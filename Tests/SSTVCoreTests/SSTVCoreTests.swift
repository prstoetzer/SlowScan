import XCTest
@testable import SSTVCore

/// Deterministic Gaussian noise (xorshift + Box-Muller).
struct TestNoise {
    var state: UInt64 = 0x2545_F491_4F6C_DD1D
    mutating func gaussian() -> Double {
        func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
        let u1 = max(1e-12, next())
        return sqrt(-2 * log(u1)) * cos(2 * Double.pi * next())
    }
}

enum Channel {
    static func addNoise(_ x: [Float], snrDB: Double, rate: Double) -> [Float] {
        var p = 0.0
        for s in x { p += Double(s) * Double(s) }
        p /= Double(max(1, x.count))
        let sigma = sqrt(p / pow(10, snrDB / 10) * (rate / 2) / 3000)
        var g = TestNoise()
        return x.map { $0 + Float(sigma * g.gaussian()) }
    }

    static func skew(_ x: [Float], ppm: Double) -> [Float] {
        let ratio = 1 + ppm * 1e-6
        let n = Int(Double(x.count) / ratio)
        return (0..<n).map { i in
            let t = Double(i) * ratio
            let k = min(Int(t), x.count - 2)
            let f = Float(t - Double(k))
            return x[k] + (x[k + 1] - x[k]) * f
        }
    }

    /// Single-sideband style frequency shift using a Hilbert FIR.
    static func shift(_ x: [Float], hz: Double, rate: Double) -> [Float] {
        let n = 255, m = n / 2
        var h = [Double](repeating: 0, count: n)
        for i in 0..<n where (i - m) % 2 != 0 {
            let w = 0.42 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1)) + 0.08 * cos(4 * Double.pi * Double(i) / Double(n - 1))
            h[i] = 2 / (Double.pi * Double(i - m)) * w
        }
        var out = [Float](repeating: 0, count: x.count)
        for i in 0..<x.count {
            var q = 0.0
            for j in 0..<n {
                let idx = i + m - j
                if idx >= 0 && idx < x.count { q += h[j] * Double(x[idx]) }
            }
            let ph = 2 * Double.pi * hz * Double(i) / rate
            out[i] = Float(Double(x[i]) * cos(ph) - q * sin(ph))
        }
        return out
    }
}

final class SSTVCoreTests: XCTestCase {

    // MARK: Helpers

    func reference(_ img: RGBImage, _ mode: SSTVMode) -> RGBImage {
        guard !mode.isColor else { return img }
        var out = img
        for i in 0..<(img.width * img.height) {
            let r = Double(img.pixels[i * 3]), g = Double(img.pixels[i * 3 + 1]), b = Double(img.pixels[i * 3 + 2])
            let v = mode.colorEncoding == .grayStudio
                ? ColorMath.studioLumaToGray(ColorMath.studioLuma(r, g, b))
                : ColorMath.clampByte(ColorMath.fullLuma(r, g, b))
            out.pixels[i * 3] = v; out.pixels[i * 3 + 1] = v; out.pixels[i * 3 + 2] = v
        }
        return out
    }

    func transmit(_ mode: SSTVMode, rate: Double, fskID: String? = nil,
                  pattern: RGBImage.Pattern = .testCard) -> (RGBImage, [Float]) {
        let img = RGBImage.testPattern(pattern, width: mode.width, height: mode.height)
        var o = TransmitOptions()
        o.sampleRate = rate
        o.fskID = fskID
        var audio = [Float](repeating: 0, count: Int(rate * 0.3))
        audio += SSTVEncoder.encode(img, mode: mode, options: o).samples
        audio += [Float](repeating: 0, count: Int(rate * 0.3))
        return (img, audio)
    }

    struct Result {
        var pictures: [ReceivedPicture] = []
        var ids: [String] = []
        var headers: [String] = []
    }

    func receive(_ audio: [Float], rate: Double, config: ReceiverConfiguration = ReceiverConfiguration(),
                 manual: SSTVModeID? = nil) -> Result {
        let rx = SSTVReceiver(sampleRate: rate, configuration: config)
        var r = Result()
        func handle(_ ev: [ReceiverEvent]) {
            for e in ev {
                switch e {
                case .imageFinished(let p): r.pictures.append(p)
                case .fskID(let s): r.ids.append(s)
                case .headerDetected(_, let d, _): r.headers.append(d)
                default: break
                }
            }
        }
        var i = 0
        var started = manual == nil
        while i < audio.count {
            let e = min(audio.count, i + 2048)
            handle(audio[i..<e].withUnsafeBufferPointer { rx.process($0) })
            if !started, let m = manual { handle(rx.start(mode: m)); started = true }
            i = e
        }
        handle(rx.flush())
        return r
    }

