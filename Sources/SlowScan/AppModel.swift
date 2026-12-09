import AppKit
import AVFoundation
import CoreAudio
import Foundation
import HamlibControl
import Observation
import SSTVCore
import UniformTypeIdentifiers

enum TXState: Equatable {
    case idle, preparing, keying, sending, unkeying, tuning

    var label: String {
        switch self {
        case .idle: return "Ready"
        case .preparing: return "Encoding…"
        case .keying: return "Keying…"
        case .sending: return "Transmitting"
        case .unkeying: return "Unkeying…"
        case .tuning: return "Tune tone"
        }
    }

    var onAir: Bool { self == .sending || self == .tuning || self == .keying || self == .unkeying }
}

/// Central controller: owns audio I/O, the SSTV receiver, the transmitter,
/// the radio controller and the gallery. Observable state lives on the main
/// queue; DSP runs on `dsp`.
@Observable
final class AppModel {
    // MARK: Audio
    private(set) var inputDevices: [AudioDeviceInfo] = []
    private(set) var outputDevices: [AudioDeviceInfo] = []
    private(set) var isListening = false
    var audioError: String?
    private(set) var inputLevelDB: Float = -100
    private(set) var inputDeviceName = ""
    private(set) var inputRate: Double = 0
    private(set) var isRecording = false

    // MARK: Receive
    private(set) var rxImage: CGImage?
    private(set) var rxInfo: ReceptionInfo?
    private(set) var rxStatus = "Not listening"
    private(set) var lastHeader: String?
    private(set) var lastFSKID: String?
    var manualMode: SSTVModeID = .martin1
    var slantAdjust: Double = 0
    var shiftAdjust: Double = 0
    private(set) var canAdjustLast = false
    private(set) var lastPictureItem: GalleryItem?
    private(set) var lastPicture: ReceivedPicture?

    // MARK: Waterfall
    private(set) var waterfall: CGImage?
    let waterfallMinHz = 300.0
    let waterfallMaxHz = 2800.0

    // MARK: Transmit
    var txMode: SSTVModeID
    private(set) var txSource: CGImage?
    private(set) var txSourceName = "Test card"
    var txFit: TXFit
    var overlays: [TextOverlay]
    var theirCall = ""
    var rst = "595"
    private(set) var txPreview: CGImage?
    private(set) var txState: TXState = .idle
    private(set) var txProgress: Double = 0
    private(set) var txRow: Int?
    private(set) var txRemaining: TimeInterval = 0
    var txError: String?

    // MARK: Subsystems
    let rig = RigController()
    let gallery: GalleryStore

    // MARK: Internals
    private let input = AudioInput()
    private let output = AudioOutput()
    private let dsp = DispatchQueue(label: "SlowScan.dsp", qos: .userInitiated)
    @ObservationIgnored private var dspTimer: DispatchSourceTimer?
    @ObservationIgnored private var receiver: SSTVReceiver?
    @ObservationIgnored private var spectrum: SpectrumAnalyzer?
    private let waterfallRenderer = WaterfallRenderer()
    @ObservationIgnored private var rxMuted = false
    @ObservationIgnored private var imageDirty = false
    @ObservationIgnored private var lastImagePush = Date.distantPast
    @ObservationIgnored private var lastWaterfallPush = Date.distantPast
    @ObservationIgnored private var recorder: WAVRecorder?
    @ObservationIgnored private var transmission: EncodedTransmission?
    @ObservationIgnored private var txPicture: CGImage?
    @ObservationIgnored private var txTimer: Timer?
    @ObservationIgnored private var txWatchdog: Timer?
    @ObservationIgnored private var lastPictureTime: Date?
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?
    @ObservationIgnored private var lastReceiverConfig: ReceiverConfiguration?

