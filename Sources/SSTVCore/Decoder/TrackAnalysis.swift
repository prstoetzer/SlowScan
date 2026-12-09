import Foundation

extension FrequencyTrack {
    /// Mean frequency between two absolute times given in milliseconds.
    @inline(__always)
    func meanMs(_ a: Double, _ b: Double, samplesPerMs: Double) -> Double {
        mean(from: a * samplesPerMs, to: b * samplesPerMs)
    }

    /// Mean absolute deviation from `center` over [x0, x1) using `steps` sub-intervals.
    func deviation(from x0: Double, to x1: Double, center: Double, steps: Int) -> Double {
        let w = (x1 - x0) / Double(steps)
        var acc = 0.0
        for i in 0..<steps {
            let a = x0 + Double(i) * w
            acc += abs(mean(from: a, to: a + w) - center)
        }
        return acc / Double(steps)
    }

    /// Find the threshold crossing nearest to `center` (all positions in samples).
    /// The signal is smoothed with a centred box of `smoothing` samples.
    func crossing(near center: Double, radius: Double, threshold: Double, falling: Bool, smoothing: Double) -> Double? {
        let lo = max(base + 1, Int((center - radius).rounded(.down)))
        let hi = min(end - 2, Int((center + radius).rounded(.up)))
        guard hi > lo else { return nil }
        let h = smoothing / 2
        var prev = mean(from: Double(lo - 1) - h, to: Double(lo - 1) + h)
        var best: Double?
        for i in lo...hi {
            let v = mean(from: Double(i) - h, to: Double(i) + h)
            let crossed = falling ? (prev > threshold && v <= threshold) : (prev < threshold && v >= threshold)
            if crossed {
                let frac = (prev - threshold) / (prev - v)
                let pos = Double(i - 1) + frac
                if best == nil || abs(pos - center) < abs(best! - center) { best = pos }
            }
            prev = v
        }
        return best
    }
}

/// A detected SSTV header.
public struct HeaderDetection: Sendable {
    public let mode: SSTVMode
    /// Absolute track position (samples) where the picture header/line 0 begins.
    public let endPosition: Double
    /// Measured tuning offset in Hz (positive = received high).
    public let frequencyOffset: Double
    public let description: String
}

/// Detects standard (8-bit) and MMSSTV extended (16-bit) VIS headers.
final class VISDetector {
    private let track: FrequencyTrack
    var samplesPerMs: Double
    var tolerance: Double
    private var nextMs: Int = 0
    private var candidate: (score: Double, ms: Int, bits: Int, code: UInt16, offset: Double)?
    private var suppressUntilMs: Int = 0

    init(track: FrequencyTrack, samplesPerMs: Double, tolerance: Double) {
        self.track = track
        self.samplesPerMs = samplesPerMs
        self.tolerance = tolerance
    }

    func reset() {
        candidate = nil
        nextMs = Int(Double(track.end) / samplesPerMs)
    }

    func poll() -> [HeaderDetection] {
        var out: [HeaderDetection] = []
        let available = Int((Double(track.end) / samplesPerMs).rounded(.down)) - 1
        let earliest = Int((Double(track.base) / samplesPerMs).rounded(.up)) + 900
        if nextMs < earliest { nextMs = earliest }
        while nextMs <= available {
            let k = nextMs
            nextMs += 1
            if k < suppressUntilMs { continue }
            for bits in [8, 16] {
                if let r = evaluate(endMs: k, bits: bits) {
                    if candidate == nil || r.score < candidate!.score {
                        candidate = (r.score, k, bits, r.code, r.offset)
                    }
                }
            }
            if let c = candidate, k >= c.ms + 10 {
                candidate = nil
                if let det = finalize(c) {
                    out.append(det)
                    suppressUntilMs = c.ms + 500
                }
            }
        }
        return out
    }

    private func m(_ a: Double, _ b: Double) -> Double {
        track.meanMs(a, b, samplesPerMs: samplesPerMs)
    }

