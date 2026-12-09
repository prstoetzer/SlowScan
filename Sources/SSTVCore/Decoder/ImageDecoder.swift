import Foundation

public enum PictureCompletion: String, Sendable, Codable {
    case complete
    case signalLost
    case stopped
    case interrupted
}

/// Decodes the scan lines of one picture from the frequency track.
///
/// Line timing is modelled as `syncStart(n) = a + b·n`. Every line's sync pulse is
/// located with a leading-edge matched filter inside a window around the
/// prediction, and a robust weighted least-squares fit over all valid pulses
/// gives `a` (phase) and `b` (period). Using the fit rather than individual
/// pulses produces straight, slant-corrected pictures even when some syncs are
/// lost in noise. When the picture ends, every line is re-rendered with the
/// final fit.
final class ImageDecoder {
    struct Measurement {
        let line: Int
        let position: Double
        let quality: Double
    }

    private struct ScanInfo {
        let channel: ScanChannel
        let startMs: Double
        let durationMs: Double
    }

    private struct LineData {
        var channels: [[Double]]
        var isEvenParity: Bool?
    }

    let mode: SSTVMode
    private(set) var track: FrequencyTrack
    let samplesPerMs: Double
    let nominalPeriod: Double
    var offsetHz: Double
    var afcEnabled: Bool
    var autoSlant: Bool
    var maxSlant: Double = 0.02
    /// Extra user slant correction (parts per million) and horizontal shift (ms).
    var manualSlantPPM: Double = 0
    var manualShiftMs: Double = 0

    private(set) var image: RGBImage
    private(set) var finished = false
    private(set) var completion: PictureCompletion = .complete
    private(set) var measurements: [Measurement] = []
    private(set) var linesRendered = 0
    private var lastValidSyncLine = -1
    private var acquiring: Bool

    private let scans: [ScanInfo]
    private let parityTone: (startMs: Double, durationMs: Double, even: Double, odd: Double)?
    private let syncOffsetMs: Double
    private let syncLengthMs: Double
    private let lostLineLimit: Int
    private var originSync: Double
    private var originLineStart: Double
    private var fit: (a: Double, b: Double, rms: Double, count: Int)?
    private var nextMeasure = 0
    private var nextRender = 0
    private var lineCache: [LineData?]
    private var measuredLines: [Bool]

    init(mode: SSTVMode, track: FrequencyTrack, samplesPerMs: Double, lineZeroStart: Double,
         offsetHz: Double, afc: Bool, autoSlant: Bool, seeds: [(Int, Double)] = [], acquiring: Bool = false) {
        self.mode = mode
        self.track = track
        self.samplesPerMs = samplesPerMs
        self.nominalPeriod = mode.linePeriod * samplesPerMs
        self.offsetHz = offsetHz
        self.afcEnabled = afc
        self.autoSlant = autoSlant
        self.acquiring = acquiring
        self.image = RGBImage(width: mode.width, height: mode.height)
        self.syncOffsetMs = mode.syncOffset
        self.syncLengthMs = mode.syncDuration
        self.lostLineLimit = max(8, Int(4000 / mode.linePeriod))
        self.originLineStart = lineZeroStart
        self.originSync = lineZeroStart + mode.syncOffset * samplesPerMs
        self.lineCache = Array(repeating: nil, count: mode.lineCount)
        self.measuredLines = Array(repeating: false, count: mode.lineCount)

        var t = 0.0
        var sc: [ScanInfo] = []
        var pt: (Double, Double, Double, Double)?
        for seg in mode.line {
            switch seg.kind {
            case .scan(let ch): sc.append(ScanInfo(channel: ch, startMs: t, durationMs: seg.duration))
            case .parityTone(let e, let o): pt = (t, seg.duration, e, o)
            default: break
            }
            t += seg.duration
        }
        self.scans = sc
        self.parityTone = pt.map { (startMs: $0.0, durationMs: $0.1, even: $0.2, odd: $0.3) }

        for (line, pos) in seeds where line >= 0 && line < mode.lineCount {
            measurements.append(Measurement(line: line, position: pos, quality: 1))
            measuredLines[line] = true
            lastValidSyncLine = max(lastValidSyncLine, line)
        }
        if !seeds.isEmpty {
            nextMeasure = (seeds.map { $0.0 }.max() ?? -1) + 1
            refit()
        }
    }

