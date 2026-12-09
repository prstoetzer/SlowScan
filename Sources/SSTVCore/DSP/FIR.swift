import Foundation

/// Windowed-sinc FIR design helpers.
public enum FIRDesign {
    /// Zeroth-order modified Bessel function of the first kind.
    static func besselI0(_ x: Double) -> Double {
        var sum = 1.0
        var term = 1.0
        let q = x * x / 4
        for k in 1..<64 {
            term *= q / Double(k * k)
            sum += term
            if term < sum * 1e-16 { break }
        }
        return sum
    }

    /// Kaiser beta for a given stopband attenuation in dB.
    public static func kaiserBeta(attenuation a: Double) -> Double {
        if a > 50 { return 0.1102 * (a - 8.7) }
        if a >= 21 { return 0.5842 * pow(a - 21, 0.4) + 0.07886 * (a - 21) }
        return 0
    }

    /// Odd filter length for a transition width (Hz) and attenuation (dB).
    public static func kaiserLength(transition: Double, sampleRate: Double, attenuation: Double) -> Int {
        let dw = 2 * Double.pi * transition / sampleRate
        var n = Int(((attenuation - 8) / (2.285 * dw)).rounded(.up)) + 1
        if n % 2 == 0 { n += 1 }
        return max(5, n)
    }

    public static func kaiserWindow(length n: Int, beta: Double) -> [Double] {
        let denom = besselI0(beta)
        return (0..<n).map { i in
            let r = n == 1 ? 0 : 2 * Double(i) / Double(n - 1) - 1
            return besselI0(beta * sqrt(max(0, 1 - r * r))) / denom
        }
    }

    /// Low-pass taps with the -6 dB point at `cutoff` Hz.
    public static func lowPass(cutoff: Double, sampleRate: Double, length n: Int, beta: Double = 6.0) -> [Double] {
        let w = kaiserWindow(length: n, beta: beta)
        let fc = cutoff / sampleRate
        let m = Double(n - 1) / 2
        var taps = (0..<n).map { i -> Double in
            let x = Double(i) - m
            let s = x == 0 ? 2 * fc : sin(2 * Double.pi * fc * x) / (Double.pi * x)
            return s * w[i]
        }
        let sum = taps.reduce(0, +)
        if sum != 0 { taps = taps.map { $0 / sum } }
        return taps
    }

    /// Band-pass taps between `low` and `high` Hz (unity gain at band centre).
    public static func bandPass(low: Double, high: Double, sampleRate: Double, length n: Int, beta: Double = 6.0) -> [Double] {
        let hp = lowPass(cutoff: high, sampleRate: sampleRate, length: n, beta: beta)
        let lp = lowPass(cutoff: low, sampleRate: sampleRate, length: n, beta: beta)
        var taps = zip(hp, lp).map { $0 - $1 }
        // Normalise gain at the band centre.
        let fc = (low + high) / 2 / sampleRate
        var re = 0.0, im = 0.0
        for (i, t) in taps.enumerated() {
            re += t * cos(2 * Double.pi * fc * Double(i))
            im -= t * sin(2 * Double.pi * fc * Double(i))
        }
        let g = sqrt(re * re + im * im)
        if g > 0 { taps = taps.map { $0 / g } }
        return taps
    }
}

/// Offline FIR filtering with the group delay removed (output aligned with input).
public enum FIRFilter {
    public static func filterAligned(_ input: [Float], taps: [Double]) -> [Float] {
        let n = taps.count
        let half = (n - 1) / 2
        let t = taps.map { Float($0) }
        var out = [Float](repeating: 0, count: input.count)
        input.withUnsafeBufferPointer { x in
            t.withUnsafeBufferPointer { h in
                out.withUnsafeMutableBufferPointer { y in
                    let count = x.count
                    for i in 0..<count {
                        // y[i] = sum_k h[k] * x[i + half - k]
                        var acc: Float = 0
                        let base = i + half
                        let kMin = max(0, base - (count - 1))
                        let kMax = min(n - 1, base)
                        if kMin <= kMax {
                            for k in kMin...kMax { acc += h[k] * x[base - k] }
                        }
                        y[i] = acc
                    }
                }
            }
        }
        return out
    }
}