    // MARK: Mode table

    func testLinePeriodsMatchMMSSTV() {
        // Line periods (ms) from MMSSTV's CSSTVSET::GetTiming.
        let expected: [SSTVModeID: Double] = [
            .robot36: 150, .robot72: 300, .robot24: 200, .bw8: 66.89709, .bw12: 100,
            .martin1: 446.446, .martin2: 226.798, .scottie1: 428.22, .scottie2: 277.692, .scottieDX: 1050.3,
            .sc2_180: 711.0437, .sc2_120: 475.52248, .sc2_60: 240.3846,
            .pd50: 388.160, .pd90: 703.040, .pd120: 508.480, .pd160: 804.416, .pd180: 754.24,
            .pd240: 1000, .pd290: 937.28, .p3: 409.375, .p5: 614.0625, .p7: 818.75,
            .mr73: 286.3, .mr90: 352.3, .mr115: 450.3, .mr140: 548.3, .mr175: 684.3,
            .mp73: 570, .mp115: 902, .mp140: 1090, .mp175: 1370,
            .ml180: 363.3, .ml240: 483.3, .ml280: 565.3, .ml320: 645.3,
            .mn73: 570, .mn110: 858, .mn140: 1090, .mc110: 428.5, .mc140: 548.5, .mc180: 704.5,
            .avt90: 375,
        ]
        for (id, ms) in expected {
            XCTAssertEqual(id.mode.linePeriod, ms, accuracy: 0.002, "\(id)")
        }
    }

    func testVISCodesUniqueAndParity() {
        var seen = Set<UInt32>()
        for m in SSTVMode.all {
            let key: UInt32
            switch m.vis {
            case .standard(let v), .avt(let v): key = UInt32(v)
            case .extended(let v): key = 0x10000 | UInt32(v)
            case .narrow(let v): key = 0x20000 | UInt32(v)
            case .none: continue
            }
            XCTAssertFalse(seen.contains(key), "Duplicate VIS for \(m.name)")
            seen.insert(key)
        }
        // Standard codes use even parity except B/W 12, which MMSSTV sends with odd parity.
        for m in SSTVMode.all {
            if case .standard(let v) = m.vis {
                let ones = (v & 0x7F).nonzeroBitCount + Int(v >> 7)
                if m.id == .bw12 { XCTAssertEqual(ones % 2, 1) } else { XCTAssertEqual(ones % 2, 0, m.name) }
            }
        }
        XCTAssertEqual(SSTVMode.all.count, SSTVModeID.allCases.count)
    }

    func testImageGeometry() {
        XCTAssertEqual(SSTVModeID.pd290.mode.resolutionString, "800×616")
        XCTAssertEqual(SSTVModeID.pd160.mode.resolutionString, "512×400")
        XCTAssertEqual(SSTVModeID.robot24.mode.resolutionString, "320×240")
        XCTAssertEqual(SSTVModeID.martin3.mode.resolutionString, "320×256")
        XCTAssertEqual(SSTVModeID.scottie1.mode.syncOffset, 1.5 + 138.24 + 1.5 + 138.24, accuracy: 1e-9)
        XCTAssertEqual(SSTVModeID.martin1.mode.imageDuration, 114.29, accuracy: 0.01)
    }

    // MARK: Round trips

    /// Every mode, clean channel, 8 kHz (fast).
    func testRoundTripEveryMode() {
        let rate = 8000.0
        for mode in SSTVMode.all {
            let (img, audio) = transmit(mode, rate: rate, fskID: "N8HM")
            let r = receive(audio, rate: rate)
            guard let p = r.pictures.first(where: { $0.info.mode == mode }) else {
                XCTFail("\(mode.name) not decoded (headers: \(r.headers))")
                continue
            }
            XCTAssertEqual(p.completion, .complete, mode.name)
            XCTAssertEqual(p.info.linesDecoded, mode.lineCount, mode.name)
            let psnr = p.image.psnr(against: reference(img, mode))
            XCTAssertGreaterThan(psnr, 20, "\(mode.name) PSNR \(psnr)")
            XCTAssertEqual(r.ids.first, "N8HM", "\(mode.name) FSK ID")
        }
    }

    func testRoundTrip48kSelectedModes() {
        for id in [SSTVModeID.robot36, .martin2, .scottie1, .pd120, .mr73, .p3, .mc110, .avt90, .fax480] {
            let mode = id.mode
            let (img, audio) = transmit(mode, rate: 48000)
            let r = receive(audio, rate: 48000)
            guard let p = r.pictures.first(where: { $0.info.mode == mode }) else {
                XCTFail("\(mode.name) not decoded")
                continue
            }
            XCTAssertGreaterThan(p.image.psnr(against: reference(img, mode)), 21, mode.name)
        }
    }

