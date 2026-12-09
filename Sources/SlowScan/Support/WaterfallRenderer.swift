import CoreGraphics
import Foundation

/// Turns spectrum rows into a scrolling waterfall image (newest row on top).
/// Used only from the DSP queue.
final class WaterfallRenderer {
    let width: Int
    let height: Int
    let minHz: Double
    let maxHz: Double
    private var rows: [[UInt8]]
    private var newest = -1
    private var floorDB: Float = -90
    private var initialized = false
    private static let palette: [UInt8] = WaterfallRenderer.makePalette()

    init(width: Int = 560, height: Int = 140, minHz: Double = 300, maxHz: Double = 2800) {
        self.width = width
        self.height = height
        self.minHz = minHz
        self.maxHz = maxHz
        rows = Array(repeating: [UInt8](repeating: 0, count: width * 4), count: height)
    }

    /// Add a spectrum row (dB per bin, starting at 0 Hz).
    func add(_ spectrum: [Float], binWidth: Double) {
        guard !spectrum.isEmpty else { return }
        var cols = [Float](repeating: -120, count: width)
        let span = maxHz - minHz
        for x in 0..<width {
            let f0 = minHz + span * Double(x) / Double(width)
            let f1 = minHz + span * Double(x + 1) / Double(width)
            let b0 = max(0, min(spectrum.count - 1, Int(f0 / binWidth)))
            let b1 = max(b0, min(spectrum.count - 1, Int(f1 / binWidth)))
            var m: Float = -200
            for b in b0...b1 { m = max(m, spectrum[b]) }
            cols[x] = m
        }
        // Track the noise floor (20th percentile) slowly.
        let sorted = cols.sorted()
        let p20 = sorted[sorted.count / 5]
        if !initialized {
            floorDB = p20
            initialized = true
        } else {
            floorDB = 0.95 * floorDB + 0.05 * p20
        }
        let range: Float = 45
        newest = (newest + 1) % height
        rows[newest].withUnsafeMutableBufferPointer { px in
            for x in 0..<width {
                let v = max(0, min(1, (cols[x] - floorDB + 3) / range))
                let idx = Int(v * 255) * 3
                px[x * 4] = Self.palette[idx]
                px[x * 4 + 1] = Self.palette[idx + 1]
                px[x * 4 + 2] = Self.palette[idx + 2]
                px[x * 4 + 3] = 255
            }
        }
    }

    func makeImage() -> CGImage? {
        guard newest >= 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let rowBytes = width * 4
        bytes.withUnsafeMutableBufferPointer { dst in
            for r in 0..<height {
                let src = rows[(newest - r + height) % height]
                src.withUnsafeBufferPointer { s in
                    for i in 0..<rowBytes { dst[r * rowBytes + i] = s[i] }
                }
            }
        }
        return ImageConversion.cgImage(rgbx: bytes, width: width, height: height)
    }

    private static func makePalette() -> [UInt8] {
        // Black → blue → cyan → yellow → red → white.
        let stops: [(Double, Double, Double, Double)] = [
            (0.00, 0.00, 0.00, 0.05),
            (0.25, 0.05, 0.10, 0.55),
            (0.45, 0.00, 0.65, 0.85),
            (0.65, 0.95, 0.90, 0.15),
            (0.85, 0.95, 0.25, 0.05),
            (1.00, 1.00, 1.00, 1.00),
        ]
        var out = [UInt8]()
        for i in 0..<256 {
            let t = Double(i) / 255
            var k = 0
            while k < stops.count - 2 && t > stops[k + 1].0 { k += 1 }
            let a = stops[k], b = stops[k + 1]
            let u = (t - a.0) / max(1e-9, b.0 - a.0)
            out.append(UInt8(((a.1 + (b.1 - a.1) * u) * 255).rounded()))
            out.append(UInt8(((a.2 + (b.2 - a.2) * u) * 255).rounded()))
            out.append(UInt8(((a.3 + (b.3 - a.3) * u) * 255).rounded()))
        }
        return out
    }
}
