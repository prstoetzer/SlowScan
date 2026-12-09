import Foundation

public struct TransmitOptions: Sendable, Equatable {
    /// Output sample rate.
    public var sampleRate: Double = 48000
    /// Peak amplitude, 0…1.
    public var amplitude: Double = 0.7
    /// Transmit sound-card clock correction in ppm (positive = card runs fast).
    public var clockCorrectionPPM: Double = 0
    /// MMSSTV-style VOX/calibration tones before the VIS.
    public var preamble: Bool = true
    /// Send the callsign as an MMSSTV FSK ID after the picture.
    public var fskID: String? = nil
    /// Send this text in Morse after the picture.
    public var cwID: String? = nil
    public var cwWPM: Double = 20
    public var cwToneHz: Double = 1000
    /// Gentle 500–3000 Hz band-pass to tidy the spectrum.
    public var bandpass: Bool = true
    /// Silence before the first tone (ms).
    public var leadInMs: Double = 0

    public init() {}
}

/// Encoded audio plus timing landmarks for progress display.
public struct EncodedTransmission: Sendable {
    public let mode: SSTVMode
    public let samples: [Float]
    public let sampleRate: Double
    /// Sample index where line 0 starts.
    public let imageStartSample: Int
    /// Sample index of the start of every transmitted line.
    public let lineStartSamples: [Int]
    /// Sample index just after the last line.
    public let imageEndSample: Int

    public var duration: Double { Double(samples.count) / sampleRate }

    /// Picture row being transmitted at a given sample position (nil outside the picture).
    public func row(atSample s: Int) -> Int? {
        guard s >= imageStartSample, s < imageEndSample, !lineStartSamples.isEmpty else { return nil }
        var lo = 0
        var hi = lineStartSamples.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStartSamples[mid] <= s { lo = mid } else { hi = mid - 1 }
        }
        switch mode.rowLayout {
        case .single: return lo
        case .doubled, .pairedLuma: return min(mode.height - 1, lo * 2 + 1)
        }
    }
}

public enum SSTVEncoder {
    /// Encode `image` (which must match the mode's resolution) into audio.
    public static func encode(_ image: RGBImage, mode: SSTVMode, options: TransmitOptions = TransmitOptions()) -> EncodedTransmission {
        precondition(image.width == mode.width && image.height == mode.height,
                     "Image must be \(mode.width)×\(mode.height) for \(mode.name)")
        let rate = options.sampleRate * (1 + options.clockCorrectionPPM * 1e-6)
        var w = ToneWriter(rate: rate, amplitude: Float(max(0, min(1, options.amplitude))),
                           reserveSeconds: mode.imageDuration + 12)
        if options.leadInMs > 0 { w.silence(ms: options.leadInMs) }

        // Preamble
        if options.preamble && mode.family != .fax {
            let tones: [Double] = mode.isNarrow
                ? [1900, 2300, 1900, 2300]
                : [1900, 1500, 1900, 1500, 2300, 1500, 2300, 1500]
            for f in tones { w.tone(f, ms: 100) }
        }

        // Header
        writeHeader(mode, &w)
        let imageStart = w.count
        for seg in mode.header { writeFixedSegment(seg, mode: mode, line: 0, &w) }

        // Picture
        let planes = Planes(image: image, mode: mode)
        var lineStarts: [Int] = []
        lineStarts.reserveCapacity(mode.lineCount)
        for n in 0..<mode.lineCount {
            lineStarts.append(w.count)
            for seg in mode.line {
                if case .scan(let ch) = seg.kind {
                    let values = planes.values(channel: ch, line: n)
                    let px = seg.duration / Double(mode.width)
                    let span = mode.whiteFrequency - mode.blackFrequency
                    for v in values {
                        w.tone(mode.blackFrequency + span * v / 255.0, ms: px)
                    }
                } else {
                    writeFixedSegment(seg, mode: mode, line: n, &w)
                }
            }
        }
        let imageEnd = w.count

        // Footer
        let fskCall = options.fskID?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
        if !fskCall.isEmpty {
            w.tone(mode.isNarrow ? 1900 : 1500, ms: 300)
            writeFSKID(fskCall, &w)
        } else if mode.family != .fax {
            w.tone(mode.isNarrow ? 1900 : 1500, ms: min(mode.linePeriod, 500))
            if !mode.isNarrow {
                for f in [1900.0, 1500, 1900, 1500] { w.tone(f, ms: 100) }
            }
        } else {
            w.tone(1500, ms: 300)
        }
        if let cw = options.cwID?.trimmingCharacters(in: .whitespaces), !cw.isEmpty {
            writeCW(cw, wpm: options.cwWPM, tone: options.cwToneHz, &w)
        }
        w.silence(ms: 20)

        if options.bandpass { w.applyBandpass(low: 500, high: 3000) }
        w.fadeEdges(ms: 4)
        return EncodedTransmission(mode: mode, samples: w.take(), sampleRate: options.sampleRate,
                                   imageStartSample: imageStart, lineStartSamples: lineStarts,
                                   imageEndSample: imageEnd)
    }

