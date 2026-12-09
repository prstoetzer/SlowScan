import Foundation

/// Settings used to launch rigctld for a locally attached radio.
public struct RigctldLaunchConfiguration: Codable, Equatable, Sendable {
    public var executablePath: String = ""
    public var model: Int = 1
    public var serialPort: String = ""
    public var baudRate: Int = 19200
    /// CI-V address in hex (Icom), empty for the backend default.
    public var civAddress: String = ""
    public var pttType: HamlibPTTType = .rig
    /// Device used for DTR/RTS/CM108 PTT (empty = same as the CAT port).
    public var pttPort: String = ""
    public var dataBits: Int = 8
    public var stopBits: Int = 1
    /// "None", "XONXOFF" or "Hardware".
    public var handshake: String = "None"
    /// "Unset", "ON" or "OFF".
    public var dtrState: String = "Unset"
    public var rtsState: String = "Unset"
    public var listenAddress: String = "127.0.0.1"
    public var tcpPort: UInt16 = 4532
    /// Extra command-line arguments, shell-style quoting allowed.
    public var extraArguments: String = ""

    public init() {}

    /// The argument vector for rigctld.
    public func arguments() -> [String] {
        var a = ["-m", String(model)]
        let port = serialPort.trimmingCharacters(in: .whitespaces)
        if !port.isEmpty {
            a += ["-r", port]
            // A host:port "port" (NET rigctl, FLRig...) takes no serial settings.
            let isNetwork = port.contains(":") && !port.hasPrefix("/")
            if !isNetwork {
                a += ["-s", String(baudRate)]
                var conf = ["data_bits=\(dataBits)", "stop_bits=\(stopBits)", "serial_handshake=\(handshake)"]
                if dtrState != "Unset" { conf.append("dtr_state=\(dtrState)") }
                if rtsState != "Unset" { conf.append("rts_state=\(rtsState)") }
                a += ["-C", conf.joined(separator: ",")]
            }
        }
        let civ = civAddress.trimmingCharacters(in: .whitespaces)
        if !civ.isEmpty {
            let hex = civ.lowercased().hasPrefix("0x") ? civ : "0x" + civ
            a += ["-c", hex]
        }
        a += ["-P", pttType.rawValue]
        if pttType.usesPort {
            let p = pttPort.isEmpty ? serialPort : pttPort
            if !p.isEmpty { a += ["-p", p] }
        }
        a += ["-T", listenAddress, "-t", String(tcpPort)]
        a += RigctldProcess.splitArguments(extraArguments)
        return a
    }

    public var commandLine: String {
        ([executablePath.isEmpty ? "rigctld" : executablePath] + arguments())
            .map { $0.contains(" ") ? "\"\($0)\"" : $0 }
            .joined(separator: " ")
    }
}

/// Finds, launches and supervises a rigctld process.
public final class RigctldProcess {
    private var process: Process?
    private let outputLock = NSLock()
    private var outputLines: [String] = []

    /// Called (on a background thread) for each line rigctld prints.
    public var onOutput: ((String) -> Void)?
    /// Called (on a background thread) when rigctld exits.
    public var onExit: ((Int32) -> Void)?

    public init() {}

    deinit { stop() }

    public var isRunning: Bool { process?.isRunning ?? false }

    public var recentOutput: [String] {
        outputLock.lock(); defer { outputLock.unlock() }
        return outputLines
    }

    /// Typical install locations (GUI apps do not inherit the shell PATH).
    public static let searchDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"]