    // MARK: Timing model

    var slantPPM: Double? {
        guard let f = fit, f.count >= 4 else { return nil }
        return (f.b / nominalPeriod - 1) * 1e6
    }

    var syncLockRatio: Double {
        let attempted = max(1, nextMeasure)
        return Double(measurements.count) / Double(attempted)
    }

    var linesDecoded: Int { linesRendered }

    /// Track position just after the last decoded line.
    var endOfDecodedLines: Double { lineStart(linesRendered) }

    /// Track position where line 0 was expected to start.
    var originStart: Double { originLineStart }

    private var useFit: Bool { autoSlant && (fit?.count ?? 0) >= 4 }

    private var scale: Double {
        let base = useFit ? fit!.b / nominalPeriod : 1.0
        return base * (1 + manualSlantPPM * 1e-6)
    }

    private func predictedSync(_ n: Int) -> Double {
        if let f = fit, f.count >= 4 { return f.a + f.b * Double(n) }
        if let m = measurements.last { return m.position + nominalPeriod * Double(n - m.line) }
        return originSync + nominalPeriod * Double(n)
    }

    private func lineStart(_ n: Int) -> Double {
        let shift = manualShiftMs * samplesPerMs
        let k = scale
        if !mode.hasLineSync {
            return originLineStart + nominalPeriod * k * Double(n) + shift
        }
        if useFit {
            let f = fit!
            let manual = (1 + manualSlantPPM * 1e-6)
            return f.a + f.b * manual * Double(n) - syncOffsetMs * samplesPerMs * k + shift
        }
        if !autoSlant {
            // Fixed clock: anchor on the first measured sync, otherwise the header.
            let anchor = measurements.first.map { $0.position - nominalPeriod * Double($0.line) } ?? originSync
            return anchor + nominalPeriod * k * Double(n) - syncOffsetMs * samplesPerMs * k + shift
        }
        if let m = measurements.last(where: { $0.line == n }) {
            return m.position - syncOffsetMs * samplesPerMs + shift
        }
        return predictedSync(n) - syncOffsetMs * samplesPerMs + shift
    }

    private func searchRadius(_ n: Int) -> Double {
        if acquiring && measurements.isEmpty { return 0.5 * nominalPeriod }
        if let f = fit, f.count >= 6 {
            let since = Double(max(0, n - lastValidSyncLine))
            return min(0.25 * nominalPeriod, 1.5 * samplesPerMs + 4 * f.rms + 0.0015 * nominalPeriod * since)
        }
        let ref = measurements.last?.line ?? -1
        let m = Double(n - ref)
        return min(0.3 * nominalPeriod, 2.5 * samplesPerMs + 0.006 * nominalPeriod * m)
    }

    private func refit() {
        guard measurements.count >= 2 else { fit = nil; return }
        var pts = measurements
        var result: (a: Double, b: Double, rms: Double)?
        for pass in 0..<3 {
            var sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
            for p in pts {
                let w = p.quality
                let x = Double(p.line)
                sw += w; sx += w * x; sy += w * p.position
                sxx += w * x * x; sxy += w * x * p.position
            }
            let den = sw * sxx - sx * sx
            guard den > 1e-9 else { break }
            let b = (sw * sxy - sx * sy) / den
            let a = (sy - b * sx) / sw
            var se = 0.0
            for p in pts {
                let r = p.position - (a + b * Double(p.line))
                se += r * r
            }
            let rms = sqrt(se / Double(pts.count))
            result = (a, b, rms)
            if pass < 2 && pts.count >= 6 {
                let limit = max(1.0 * samplesPerMs, 3 * rms)
                let kept = pts.filter { abs($0.position - (a + b * Double($0.line))) <= limit }
                if kept.count == pts.count || kept.count < 4 { break }
                pts = kept
            } else {
                break
            }
        }
        guard let r = result, abs(r.b / nominalPeriod - 1) <= maxSlant else {
            fit = nil
            return
        }
        fit = (r.a, r.b, max(r.rms, 0.05 * samplesPerMs), pts.count)
    }