    /// Audio for a CW identification only.
    public static func cwOnly(_ text: String, wpm: Double, tone: Double, sampleRate: Double, amplitude: Double) -> [Float] {
        var w = ToneWriter(rate: sampleRate, amplitude: Float(amplitude), reserveSeconds: 10)
        writeCW(text, wpm: wpm, tone: tone, &w)
        w.silence(ms: 20)
        return w.take()
    }

    /// A steady tone (for setting levels).
    public static func tone(_ frequency: Double, seconds: Double, sampleRate: Double, amplitude: Double) -> [Float] {
        var w = ToneWriter(rate: sampleRate, amplitude: Float(amplitude), reserveSeconds: seconds)
        w.tone(frequency, ms: seconds * 1000)
        w.fadeEdges(ms: 5)
        return w.take()
    }

    // MARK: Pieces

    private static func writeFixedSegment(_ seg: Segment, mode: SSTVMode, line n: Int, _ w: inout ToneWriter) {
        switch seg.kind {
        case .sync: w.tone(mode.syncFrequency, ms: seg.duration)
        case .tone(let f): w.tone(f, ms: seg.duration)
        case .parityTone(let even, let odd): w.tone(n % 2 == 0 ? even : odd, ms: seg.duration)
        case .hold: w.hold(ms: seg.duration)
        case .silence: w.silence(ms: seg.duration)
        case .scan: w.tone(mode.blackFrequency, ms: seg.duration)
        }
    }

    static func writeVISBits(_ code: UInt32, bits: Int, _ w: inout ToneWriter) {
        w.tone(1900, ms: 300)
        w.tone(1200, ms: 10)
        w.tone(1900, ms: 300)
        w.tone(1200, ms: 30)
        var d = code
        for _ in 0..<bits {
            w.tone(d & 1 == 1 ? 1100 : 1300, ms: 30)
            d >>= 1
        }
        w.tone(1200, ms: 30)
    }

    static func writeFSKWord(_ value: Int, _ w: inout ToneWriter) {
        var c = value
        for _ in 0..<6 {
            w.tone(c & 1 == 1 ? 1900 : 2100, ms: 22)
            c >>= 1
        }
    }

    private static func writeHeader(_ mode: SSTVMode, _ w: inout ToneWriter) {
        switch mode.vis {
        case .standard(let v):
            writeVISBits(UInt32(v), bits: 8, &w)
        case .extended(let v):
            writeVISBits(UInt32(v), bits: 16, &w)
        case .avt(let v):
            for _ in 0..<3 { writeVISBits(UInt32(v), bits: 8, &w) }
            var sd = 0x5FA0
            for _ in 0..<32 {
                w.tone(1900, ms: 9.7646)
                var d = sd
                for _ in 0..<16 {
                    w.tone(d & 0x8000 != 0 ? 1600 : 2200, ms: 9.7646)
                    d <<= 1
                }
                sd = ((sd & 0xFF00) - 0x0100) | ((sd & 0x00FF) + 0x0001)
            }
            w.silence(ms: 0.30514375)
        case .narrow(let d):
            w.tone(1900, ms: 300)
            w.tone(2100, ms: 100)
            w.tone(1900, ms: 22)
            writeFSKWord(0x2D, &w)
            writeFSKWord(0x15, &w)
            writeFSKWord(Int(d), &w)
            writeFSKWord(Int(d) ^ 0x15, &w)
        case .none:
            // FAX480 phasing (QSSTV): 1220 cycles of 1500/2300 Hz, 2.05 ms each.
            for _ in 0..<1220 {
                w.tone(1500, ms: 2.05)
                w.tone(2300, ms: 2.05)
            }
        }
    }

