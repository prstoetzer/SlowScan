import Foundation

public struct ReceiverConfiguration: Sendable, Equatable {
    /// Correct slant from the measured line rate.
    public var autoSlant = true
    /// Track tuning drift using the sync pulses.
    public var afc = true
    /// Start pictures from their sync rhythm when the VIS was missed.
    public var syncAutoStart = true
    /// Maximum tuning error accepted for VIS/FSK headers (Hz).
    public var visTolerance: Double = 250
    /// Receive sound-card clock correction in parts per million (positive = card runs fast).
    public var clockCorrectionPPM: Double = 0
    /// Restrict sync auto-start to these modes (nil = all eligible modes).
    public var syncAutoStartModes: Set<SSTVModeID>? = nil
    /// Largest slant (fractional line-rate error) the slant fit may correct.
    public var maxSlant: Double = 0.02
    /// One-sided demodulator bandwidth around 1900 Hz. Narrower is quieter, wider is sharper.
    public var demodulatorBandwidth: Double = 600
    /// Clamp discriminator clicks to this range (nil = off; testing showed clamping hurts weak-signal sync).
    public var clickLimit: ClosedRange<Float>? = nil

    public init() {}
}

public struct ReceptionInfo: Sendable, Identifiable {
    public let id: UUID
    public let mode: SSTVMode
    public let startedAt: Date
    /// What started the picture: "VIS 44", "Sync", "Manual"...
    public let trigger: String
    public var linesDecoded: Int
    public var rowsDecoded: Int
    public var frequencyOffset: Double
    public var slantPPM: Double?
    public var syncLockRatio: Double

    public var progress: Double { Double(linesDecoded) / Double(max(1, mode.lineCount)) }
}

public struct ReceivedPicture: Sendable, Identifiable {
    public var id: UUID { info.id }
    public let info: ReceptionInfo
    public let image: RGBImage
    public let completion: PictureCompletion
}

public enum ReceiverEvent: Sendable {
    case headerDetected(mode: SSTVMode, description: String, frequencyOffset: Double)
    case imageStarted(ReceptionInfo)
    case imageProgress(ReceptionInfo, rows: Range<Int>)
    case imageFinished(ReceivedPicture)
    case fskID(String)
}

/// Streaming SSTV receiver: feed it audio, get pictures.
///
/// Not thread-safe; drive it from a single queue.
public final class SSTVReceiver {
    public let sampleRate: Double
    public private(set) var configuration: ReceiverConfiguration

    private let demod: FMDemodulator
    private let track: FrequencyTrack
    private var samplesPerMs: Double
    private let vis: VISDetector
    private let fsk: FSKDetector
    private let pulses: SyncPulseDetector
    private let syncModes: SyncModeDetector
    private var decoder: ImageDecoder?
    private var info: ReceptionInfo?
    private var avtSearch: (visEnd: Double, offset: Double, description: String)?
    private var lastOffset: Double = 0
    private var scratch: [Float] = []
    private var lastDecoder: ImageDecoder?
    public private(set) var lastPicture: ReceivedPicture?

    public init(sampleRate: Double, configuration: ReceiverConfiguration = ReceiverConfiguration()) {
        self.sampleRate = sampleRate
        self.configuration = configuration
        let demod = FMDemodulator(inputRate: sampleRate, bandwidth: configuration.demodulatorBandwidth)
        demod.outputLimit = configuration.clickLimit
        self.demod = demod
        let track = FrequencyTrack(rate: demod.outputRate)
        self.track = track
        let spm = demod.outputRate * (1 + configuration.clockCorrectionPPM * 1e-6) / 1000
        self.samplesPerMs = spm
        self.vis = VISDetector(track: track, samplesPerMs: spm, tolerance: configuration.visTolerance)
        self.fsk = FSKDetector(track: track, samplesPerMs: spm, tolerance: configuration.visTolerance)
        self.pulses = SyncPulseDetector(track: track, samplesPerMs: spm)
        self.syncModes = SyncModeDetector(samplesPerMs: spm)
        syncModes.enabledModes = configuration.syncAutoStartModes
        scratch.reserveCapacity(8192)
    }

    /// Rate of the internal frequency track (samples per second).
    public var trackRate: Double { demod.outputRate }

    public func update(configuration c: ReceiverConfiguration) {
        configuration = c
        samplesPerMs = demod.outputRate * (1 + c.clockCorrectionPPM * 1e-6) / 1000
        vis.samplesPerMs = samplesPerMs
        vis.tolerance = c.visTolerance
        fsk.samplesPerMs = samplesPerMs
        fsk.tolerance = c.visTolerance
        pulses.samplesPerMs = samplesPerMs
        syncModes.samplesPerMs = samplesPerMs
        syncModes.enabledModes = c.syncAutoStartModes
        if let d = decoder {
            d.afcEnabled = c.afc
            d.autoSlant = c.autoSlant
            d.maxSlant = c.maxSlant
        }
    }

    public var isReceiving: Bool { decoder != nil }
    public var isAcquiringAVT: Bool { avtSearch != nil }
    public var currentInfo: ReceptionInfo? { info.map { updated($0) } }
    public var currentImage: RGBImage? { decoder?.image }