    // MARK: Sync measurement

    /// Returns false if more audio is needed.
    private func measureSync(_ n: Int) -> Bool {
        let pred = predictedSync(n)
        let radius = searchRadius(n)
        let lenI = max(2, Int((syncLengthMs * samplesPerMs).rounded()))
        let guardI = max(2, Int(samplesPerMs.rounded()))
        let lo = Int((pred - radius).rounded(.down)) - guardI
        let hi = Int((pred + radius).rounded(.up)) + lenI
        if hi + 2 >= track.end { return false }
        if lo < track.base {
            // Data no longer available; treat as missing.
            return true
        }
        let syncF = mode.syncFrequency + offsetHz
        let span = mode.blackFrequency - mode.syncFrequency
        let thrLow = syncF + 0.25 * span
        let thrHigh = syncF + 0.70 * span
        let count = hi - lo + 1
        var cum = [Double](repeating: 0, count: count + 1)
        for i in 0..<count {
            let f = Double(track.value(at: lo + i))
            let u = min(1, max(0, (thrHigh - f) / (thrHigh - thrLow)))
            cum[i + 1] = cum[i] + u
        }
        @inline(__always) func boxSum(_ a: Int, _ len: Int) -> Double {
            let s = a - lo
            return cum[s + len] - cum[s]
        }
        var bestX = -1
        var bestScore = -Double.infinity
        let xs = lo + guardI
        let xe = hi - lenI
        if xe < xs { return true }
        for x in xs...xe {
            let score = boxSum(x, lenI) - 3 * boxSum(x - guardI, guardI)
            if score > bestScore {
                bestScore = score
                bestX = x
            }
        }
        guard bestX >= 0 else { return true }
        let q = boxSum(bestX, lenI) / Double(lenI)
        let g = boxSum(bestX - guardI, guardI) / Double(guardI)
        if q >= 0.55 && g <= 0.45 {
            let pos = Double(bestX)
            measurements.append(Measurement(line: n, position: pos, quality: q))
            measuredLines[n] = true
            lastValidSyncLine = n
            acquiring = false
            if afcEnabled {
                let a = pos + 0.2 * Double(lenI)
                let b = pos + 0.8 * Double(lenI)
                let measured = track.mean(from: a, to: b)
                let err = measured - syncF
                if abs(err) < 120 {
                    offsetHz = max(-300, min(300, offsetHz + 0.15 * err))
                }
            }
            refit()
        }
        return true
    }

    // MARK: Rendering

    private func pixelValue(_ f: Double) -> Double {
        (f - offsetHz - mode.blackFrequency) / (mode.whiteFrequency - mode.blackFrequency) * 255
    }

    /// Decode line `n` into cached channel values. Returns false if audio is missing.
    private func decodeLine(_ n: Int) -> Bool {
        let start = lineStart(n)
        let k = scale
        let spm = samplesPerMs * k
        let endPos = start + mode.linePeriod * spm
        if Int(endPos.rounded(.up)) + 2 >= track.end { return false }
        let w = mode.width
        var channels: [[Double]] = []
        channels.reserveCapacity(scans.count)
        for s in scans {
            var vals = [Double](repeating: 0, count: w)
            let x0 = start + s.startMs * spm
            let step = s.durationMs * spm / Double(w)
            for i in 0..<w {
                let a = x0 + Double(i) * step
                vals[i] = pixelValue(track.mean(from: a, to: a + step))
            }
            channels.append(vals)
        }
        var parity: Bool?
        if let p = parityTone {
            let a = start + (p.startMs + 0.15 * p.durationMs) * spm
            let b = start + (p.startMs + 0.85 * p.durationMs) * spm
            let f = track.mean(from: a, to: b) - offsetHz
            parity = abs(f - p.even) < abs(f - p.odd)
        }
        lineCache[n] = LineData(channels: channels, isEvenParity: parity)
        return true
    }

