import Foundation

/// Colour conversions used by SSTV modes. The coefficients match MMSSTV
/// (ITU-R BT.601, studio range) so pictures interoperate with MMSSTV and QSSTV.
public enum ColorMath {
    @inline(__always)
    public static func clampByte(_ v: Double) -> UInt8 {
        if v <= 0 { return 0 }
        if v >= 255 { return 255 }
        return UInt8(v.rounded())
    }

    @inline(__always)
    public static func clamp255(_ v: Double) -> Double { min(255, max(0, v)) }

    /// RGB (0…255) to studio-range Y (16…235), Cb and Cr (16…240, 128 = neutral).
    @inline(__always)
    public static func rgbToYCbCr(_ r: Double, _ g: Double, _ b: Double) -> (y: Double, cb: Double, cr: Double) {
        let y = 16.0 + 0.256773 * r + 0.504097 * g + 0.097900 * b
        let cr = 128.0 + 0.439187 * r - 0.367766 * g - 0.071421 * b
        let cb = 128.0 - 0.148213 * r - 0.290974 * g + 0.439187 * b
        return (clamp255(y), clamp255(cb), clamp255(cr))
    }

    /// Studio-range Y/Cb/Cr back to RGB bytes.
    @inline(__always)
    public static func yCbCrToRGB(_ y: Double, _ cb: Double, _ cr: Double) -> (UInt8, UInt8, UInt8) {
        let yy = 1.164457 * (y - 16.0)
        let u = cb - 128.0
        let v = cr - 128.0
        return (clampByte(yy + 1.596128 * v),
                clampByte(yy - 0.813022 * v - 0.391786 * u),
                clampByte(yy + 2.017364 * u))
    }

    @inline(__always)
    public static func studioLuma(_ r: Double, _ g: Double, _ b: Double) -> Double {
        clamp255(16.0 + 0.256773 * r + 0.504097 * g + 0.097900 * b)
    }

    @inline(__always)
    public static func fullLuma(_ r: Double, _ g: Double, _ b: Double) -> Double {
        clamp255(0.299 * r + 0.587 * g + 0.114 * b)
    }

    @inline(__always)
    public static func studioLumaToGray(_ y: Double) -> UInt8 { clampByte(1.164457 * (y - 16.0)) }
}
