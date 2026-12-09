import Foundation
import SSTVCore

// sstvcli: command-line companion to SlowScan.
//
//   sstvcli modes
//   sstvcli encode --mode M1 [--input image.ppm | --pattern bars] --output out.wav
//                  [--rate 48000] [--no-preamble] [--fskid CALL] [--cwid TEXT] [--ppm 0]
//   sstvcli decode --input in.wav [--outdir .] [--ppm 0] [--no-slant] [--no-afc] [--mode M1]
//   sstvcli selftest [--rate 48000] [--snr 30] [--offset 0] [--skew 0] [--mode M1]

struct CLIError: Error, CustomStringConvertible {
    let description: String
}

func argValue(_ args: [String], _ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func hasFlag(_ args: [String], _ name: String) -> Bool { args.contains(name) }

func loadImage(_ path: String) throws -> RGBImage {
    let url = URL(fileURLWithPath: path)
    let data = try Data(contentsOf: url)
    if let img = ImageFiles.readPNM(data) { return img }
    throw CLIError(description: "Unsupported image file (use binary PPM/PGM): \(path)")
}

/// Deterministic Gaussian noise generator (Box-Muller over a xorshift PRNG).
struct NoiseSource {
    var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func uniform() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func gaussian() -> Double {
        let u1 = max(1e-12, uniform())
        let u2 = uniform()
        return sqrt(-2 * log(u1)) * cos(2 * Double.pi * u2)
    }
}

/// Impair audio: frequency shift (single-sideband style), noise, and sample-clock skew.
func impair(_ samples: [Float], rate: Double, snrDB: Double?, offsetHz: Double, skewPPM: Double, seed: UInt64 = 1) -> [Float] {
    var x = samples
    if offsetHz != 0 {
        // Frequency shift via an analytic signal approximation (Hilbert FIR).
        let n = 255
        var h = [Double](repeating: 0, count: n)
        let m = n / 2
        for i in 0..<n {
            let k = i - m
            if k % 2 != 0 {
                let w = 0.42 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1)) + 0.08 * cos(4 * Double.pi * Double(i) / Double(n - 1))
                h[i] = 2 / (Double.pi * Double(k)) * w
            }
        }
        var out = [Float](repeating: 0, count: x.count)
        for i in 0..<x.count {
            var q = 0.0
            for j in 0..<n {
                let idx = i + m - j
                if idx >= 0 && idx < x.count { q += h[j] * Double(x[idx]) }
            }
            let ph = 2 * Double.pi * offsetHz * Double(i) / rate
            out[i] = Float(Double(x[i]) * cos(ph) - q * sin(ph))
        }
        x = out
    }
    if skewPPM != 0 {
        // Resample so that the audio plays back slightly faster/slower.
        let ratio = 1 + skewPPM * 1e-6
        let n = Int(Double(x.count) / ratio)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) * ratio
            let k = Int(t)
            let f = Float(t - Double(k))
            let a = x[min(k, x.count - 1)]
            let b = x[min(k + 1, x.count - 1)]
            out[i] = a + (b - a) * f
        }
        x = out
    }
    if let snr = snrDB {
        // SNR measured in a 3 kHz bandwidth.
        var power = 0.0
        for s in x { power += Double(s) * Double(s) }
        power /= Double(max(1, x.count))
        let noiseInBand = power / pow(10, snr / 10)
        let sigma = sqrt(noiseInBand * (rate / 2) / 3000)
        var g = NoiseSource(seed: seed)
        for i in 0..<x.count { x[i] += Float(sigma * g.gaussian()) }
    }
    return x
}