    init() {
        Keys.registerDefaults()
        let d = UserDefaults.standard
        txMode = SSTVModeID(rawValue: d.string(forKey: Keys.txMode) ?? "") ?? .martin1
        txFit = TXFit(rawValue: d.string(forKey: Keys.txFit) ?? "") ?? .fill
        if let data = d.data(forKey: Keys.overlays),
           let saved = try? JSONDecoder().decode([TextOverlay].self, from: data) {
            overlays = saved
        } else {
            overlays = TextOverlay.defaults
        }
        gallery = GalleryStore(folder: AppSettings().galleryFolder)
        output.onFinished = { [weak self] in self?.playbackFinished() }
        refreshDevices()
        refreshTXPreview()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.settingsChanged()
            }
        if d.bool(forKey: Keys.listenOnLaunch) {
            DispatchQueue.main.async { [weak self] in self?.startListening() }
        }
        if d.bool(forKey: Keys.autoConnectRig) {
            DispatchQueue.main.async { [weak self] in self?.rig.connect() }
        }
    }

    // MARK: - Settings

    private func settingsChanged() {
        let s = AppSettings()
        input.channelSelection = s.inputChannel
        let cfg = s.receiverConfiguration
        if cfg != lastReceiverConfig {
            let rebuild = cfg.demodulatorBandwidth != lastReceiverConfig?.demodulatorBandwidth
            lastReceiverConfig = cfg
            dsp.async { [weak self] in
                guard let self, let rx = self.receiver else { return }
                if rebuild {
                    // The receive filter is fixed when the demodulator is built.
                    self.receiver = SSTVReceiver(sampleRate: rx.sampleRate, configuration: cfg)
                } else {
                    rx.update(configuration: cfg)
                }
            }
        }
        gallery.setFolder(s.galleryFolder)
        refreshTXPreview()
    }

    func refreshDevices() {
        inputDevices = AudioDevices.inputs
        outputDevices = AudioDevices.outputs
    }

    // MARK: - Listening

    func toggleListening() {
        if isListening { stopListening() } else { startListening() }
    }

    func startListening() {
        guard !isListening else { return }
        audioError = nil
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            openInput()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { [weak self] in
                    if granted {
                        self?.openInput()
                    } else {
                        self?.audioError = "SlowScan needs microphone access to receive. Enable it in System Settings › Privacy & Security › Microphone."
                    }
                }
            }
        default:
            audioError = "Microphone access is turned off for SlowScan. Enable it in System Settings › Privacy & Security › Microphone, then click Listen."
        }
    }

    private func openInput() {
        refreshDevices()
        guard let device = AudioDevices.resolve(uid: UserDefaults.standard.string(forKey: Keys.inputDeviceUID), input: true) else {
            audioError = "No audio input device was found."
            return
        }
        do {
            let s = AppSettings()
            input.channelSelection = s.inputChannel
            try input.start(deviceID: device.id)
            let rate = input.sampleRate
            let cfg = s.receiverConfiguration
            lastReceiverConfig = cfg
            let maxHz = waterfallMaxHz
            dsp.async { [weak self] in
                self?.receiver = SSTVReceiver(sampleRate: rate, configuration: cfg)
                self?.spectrum = SpectrumAnalyzer(sampleRate: rate, maxFrequency: maxHz + 100)
                self?.rxMuted = false
            }
            inputDeviceName = device.name
            inputRate = rate
            isListening = true
            rxStatus = "Listening · \(device.name) · \(Int(rate)) Hz"
            startDSPTimer()
        } catch {
            audioError = "Could not open \(device.name): \(error.localizedDescription)"
        }
    }

    func stopListening() {
        dspTimer?.cancel()
        dspTimer = nil
        input.stop()
        stopRecording()
        isListening = false
        rxStatus = "Not listening"
        dsp.async { [weak self] in
            self?.receiver = nil
            self?.spectrum = nil
        }
    }

    /// Re-open the input (after the device or channel changed).
    func restartListening() {
        guard isListening else { return }
        stopListening()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.startListening() }
    }

    // MARK: - DSP loop

    private func startDSPTimer() {
        dspTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: dsp)
        t.schedule(deadline: .now() + .milliseconds(30), repeating: .milliseconds(30), leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.dspTick() }
        t.resume()
        dspTimer = t
    }

    /// Runs on the DSP queue.
    private func dspTick() {
        let samples = input.ring.read()
        guard !samples.isEmpty else { return }

        var sum: Float = 0
        for s in samples { sum += s * s }
        let rmsDB = 10 * log10(max(sum / Float(samples.count), 1e-12))

        recorder?.append(samples)

        if let sa = spectrum {
            for row in sa.process(samples) { waterfallRenderer.add(row, binWidth: sa.binWidth) }
        }
        let now = Date()
        var wf: CGImage?
        if now.timeIntervalSince(lastWaterfallPush) > 0.06 {
            wf = waterfallRenderer.makeImage()
            lastWaterfallPush = now
        }

        var events: [ReceiverEvent] = []
        if !rxMuted, let rx = receiver { events = rx.process(samples) }
        var finished: [(ReceivedPicture, CGImage)] = []
        for e in events {
            switch e {
            case .imageStarted, .imageProgress: imageDirty = true
            case .imageFinished(let pic):
                if let cg = ImageConversion.cgImage(from: pic.image) { finished.append((pic, cg)) }
                imageDirty = false
            default: break
            }
        }
        var live: CGImage?
        if imageDirty, now.timeIntervalSince(lastImagePush) > 0.12, let img = receiver?.currentImage {
            live = ImageConversion.cgImage(from: img)
            imageDirty = false
            lastImagePush = now
        }
        let info = receiver?.currentInfo
        DispatchQueue.main.async { [weak self] in
            self?.applyDSP(levelDB: rmsDB, waterfall: wf, live: live, info: info, events: events, finished: finished)
        }
    }

    private func applyDSP(levelDB: Float, waterfall wf: CGImage?, live: CGImage?, info: ReceptionInfo?,
                          events: [ReceiverEvent], finished: [(ReceivedPicture, CGImage)]) {
        let level = (levelDB * 2).rounded() / 2
        if level != inputLevelDB { inputLevelDB = level }
        if let wf { waterfall = wf }
        for e in events {
            switch e {
            case .headerDetected(let mode, let desc, let offset):
                lastHeader = String(format: "%@ → %@ (%+.0f Hz)", desc, mode.name, offset)
            case .imageStarted(let i):
                rxStatus = "Receiving \(i.mode.name) · \(i.trigger)"
                canAdjustLast = false
                slantAdjust = 0
                shiftAdjust = 0
                lastFSKID = nil
            case .fskID(let call):
                lastFSKID = call
                attachCallsign(call)
            default:
                break
            }
        }
        if let live { rxImage = live }
        // Assign only on change: every assignment invalidates the views that read it.
        let changed = (info == nil) != (rxInfo == nil) || info?.id != rxInfo?.id
            || info?.linesDecoded != rxInfo?.linesDecoded
            || info?.frequencyOffset != rxInfo?.frequencyOffset
        if changed { rxInfo = info }
        if let i = info {
            let status = "Receiving \(i.mode.name) · line \(i.linesDecoded)/\(i.mode.lineCount)"
            if status != rxStatus { rxStatus = status }
        }
        for (pic, cg) in finished { pictureFinished(pic, image: cg) }
    }

    private func pictureFinished(_ pic: ReceivedPicture, image: CGImage) {
        rxImage = image
        rxInfo = nil
        lastPicture = pic
        lastPictureTime = Date()
        canAdjustLast = true
        let pct = Double(pic.info.linesDecoded) / Double(max(1, pic.info.mode.lineCount)) * 100
        let how: String
        switch pic.completion {
        case .complete: how = "complete"
        case .signalLost: how = String(format: "signal lost at %.0f%%", pct)
        case .stopped: how = String(format: "stopped at %.0f%%", pct)
        case .interrupted: how = String(format: "interrupted at %.0f%%", pct)
        }
        rxStatus = "\(pic.info.mode.name) \(how)"
        let s = AppSettings()
        guard s.autoSave, pct >= Double(s.minSavePercent) else {
            lastPictureItem = nil
            return
        }
        let item = GalleryItem(kind: .received, fileName: "", modeShortName: pic.info.mode.shortName,
                               modeName: pic.info.mode.name, date: pic.info.startedAt,
                               frequency: rig.status.frequency, callsign: nil,
                               completion: pic.completion.rawValue, slantPPM: pic.info.slantPPM,
                               offsetHz: pic.info.frequencyOffset, trigger: pic.info.trigger)
        lastPictureItem = try? gallery.add(image, item: item)
    }

    private func attachCallsign(_ call: String) {
        guard let t = lastPictureTime, Date().timeIntervalSince(t) < 30,
              var item = lastPictureItem, item.callsign == nil else { return }
        item.callsign = call
        gallery.update(item)
        lastPictureItem = item
    }

    // MARK: - Receive controls

    func forceStart() {
        guard isListening else { startListening(); return }
        let mode = manualMode
        dsp.async { [weak self] in
            guard let self, let rx = self.receiver else { return }
            let events = rx.start(mode: mode)
            let info = rx.currentInfo
            self.imageDirty = true
            DispatchQueue.main.async {
                self.applyDSP(levelDB: self.inputLevelDB, waterfall: nil, live: nil, info: info, events: events, finished: [])
            }
        }
    }

    func stopReception() {
        dsp.async { [weak self] in
            guard let self, let rx = self.receiver else { return }
            let events = rx.stop()
            var finished: [(ReceivedPicture, CGImage)] = []
            for e in events {
                if case .imageFinished(let p) = e, let cg = ImageConversion.cgImage(from: p.image) { finished.append((p, cg)) }
            }
            let done = finished
            DispatchQueue.main.async {
                self.applyDSP(levelDB: self.inputLevelDB, waterfall: nil, live: nil, info: nil, events: events, finished: done)
            }
        }
    }

    /// Re-render the last picture with the slant/shift sliders.
    func applyAdjustment() {
        let slant = slantAdjust
        let shift = shiftAdjust
        dsp.async { [weak self] in
            guard let self, let img = self.receiver?.adjustLastPicture(slantPPM: slant, shiftMs: shift),
                  let cg = ImageConversion.cgImage(from: img) else { return }
            DispatchQueue.main.async {
                self.rxImage = cg
                if let item = self.lastPictureItem { self.gallery.replaceImage(cg, for: item) }
            }
        }
    }

    func resetAdjustment() {
        slantAdjust = 0
        shiftAdjust = 0
        applyAdjustment()
    }

    func useFSKIDAsTheirCall() {
        if let id = lastFSKID { theirCall = id }
        refreshTXPreview()
    }

    // MARK: - Recording

    func toggleRecording() {
        if isRecording { stopRecording(); return }
        guard isListening else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.wav]
        panel.nameFieldStringValue = "SlowScan-\(Self.fileStamp()).wav"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let rec = try WAVRecorder(url: url, sampleRate: input.sampleRate)
            dsp.async { [weak self] in self?.recorder = rec }
            isRecording = true
        } catch {
            audioError = "Could not start recording: \(error.localizedDescription)"
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        dsp.async { [weak self] in
            self?.recorder?.close()
            self?.recorder = nil
        }
    }

    // MARK: - Decoding files

    func openAudioFilePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.audio]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        decodeAudioFile(url)
    }

    func decodeAudioFile(_ url: URL) {
        rxStatus = "Decoding \(url.lastPathComponent)…"
        let cfg = AppSettings().receiverConfiguration
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (samples, rate) = try AudioFileReader.readMono(url)
                let rx = SSTVReceiver(sampleRate: rate, configuration: cfg)
                var pictures: [ReceivedPicture] = []
                var calls: [Int: String] = [:]
                func collect(_ events: [ReceiverEvent]) {
                    for e in events {
                        switch e {
                        case .imageFinished(let p): pictures.append(p)
                        case .fskID(let c): if !pictures.isEmpty { calls[pictures.count - 1] = c }
                        default: break
                        }
                    }
                }
                var i = 0
                while i < samples.count {
                    let e = min(samples.count, i + 16384)
                    collect(samples[i..<e].withUnsafeBufferPointer { rx.process($0) })
                    i = e
                }
                collect(rx.flush())
                let decoded = pictures
                let callsigns = calls
                let images = decoded.map { ImageConversion.cgImage(from: $0.image) }
                DispatchQueue.main.async {
                    for (n, p) in decoded.enumerated() {
                        guard let cg = images[n] else { continue }
                        let item = GalleryItem(kind: .received, fileName: "", modeShortName: p.info.mode.shortName,
                                               modeName: p.info.mode.name, date: Date(), frequency: nil,
                                               callsign: callsigns[n], completion: p.completion.rawValue,
                                               slantPPM: p.info.slantPPM, offsetHz: p.info.frequencyOffset,
                                               trigger: "File · " + p.info.trigger)
                        _ = try? self.gallery.add(cg, item: item)
                        self.rxImage = cg
                    }
                    self.rxStatus = decoded.isEmpty
                        ? "No SSTV pictures found in \(url.lastPathComponent)"
                        : "Decoded \(decoded.count) picture\(decoded.count == 1 ? "" : "s") from \(url.lastPathComponent)"
                }
            } catch {
                DispatchQueue.main.async { self.audioError = "Could not decode \(url.lastPathComponent): \(error.localizedDescription)" }
            }
        }
    }

    // MARK: - Transmit image

    var txModeInfo: SSTVMode { txMode.mode }

    func txSettingsChanged() {
        let d = UserDefaults.standard
        d.set(txMode.rawValue, forKey: Keys.txMode)
        d.set(txFit.rawValue, forKey: Keys.txFit)
        if let data = try? JSONEncoder().encode(overlays) { d.set(data, forKey: Keys.overlays) }
        refreshTXPreview()
    }

    func refreshTXPreview() {
        let mode = txMode.mode
        let s = AppSettings()
        let macros = OverlayMacros(myCall: s.callsign, myName: s.operatorName, myGrid: s.grid,
                                   theirCall: theirCall.uppercased().trimmingCharacters(in: .whitespaces),
                                   rst: rst, modeName: mode.shortName, date: Date())
        txPreview = TXComposer.render(source: txSource, width: mode.width, height: mode.height, fit: txFit,
                                      overlays: overlays, macros: macros)
    }

    func setTXImage(_ image: CGImage?, name: String) {
        txSource = image
        txSourceName = image == nil ? "Test card" : name
        refreshTXPreview()
    }

    func loadTXImage(url: URL) {
        guard let img = ImageConversion.loadImage(url: url) else {
            txError = "Could not open \(url.lastPathComponent) as an image."
            return
        }
        setTXImage(img, name: url.lastPathComponent)
    }

    func openTXImagePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadTXImage(url: url)
    }

    func pasteTXImage() {
        if let img = ImageConversion.pasteboardImage() {
            setTXImage(img, name: "Pasted image")
        } else {
            txError = "The clipboard does not contain an image."
        }
    }

    func useLastReceivedAsTX() {
        guard let img = rxImage else { return }
        setTXImage(img, name: "Last received picture")
    }

    func useGalleryItemAsTX(_ item: GalleryItem) {
        guard let img = gallery.cgImage(for: item) else { return }
        setTXImage(img, name: item.title)
    }

    func clearTXImage() { setTXImage(nil, name: "") }

    func applyPreset(_ preset: [TextOverlay]) {
        overlays = preset.map { var o = $0; o.id = UUID(); return o }
        txSettingsChanged()
    }

    // MARK: - Transmitting

    private func outputDevice() -> AudioDeviceInfo? {
        AudioDevices.resolve(uid: UserDefaults.standard.string(forKey: Keys.outputDeviceUID), input: false)
    }

    func transmit() {
        guard txState == .idle else { return }
        txError = nil
        refreshTXPreview()
        let mode = txMode.mode
        guard let preview = txPreview,
              let rgb = ImageConversion.rgbImage(from: preview, width: mode.width, height: mode.height) else {
            txError = "Could not prepare the transmit picture."
            return
        }
        guard let device = outputDevice() else {
            txError = "No audio output device was found."
            return
        }
        let rate = AudioOutput.preferredSampleRate(deviceID: device.id)
        let options = AppSettings().transmitOptions(sampleRate: rate)
        txPicture = preview
        txState = .preparing
        DispatchQueue.global(qos: .userInitiated).async {
            let tx = SSTVEncoder.encode(rgb, mode: mode, options: options)
            DispatchQueue.main.async { self.keyAndPlay(tx.samples, sampleRate: tx.sampleRate, deviceID: device.id, transmission: tx) }
        }
    }

    /// Transmit a steady tone (default 1900 Hz) for up to 10 s to set levels.
    func tune() {
        guard txState == .idle else { return }
        guard let device = outputDevice() else {
            txError = "No audio output device was found."
            return
        }
        let s = AppSettings()
        let rate = AudioOutput.preferredSampleRate(deviceID: device.id)
        let tone = SSTVEncoder.tone(s.tuneFrequency, seconds: 10, sampleRate: rate, amplitude: s.txLevel)
        txPicture = nil
        txState = .preparing
        keyAndPlay(tone, sampleRate: rate, deviceID: device.id, transmission: nil, tuning: true)
    }

    private func keyAndPlay(_ samples: [Float], sampleRate: Double, deviceID: AudioDeviceID,
                            transmission tx: EncodedTransmission?, tuning: Bool = false) {
        guard txState == .preparing else { return }  // stopped while encoding
        transmission = tx
        setRXMuted(true)
        txState = .keying
        rig.setPTT(true) { [weak self] error in
            guard let self else { return }
            guard self.txState == .keying else {
                self.rig.setPTT(false)
                return
            }
            if let error {
                self.failTX("Could not key the radio: \(error.localizedDescription)")
                return
            }
            let lead = self.rig.isConnected ? AppSettings().pttLeadMs : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(lead)) { [weak self] in
                guard let self, self.txState == .keying else { return }
                do {
                    try self.output.play(samples, sampleRate: sampleRate, deviceID: deviceID)
                    self.txState = tuning ? .tuning : .sending
                    self.startTXProgress(sampleRate: sampleRate)
                    self.armWatchdog(seconds: Double(samples.count) / sampleRate + 20)
                } catch {
                    self.failTX(error.localizedDescription)
                }
            }
        }
    }

    private func startTXProgress(sampleRate: Double) {
        txTimer?.invalidate()
        txTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let p = self.output.progress
            guard p.total > 0 else { return }
            self.txProgress = Double(p.position) / Double(p.total)
            self.txRemaining = Double(p.total - p.position) / sampleRate
            self.txRow = self.transmission?.row(atSample: p.position)
        }
    }

    private func armWatchdog(seconds: Double) {
        txWatchdog?.invalidate()
        txWatchdog = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, self.txState != .idle else { return }
            self.txError = "Transmit watchdog expired; the transmitter was unkeyed."
            self.stopTransmit()
        }
    }

    private func playbackFinished() {
        guard txState == .sending || txState == .tuning else { return }
        let sent = txState == .sending
        txState = .unkeying
        let tail = rig.isConnected ? AppSettings().pttTailMs : 50
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(tail)) { [weak self] in
            guard let self else { return }
            self.output.stop()
            self.rig.setPTT(false) { [weak self] _ in self?.finishTX(saveSent: sent) }
        }
    }

    func stopTransmit() {
        switch txState {
        case .idle:
            return
        case .preparing:
            txState = .idle
        default:
            output.stop()
            rig.setPTT(false) { _ in }
            finishTX(saveSent: false)
        }
    }

    /// Stop whatever is happening (⌘.).
    func stopAll() {
        if txState != .idle { stopTransmit() } else { stopReception() }
    }

    private func failTX(_ message: String) {
        output.stop()
        rig.setPTT(false) { _ in }
        txError = message
        finishTX(saveSent: false)
    }

    private func finishTX(saveSent: Bool) {
        guard txState != .idle else { return }
        txTimer?.invalidate()
        txTimer = nil
        txWatchdog?.invalidate()
        txWatchdog = nil
        if saveSent, AppSettings().saveSent, let img = txPicture, let tx = transmission {
            let item = GalleryItem(kind: .sent, fileName: "", modeShortName: tx.mode.shortName, modeName: tx.mode.name,
                                   date: Date(), frequency: rig.status.frequency,
                                   callsign: theirCall.isEmpty ? nil : theirCall.uppercased(),
                                   completion: nil, slantPPM: nil, offsetHz: nil, trigger: nil)
            _ = try? gallery.add(img, item: item)
        }
        transmission = nil
        txState = .idle
        txProgress = 0
        txRow = nil
        txRemaining = 0
        setRXMuted(false)
    }

    private func setRXMuted(_ muted: Bool) {
        dsp.async { [weak self] in
            guard let self else { return }
            if !muted {
                // Drop whatever was captured while transmitting.
                _ = self.input.ring.read()
                self.receiver?.reset()
            }
            self.rxMuted = muted
        }
    }

    // MARK: - Export

    func exportTXWAV() {
        refreshTXPreview()
        let mode = txMode.mode
        guard let preview = txPreview,
              let rgb = ImageConversion.rgbImage(from: preview, width: mode.width, height: mode.height) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.wav]
        panel.nameFieldStringValue = "\(mode.shortName)-\(Self.fileStamp()).wav"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let options = AppSettings().transmitOptions(sampleRate: 48000)
        DispatchQueue.global(qos: .userInitiated).async {
            let tx = SSTVEncoder.encode(rgb, mode: mode, options: options)
            do {
                try WAVFile.write16(tx.samples, sampleRate: tx.sampleRate, to: url)
            } catch {
                DispatchQueue.main.async { self.txError = "Could not write \(url.lastPathComponent): \(error.localizedDescription)" }
            }
        }
    }

    func saveRXImageAs() {
        guard let img = rxImage else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.png]
        let mode = lastPicture?.info.mode.shortName ?? "SSTV"
        panel.nameFieldStringValue = "\(mode)-\(Self.fileStamp()).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try ImageConversion.writePNG(img, to: url) } catch { audioError = error.localizedDescription }
    }

    func copyRXImage() {
        if let img = rxImage { ImageConversion.copyToPasteboard(img) }
    }

    func revealInFinder(_ item: GalleryItem) {
        NSWorkspace.shared.activateFileViewerSelecting([gallery.url(for: item)])
    }

    func showGalleryItem(_ item: GalleryItem) {
        if let img = gallery.cgImage(for: item) { rxImage = img }
    }

    // MARK: - Lifecycle

    func shutdown() {
        if txState != .idle { output.stop() }
        rig.shutdown()
        dspTimer?.cancel()
        dspTimer = nil
        input.stop()
        dsp.sync {
            recorder?.close()
            recorder = nil
        }
    }

    static func fileStamp() -> String {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}
