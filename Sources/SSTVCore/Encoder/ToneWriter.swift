import Foundation

/// Phase-continuous tone generator with exact cumulative timing (like MMSSTV's
/// modulator: durations accumulate in absolute time, so rounding never drifts).
struct ToneWriter {
    let rate: Double
    let amplitude: Float
    private(set) var samples: [Float] = []
    private var phase = 0.0
    private var timeMs = 0.0
    private(set) var lastFrequency = 1500.0

    init(rate: Double, amplitude: Float, reserveSeconds: Double) {
        self.rate = rate
        self.amplitude = amplitude
        samples.reserveCapacity(Int(rate * reserveSeconds))
    }

    var count: Int { samples.count }
    var elapsedMs: Double { timeMs }

    mutating func tone(_ frequency: Double, ms: Double) {
        timeMs += ms
        let target = Int((timeMs * rate / 1000).rounded(.down))
        if frequency <= 0 {
            while samples.count < target { samples.append(0) }
            return
        }
        lastFrequency = frequency
        let inc = 2 * Double.pi * frequency / rate
        while samples.count < target {
            phase += inc
            if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            samples.append(amplitude * Float(sin(phase)))
        }
    }

    mutating func silence(ms: Double) { tone(0, ms: ms) }

    mutating func hold(ms: Double) { tone(lastFrequency, ms: ms) }

    /// Keyed tone with raised-cosine edges (CW).
    mutating func keyed(_ frequency: Double, ms: Double, riseMs: Double = 5) {
        let start = samples.count
        timeMs += ms
        let target = Int((timeMs * rate / 1000).rounded(.down))
        let n = target - start
        guard n > 0 else { return }
        let rise = max(1, min(n / 2, Int(riseMs * rate / 1000)))
        let inc = 2 * Double.pi * frequency / rate
        for i in 0..<n {
            phase += inc
            if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            var env = 1.0
            if i < rise { env = 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(rise)) }
            if i >= n - rise { env = min(env, 0.5 - 0.5 * cos(Double.pi * Double(n - 1 - i) / Double(rise))) }
            samples.append(amplitude * Float(env * sin(phase)))
        }
    }

    mutating func take() -> [Float] {
        let s = samples
        samples = []
        return s
    }

    mutating func applyBandpass(low: Double, high: Double) {
        let n = FIRDesign.kaiserLength(transition: 250, sampleRate: rate, attenuation: 50)
        let taps = FIRDesign.bandPass(low: low, high: high, sampleRate: rate, length: n,
                                      beta: FIRDesign.kaiserBeta(attenuation: 50))
        samples = FIRFilter.filterAligned(samples, taps: taps)
    }

    mutating func fadeEdges(ms: Double) {
        let n = min(samples.count / 2, Int(ms * rate / 1000))
        guard n > 1 else { return }
        for i in 0..<n {
            let g = Float(0.5 - 0.5 * cos(Double.pi * Double(i) / Double(n)))
            samples[i] *= g
            samples[samples.count - 1 - i] *= g
        }
    }
}

/// International Morse code for CW identification.
public enum Morse {
    static let table: [Character: String] = [
        "A": ".-", "B": "-...", "C": "-.-.", "D": "-..", "E": ".", "F": "..-.", "G": "--.", "H": "....",
        "I": "..", "J": ".---", "K": "-.-", "L": ".-..", "M": "--", "N": "-.", "O": "---", "P": ".--.",
        "Q": "--.-", "R": ".-.", "S": "...", "T": "-", "U": "..-", "V": "...-", "W": ".--", "X": "-..-",
        "Y": "-.--", "Z": "--..",
        "0": "-----", "1": ".----", "2": "..---", "3": "...--", "4": "....-", "5": ".....",
        "6": "-....", "7": "--...", "8": "---..", "9": "----.",
        "/": "-..-.", "?": "..--..", ".": ".-.-.-", ",": "--..--", "=": "-...-", "-": "-....-",
        "+": ".-.-.", "@": ".--.-.",
    ]

    public static func code(for c: Character) -> String? { table[Character(c.uppercased())] }

    /// Duration of `text` at `wpm` (PARIS timing), in milliseconds.
    public static func duration(_ text: String, wpm: Double) -> Double {
        let dot = 1200 / max(5, wpm)
        var units = 0
        for word in text.uppercased().split(separator: " ") {
            for ch in word {
                guard let c = table[ch] else { continue }
                for el in c { units += (el == "." ? 1 : 3) + 1 }
                units += 2
            }
            units += 4
        }
        return Double(units) * dot
    }
}