    /// Test whether a VIS whose stop bit ends at `endMs` is present.
    private func evaluate(endMs: Int, bits: Int) -> (score: Double, code: UInt16, offset: Double)? {
        let stopStart = Double(endMs) - 30
        let bitsStart = stopStart - 30 * Double(bits)
        let startBit = bitsStart - 30
        let leaderStart = startBit - 200
        if leaderStart * samplesPerMs < Double(track.base) { return nil }

        // Cheap tests first.
        let stop = m(stopStart + 5, stopStart + 25)
        let start = m(startBit + 5, startBit + 25)
        let leader = m(leaderStart, startBit - 10)
        let offset = leader - 1900
        if abs(offset) > tolerance { return nil }
        let syncF = 1200 + offset
        if abs(stop - syncF) > 65 || abs(start - syncF) > 65 { return nil }

        var code: UInt16 = 0
        var score = (stop - syncF) * (stop - syncF) + (start - syncF) * (start - syncF)
        for i in 0..<bits {
            let a = bitsStart + 30 * Double(i)
            let f = m(a + 5, a + 25) - offset
            if abs(f - 1100) < 75 {
                code |= UInt16(1) << UInt16(i)
                score += (f - 1100) * (f - 1100)
            } else if abs(f - 1300) < 75 {
                score += (f - 1300) * (f - 1300)
            } else {
                return nil
            }
        }
        // Validate the code before the (more expensive) leader stability check.
        if bits == 8 {
            let c8 = UInt8(code & 0xFF)
            if c8 == 0x23 { return nil }
            guard SSTVMode.mode(standardVIS: c8) != nil else { return nil }
        } else {
            guard code & 0xFF == 0x23, SSTVMode.mode(extendedVIS: code) != nil else { return nil }
        }
        let dev = track.deviation(from: leaderStart * samplesPerMs, to: (startBit - 10) * samplesPerMs,
                                  center: leader, steps: 19)
        if dev > 60 { return nil }
        score += dev * dev * 4
        return (score, code, offset)
    }

    private func finalize(_ c: (score: Double, ms: Int, bits: Int, code: UInt16, offset: Double)) -> HeaderDetection? {
        let mode: SSTVMode?
        if c.bits == 8 {
            mode = SSTVMode.mode(standardVIS: UInt8(c.code & 0xFF))
        } else {
            mode = SSTVMode.mode(extendedVIS: c.code)
        }
        guard let mode else { return nil }
        // Refine using the leader -> start bit edge (1900 -> 1200 Hz).
        let nominalStartBit = (Double(c.ms) - 30 * Double(c.bits + 2)) * samplesPerMs
        let threshold = 1550 + c.offset
        let edge = track.crossing(near: nominalStartBit, radius: 4 * samplesPerMs, threshold: threshold,
                                  falling: true, smoothing: max(2, 0.4 * samplesPerMs)) ?? nominalStartBit
        let end = edge + 30 * Double(c.bits + 2) * samplesPerMs
        let desc = c.bits == 8 ? String(format: "VIS %d", Int(c.code & 0x7F)) : String(format: "VIS 0x%04X", Int(c.code))
        return HeaderDetection(mode: mode, endPosition: end, frequencyOffset: c.offset, description: desc)
    }
}

/// Decodes MMSSTV FSK words (22 ms bits, 1900 Hz = 1, 2100 Hz = 0):
/// FSK callsign IDs and the narrow-mode header.
final class FSKDetector {
    enum Result {
        case callsign(String, offset: Double)
        case narrowHeader(HeaderDetection)
    }

    private let track: FrequencyTrack
    var samplesPerMs: Double
    var tolerance: Double
    private var nextMs = 0
    private var session: (edgeMs: Double, offset: Double, bits: [Int])?
    private var suppressUntilMs = 0

    init(track: FrequencyTrack, samplesPerMs: Double, tolerance: Double) {
        self.track = track
        self.samplesPerMs = samplesPerMs
        self.tolerance = tolerance
    }

    func reset() {
        session = nil
        nextMs = Int(Double(track.end) / samplesPerMs)
    }

    /// Stop scanning up to the present (used while a picture is being decoded).
    func skip() {
        session = nil
        nextMs = max(nextMs, Int(Double(track.end) / samplesPerMs) - 200)
    }

    /// Re-scan from an earlier time (after a picture ends, to catch its FSK ID).
    func rewind(toMs ms: Double) {
        session = nil
        let earliest = Int((Double(track.base) / samplesPerMs).rounded(.up)) + 100
        nextMs = max(earliest, min(nextMs, Int(ms)))
        suppressUntilMs = min(suppressUntilMs, Int(ms))
    }

    private func m(_ a: Double, _ b: Double) -> Double {
        track.meanMs(a, b, samplesPerMs: samplesPerMs)
    }

