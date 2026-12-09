import Foundation

/// Portable image file helpers (PNG writer, PPM/PNM reader and writer).
/// The macOS app uses ImageIO; these keep the core and CLI platform-independent.
public enum ImageFiles {
    // MARK: PNG (stored/uncompressed deflate)

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    private static func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let t = Array(type.utf8)
        return be32(UInt32(body.count)) + t + body + be32(crc32(t + body))
    }

    /// Encode an RGB image as PNG.
    public static func pngData(_ image: RGBImage) -> Data {
        var raw = [UInt8]()
        raw.reserveCapacity((image.width * 3 + 1) * image.height)
        for y in 0..<image.height {
            raw.append(0)
            let s = y * image.width * 3
            raw.append(contentsOf: image.pixels[s..<(s + image.width * 3)])
        }
        // zlib stream with stored blocks.
        var z: [UInt8] = [0x78, 0x01]
        var off = 0
        while off < raw.count || raw.isEmpty {
            let n = min(65535, raw.count - off)
            let final: UInt8 = off + n >= raw.count ? 1 : 0
            z.append(final)
            z.append(UInt8(n & 0xFF)); z.append(UInt8(n >> 8))
            z.append(UInt8(~n & 0xFF)); z.append(UInt8((~n >> 8) & 0xFF))
            z.append(contentsOf: raw[off..<(off + n)])
            off += n
            if raw.isEmpty { break }
        }
        var a: UInt32 = 1, b: UInt32 = 0
        for v in raw { a = (a + UInt32(v)) % 65521; b = (b + a) % 65521 }
        z += be32(b << 16 | a)
        var ihdr = be32(UInt32(image.width)) + be32(UInt32(image.height))
        ihdr += [8, 2, 0, 0, 0]
        var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        out += chunk("IHDR", ihdr)
        out += chunk("IDAT", z)
        out += chunk("IEND", [])
        return Data(out)
    }

    public static func writePNG(_ image: RGBImage, to url: URL) throws {
        try pngData(image).write(to: url)
    }

    // MARK: PPM

    public static func ppmData(_ image: RGBImage) -> Data {
        var d = Data("P6\n\(image.width) \(image.height)\n255\n".utf8)
        d.append(contentsOf: image.pixels)
        return d
    }

    /// Read binary PPM (P6) or PGM (P5).
    public static func readPNM(_ data: Data) -> RGBImage? {
        let bytes = [UInt8](data)
        var pos = 0
        func token() -> String? {
            while pos < bytes.count {
                if bytes[pos] == UInt8(ascii: "#") {
                    while pos < bytes.count && bytes[pos] != 10 { pos += 1 }
                } else if bytes[pos] == 32 || bytes[pos] == 9 || bytes[pos] == 10 || bytes[pos] == 13 {
                    pos += 1
                } else { break }
            }
            var s = ""
            while pos < bytes.count, !(bytes[pos] == 32 || bytes[pos] == 9 || bytes[pos] == 10 || bytes[pos] == 13) {
                s.append(Character(UnicodeScalar(bytes[pos])))
                pos += 1
            }
            return s.isEmpty ? nil : s
        }
        guard let magic = token(), magic == "P6" || magic == "P5",
              let w = token().flatMap({ Int($0) }), let h = token().flatMap({ Int($0) }),
              let mx = token().flatMap({ Int($0) }), mx > 0, mx < 256, w > 0, h > 0 else { return nil }
        pos += 1
        let channels = magic == "P6" ? 3 : 1
        guard bytes.count >= pos + w * h * channels else { return nil }
        var img = RGBImage(width: w, height: h)
        for i in 0..<(w * h) {
            if channels == 3 {
                img.pixels[i * 3] = bytes[pos + i * 3]
                img.pixels[i * 3 + 1] = bytes[pos + i * 3 + 1]
                img.pixels[i * 3 + 2] = bytes[pos + i * 3 + 2]
            } else {
                let v = bytes[pos + i]
                img.pixels[i * 3] = v; img.pixels[i * 3 + 1] = v; img.pixels[i * 3 + 2] = v
            }
        }
        return img
    }
}
