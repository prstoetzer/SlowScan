import Foundation

public enum WAVError: Error, LocalizedError {
    case notRIFF, noFormat, noData, unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notRIFF: return "Not a RIFF/WAVE file."
        case .noFormat: return "WAV file has no format chunk."
        case .noData: return "WAV file has no data chunk."
        case .unsupported(let s): return "Unsupported WAV format: \(s)"
        }
    }
}

/// Minimal WAV reader/writer (PCM 8/16/24/32-bit and IEEE float).
public struct WAVFile {
    public var sampleRate: Double
    /// Samples per channel, normalised to -1…1.
    public var channels: [[Float]]

    public init(sampleRate: Double, channels: [[Float]]) {
        self.sampleRate = sampleRate
        self.channels = channels
    }

    public var frameCount: Int { channels.first?.count ?? 0 }

    /// Mono mix (or a single selected channel).
    public func mono(channel: Int? = nil) -> [Float] {
        guard !channels.isEmpty else { return [] }
        if let c = channel, c >= 0, c < channels.count { return channels[c] }
        if channels.count == 1 { return channels[0] }
        let n = frameCount
        var out = [Float](repeating: 0, count: n)
        let scale = 1 / Float(channels.count)
        for ch in channels { for i in 0..<n { out[i] += ch[i] * scale } }
        return out
    }

    public static func read(_ url: URL) throws -> WAVFile {
        try parse(Data(contentsOf: url))
    }

    public static func parse(_ data: Data) throws -> WAVFile {
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        func tag(_ o: Int) -> String { String(bytes: bytes[o..<(o + 4)], encoding: .ascii) ?? "" }
        guard bytes.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE" else { throw WAVError.notRIFF }
        var pos = 12
        var format = 0, channelCount = 0, rate = 0, bits = 0
        var dataRange: Range<Int>?
        while pos + 8 <= bytes.count {
            let id = tag(pos)
            let size = u32(pos + 4)
            let body = pos + 8
            let bodyEnd = min(bytes.count, body + size)
            if id == "fmt " {
                format = u16(body)
                channelCount = u16(body + 2)
                rate = u32(body + 4)
                bits = u16(body + 14)
                if format == 0xFFFE && size >= 26 { format = u16(body + 24) }
            } else if id == "data" {
                dataRange = body..<bodyEnd
            }
            pos = body + size + (size & 1)
        }
        guard channelCount > 0 else { throw WAVError.noFormat }
        guard let range = dataRange else { throw WAVError.noData }
        let bytesPerSample = bits / 8
        guard bytesPerSample > 0 else { throw WAVError.unsupported("\(bits) bits") }
        let frameBytes = bytesPerSample * channelCount
        let frames = range.count / frameBytes
        var out = [[Float]](repeating: [Float](repeating: 0, count: frames), count: channelCount)
        try bytes.withUnsafeBufferPointer { raw in
            for f in 0..<frames {
                for c in 0..<channelCount {
                    let o = range.lowerBound + f * frameBytes + c * bytesPerSample
                    let v: Float
                    switch (format, bits) {
                    case (1, 8): v = (Float(raw[o]) - 128) / 128
                    case (1, 16): v = Float(Int16(bitPattern: UInt16(raw[o]) | UInt16(raw[o + 1]) << 8)) / 32768
                    case (1, 24):
                        var x = Int32(raw[o]) | Int32(raw[o + 1]) << 8 | Int32(raw[o + 2]) << 16
                        if x & 0x800000 != 0 { x |= ~0xFFFFFF }
                        v = Float(x) / 8_388_608
                    case (1, 32):
                        let x = UInt32(raw[o]) | UInt32(raw[o + 1]) << 8 | UInt32(raw[o + 2]) << 16 | UInt32(raw[o + 3]) << 24
                        v = Float(Int32(bitPattern: x)) / 2_147_483_648
                    case (3, 32):
                        let x = UInt32(raw[o]) | UInt32(raw[o + 1]) << 8 | UInt32(raw[o + 2]) << 16 | UInt32(raw[o + 3]) << 24
                        v = Float(bitPattern: x)
                    case (3, 64):
                        var x: UInt64 = 0
                        for k in 0..<8 { x |= UInt64(raw[o + k]) << UInt64(8 * k) }
                        v = Float(Double(bitPattern: x))
                    default:
                        throw WAVError.unsupported("format \(format), \(bits) bits")
                    }
                    out[c][f] = v
                }
            }
        }
        return WAVFile(sampleRate: Double(rate), channels: out)
    }

    /// 16-bit PCM WAV data for mono samples.
    public static func encode16(_ samples: [Float], sampleRate: Double) -> Data {
        var d = Data()
        func put32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        let rate = UInt32(sampleRate.rounded())
        let dataBytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); put32(36 + dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); put32(16)
        put16(1); put16(1); put32(rate); put32(rate * 2); put16(2); put16(16)
        d.append(contentsOf: Array("data".utf8)); put32(dataBytes)
        var pcm = [Int16](repeating: 0, count: samples.count)
        for (i, s) in samples.enumerated() {
            pcm[i] = Int16(max(-32767, min(32767, (s * 32767).rounded())))
        }
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    public static func write16(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        try encode16(samples, sampleRate: sampleRate).write(to: url)
    }
}