func decodeAll(_ samples: [Float], rate: Double, config: ReceiverConfiguration, forcedMode: SSTVModeID?) -> (pictures: [ReceivedPicture], ids: [String], log: [String]) {
    let rx = SSTVReceiver(sampleRate: rate, configuration: config)
    var pictures: [ReceivedPicture] = []
    var ids: [String] = []
    var log: [String] = []
    func handle(_ events: [ReceiverEvent]) {
        for e in events {
            switch e {
            case .headerDetected(let m, let d, let off):
                log.append(String(format: "header: %@ → %@ (offset %+.1f Hz)", d, m.name, off))
            case .imageStarted(let i):
                log.append("start: \(i.mode.name) [\(i.trigger)]")
            case .imageProgress:
                break
            case .imageFinished(let p):
                pictures.append(p)
                log.append(String(format: "done: %@ %@ lines %d/%d slant %@ offset %+.1f Hz lock %.0f%%",
                                  p.info.mode.name, p.completion.rawValue, p.info.linesDecoded, p.info.mode.lineCount,
                                  p.info.slantPPM.map { String(format: "%+.0f ppm", $0) } ?? "n/a",
                                  p.info.frequencyOffset, p.info.syncLockRatio * 100))
            case .fskID(let s):
                ids.append(s)
                log.append("FSK ID: \(s)")
            }
        }
    }
    let chunk = 4096
    var i = 0
    var started = forcedMode == nil
    while i < samples.count {
        let end = min(samples.count, i + chunk)
        handle(samples[i..<end].withUnsafeBufferPointer { rx.process($0) })
        if !started, let m = forcedMode {
            handle(rx.start(mode: m))
            started = true
        }
        i = end
    }
    handle(rx.flush())
    return (pictures, ids, log)
}

/// What a perfect receiver would show: grayscale for monochrome modes.
func referenceImage(_ img: RGBImage, for mode: SSTVMode) -> RGBImage {
    guard !mode.isColor else { return img }
    var out = img
    for i in 0..<(img.width * img.height) {
        let r = Double(img.pixels[i * 3]), g = Double(img.pixels[i * 3 + 1]), b = Double(img.pixels[i * 3 + 2])
        let v = mode.colorEncoding == .grayStudio
            ? ColorMath.studioLumaToGray(ColorMath.studioLuma(r, g, b))
            : ColorMath.clampByte(ColorMath.fullLuma(r, g, b))
        out.pixels[i * 3] = v; out.pixels[i * 3 + 1] = v; out.pixels[i * 3 + 2] = v
    }
    return out
}

