import AppKit
import CoreGraphics
import Foundation
import SwiftUI

enum OverlayPosition: String, Codable, CaseIterable, Identifiable {
    case top, center, bottom, topLeft, topRight, bottomLeft, bottomRight
    var id: String { rawValue }
    var label: String {
        switch self {
        case .top: return "Top"
        case .center: return "Center"
        case .bottom: return "Bottom"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }
}

/// A line of text drawn over the transmit picture. Text may contain macros
/// (see `OverlayMacros`).
struct TextOverlay: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var position: OverlayPosition
    /// Font size as a fraction of the picture height.
    var size: Double = 0.11
    var colorHex: String = "#FFFFFF"
    var outline: Bool = true
    var box: Bool = false
    var bold: Bool = true

    static let defaults: [TextOverlay] = [
        TextOverlay(text: "%o de %c", position: .top, size: 0.12, colorHex: "#FFE14D"),
        TextOverlay(text: "UR %r  %m", position: .bottom, size: 0.09, colorHex: "#FFFFFF", box: true),
    ]

    static let presets: [(name: String, overlays: [TextOverlay])] = [
        ("CQ", [TextOverlay(text: "CQ SSTV", position: .top, size: 0.15, colorHex: "#FFE14D"),
                TextOverlay(text: "de %c  %g", position: .bottom, size: 0.10, colorHex: "#FFFFFF", box: true)]),
        ("Reply", defaults),
        ("73", [TextOverlay(text: "73 %o", position: .top, size: 0.14, colorHex: "#7CF0FF"),
                TextOverlay(text: "de %c  %d %t", position: .bottom, size: 0.08, colorHex: "#FFFFFF", box: true)]),
        ("Callsign only", [TextOverlay(text: "%c", position: .bottomRight, size: 0.12, colorHex: "#FFFFFF")]),
        ("None", []),
    ]
}

/// Values substituted into overlay text.
struct OverlayMacros: Equatable {
    var myCall = ""
    var myName = ""
    var myGrid = ""
    var theirCall = ""
    var rst = ""
    var modeName = ""
    var date = Date()

    static let help = "%c my call · %n my name · %g my grid · %o their call · %r RST · %m mode · %d UTC date · %t UTC time"

    func expand(_ text: String) -> String {
        let utc = TimeZone(identifier: "UTC")!
        let df = DateFormatter()
        df.timeZone = utc
        df.dateFormat = "yyyy-MM-dd"
        let tf = DateFormatter()
        tf.timeZone = utc
        tf.dateFormat = "HHmm'Z'"
        var out = ""
        var it = text.makeIterator()
        while let c = it.next() {
            guard c == "%" else { out.append(c); continue }
            guard let k = it.next() else { out.append("%"); break }
            switch k {
            case "c": out += myCall
            case "n": out += myName
            case "g": out += myGrid
            case "o": out += theirCall.isEmpty ? "QRZ?" : theirCall
            case "r": out += rst
            case "m": out += modeName
            case "d": out += df.string(from: date)
            case "t": out += tf.string(from: date)
            case "%": out += "%"
            default: out.append("%"); out.append(k)
            }
        }
        return out
    }
}

enum TXComposer {
    /// Compose the transmit picture at the mode's resolution.
    static func render(source: CGImage?, width: Int, height: Int, fit: TXFit,
                       overlays: [TextOverlay], macros: OverlayMacros) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: ImageConversion.rgbSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let W = CGFloat(width), H = CGFloat(height)
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .high

        if let src = source {
            let sw = CGFloat(src.width), sh = CGFloat(src.height)
            var rect = CGRect(x: 0, y: 0, width: W, height: H)
            switch fit {
            case .fill:
                let s = max(W / sw, H / sh)
                rect = CGRect(x: (W - sw * s) / 2, y: (H - sh * s) / 2, width: sw * s, height: sh * s)
            case .fit:
                let s = min(W / sw, H / sh)
                rect = CGRect(x: (W - sw * s) / 2, y: (H - sh * s) / 2, width: sw * s, height: sh * s)
            case .stretch:
                break
            }
            ctx.draw(src, in: rect)
        } else {
            drawPlaceholder(ctx, W, H)
        }

        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        for o in overlays {
            let text = macros.expand(o.text)
            if text.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            draw(text, overlay: o, W, H)
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private static func attributes(_ o: TextOverlay, fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        let font = o.bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize)
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(hex: o.colorHex) ?? .white]
        if o.outline {
            a[.strokeColor] = NSColor.black
            a[.strokeWidth] = -4.0
        }
        return a
    }

    private static func draw(_ text: String, overlay o: TextOverlay, _ W: CGFloat, _ H: CGFloat) {
        var fontSize = max(6, CGFloat(o.size) * H)
        var str = NSAttributedString(string: text, attributes: attributes(o, fontSize: fontSize))
        var size = str.size()
        let maxWidth = W * 0.94
        if size.width > maxWidth {
            fontSize *= maxWidth / size.width
            str = NSAttributedString(string: text, attributes: attributes(o, fontSize: fontSize))
            size = str.size()
        }
        let margin = H * 0.03
        var x: CGFloat
        switch o.position {
        case .topLeft, .bottomLeft: x = margin
        case .topRight, .bottomRight: x = W - size.width - margin
        default: x = (W - size.width) / 2
        }
        var y: CGFloat
        switch o.position {
        case .top, .topLeft, .topRight: y = H - size.height - margin
        case .bottom, .bottomLeft, .bottomRight: y = margin
        case .center: y = (H - size.height) / 2
        }
        x = max(0, x)
        y = max(0, y)
        if o.box {
            let pad = fontSize * 0.25
            let r = CGRect(x: x - pad, y: y - pad * 0.4, width: size.width + 2 * pad, height: size.height + pad * 0.8)
            NSColor(white: 0, alpha: 0.55).setFill()
            NSBezierPath(roundedRect: r, xRadius: pad, yRadius: pad).fill()
        }
        str.draw(at: NSPoint(x: x, y: y))
    }

    private static func drawPlaceholder(_ ctx: CGContext, _ W: CGFloat, _ H: CGFloat) {
        // A simple colour test card so there is always something to send.
        let colors: [(CGFloat, CGFloat, CGFloat)] = [
            (0.92, 0.92, 0.92), (0.92, 0.92, 0.06), (0.06, 0.92, 0.92), (0.06, 0.92, 0.06),
            (0.92, 0.06, 0.92), (0.92, 0.06, 0.06), (0.06, 0.06, 0.92), (0.06, 0.06, 0.06),
        ]
        let bw = W / CGFloat(colors.count)
        for (i, c) in colors.enumerated() {
            ctx.setFillColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1))
            ctx.fill(CGRect(x: CGFloat(i) * bw, y: H * 0.25, width: bw + 1, height: H * 0.75))
        }
        for i in 0..<16 {
            let g = CGFloat(i) / 15
            ctx.setFillColor(CGColor(gray: g, alpha: 1))
            ctx.fill(CGRect(x: CGFloat(i) * W / 16, y: 0, width: W / 16 + 1, height: H * 0.25))
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int((c.redComponent * 255).rounded())
        let g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}

extension Color {
    init(hex: String) {
        self.init(nsColor: NSColor(hex: hex) ?? .white)
    }

    var hexString: String { NSColor(self).hexString }
}
