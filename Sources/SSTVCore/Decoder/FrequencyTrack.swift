import Foundation

/// Stores the demodulated instantaneous frequency with absolute sample indices
/// and prefix sums, so mean frequency over any fractional interval is O(1).
public final class FrequencyTrack {
    public let rate: Double
    /// Absolute index of `values[0]`.
    public private(set) var base: Int = 0
    public private(set) var values: [Float] = []
    /// prefix[i] = Σ (values[0..<i] - reference)
    private var prefix: [Double] = [0]
    private let reference: Double = 1900

    public init(rate: Double) {
        self.rate = rate
        values.reserveCapacity(1 << 16)
        prefix.reserveCapacity(1 << 16)
    }

    /// Create a track holding a copy of `values` starting at absolute index `base`.
    public init(rate: Double, base: Int, values newValues: [Float]) {
        self.rate = rate
        self.base = base
        append(contentsOf: newValues)
    }

    /// Copy of the samples in [from, end) as a standalone track with the same indices.
    public func snapshot(from absoluteIndex: Int) -> FrequencyTrack {
        let start = max(base, min(end, absoluteIndex))
        let slice = Array(values[(start - base)...])
        return FrequencyTrack(rate: rate, base: start, values: slice)
    }

    /// One past the last absolute index.
    public var end: Int { base + values.count }

    public func samples(forMilliseconds ms: Double) -> Double { ms * rate / 1000 }

    public func append(contentsOf newValues: [Float]) {
        values.append(contentsOf: newValues)
        var acc = prefix[prefix.count - 1]
        for v in newValues {
            acc += Double(v) - reference
            prefix.append(acc)
        }
    }

    @inline(__always)
    public func value(at absoluteIndex: Int) -> Float {
        let i = absoluteIndex - base
        if i < 0 { return values.first ?? Float(reference) }
        if i >= values.count { return values.last ?? Float(reference) }
        return values[i]
    }

    /// Cumulative integral of (f - reference) up to fractional absolute position x.
    @inline(__always)
    private func cumulative(_ x: Double) -> Double {
        let rel = x - Double(base)
        if rel <= 0 { return 0 }
        let count = values.count
        if rel >= Double(count) { return prefix[count] }
        let i = Int(rel)
        let frac = rel - Double(i)
        return prefix[i] + frac * (Double(values[i]) - reference)
    }

    /// Mean frequency over [x0, x1) in absolute fractional sample positions.
    public func mean(from x0: Double, to x1: Double) -> Double {
        if x1 - x0 < 1e-9 {
            return Double(value(at: Int(x0.rounded(.down))))
        }
        return (cumulative(x1) - cumulative(x0)) / (x1 - x0) + reference
    }

    /// Discard samples before `absoluteIndex`.
    public func trim(before absoluteIndex: Int) {
        let drop = absoluteIndex - base
        guard drop > 0 else { return }
        let n = min(drop, values.count)
        let offset = prefix[n]
        values.removeFirst(n)
        prefix.removeFirst(n)
        for i in 0..<prefix.count { prefix[i] -= offset }
        base += n
    }

    public func reset(at absoluteIndex: Int = 0) {
        values.removeAll(keepingCapacity: true)
        prefix = [0]
        base = absoluteIndex
    }
}