    // MARK: Processing

    public func process(_ samples: [Float]) -> [ReceiverEvent] {
        samples.withUnsafeBufferPointer { process($0) }
    }

    public func process(_ samples: UnsafeBufferPointer<Float>) -> [ReceiverEvent] {
        var events: [ReceiverEvent] = []
        scratch.removeAll(keepingCapacity: true)
        demod.process(samples, output: &scratch)
        track.append(contentsOf: scratch)
        runDetectors(&events)
        return events
    }

    private func runDetectors(_ events: inout [ReceiverEvent]) {
        for det in vis.poll() { handleHeader(det, &events) }
        // FSK headers/IDs never occur inside a picture; scanning picture content
        // only produces false sessions that can mask the real ID afterwards.
        let fskResults: [FSKDetector.Result]
        if decoder == nil {
            fskResults = fsk.poll()
        } else {
            fsk.skip()
            fskResults = []
        }
        for r in fskResults {
            switch r {
            case .callsign(let call, _):
                events.append(.fskID(call))
            case .narrowHeader(let det):
                handleHeader(det, &events)
            }
        }
        if decoder == nil && avtSearch == nil && configuration.syncAutoStart {
            pulses.offset = lastOffset
            for p in pulses.poll() {
                if let lock = syncModes.add(p) {
                    startFromLock(lock, &events)
                    break
                }
            }
        } else {
            pulses.skip()
        }
        if let s = avtSearch { resolveAVT(s, &events) }
        if let d = decoder {
            if let rows = d.advance(), let i = info {
                events.append(.imageProgress(updated(i), rows: rows))
            }
            if d.finished { finishCurrent(d.completion, &events) }
        }
        trimIfNeeded()
    }

    private func updated(_ i: ReceptionInfo) -> ReceptionInfo {
        guard let d = decoder ?? lastDecoder else { return i }
        var x = i
        x.linesDecoded = d.linesDecoded
        x.rowsDecoded = d.rowsDecoded
        x.frequencyOffset = d.offsetHz
        x.slantPPM = d.slantPPM
        x.syncLockRatio = d.syncLockRatio
        return x
    }

    // MARK: Starting pictures

    private func handleHeader(_ det: HeaderDetection, _ events: inout [ReceiverEvent]) {
        if det.mode.family == .avt {
            if avtSearch != nil { return }  // repeated AVT VIS
            if decoder != nil { finishCurrent(.interrupted, &events) }
            avtSearch = (det.endPosition, det.frequencyOffset, det.description)
            events.append(.headerDetected(mode: det.mode, description: det.description,
                                          frequencyOffset: det.frequencyOffset))
            return
        }
        if decoder != nil { finishCurrent(.interrupted, &events) }
        avtSearch = nil
        events.append(.headerDetected(mode: det.mode, description: det.description,
                                      frequencyOffset: det.frequencyOffset))
        let lineZero = det.endPosition + det.mode.headerDuration * samplesPerMs
        begin(mode: det.mode, lineZero: lineZero, offset: det.frequencyOffset, trigger: det.description,
              seeds: [], acquiring: false, &events)
    }

    private func startFromLock(_ lock: SyncModeDetector.Lock, _ events: inout [ReceiverEvent]) {
        let mode = lock.mode
        let k = lock.period / (mode.linePeriod * samplesPerMs)
        let lineZero = lock.firstSync - mode.syncOffset * samplesPerMs * k
        begin(mode: mode, lineZero: lineZero, offset: lastOffset, trigger: "Sync", seeds: lock.pulses,
              acquiring: false, &events)
    }

    private func begin(mode: SSTVMode, lineZero: Double, offset: Double, trigger: String,
                       seeds: [(Int, Double)], acquiring: Bool, _ events: inout [ReceiverEvent]) {
        let d = ImageDecoder(mode: mode, track: track, samplesPerMs: samplesPerMs, lineZeroStart: lineZero,
                             offsetHz: offset, afc: configuration.afc, autoSlant: configuration.autoSlant,
                             seeds: seeds, acquiring: acquiring)
        d.maxSlant = configuration.maxSlant
        decoder = d
        let i = ReceptionInfo(id: UUID(), mode: mode, startedAt: Date(), trigger: trigger,
                              linesDecoded: 0, rowsDecoded: 0, frequencyOffset: offset,
                              slantPPM: nil, syncLockRatio: 0)
        info = i
        events.append(.imageStarted(i))
        syncModes.reset()
        pulses.skip()
        if let rows = d.advance() { events.append(.imageProgress(updated(i), rows: rows)) }
        if d.finished { finishCurrent(d.completion, &events) }
    }

    /// Start decoding `mode` immediately, locking onto the next sync pulse.
    public func start(mode id: SSTVModeID) -> [ReceiverEvent] {
        var events: [ReceiverEvent] = []
        if decoder != nil { finishCurrent(.interrupted, &events) }
        avtSearch = nil
        let mode = id.mode
        let now = Double(track.end)
        let lineZero = now - mode.syncOffset * samplesPerMs
        begin(mode: mode, lineZero: lineZero, offset: lastOffset, trigger: "Manual", seeds: [],
              acquiring: mode.hasLineSync, &events)
        return events
    }