    private func channel(_ data: LineData, _ ch: ScanChannel) -> [Double]? {
        for (i, s) in scans.enumerated() where s.channel == ch { return data.channels[i] }
        return nil
    }

    /// Write picture rows for line `n` from the cache.
    @discardableResult
    private func compose(_ n: Int) -> Range<Int> {
        guard let data = lineCache[n] else { return n..<n }
        let w = mode.width
        var rowA = [UInt8](repeating: 0, count: w * 3)
        var rowB: [UInt8]? = nil

        switch mode.colorEncoding {
        case .rgb:
            let r = channel(data, .red) ?? []
            let g = channel(data, .green) ?? []
            let b = channel(data, .blue) ?? []
            for x in 0..<w {
                rowA[x * 3] = ColorMath.clampByte(r.isEmpty ? 0 : r[x])
                rowA[x * 3 + 1] = ColorMath.clampByte(g.isEmpty ? 0 : g[x])
                rowA[x * 3 + 2] = ColorMath.clampByte(b.isEmpty ? 0 : b[x])
            }
        case .grayStudio, .grayFull:
            let y = channel(data, .luma) ?? []
            for x in 0..<w {
                let v = mode.colorEncoding == .grayStudio ? ColorMath.studioLumaToGray(y[x]) : ColorMath.clampByte(y[x])
                rowA[x * 3] = v; rowA[x * 3 + 1] = v; rowA[x * 3 + 2] = v
            }
        case .ycbcr:
            let y = channel(data, .luma) ?? [Double](repeating: 128, count: w)
            var cr = channel(data, .chromaR)
            var cb = channel(data, .chromaB)
            if let alt = channel(data, .chromaAlternating) {
                let even = data.isEvenParity ?? (n % 2 == 0)
                if even { cr = alt } else { cb = alt }
                // Find the other colour difference in a neighbouring line.
                let order = [n ^ 1, n - 1, n + 1, n - 2, n + 2]
                for m in order where m >= 0 && m < mode.lineCount {
                    guard let other = lineCache[m], let oAlt = channel(other, .chromaAlternating) else { continue }
                    let oEven = other.isEvenParity ?? (m % 2 == 0)
                    if oEven == even { continue }
                    if even { cb = oAlt } else { cr = oAlt }
                    break
                }
            }
            let crv = cr ?? [Double](repeating: 128, count: w)
            let cbv = cb ?? [Double](repeating: 128, count: w)
            for x in 0..<w {
                let c = ColorMath.yCbCrToRGB(y[x], cbv[x], crv[x])
                rowA[x * 3] = c.0; rowA[x * 3 + 1] = c.1; rowA[x * 3 + 2] = c.2
            }
            if mode.rowLayout == .pairedLuma, let y2 = channel(data, .luma2) {
                var rb = [UInt8](repeating: 0, count: w * 3)
                for x in 0..<w {
                    let c = ColorMath.yCbCrToRGB(y2[x], cbv[x], crv[x])
                    rb[x * 3] = c.0; rb[x * 3 + 1] = c.1; rb[x * 3 + 2] = c.2
                }
                rowB = rb
            }
        }

        let rows: Range<Int>
        switch mode.rowLayout {
        case .single:
            rows = n..<(n + 1)
            writeRow(n, rowA)
        case .doubled:
            rows = (2 * n)..<(2 * n + 2)
            writeRow(2 * n, rowA)
            writeRow(2 * n + 1, rowA)
        case .pairedLuma:
            rows = (2 * n)..<(2 * n + 2)
            writeRow(2 * n, rowA)
            writeRow(2 * n + 1, rowB ?? rowA)
        }
        return rows
    }