    /// Locate an executable (`rigctld` by default), preferring an explicit path.
    public static func locateExecutable(named name: String = "rigctld", preferred: String? = nil) -> String? {
        let fm = FileManager.default
        if let p = preferred?.trimmingCharacters(in: .whitespaces), !p.isEmpty, fm.isExecutableFile(atPath: p) {
            return p
        }
        var dirs = searchDirectories
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            dirs += path.split(separator: ":").map(String.init)
        }
        for d in dirs {
            let candidate = (d as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// Serial devices that could be a CAT or PTT port.
    public static func serialPorts() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        let picks = names.filter {
            $0.hasPrefix("cu.") || $0.hasPrefix("ttyUSB") || $0.hasPrefix("ttyACM") || $0.hasPrefix("hidraw")
        }
        return picks.sorted().map { "/dev/" + $0 }.filter { !$0.contains("Bluetooth-Incoming") }
    }

    /// Run `rigctld -l` and parse the model list.
    public static func listModels(executable: String) throws -> [RigModelInfo] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["-l"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parseModelList(String(decoding: data, as: UTF8.self))
    }

    /// Parse `rigctl -l` / `rigctld -l` output (Hamlib 3.x and 4.x layouts).
    public static func parseModelList(_ text: String) -> [RigModelInfo] {
        var result: [RigModelInfo] = []
        var mfgStart = 8, modelStart = 31, versionStart = 55
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.contains("Rig #") && line.contains("Mfg") {
                if let r = line.range(of: "Mfg") { mfgStart = line.distance(from: line.startIndex, to: r.lowerBound) }
                if let r = line.range(of: "Model") { modelStart = line.distance(from: line.startIndex, to: r.lowerBound) }
                if let r = line.range(of: "Version") { versionStart = line.distance(from: line.startIndex, to: r.lowerBound) }
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let first = trimmed.split(separator: " ").first, let id = Int(first) else { continue }
            let chars = Array(line)
            func slice(_ a: Int, _ b: Int) -> String {
                guard a < chars.count else { return "" }
                return String(chars[a..<min(b, chars.count)]).trimmingCharacters(in: .whitespaces)
            }
            // Prefer splitting on runs of two or more spaces; fall back to fixed columns.
            let fields = trimmed.components(separatedBy: "  ").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            var mfg: String
            var model: String
            var version = ""
            var status = ""
            if fields.count >= 4 {
                mfg = fields[1]
                model = fields[2]
                version = fields[3]
                if fields.count >= 5 {
                    // 4.x prints "Status  Macro" in either order; the macro starts with RIG_MODEL_.
                    status = fields[4...].first(where: { !$0.hasPrefix("RIG_MODEL") }) ?? ""
                }
            } else {
                mfg = slice(mfgStart, modelStart)
                model = slice(modelStart, versionStart)
            }
            if mfg.isEmpty { mfg = slice(mfgStart, modelStart) }
            if model.isEmpty { model = slice(modelStart, versionStart) }
            result.append(RigModelInfo(id: id, manufacturer: mfg, model: model, version: version, status: status))
        }
        return result
    }

    /// Split a command-line string, honouring single and double quotes.
    public static func splitArguments(_ s: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        var inToken = false
        for c in s {
            if let q = quote {
                if c == q { quote = nil } else { current.append(c) }
            } else if c == "\"" || c == "'" {
                quote = c
                inToken = true
            } else if c == " " || c == "\t" {
                if inToken { args.append(current); current = ""; inToken = false }
            } else {
                current.append(c)
                inToken = true
            }
        }
        if inToken { args.append(current) }
        return args
    }

    /// Launch rigctld. Throws if the executable cannot be started.
    public func start(_ config: RigctldLaunchConfiguration) throws {
        stop()
        guard let exe = RigctldProcess.locateExecutable(preferred: config.executablePath) else {
            throw RigctlError.connectFailed("rigctld not found. Install Hamlib (brew install hamlib) or set its path.")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = config.arguments()
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let self else { return }
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(separator: "\n") {
                let l = String(line)
                self.outputLock.lock()
                self.outputLines.append(l)
                if self.outputLines.count > 200 { self.outputLines.removeFirst(self.outputLines.count - 200) }
                self.outputLock.unlock()
                self.onOutput?(l)
            }
        }
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            // Only report unexpected exits; stop() clears `process` first.
            guard let self, self.process === proc else { return }
            self.onExit?(proc.terminationStatus)
        }
        outputLock.lock()
        outputLines = ["$ " + ([exe] + p.arguments!).joined(separator: " ")]
        outputLock.unlock()
        try p.run()
        process = p
    }

    /// Wait until rigctld accepts TCP connections (or exits).
    public func waitUntilListening(host: String, port: UInt16, timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let p = process, !p.isRunning { return false }
            if RigctldClient.isListening(host: host, port: port) {
                // Give rigctld a moment to finish opening the radio.
                Thread.sleep(forTimeInterval: 0.3)
                return process?.isRunning ?? false
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    public func stop() {
        guard let p = process else { return }
        process = nil
        if p.isRunning {
            p.terminate()
            let deadline = Date().addingTimeInterval(2)
            while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }
}