    /// Stop the picture in progress (it is still delivered as a partial picture).
    public func stop() -> [ReceiverEvent] {
        var events: [ReceiverEvent] = []
        avtSearch = nil
        if decoder != nil { finishCurrent(.stopped, &events) }
        return events
    }

    /// Signal end of input (for file decoding): pad with silence and finish.
    public func flush() -> [ReceiverEvent] {
        var events: [ReceiverEvent] = []
        let pad = [Float](repeating: 0, count: Int(sampleRate * 2))
        events += process(pad)
        if let s = avtSearch { resolveAVT(s, &events, force: true) }
        if decoder != nil { finishCurrent(.stopped, &events) }
        return events
    }

    /// Forget all state (after transmitting, for example).
    public func reset() {
        decoder = nil
        info = nil
        avtSearch = nil
        demod.reset()
        track.reset(at: track.end)
        vis.reset()
        fsk.reset()
        pulses.skip()
        syncModes.reset()
    }

    /// Re-render the most recent picture with manual slant (ppm) and shift (ms) corrections.
    public func adjustLastPicture(slantPPM: Double, shiftMs: Double) -> RGBImage? {
        guard let d = lastDecoder else { return nil }
        return d.adjust(slantPPM: slantPPM, shiftMs: shiftMs)
    }

    // MARK: Finishing

    private func finishCurrent(_ reason: PictureCompletion, _ events: inout [ReceiverEvent]) {
        guard let d = decoder, let i = info else { return }
        if !d.finished { d.finish(reason) }
        lastOffset = d.offsetHz
        let final = updated(i)
        d.detach()
        let pic = ReceivedPicture(info: final, image: d.image, completion: d.completion)
        lastPicture = pic
        lastDecoder = d
        decoder = nil
        info = nil
        events.append(.imageFinished(pic))
        // Look for an FSK ID right after the last good line.
        fsk.rewind(toMs: d.endOfDecodedLines / samplesPerMs - 200)
        syncModes.reset()
        pulses.skip()
    }

    // MARK: AVT

    private static let avtFrameMs = 9.7646

    private func avtScore(_ h0: Double, offset: Double) -> Double {
        let frame = Self.avtFrameMs * samplesPerMs
        var se = 0.0
        var n = 0
        var sd = 0x5FA0
        for f in 0..<32 {
            let fs = h0 + Double(f * 17) * frame
            for slot in 0..<17 {
                let expected: Double
                if slot == 0 { expected = 1900 } else { expected = ((sd >> (16 - slot)) & 1) == 1 ? 1600 : 2200 }
                let a = fs + (Double(slot) + 0.2) * frame
                let b = fs + (Double(slot) + 0.8) * frame
                let m = track.mean(from: a, to: b) - offset
                se += (m - expected) * (m - expected)
                n += 1
            }
            sd = ((sd & 0xFF00) - 0x0100) | ((sd & 0x00FF) + 0x0001)
        }
        return sqrt(se / Double(n))
    }

    private func resolveAVT(_ s: (visEnd: Double, offset: Double, description: String),
                            _ events: inout [ReceiverEvent], force: Bool = false) {
        let headerMs = 32 * 17 * Self.avtFrameMs
        let needed = s.visEnd + (2 * 910 + headerMs + 30) * samplesPerMs
        if Double(track.end) < needed && !force { return }
        avtSearch = nil
        var best: (score: Double, start: Double)?
        for k in 0...2 {
            let nominal = s.visEnd + Double(k) * 910 * samplesPerMs
            if nominal + (headerMs + 5) * samplesPerMs > Double(track.end) { continue }
            var delta = -10.0
            while delta <= 10.0 {
                let h0 = nominal + delta * samplesPerMs
                let sc = avtScore(h0, offset: s.offset)
                if best == nil || sc < best!.score { best = (sc, h0) }
                delta += 0.5
            }
        }
        guard var b = best, b.score < 180 else { return }
        // Fine search.
        var delta = -0.5
        let coarse = b.start
        while delta <= 0.5 {
            let h0 = coarse + delta * samplesPerMs
            let sc = avtScore(h0, offset: s.offset)
            if sc < b.score { b = (sc, h0) }
            delta += 0.05
        }
        let lineZero = b.start + (headerMs + 0.30514375) * samplesPerMs
        begin(mode: SSTVModeID.avt90.mode, lineZero: lineZero, offset: s.offset, trigger: s.description,
              seeds: [], acquiring: false, &events)
    }

    // MARK: Housekeeping

    private func trimIfNeeded() {
        let keepSamples = Int(16_000 * samplesPerMs)
        var keepFrom = track.end - keepSamples
        if let d = decoder {
            keepFrom = min(keepFrom, Int(d.originStart) - Int(2000 * samplesPerMs))
        }
        if let s = avtSearch {
            keepFrom = min(keepFrom, Int(s.visEnd) - Int(1000 * samplesPerMs))
        }
        if keepFrom - track.base > Int(8000 * samplesPerMs) {
            track.trim(before: keepFrom)
        }
    }
}
