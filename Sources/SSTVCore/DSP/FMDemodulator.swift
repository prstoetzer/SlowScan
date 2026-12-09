import Foundation

/// Streaming FM discriminator for SSTV.
///
/// Audio is mixed down to complex baseband around `centerFrequency`, low-pass
/// filtered and decimated by a polyphase FIR, then the instantaneous frequency
/// is taken from the phase difference of consecutive baseband samples.
/// Output is one frequency value (Hz) per decimated sample.
public final class FMDemodulator {
    public let inputRate: Double
    public let decimation: Int
    public let outputRate: Double
    public let centerFrequency: Double

    private let taps: [Float]
    private var histRe: [Float]
    private var histIm: [Float]
    private var pos = 0
    private var phaseCos = 1.0
    private var phaseSin = 0.0
    private let stepCos: Double
    private let stepSin: Double
    private var renormCounter = 0
    private var decimCounter = 0
    private var prevRe: Float = 1
    private var prevIm: Float = 0
    private let radToHz: Double
    /// Output limiter: clamps discriminator clicks to a plausible SSTV range.
    public var outputLimit: ClosedRange<Float>? = nil

    /// - Parameters:
    ///   - inputRate: audio sample rate (already corrected for sound-card clock error if desired).
    ///   - bandwidth: one-sided pass bandwidth in Hz around the centre (the -6 dB point is 300 Hz beyond).
    public init(inputRate: Double, centerFrequency: Double = 1900, bandwidth: Double = 600) {
        self.inputRate = inputRate
        self.centerFrequency = centerFrequency
        let d = max(1, Int((inputRate / 11025.0).rounded(.down)))
        self.decimation = d
        self.outputRate = inputRate / Double(d)
        let transition = 600.0
        let n = FIRDesign.kaiserLength(transition: transition, sampleRate: inputRate, attenuation: 55)
        let beta = FIRDesign.kaiserBeta(attenuation: 55)
        self.taps = FIRDesign.lowPass(cutoff: bandwidth + transition / 2, sampleRate: inputRate,
                                      length: n, beta: beta).map { Float($0) }
        self.histRe = [Float](repeating: 0, count: 2 * n)
        self.histIm = [Float](repeating: 0, count: 2 * n)
        let w = 2 * Double.pi * centerFrequency / inputRate
        self.stepCos = cos(w)
        self.stepSin = sin(w)
        self.radToHz = outputRate / (2 * Double.pi)
    }

    public var filterLength: Int { taps.count }

    /// Group delay in output samples (input FIR delay expressed at the output rate).
    public var groupDelay: Double { Double(taps.count - 1) / 2 / Double(decimation) }

    public func reset() {
        for i in 0..<histRe.count { histRe[i] = 0; histIm[i] = 0 }
        pos = 0
        phaseCos = 1
        phaseSin = 0
        decimCounter = 0
        prevRe = 1
        prevIm = 0
    }

    /// Process audio and append frequency samples (Hz) to `output`.
    public func process(_ input: UnsafeBufferPointer<Float>, output: inout [Float]) {
        let n = taps.count
        let d = decimation
        let fc = Float(centerFrequency)
        let k = Float(radToHz)
        taps.withUnsafeBufferPointer { h in
            histRe.withUnsafeMutableBufferPointer { hr in
                histIm.withUnsafeMutableBufferPointer { hi in
                    for x in input {
                        // Mix down: x * e^{-j w n}
                        let re = Float(Double(x) * phaseCos)
                        let im = Float(-Double(x) * phaseSin)
                        let nc = phaseCos * stepCos - phaseSin * stepSin
                        let ns = phaseSin * stepCos + phaseCos * stepSin
                        phaseCos = nc
                        phaseSin = ns
                        renormCounter += 1
                        if renormCounter >= 4096 {
                            renormCounter = 0
                            let mag = (phaseCos * phaseCos + phaseSin * phaseSin).squareRoot()
                            phaseCos /= mag
                            phaseSin /= mag
                        }
                        // Store twice so the newest n samples are contiguous at pos+1 ... pos+n.
                        pos += 1
                        if pos >= n { pos = 0 }
                        hr[pos] = re
                        hr[pos + n] = re
                        hi[pos] = im
                        hi[pos + n] = im
                        decimCounter += 1
                        if decimCounter < d { continue }
                        decimCounter = 0
                        // Window: oldest at pos+1, newest at pos+n.
                        var accR: Float = 0
                        var accI: Float = 0
                        let base = pos + 1
                        for j in 0..<n {
                            let t = h[j]
                            accR += t * hr[base + j]
                            accI += t * hi[base + j]
                        }
                        // Discriminator: arg(z[m] * conj(z[m-1]))
                        let dr = accR * prevRe + accI * prevIm
                        let di = accI * prevRe - accR * prevIm
                        prevRe = accR
                        prevIm = accI
                        var f = fc + atan2f(di, dr) * k
                        if let lim = outputLimit { f = min(lim.upperBound, max(lim.lowerBound, f)) }
                        output.append(f)
                    }
                }
            }
        }
    }

    public func process(_ input: [Float], output: inout [Float]) {
        input.withUnsafeBufferPointer { process($0, output: &output) }
    }
}