    func poll() -> [Result] {
        var out: [Result] = []
        let availableMs = Double(track.end) / samplesPerMs
        if let s = session {
            if let r = continueSession(s, availableMs: availableMs) { out.append(r) }
            if session != nil { return out }
        }
        let earliest = Int((Double(track.base) / samplesPerMs).rounded(.up)) + 100
        if nextMs < earliest { nextMs = earliest }
        let lastTestable = Int(availableMs) - 22
        while nextMs <= lastTestable && session == nil {
            let k = Double(nextMs)
            nextMs += 1
            if Int(k) < suppressUntilMs { continue }
            // 2100 Hz guard ending at k, followed by the 1900 Hz start bit.
            let guardF = m(k - 85, k - 8)
            let offset = guardF - 2100
            if abs(offset) > tolerance { continue }
            let startF = m(k + 4, k + 18)
            if abs(startF - (1900 + offset)) > 90 { continue }
            let dev = track.deviation(from: (k - 85) * samplesPerMs, to: (k - 8) * samplesPerMs,
                                      center: guardF, steps: 7)
            if dev > 110 { continue }
            let nominal = k * samplesPerMs
            let edge = track.crossing(near: nominal, radius: 6 * samplesPerMs, threshold: 2000 + offset,
                                      falling: true, smoothing: max(2, 4 * samplesPerMs)) ?? nominal
            session = (edge / samplesPerMs, offset, [])
            if let r = continueSession(session!, availableMs: availableMs) { out.append(r) }
        }
        return out
    }

    private func word(_ bits: [Int], _ index: Int) -> Int? {
        let s = index * 6
        guard bits.count >= s + 6 else { return nil }
        var v = 0
        for i in 0..<6 where bits[s + i] == 1 { v |= 1 << i }
        return v
    }

    private enum Parse {
        case needMore
        case finished(Result?)
    }

    private func continueSession(_ s: (edgeMs: Double, offset: Double, bits: [Int]), availableMs: Double) -> Result? {
        var bits = s.bits
        while true {
            switch parse(bits, edgeMs: s.edgeMs, offset: s.offset) {
            case .finished(let r):
                return r
            case .needMore:
                break
            }
            let center = s.edgeMs + 22 * Double(bits.count + 1) + 11
            if center + 9 > availableMs { break }
            let f = m(center - 9, center + 9) - s.offset
            if abs(f - 2000) > 450 {
                endSession(at: center)
                return nil
            }
            bits.append(f < 2000 ? 1 : 0)
        }
        session = (s.edgeMs, s.offset, bits)
        return nil
    }

    private func parse(_ bits: [Int], edgeMs: Double, offset: Double) -> Parse {
        guard let w0 = word(bits, 0) else { return .needMore }
        if w0 == 0x2A {
            var chars: [Int] = []
            var idx = 1
            while let w = word(bits, idx) {
                if w == 0x01 {
                    guard let sum = word(bits, idx + 1) else { return .needMore }
                    endSession(at: edgeMs + 22 * Double(6 * (idx + 2) + 1))
                    let x = chars.reduce(0) { $0 ^ $1 }
                    guard x == sum, !chars.isEmpty else { return .finished(nil) }
                    let text = String(chars.map { Character(UnicodeScalar(UInt8($0 + 0x20))) })
                    return .finished(.callsign(text.trimmingCharacters(in: .whitespaces), offset: offset))
                }
                // Callsign characters only: space, '-', '/', digits, letters.
                let ascii = w + 0x20
                let valid = ascii == 0x20 || ascii == 0x2D || ascii == 0x2F
                    || (0x30...0x39).contains(ascii) || (0x41...0x5A).contains(ascii)
                if !valid {
                    endSession(at: edgeMs + 22 * Double(6 * (idx + 1)))
                    return .finished(nil)
                }
                chars.append(w)
                idx += 1
                if chars.count > 20 {
                    endSession(at: edgeMs + 22 * Double(6 * idx))
                    return .finished(nil)
                }
            }
            return .needMore
        } else if w0 == 0x2D {
            guard let w1 = word(bits, 1) else { return .needMore }
            guard w1 == 0x15 else {
                endSession(at: edgeMs + 150)
                return .finished(nil)
            }
            guard let d = word(bits, 2), let chk = word(bits, 3) else { return .needMore }
            let endMs = edgeMs + 22 * 25
            endSession(at: endMs)
            guard chk == (d ^ 0x15), let mode = SSTVMode.mode(narrowCode: UInt8(d)) else { return .finished(nil) }
            return .finished(.narrowHeader(HeaderDetection(
                mode: mode, endPosition: endMs * samplesPerMs, frequencyOffset: offset,
                description: String(format: "Narrow VIS 0x%02X", d))))
        } else {
            endSession(at: edgeMs + 100)
            return .finished(nil)
        }
    }

    private func endSession(at ms: Double) {
        session = nil
        suppressUntilMs = Int(ms) + 30
        nextMs = max(nextMs, suppressUntilMs)
    }
}
