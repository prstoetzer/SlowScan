import Foundation

/// A sync pulse found by the free-running pulse detector.
struct SyncPulse {
    /// Absolute track position of the falling edge (pulse start), in samples.
    let start: Double
    let widthMs: Double
    let frequency: Double
}

/// Schmitt-trigger pulse detector on the (lightly smoothed) frequency track.
/// Used while idle to recognise modes from their line sync rhythm.
final class SyncPulseDetector {
    private let track: FrequencyTrack
    var samplesPerMs: Double
    var offset: Double = 0
    private var next: Int
    private var inPulse = false
    private var pulseStart = 0.0

    init(track: FrequencyTrack, samplesPerMs: Double) {
        self.track = track
        self.samplesPerMs = samplesPerMs
        self.next = track.end
    }

    func skip() {
        next = track.end
        inPulse = false
    }

    func poll() -> [SyncPulse] {
        var out: [SyncPulse] = []
        let half = 0.5 * samplesPerMs
        let low = 1275 + offset
        let high = 1350 + offset
        let last = track.end - Int(half.rounded(.up)) - 1
        if next < track.base + Int(half) + 1 { next = track.base + Int(half) + 1 }
        while next <= last {
            let i = Double(next)
            let v = track.mean(from: i - half, to: i + half)
            if !inPulse {
                if v < low {
                    inPulse = true
                    pulseStart = i
                }
            } else if v > high {
                inPulse = false
                let w = (i - pulseStart) / samplesPerMs
                if w >= 3.5 && w <= 26 {
                    let a = pulseStart + 0.2 * (i - pulseStart)
                    let b = pulseStart + 0.8 * (i - pulseStart)
                    out.append(SyncPulse(start: pulseStart, widthMs: w, frequency: track.mean(from: a, to: b)))
                }
            }
            next += 1
        }
        return out
    }
}

/// Recognises a mode from a run of regularly spaced sync pulses.
final class SyncModeDetector {
    struct Lock {
        let mode: SSTVMode
        /// Sync start position of the first pulse of the run (line 0).
        let firstSync: Double
        /// Measured line period in samples.
        let period: Double
        /// (line index, sync position) pairs used for the lock.
        let pulses: [(Int, Double)]
    }

    var samplesPerMs: Double
    var requiredIntervals = 4
    var tolerance = 0.003
    var enabledModes: Set<SSTVModeID>?
    private var pulses: [SyncPulse] = []

    init(samplesPerMs: Double) {
        self.samplesPerMs = samplesPerMs
    }

    func reset() { pulses.removeAll() }

    private lazy var candidates: [SSTVMode] = SSTVMode.all.filter {
        $0.syncAutoDetect && $0.hasLineSync && !$0.isNarrow
    }

    func add(_ p: SyncPulse) -> Lock? {
        pulses.append(p)
        if pulses.count > 24 { pulses.removeFirst(pulses.count - 24) }
        let newest = p
        var best: (lock: Lock, error: Double)?
        for mode in candidates {
            if let allowed = enabledModes, !allowed.contains(mode.id) { continue }
            let sd = mode.syncDuration
            if abs(newest.widthMs - sd) > max(2.0, 0.4 * sd) { continue }
            let period = mode.linePeriod * samplesPerMs
            // Walk backwards collecting pulses that sit on the period grid.
            var chain: [(Int, Double)] = [(0, newest.start)]
            var lineIdx = 0
            var lastPos = newest.start
            var misses = 0
            for q in pulses.dropLast().reversed() {
                if abs(q.widthMs - sd) > max(2.0, 0.4 * sd) { continue }
                let gap = lastPos - q.start
                if gap <= 0 { continue }
                let k = (gap / period).rounded()
                if k < 1 || k > 2 { if gap > 2.5 * period { break } else { continue } }
                let err = abs(gap - k * period) / period
                if err > tolerance * k + 1.5 * samplesPerMs / period { continue }
                lineIdx -= Int(k)
                misses += Int(k) - 1
                chain.append((lineIdx, q.start))
                lastPos = q.start
                if misses > 1 { break }
            }
            let intervals = chain.count - 1
            guard intervals >= requiredIntervals, misses <= 1 else { continue }
            // Least-squares line through the chain.
            let n = Double(chain.count)
            let sx = chain.reduce(0.0) { $0 + Double($1.0) }
            let sy = chain.reduce(0.0) { $0 + $1.1 }
            let sxx = chain.reduce(0.0) { $0 + Double($1.0) * Double($1.0) }
            let sxy = chain.reduce(0.0) { $0 + Double($1.0) * $1.1 }
            let den = n * sxx - sx * sx
            guard den != 0 else { continue }
            let b = (n * sxy - sx * sy) / den
            let a = (sy - b * sx) / n
            let slantErr = abs(b / period - 1)
            if slantErr > tolerance { continue }
            let rms = sqrt(chain.reduce(0.0) { $0 + pow($1.1 - (a + b * Double($1.0)), 2) } / n)
            let error = slantErr + rms / period
            let firstLine = chain.map { $0.0 }.min() ?? 0
            let ordered = chain.map { ($0.0 - firstLine, $0.1) }.sorted { $0.0 < $1.0 }
            let lock = Lock(mode: mode, firstSync: a + b * Double(firstLine), period: b, pulses: ordered)
            if best == nil || error < best!.error { best = (lock, error) }
        }
        if let best {
            pulses.removeAll()
            return best.lock
        }
        return nil
    }
}
