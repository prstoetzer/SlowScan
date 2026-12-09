import Foundation

/// In-place iterative radix-2 complex FFT.
public final class FFT {
    public let size: Int
    private let log2n: Int
    private var cosTable: [Float]
    private var sinTable: [Float]
    private var bitRev: [Int]

    public init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        var l = 0
        while (1 << l) < size { l += 1 }
        log2n = l
        cosTable = (0..<(size / 2)).map { Float(cos(2 * Double.pi * Double($0) / Double(size))) }
        sinTable = (0..<(size / 2)).map { Float(-sin(2 * Double.pi * Double($0) / Double(size))) }
        bitRev = (0..<size).map { i in
            var r = 0
            var x = i
            for _ in 0..<l { r = (r << 1) | (x & 1); x >>= 1 }
            return r
        }
    }

    public func transform(re: inout [Float], im: inout [Float]) {
        let n = size
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                bitRev.withUnsafeBufferPointer { br in
                    for k in 0..<n {
                        let j = br[k]
                        if j > k {
                            let tr = r[k]; r[k] = r[j]; r[j] = tr
                            let ti = i[k]; i[k] = i[j]; i[j] = ti
                        }
                    }
                }
                cosTable.withUnsafeBufferPointer { ct in
                    sinTable.withUnsafeBufferPointer { st in
                        var len = 2
                        while len <= n {
                            let half = len / 2
                            let step = n / len
                            var start = 0
                            while start < n {
                                var t = 0
                                for k in start..<(start + half) {
                                    let wr = ct[t], wi = st[t]
                                    let xr = r[k + half], xi = i[k + half]
                                    let vr = xr * wr - xi * wi
                                    let vi = xr * wi + xi * wr
                                    r[k + half] = r[k] - vr
                                    i[k + half] = i[k] - vi
                                    r[k] += vr
                                    i[k] += vi
                                    t += step
                                }
                                start += len
                            }
                            len <<= 1
                        }
                    }
                }
            }
        }
    }
}

/// Produces power spectrum rows (dB) for a waterfall display.
public final class SpectrumAnalyzer {
    public let sampleRate: Double
    public let fftSize: Int
    public let hop: Int
    public let maxFrequency: Double
    public let binCount: Int
    private let fft: FFT
    private let window: [Float]
    private var ring: [Float]
    private var ringPos = 0
    private var filled = 0
    private var sinceRow = 0
    private var re: [Float]
    private var im: [Float]

    public init(sampleRate: Double, maxFrequency: Double = 3200, rowsPerSecond: Double = 16) {
        self.sampleRate = sampleRate
        var n = 1024
        while sampleRate / Double(n) > 6.5 && n < 32768 { n *= 2 }
        fftSize = n
        hop = max(1, Int(sampleRate / rowsPerSecond))
        self.maxFrequency = maxFrequency
        binCount = min(n / 2, Int(maxFrequency / (sampleRate / Double(n))) + 1)
        fft = FFT(size: n)
        window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n - 1))) }
        ring = [Float](repeating: 0, count: n)
        re = [Float](repeating: 0, count: n)
        im = [Float](repeating: 0, count: n)
    }

    public var binWidth: Double { sampleRate / Double(fftSize) }

    public func process(_ samples: UnsafeBufferPointer<Float>) -> [[Float]] {
        var rows: [[Float]] = []
        for s in samples {
            ring[ringPos] = s
            ringPos = (ringPos + 1) % fftSize
            if filled < fftSize { filled += 1 }
            sinceRow += 1
            if sinceRow >= hop && filled == fftSize {
                sinceRow = 0
                rows.append(computeRow())
            }
        }
        return rows
    }

    public func process(_ samples: [Float]) -> [[Float]] {
        samples.withUnsafeBufferPointer { process($0) }
    }

    private func computeRow() -> [Float] {
        for k in 0..<fftSize {
            re[k] = ring[(ringPos + k) % fftSize] * window[k]
            im[k] = 0
        }
        fft.transform(re: &re, im: &im)
        var out = [Float](repeating: 0, count: binCount)
        let norm = 4 / Float(fftSize * fftSize)
        for k in 0..<binCount {
            let p = (re[k] * re[k] + im[k] * im[k]) * norm
            out[k] = 10 * log10f(p + 1e-12)
        }
        return out
    }
}

/// Thread-safe single-producer/single-consumer sample FIFO for audio callbacks.
public final class SampleRingBuffer {
    private let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private var readIndex = 0
    private var writeIndex = 0
    private var stored = 0
    private let lock = NSLock()
    public private(set) var overruns = 0

    public init(capacity: Int) {
        self.capacity = capacity
        storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit { storage.deallocate() }

    public var available: Int {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    public func write(_ data: UnsafePointer<Float>, count: Int) {
        lock.lock(); defer { lock.unlock() }
        var n = count
        var src = data
        if n > capacity {
            src += n - capacity
            n = capacity
        }
        if stored + n > capacity {
            let drop = stored + n - capacity
            readIndex = (readIndex + drop) % capacity
            stored -= drop
            overruns += 1
        }
        let first = min(n, capacity - writeIndex)
        (storage + writeIndex).update(from: src, count: first)
        if n > first { storage.update(from: src + first, count: n - first) }
        writeIndex = (writeIndex + n) % capacity
        stored += n
    }

    public func read(maxCount: Int = Int.max) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let n = min(maxCount, stored)
        guard n > 0 else { return [] }
        var out = [Float](repeating: 0, count: n)
        out.withUnsafeMutableBufferPointer { dst in
            let first = min(n, capacity - readIndex)
            dst.baseAddress!.update(from: storage + readIndex, count: first)
            if n > first { (dst.baseAddress! + first).update(from: storage, count: n - first) }
        }
        readIndex = (readIndex + n) % capacity
        stored -= n
        return out
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        readIndex = 0
        writeIndex = 0
        stored = 0
    }
}