    // MARK: Impairments

    func testMistuningIsCompensated() {
        let rate = 11025.0
        for id in [SSTVModeID.robot36, .martin1, .pd90, .mn73] {
            let mode = id.mode
            let (img, audio) = transmit(mode, rate: rate)
            let shifted = Channel.shift(audio, hz: 110, rate: rate)
            let r = receive(shifted, rate: rate)
            guard let p = r.pictures.first else { XCTFail("\(mode.name) not decoded"); continue }
            XCTAssertEqual(p.info.frequencyOffset, 110, accuracy: 8, mode.name)
            XCTAssertGreaterThan(p.image.psnr(against: img), 21, mode.name)
        }
    }

    func testSlantIsCorrected() {
        let rate = 11025.0
        for (id, ppm) in [(SSTVModeID.martin1, 800.0), (.scottie2, -1200), (.pd120, 400), (.robot72, -600)] {
            let mode = id.mode
            let (img, audio) = transmit(mode, rate: rate)
            let r = receive(Channel.skew(audio, ppm: ppm), rate: rate)
            guard let p = r.pictures.first else { XCTFail("\(mode.name) not decoded"); continue }
            XCTAssertEqual(p.info.slantPPM ?? 0, -ppm, accuracy: 30, mode.name)
            XCTAssertGreaterThan(p.image.psnr(against: img), 21, mode.name)
        }
    }

    func testClockCorrectionSettingAlsoWorksWithoutAutoSlant() {
        let rate = 11025.0
        let mode = SSTVModeID.martin2.mode
        let (img, audio) = transmit(mode, rate: rate)
        var cfg = ReceiverConfiguration()
        cfg.autoSlant = false
        cfg.clockCorrectionPPM = -500
        let r = receive(Channel.skew(audio, ppm: 500), rate: rate, config: cfg)
        guard let p = r.pictures.first else { return XCTFail("not decoded") }
        XCTAssertGreaterThan(p.image.psnr(against: img), 21)
    }

    func testWeakSignal() {
        let rate = 11025.0
        for id in [SSTVModeID.robot36, .martin1, .scottie1, .pd90] {
            let mode = id.mode
            let (_, audio) = transmit(mode, rate: rate)
            let r = receive(Channel.addNoise(audio, snrDB: 6, rate: rate), rate: rate)
            guard let p = r.pictures.first(where: { $0.info.mode == mode }) else {
                XCTFail("\(mode.name) not decoded at 6 dB SNR")
                continue
            }
            XCTAssertEqual(p.completion, .complete, mode.name)
            XCTAssertGreaterThan(p.info.syncLockRatio, 0.8, mode.name)
        }
    }

    // MARK: Starting without VIS

    func testSyncAutoStartWithoutVIS() {
        let rate = 11025.0
        for id in [SSTVModeID.robot36, .martin1, .scottie1, .sc2_180, .pd120, .p3, .mr90, .fax480] {
            let mode = id.mode
            var (_, audio) = transmit(mode, rate: rate)
            audio.removeFirst(Int(rate * 8))
            let r = receive(audio, rate: rate)
            XCTAssertEqual(r.pictures.first?.info.mode, mode, "\(mode.name) not recognised from syncs")
            XCTAssertEqual(r.pictures.first?.info.trigger, "Sync")
        }
    }

    func testManualStart() {
        let rate = 11025.0
        let mode = SSTVModeID.pd90.mode
        var (_, audio) = transmit(mode, rate: rate)
        audio.removeFirst(Int(rate * 5))
        var cfg = ReceiverConfiguration()
        cfg.syncAutoStart = false
        let r = receive(audio, rate: rate, config: cfg, manual: .pd90)
        guard let p = r.pictures.first else { return XCTFail("no picture") }
        XCTAssertEqual(p.info.mode, mode)
        XCTAssertEqual(p.info.trigger, "Manual")
        XCTAssertGreaterThan(p.info.linesDecoded, 100)
        XCTAssertGreaterThan(p.info.syncLockRatio, 0.9)
    }

    func testNoFalsePicturesFromNoise() {
        let rate = 11025.0
        var g = TestNoise()
        let noise = (0..<Int(rate * 60)).map { _ in Float(0.2 * g.gaussian()) }
        let r = receive(noise, rate: rate)
        XCTAssertTrue(r.pictures.isEmpty, "Decoded \(r.pictures.map { $0.info.mode.name }) from noise")
        XCTAssertTrue(r.ids.isEmpty)
    }

    func testBackToBackPictures() {
        let rate = 11025.0
        let (_, a) = transmit(SSTVModeID.robot36.mode, rate: rate, fskID: "AB1CD")
        let (_, b) = transmit(SSTVModeID.martin2.mode, rate: rate, fskID: "N8HM")
        let r = receive(a + b, rate: rate)
        XCTAssertEqual(r.pictures.map { $0.info.mode.id }, [.robot36, .martin2])
        XCTAssertEqual(r.ids, ["AB1CD", "N8HM"])
    }

