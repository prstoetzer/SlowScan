import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SSTVCore
import UniformTypeIdentifiers

enum ImageConversion {
    static let rgbSpace = CGColorSpaceCreateDeviceRGB()

    /// RGBImage → CGImage (32-bit RGBX).
    static func cgImage(from img: RGBImage) -> CGImage? {
        let n = img.width * img.height
        var bytes = [UInt8](repeating: 255, count: n * 4)
        img.pixels.withUnsafeBufferPointer { src in
            bytes.withUnsafeMutableBufferPointer { dst in
                for i in 0..<n {
                    dst[i * 4] = src[i * 3]
                    dst[i * 4 + 1] = src[i * 3 + 1]
                    dst[i * 4 + 2] = src[i * 3 + 2]
                }
            }
        }
        return cgImage(rgbx: bytes, width: img.width, height: img.height)
    }

    /// Wrap tightly packed RGBX bytes in a CGImage.
    static func cgImage(rgbx bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: rgbSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Render a CGImage at an exact size and read back RGB bytes.
    static func rgbImage(from image: CGImage, width: Int, height: Int) -> RGBImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: rgbSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = ctx.data else { return nil }
        let src = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var out = RGBImage(width: width, height: height)
        out.pixels.withUnsafeMutableBufferPointer { dst in
            for i in 0..<(width * height) {
                dst[i * 3] = src[i * 4]
                dst[i * 3 + 1] = src[i * 4 + 1]
                dst[i * 3 + 2] = src[i * 4 + 2]
            }
        }
        return out
    }

    /// Load an image file with EXIF orientation applied, limited to `maxPixelSize`.
    static func loadImage(url: URL, maxPixelSize: Int = 2400) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    static func cgImage(from nsImage: NSImage) -> CGImage? {
        nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let data = pngData(image) else {
            throw NSError(domain: "SlowScan", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
        }
        try data.write(to: url, options: .atomic)
    }

    static func nsImage(_ cg: CGImage) -> NSImage {
        NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Image from the general pasteboard, if any.
    static func pasteboardImage() -> CGImage? {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL],
           let url = urls.first, let img = loadImage(url: url) {
            return img
        }
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage], let first = images.first {
            return cgImage(from: first)
        }
        return nil
    }

    static func copyToPasteboard(_ image: CGImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImage(image)])
    }
}