func run() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first else {
        print("usage: sstvcli modes | encode | decode | selftest  (see source header for options)")
        return
    }
    args.removeFirst()
    switch command {
    case "modes":
        print("Mode                 Short     VIS              Size      Time   Color")
        for m in SSTVMode.all {
            let name = m.name.padding(toLength: 20, withPad: " ", startingAt: 0)
            let short = m.shortName.padding(toLength: 9, withPad: " ", startingAt: 0)
            let vis = m.visDisplay.padding(toLength: 16, withPad: " ", startingAt: 0)
            let size = m.resolutionString.padding(toLength: 9, withPad: " ", startingAt: 0)
            let dur = m.durationString.padding(toLength: 6, withPad: " ", startingAt: 0)
            print("\(name) \(short) \(vis) \(size) \(dur) \(m.isColor ? "color" : "mono")")
        }

    case "encode":
        guard let modeName = argValue(args, "--mode"), let mode = SSTVMode.find(modeName) else {
            throw CLIError(description: "--mode required (see `sstvcli modes`)")
        }
        guard let output = argValue(args, "--output") else { throw CLIError(description: "--output required") }
        var image: RGBImage
        if let input = argValue(args, "--input") {
            image = try loadImage(input).aspectFilled(width: mode.width, height: mode.height)
        } else {
            let p = RGBImage.Pattern(rawValue: argValue(args, "--pattern") ?? "testCard") ?? .testCard
            image = RGBImage.testPattern(p, width: mode.width, height: mode.height)
        }
        var opts = TransmitOptions()
        opts.sampleRate = Double(argValue(args, "--rate") ?? "48000") ?? 48000
        opts.preamble = !hasFlag(args, "--no-preamble")
        opts.fskID = argValue(args, "--fskid")
        opts.cwID = argValue(args, "--cwid")
        opts.clockCorrectionPPM = Double(argValue(args, "--ppm") ?? "0") ?? 0
        let tx = SSTVEncoder.encode(image, mode: mode, options: opts)
        try WAVFile.write16(tx.samples, sampleRate: tx.sampleRate, to: URL(fileURLWithPath: output))
        print(String(format: "%@: %.1f s of audio written to %@", mode.name, tx.duration, output))

    case "decode":
        guard let input = argValue(args, "--input") else { throw CLIError(description: "--input required") }
        let wav = try WAVFile.read(URL(fileURLWithPath: input))
        var cfg = ReceiverConfiguration()
        cfg.clockCorrectionPPM = Double(argValue(args, "--ppm") ?? "0") ?? 0
        cfg.autoSlant = !hasFlag(args, "--no-slant")
        cfg.afc = !hasFlag(args, "--no-afc")
        let forced = argValue(args, "--mode").flatMap { SSTVMode.find($0)?.id }
        let outdir = argValue(args, "--outdir") ?? "."
        let result = decodeAll(wav.mono(), rate: wav.sampleRate, config: cfg, forcedMode: forced)
        for l in result.log { print(l) }
        for (n, p) in result.pictures.enumerated() {
            let path = "\(outdir)/sstv_\(n + 1)_\(p.info.mode.shortName).png"
            try ImageFiles.writePNG(p.image, to: URL(fileURLWithPath: path))
            print("wrote \(path)")
        }
        if result.pictures.isEmpty { print("no pictures decoded") }

    case "selftest":
        let rate = Double(argValue(args, "--rate") ?? "48000") ?? 48000
        let snr = argValue(args, "--snr").flatMap { Double($0) }
        let offset = Double(argValue(args, "--offset") ?? "0") ?? 0
        let skew = Double(argValue(args, "--skew") ?? "0") ?? 0
        let only = argValue(args, "--mode").flatMap { SSTVMode.find($0) }
        let pattern = RGBImage.Pattern(rawValue: argValue(args, "--pattern") ?? "testCard") ?? .testCard
        let save = argValue(args, "--save")
        var failures = 0
        for mode in SSTVMode.all where only == nil || only == mode {
            let img = RGBImage.testPattern(pattern, width: mode.width, height: mode.height)
            var opts = TransmitOptions()
            opts.sampleRate = rate
            opts.fskID = "N0CALL"
            var audio = [Float](repeating: 0, count: Int(rate * 0.5))
            audio += SSTVEncoder.encode(img, mode: mode, options: opts).samples
            audio += [Float](repeating: 0, count: Int(rate * 0.5))
            audio = impair(audio, rate: rate, snrDB: snr, offsetHz: offset, skewPPM: skew)
            if let cut = argValue(args, "--cut").flatMap({ Double($0) }) {
                audio.removeFirst(min(audio.count, Int(cut * rate)))
                var cfg = ReceiverConfiguration()
                if hasFlag(args, "--nosync") { cfg.syncAutoStart = false }
                let r = decodeAll(audio, rate: rate, config: cfg, forcedMode: argValue(args, "--force").flatMap { SSTVMode.find($0)?.id })
                print("\(mode.name): " + r.log.joined(separator: " | "))
                if let dir = save, let p = r.pictures.first {
                    try ImageFiles.writePNG(p.image, to: URL(fileURLWithPath: "\(dir)/cut_\(mode.shortName).png"))
                }
                continue
            }
            let t0 = Date()
            var cfg = ReceiverConfiguration()
            if let bw = argValue(args, "--bw").flatMap({ Double($0) }) { cfg.demodulatorBandwidth = bw }
            if hasFlag(args, "--nolimit") { cfg.clickLimit = nil }
            if let l = argValue(args, "--limit") {
                let p = l.split(separator: ":").compactMap { Float($0) }
                if p.count == 2 { cfg.clickLimit = p[0]...p[1] }
            }
            let result = decodeAll(audio, rate: rate, config: cfg, forcedMode: nil)
            let dt = Date().timeIntervalSince(t0)
            if let p = result.pictures.first(where: { $0.info.mode == mode }) {
                let psnr = p.image.psnr(against: referenceImage(img, for: mode))
                let ok = psnr > 20 && p.completion == .complete
                if !ok { failures += 1 }
                print(String(format: "%@ %-16@ PSNR %5.1f dB  %@  lines %3d/%3d  slant %@  off %+6.1f  id %@  %.1fx RT",
                             ok ? "PASS" : "FAIL", mode.name as NSString, psnr, p.completion.rawValue,
                             p.info.linesDecoded, mode.lineCount,
                             p.info.slantPPM.map { String(format: "%+5.0f", $0) } ?? "  n/a",
                             p.info.frequencyOffset, result.ids.first ?? "-", Double(audio.count) / rate / dt))
                if let dir = save {
                    try ImageFiles.writePNG(p.image, to: URL(fileURLWithPath: "\(dir)/\(mode.shortName).png"))
                }
            } else {
                failures += 1
                print("FAIL \(mode.name): not decoded. " + result.log.joined(separator: " | "))
            }
        }
        print(failures == 0 ? "All modes passed." : "\(failures) failure(s).")
        if failures > 0 { exit(1) }

    default:
        throw CLIError(description: "unknown command \(command)")
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