    private func writeRow(_ row: Int, _ data: [UInt8]) {
        guard row >= 0 && row < image.height else { return }
        let base = row * image.width * 3
        image.pixels.withUnsafeMutableBufferPointer { p in
            for i in 0..<data.count { p[base + i] = data[i] }
        }
    }

    // MARK: Driving

    /// Process newly available audio. Returns the rows that changed.
    func advance() -> Range<Int>? {
        var lo = Int.max
        var hi = Int.min
        func note(_ r: Range<Int>) {
            if r.isEmpty { return }
            lo = min(lo, r.lowerBound)
            hi = max(hi, r.upperBound)
        }
        while !finished {
            var progressed = false
            if mode.hasLineSync && nextMeasure < mode.lineCount && nextMeasure <= nextRender {
                if measureSync(nextMeasure) {
                    nextMeasure += 1
                    progressed = true
                }
            }
            if nextRender < mode.lineCount && (!mode.hasLineSync || nextRender < nextMeasure) {
                if decodeLine(nextRender) {
                    note(compose(nextRender))
                    if parityTone != nil {
                        // Robot 36: the partner line may now get its proper colour.
                        let partner = nextRender ^ 1
                        if partner < nextRender, lineCache[partner] != nil { note(compose(partner)) }
                    }
                    nextRender += 1
                    linesRendered = nextRender
                    progressed = true
                }
            }
            if mode.hasLineSync {
                let missing = (nextMeasure - 1) - lastValidSyncLine
                if missing >= lostLineLimit && nextMeasure > 0 {
                    finish(.signalLost)
                    note(0..<image.height)
                    break
                }
            }
            if nextRender >= mode.lineCount {
                finish(.complete)
                note(0..<image.height)
                break
            }
            if !progressed { break }
        }
        return lo <= hi ? lo..<hi : nil
    }

    func finish(_ reason: PictureCompletion) {
        guard !finished else { return }
        finished = true
        completion = reason
        var valid = linesRendered
        if reason == .signalLost && mode.hasLineSync {
            valid = min(linesRendered, lastValidSyncLine + 1)
        }
        linesRendered = max(0, valid)
        rerender()
    }

    /// Re-render every decoded line with the current timing model.
    func rerender() {
        let count = linesRendered
        for i in 0..<lineCache.count { lineCache[i] = nil }
        for n in 0..<count { _ = decodeLine(n) }
        for n in 0..<count where lineCache[n] != nil { compose(n) }
        // Blank rows that were never decoded.
        let firstBlank: Int
        switch mode.rowLayout {
        case .single: firstBlank = count
        case .doubled, .pairedLuma: firstBlank = count * 2
        }
        if firstBlank < image.height {
            let black = [UInt8](repeating: 0, count: image.width * 3)
            for r in firstBlank..<image.height { writeRow(r, black) }
        }
    }

    /// Keep a private copy of the audio this picture needs, so the shared live
    /// track can be trimmed while this picture can still be re-rendered.
    func detach() {
        let from = Int((lineStart(0) - 1000 * samplesPerMs).rounded(.down))
        track = track.snapshot(from: from)
    }

    /// Apply manual slant/shift corrections and re-render.
    func adjust(slantPPM: Double, shiftMs: Double) -> RGBImage {
        manualSlantPPM = slantPPM
        manualShiftMs = shiftMs
        rerender()
        return image
    }

    var rowsDecoded: Int {
        switch mode.rowLayout {
        case .single: return linesRendered
        case .doubled, .pairedLuma: return linesRendered * 2
        }
    }
}