    func testAdjustLastPicture() {
        let rate = 11025.0
        let mode = SSTVModeID.martin2.mode
        let (_, audio) = transmit(mode, rate: rate)
        let rx = SSTVReceiver(sampleRate: rate)
        _ = rx.process(audio)
        _ = rx.flush()
        guard let original = rx.lastPicture?.image else { return XCTFail("no picture") }
        let shifted = rx.adjustLastPicture(slantPPM: 2000, shiftMs: 3)
        XCTAssertNotNil(shifted)
        XCTAssertNotEqual(shifted, original)
        let restored = rx.adjustLastPicture(slantPPM: 0, shiftMs: 0)
        XCTAssertEqual(restored, original)
    }

    // MARK: Encoder details

    func testEncoderTimingIsExact() {
        let mode = SSTVModeID.martin1.mode
        let img = RGBImage(width: mode.width, height: mode.height)
        var o = TransmitOptions()
        o.sampleRate = 44100
        o.bandpass = false
        let tx = SSTVEncoder.encode(img, mode: mode, options: o)
        let perLine = Double(tx.lineStartSamples[100] - tx.lineStartSamples[0]) / 100
        XCTAssertEqual(perLine, mode.linePeriod * 44.1, accuracy: 0.02)
        XCTAssertEqual(tx.row(atSample: tx.lineStartSamples[10] + 5), 10)
        XCTAssertNil(tx.row(atSample: 0))
    }

    func testCWIDDuration() {
        let ms = Morse.duration("N8HM", wpm: 20)
        XCTAssertGreaterThan(ms, 2000)
        XCTAssertLessThan(ms, 4000)
        let audio = SSTVEncoder.cwOnly("N8HM", wpm: 20, tone: 1000, sampleRate: 8000, amplitude: 0.5)
        XCTAssertGreaterThan(audio.count, 8000 * 2)
    }

    // MARK: I/O and DSP

    func testWAVRoundTrip() throws {
        let samples = (0..<1000).map { Float(sin(Double($0) / 10)) * 0.5 }
        let data = WAVFile.encode16(samples, sampleRate: 22050)
        let wav = try WAVFile.parse(data)
        XCTAssertEqual(wav.sampleRate, 22050)
        XCTAssertEqual(wav.frameCount, 1000)
        for i in stride(from: 0, to: 1000, by: 97) {
            XCTAssertEqual(wav.channels[0][i], samples[i], accuracy: 1.0 / 16000)
        }
    }

    func testPNGWriter() {
        let img = RGBImage.testPattern(.colorBars, width: 33, height: 17)
        let png = [UInt8](ImageFiles.pngData(img))
        XCTAssertEqual(Array(png[0..<8]), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertGreaterThan(png.count, 33 * 17 * 3)
    }

    func testPNMRoundTrip() {
        let img = RGBImage.testPattern(.gradient, width: 20, height: 10)
        XCTAssertEqual(ImageFiles.readPNM(ImageFiles.ppmData(img)), img)
    }

    func testSpectrumPeak() {
        let rate = 48000.0
        let sa = SpectrumAnalyzer(sampleRate: rate)
        let tone = (0..<Int(rate)).map { Float(sin(2 * Double.pi * 1900 * Double($0) / rate)) }
        guard let row = sa.process(tone).last else { return XCTFail("no spectrum") }
        let peak = row.indices.max { row[$0] < row[$1] }!
        XCTAssertEqual(Double(peak) * sa.binWidth, 1900, accuracy: sa.binWidth * 1.5)
    }

    func testRingBuffer() {
        let rb = SampleRingBuffer(capacity: 8)
        let a: [Float] = [1, 2, 3, 4, 5]
        a.withUnsafeBufferPointer { rb.write($0.baseAddress!, count: 5) }
        XCTAssertEqual(rb.read(maxCount: 3), [1, 2, 3])
        let b: [Float] = [6, 7, 8, 9, 10, 11]
        b.withUnsafeBufferPointer { rb.write($0.baseAddress!, count: 6) }
        XCTAssertEqual(rb.available, 8)
        XCTAssertEqual(rb.read(), [4, 5, 6, 7, 8, 9, 10, 11])
        XCTAssertEqual(rb.available, 0)
    }

    func testResizeAndFill() {
        let img = RGBImage.testPattern(.checker, width: 640, height: 480)
        let r = img.aspectFilled(width: 320, height: 256)
        XCTAssertEqual(r.width, 320)
        XCTAssertEqual(r.height, 256)
    }
}
