import AVFoundation
import Foundation

/// Reads any audio file macOS understands (WAV, AIFF, MP3, M4A, FLAC, CAF…).
enum AudioFileReader {
    static func readMono(_ url: URL) throws -> (samples: [Float], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw AudioError.message("The audio file is empty.")
        }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData else {
            throw AudioError.message("Unsupported audio sample format.")
        }
        let n = Int(buffer.frameLength)
        let channels = Int(format.channelCount)
        var mono = [Float](repeating: 0, count: n)
        if channels <= 1 {
            for i in 0..<n { mono[i] = data[0][i] }
        } else {
            let scale = 1 / Float(channels)
            for c in 0..<channels {
                let p = data[c]
                for i in 0..<n { mono[i] += p[i] * scale }
            }
        }
        return (mono, format.sampleRate)
    }
}

/// Streams mono samples into a 16-bit PCM WAV file.
final class WAVRecorder {
    private let handle: FileHandle
    private(set) var frames = 0
    let url: URL
    let sampleRate: Double

    init(url: URL, sampleRate: Double) throws {
        self.url = url
        self.sampleRate = sampleRate
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        handle.write(WAVRecorder.header(frames: 0, sampleRate: sampleRate))
    }

    func append(_ samples: [Float]) {
        var pcm = [Int16](repeating: 0, count: samples.count)
        for (i, s) in samples.enumerated() {
            pcm[i] = Int16(max(-32767, min(32767, (s * 32767).rounded())))
        }
        pcm.withUnsafeBytes { handle.write(Data($0)) }
        frames += samples.count
    }

    func close() {
        handle.seek(toFileOffset: 0)
        handle.write(WAVRecorder.header(frames: frames, sampleRate: sampleRate))
        try? handle.close()
    }

    private static func header(frames: Int, sampleRate: Double) -> Data {
        var d = Data()
        func put32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        let rate = UInt32(sampleRate.rounded())
        let bytes = UInt32(frames * 2)
        d.append(contentsOf: Array("RIFF".utf8)); put32(36 + bytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); put32(16)
        put16(1); put16(1); put32(rate); put32(rate * 2); put16(2); put16(16)
        d.append(contentsOf: Array("data".utf8)); put32(bytes)
        return d
    }
}
