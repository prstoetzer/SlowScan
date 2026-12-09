import Foundation

/// A simple 8-bit RGB raster. Pixel data is row-major, 3 bytes per pixel.
public struct RGBImage: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, fill: (UInt8, UInt8, UInt8) = (0, 0, 0)) {
        precondition(width > 0 && height > 0, "Image dimensions must be positive")
        self.width = width
        self.height = height
        var p = [UInt8](repeating: 0, count: width * height * 3)
        if fill != (0, 0, 0) {
            for i in 0..<(width * height) {
                p[i * 3] = fill.0
                p[i * 3 + 1] = fill.1
                p[i * 3 + 2] = fill.2
            }
        }
        self.pixels = p
    }

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 3, "Pixel buffer size mismatch")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    @inline(__always)
    public func pixel(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let i = (y * width + x) * 3
        return (pixels[i], pixels[i + 1], pixels[i + 2])
    }

    @inline(__always)
    public mutating func setPixel(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
        let i = (y * width + x) * 3
        pixels[i] = r
        pixels[i + 1] = g
        pixels[i + 2] = b
    }

    /// Copy one row from another image of the same width.
    public mutating func copyRow(_ row: Int, from other: RGBImage, sourceRow: Int) {
        precondition(other.width == width)
        let n = width * 3
        let dst = row * n
        let src = sourceRow * n
        pixels.withUnsafeMutableBufferPointer { d in
            other.pixels.withUnsafeBufferPointer { s in
                for i in 0..<n { d[dst + i] = s[src + i] }
            }
        }
    }

    /// Bilinear resample to a new size.
    public func resized(width newWidth: Int, height newHeight: Int) -> RGBImage {
        if newWidth == width && newHeight == height { return self }
        var out = RGBImage(width: newWidth, height: newHeight)
        let sx = Double(width) / Double(newWidth)
        let sy = Double(height) / Double(newHeight)
        pixels.withUnsafeBufferPointer { src in
            out.pixels.withUnsafeMutableBufferPointer { dst in
                for y in 0..<newHeight {
                    let fy = max(0, min(Double(height - 1), (Double(y) + 0.5) * sy - 0.5))
                    let y0 = Int(fy)
                    let y1 = min(height - 1, y0 + 1)
                    let wy = fy - Double(y0)
                    for x in 0..<newWidth {
                        let fx = max(0, min(Double(width - 1), (Double(x) + 0.5) * sx - 0.5))
                        let x0 = Int(fx)
                        let x1 = min(width - 1, x0 + 1)
                        let wx = fx - Double(x0)
                        for c in 0..<3 {
                            let a = Double(src[(y0 * width + x0) * 3 + c])
                            let b = Double(src[(y0 * width + x1) * 3 + c])
                            let cc = Double(src[(y1 * width + x0) * 3 + c])
                            let d = Double(src[(y1 * width + x1) * 3 + c])
                            let v = (a * (1 - wx) + b * wx) * (1 - wy) + (cc * (1 - wx) + d * wx) * wy
                            dst[(y * newWidth + x) * 3 + c] = UInt8(max(0, min(255, v.rounded())))
                        }
                    }
                }
            }
        }
        return out
    }

    /// Scale to fill the target size, cropping the overflow (centered).
    public func aspectFilled(width tw: Int, height th: Int) -> RGBImage {
        let scale = max(Double(tw) / Double(width), Double(th) / Double(height))
        let cw = max(1, min(width, Int((Double(tw) / scale).rounded())))
        let ch = max(1, min(height, Int((Double(th) / scale).rounded())))
        let ox = (width - cw) / 2
        let oy = (height - ch) / 2
        var crop = RGBImage(width: cw, height: ch)
        for y in 0..<ch {
            for x in 0..<cw {
                let p = pixel(x + ox, y + oy)
                crop.setPixel(x, y, p.r, p.g, p.b)
            }
        }
        return crop.resized(width: tw, height: th)
    }

    /// Peak signal-to-noise ratio against another image of equal size (dB).
    public func psnr(against other: RGBImage) -> Double {
        precondition(width == other.width && height == other.height)
        var se = 0.0
        for i in 0..<pixels.count {
            let d = Double(pixels[i]) - Double(other.pixels[i])
            se += d * d
        }
        let mse = se / Double(pixels.count)
        if mse == 0 { return 99 }
        return 10 * log10(255 * 255 / mse)
    }

    /// PSNR restricted to a row range (useful for partial images).
    public func psnr(against other: RGBImage, rows: Range<Int>) -> Double {
        var se = 0.0
        var n = 0
        for y in rows {
            for i in (y * width * 3)..<((y + 1) * width * 3) {
                let d = Double(pixels[i]) - Double(other.pixels[i])
                se += d * d
                n += 1
            }
        }
        let mse = se / Double(max(1, n))
        if mse == 0 { return 99 }
        return 10 * log10(255 * 255 / mse)
    }
}