    static func writeFSKID(_ call: String, _ w: inout ToneWriter) {
        w.tone(2100, ms: 100)
        w.tone(1900, ms: 22)
        writeFSKWord(0x2A, &w)
        var sum = 0
        for scalar in call.unicodeScalars.prefix(20) {
            var v = Int(scalar.value)
            if v < 0x20 || v > 0x5F { v = 0x3F }  // '?' for unsupported characters
            let c = (v - 0x20) & 0x3F
            sum ^= c
            writeFSKWord(c, &w)
        }
        writeFSKWord(0x01, &w)
        writeFSKWord(sum, &w)
        w.tone(2100, ms: 100)
    }

    private static func writeCW(_ text: String, wpm: Double, tone: Double, _ w: inout ToneWriter) {
        let dot = 1200 / max(5, wpm)
        w.silence(ms: 250)
        for word in text.uppercased().split(separator: " ") {
            for ch in word {
                guard let code = Morse.code(for: ch) else { continue }
                for el in code {
                    w.keyed(tone, ms: el == "." ? dot : 3 * dot)
                    w.silence(ms: dot)
                }
                w.silence(ms: 2 * dot)
            }
            w.silence(ms: 4 * dot)
        }
    }
}

/// Pre-computed per-row colour planes for the encoder.
private struct Planes {
    let mode: SSTVMode
    let width: Int
    let height: Int
    var r: [Double], g: [Double], b: [Double]
    var y: [Double], cb: [Double], cr: [Double]

    init(image: RGBImage, mode: SSTVMode) {
        self.mode = mode
        width = image.width
        height = image.height
        let n = width * height
        r = [Double](repeating: 0, count: n)
        g = r; b = r; y = r; cb = r; cr = r
        for i in 0..<n {
            let rr = Double(image.pixels[i * 3])
            let gg = Double(image.pixels[i * 3 + 1])
            let bb = Double(image.pixels[i * 3 + 2])
            r[i] = rr; g[i] = gg; b[i] = bb
            switch mode.colorEncoding {
            case .ycbcr:
                let c = ColorMath.rgbToYCbCr(rr, gg, bb)
                y[i] = c.y; cb[i] = c.cb; cr[i] = c.cr
            case .grayStudio:
                y[i] = ColorMath.studioLuma(rr, gg, bb)
            case .grayFull:
                y[i] = ColorMath.fullLuma(rr, gg, bb)
            case .rgb:
                break
            }
        }
    }

    private func row(_ plane: [Double], _ row: Int) -> ArraySlice<Double> {
        let rr = max(0, min(height - 1, row))
        return plane[(rr * width)..<((rr + 1) * width)]
    }

    private func average(_ plane: [Double], _ a: Int, _ b: Int) -> [Double] {
        let ra = row(plane, a)
        let rb = row(plane, b)
        return zip(ra, rb).map { ($0 + $1) / 2 }
    }

    /// Values (0…255) for a channel of transmitted line `n`.
    func values(channel: ScanChannel, line n: Int) -> [Double] {
        let paired = mode.rowLayout != .single
        let r0 = paired ? 2 * n : n
        let r1 = paired ? 2 * n + 1 : n
        func plane(_ p: [Double]) -> [Double] { paired ? average(p, r0, r1) : Array(row(p, r0)) }
        switch channel {
        case .red: return plane(r)
        case .green: return plane(g)
        case .blue: return plane(b)
        case .luma:
            return mode.rowLayout == .pairedLuma ? Array(row(y, r0)) : plane(y)
        case .luma2:
            return Array(row(y, r1))
        case .chromaR: return plane(cr)
        case .chromaB: return plane(cb)
        case .chromaAlternating:
            // Robot 36: average the colour difference over the line pair.
            return n % 2 == 0 ? average(cr, n, n + 1) : average(cb, n - 1, n)
        }
    }
}