// MARK: - Test patterns

extension RGBImage {
    public enum Pattern: String, CaseIterable, Sendable {
        case colorBars, gradient, checker, testCard
    }

    /// Generate a deterministic test pattern.
    public static func testPattern(_ pattern: Pattern, width: Int, height: Int) -> RGBImage {
        var img = RGBImage(width: width, height: height)
        switch pattern {
        case .colorBars:
            let bars: [(UInt8, UInt8, UInt8)] = [
                (235, 235, 235), (235, 235, 16), (16, 235, 235), (16, 235, 16),
                (235, 16, 235), (235, 16, 16), (16, 16, 235), (16, 16, 16),
            ]
            for y in 0..<height {
                for x in 0..<width {
                    let c: (UInt8, UInt8, UInt8)
                    if y < height * 3 / 4 {
                        c = bars[min(7, x * 8 / width)]
                    } else {
                        let v = UInt8(16 + (219 * x) / max(1, width - 1))
                        c = (v, v, v)
                    }
                    img.setPixel(x, y, c.0, c.1, c.2)
                }
            }
        case .gradient:
            for y in 0..<height {
                for x in 0..<width {
                    let rx: Int = (255 * x) / max(1, width - 1)
                    let gy: Int = (255 * y) / max(1, height - 1)
                    let bz: Int = 255 - rx / 2 - gy / 2
                    img.setPixel(x, y, UInt8(rx), UInt8(gy), UInt8(bz))
                }
            }
        case .checker:
            let cell = max(4, width / 16)
            for y in 0..<height {
                for x in 0..<width {
                    let on = ((x / cell) + (y / cell)) % 2 == 0
                    let v: UInt8 = on ? 230 : 25
                    img.setPixel(x, y, v, v, v)
                }
            }
        case .testCard:
            for y in 0..<height {
                for x in 0..<width {
                    let fx = Double(x) / Double(width)
                    let fy = Double(y) / Double(height)
                    let r = 0.5 + 0.45 * sin(2 * Double.pi * (fx * 2 + fy))
                    let g = 0.5 + 0.45 * sin(2 * Double.pi * (fy * 2 - fx * 0.5) + 1)
                    let b = 0.5 + 0.45 * cos(2 * Double.pi * (fx + fy * 1.5))
                    img.setPixel(x, y, UInt8(r * 255), UInt8(g * 255), UInt8(b * 255))
                }
            }
            // White frame and centre cross
            for x in 0..<width {
                img.setPixel(x, 0, 255, 255, 255)
                img.setPixel(x, height - 1, 255, 255, 255)
                img.setPixel(x, height / 2, 255, 255, 255)
            }
            for y in 0..<height {
                img.setPixel(0, y, 255, 255, 255)
                img.setPixel(width - 1, y, 255, 255, 255)
                img.setPixel(width / 2, y, 255, 255, 255)
            }
        }
        return img
    }
}
