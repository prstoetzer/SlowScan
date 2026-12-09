import Foundation
#if canImport(Glibc)
import Glibc
private let sockStream = Int32(SOCK_STREAM.rawValue)
private let sendFlags = Int32(MSG_NOSIGNAL)
#elseif canImport(Darwin)
import Darwin
private let sockStream = SOCK_STREAM
private let sendFlags: Int32 = 0
#endif

@inline(__always) private func closeSocket(_ fd: Int32) {
    #if canImport(Glibc)
    _ = Glibc.close(fd)
    #else
    _ = Darwin.close(fd)
    #endif
}

/// Client for Hamlib's `rigctld` network protocol.
///
/// Uses the extended response protocol (`+` prefix): every reply ends with
/// `RPRT n`, which makes parsing unambiguous across Hamlib versions. When
/// rigctld runs with `--vfo`, the client detects it with `\chk_vfo` and adds
/// the `currVFO` argument. Calls are synchronous and serialised internally;
/// call them from a background queue.
public final class RigctldClient {
    private var fd: Int32 = -1
    private var buffer = [UInt8]()
    private let lock = NSLock()
    public private(set) var vfoMode = false
    public private(set) var host = ""
    public private(set) var port: UInt16 = 4532
    public var commandTimeout: TimeInterval = 3

    public init() {}

    deinit { disconnect() }

    public var isConnected: Bool {
        lock.lock(); defer { lock.unlock() }
        return fd >= 0
    }

    // MARK: Connection

    /// Connect and detect `--vfo` mode. A freshly started rigctld sometimes
    /// resets the first connection, so a reset during the handshake is retried.
    public func connect(host: String, port: UInt16, timeout: TimeInterval = 3) throws {
        lock.lock()
        defer { lock.unlock() }
        var attempt = 0
        while true {
            attempt += 1
            try openSocketLocked(host: host, port: port, timeout: timeout)
            do {
                vfoMode = try probeVFOModeLocked()
                return
            } catch RigctlError.closed where attempt < 4 {
                Thread.sleep(forTimeInterval: 0.25)
            } catch RigctlError.timeout {
                // Very old rigctld without \chk_vfo: assume normal mode.
                vfoMode = false
                buffer.removeAll()
                return
            } catch {
                closeLocked()
                throw error
            }
        }
    }

    /// True if something accepts TCP connections on host:port (no protocol exchange).
    public static func isListening(host: String, port: UInt16, timeout: TimeInterval = 0.5) -> Bool {
        let c = RigctldClient()
        c.lock.lock()
        defer { c.lock.unlock() }
        guard (try? c.openSocketLocked(host: host, port: port, timeout: timeout)) != nil else { return false }
        c.closeLocked()
        return true
    }

    private func openSocketLocked(host: String, port: UInt16, timeout: TimeInterval) throws {
        closeLocked()
        self.host = host
        self.port = port

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = sockStream
        var result: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, String(port), &hints, &result)
        guard rc == 0, let first = result else {
            throw RigctlError.connectFailed(String(cString: gai_strerror(rc)))
        }
        defer { freeaddrinfo(result) }

        var lastError = "no usable address"
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            let s = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            if s < 0 { lastError = String(cString: strerror(errno)); ai = a.pointee.ai_next; continue }
            let flags = fcntl(s, F_GETFL)
            _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
            var ok = false
            if Glue.connect(s, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 {
                ok = true
            } else if errno == EINPROGRESS {
                var p = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
                let n = poll(&p, 1, Int32(timeout * 1000))
                if n == 1 {
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len)
                    if err == 0 { ok = true } else { lastError = String(cString: strerror(err)) }
                } else {
                    lastError = "timed out"
                }
            } else {
                lastError = String(cString: strerror(errno))
            }
            if ok {
                _ = fcntl(s, F_SETFL, flags & ~O_NONBLOCK)
                var one: Int32 = 1
                setsockopt(s, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
                #if canImport(Darwin)
                setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                #endif
                fd = s
                buffer.removeAll()
                break
            }
            closeSocket(s)
            ai = a.pointee.ai_next
        }
        guard fd >= 0 else { throw RigctlError.connectFailed(lastError) }
        setReceiveTimeout(commandTimeout)
    }

    public func disconnect() {
        lock.lock(); defer { lock.unlock() }
        closeLocked()
    }

    private func closeLocked() {
        if fd >= 0 {
            closeSocket(fd)
            fd = -1
        }
        buffer.removeAll()
    }

    private func setReceiveTimeout(_ t: TimeInterval) {
        var tv = timeval(tv_sec: Int(t), tv_usec: suseconds_t(Int((t - floor(t)) * 1_000_000)))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    // MARK: Low level I/O

    private func sendLocked(_ text: String) throws {
        guard fd >= 0 else { throw RigctlError.notConnected }
        let bytes = Array(text.utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBufferPointer { p in
                send(fd, p.baseAddress! + sent, bytes.count - sent, sendFlags)
            }
            if n <= 0 {
                closeLocked()
                throw RigctlError.closed
            }
            sent += n
        }
    }

    private func readLineLocked() throws -> String {
        let deadline = Date().addingTimeInterval(commandTimeout)
        while true {
            if let nl = buffer.firstIndex(of: 10) {
                let line = Array(buffer[..<nl])
                buffer.removeSubrange(...nl)
                return String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard fd >= 0 else { throw RigctlError.notConnected }
            var chunk = [UInt8](repeating: 0, count: 1024)
            let n = chunk.withUnsafeMutableBufferPointer { recv(fd, $0.baseAddress!, 1024, 0) }
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
            } else if n == 0 {
                closeLocked()
                throw RigctlError.closed
            } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                if Date() > deadline { throw RigctlError.timeout }
            } else {
                closeLocked()
                throw RigctlError.closed
            }
        }
    }

    /// Send a command using the extended protocol and return its key/value lines.
    @discardableResult
    public func execute(_ command: String) throws -> [(key: String, value: String)] {
        lock.lock(); defer { lock.unlock() }
        return try executeLocked(command)
    }

    private func executeLocked(_ command: String) throws -> [(key: String, value: String)] {
        guard fd >= 0 else { throw RigctlError.notConnected }
        buffer.removeAll()
        try sendLocked("+" + command + "\n")
        var pairs: [(key: String, value: String)] = []
        for _ in 0..<64 {
            let line = try readLineLocked()
            if line.hasPrefix("RPRT") {
                let code = Int(line.dropFirst(4).trimmingCharacters(in: .whitespaces)) ?? -8
                if code != 0 { throw RigctlError.rigError(code) }
                return pairs
            }
            if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                pairs.append((key, value))
            } else if !line.isEmpty {
                pairs.append(("", line))
            }
        }
        throw RigctlError.protocolError("no RPRT terminator")
    }

    private func probeVFOModeLocked() throws -> Bool {
        buffer.removeAll()
        try sendLocked("\\chk_vfo\n")
        let line = try readLineLocked()
        // Formats seen: "0", "1", "CHKVFO 1", "ChkVFO: 1", or "RPRT -n" on old versions.
        if line.hasPrefix("RPRT") { return false }
        let digits = line.split(whereSeparator: { !$0.isNumber })
        return digits.last.map { $0 == "1" } ?? false
    }

    private func vfoArg() -> String { vfoMode ? " currVFO" : "" }

    private func value(_ pairs: [(key: String, value: String)], preferring keys: [String]) -> String? {
        for k in keys { if let v = pairs.first(where: { $0.key.caseInsensitiveCompare(k) == .orderedSame })?.value { return v } }
        return pairs.last(where: { !$0.key.lowercased().hasPrefix("get_") && !$0.key.lowercased().hasPrefix("set_") })?.value
    }

    // MARK: Rig commands

    public func getFrequency() throws -> Double {
        let r = try execute("f" + vfoArg())
        guard let v = value(r, preferring: ["Frequency"]), let f = Double(v) else {
            throw RigctlError.protocolError("frequency")
        }
        return f
    }

    public func setFrequency(_ hz: Double) throws {
        try execute("F" + vfoArg() + " " + String(format: "%.0f", hz))
    }

    public func getMode() throws -> (mode: String, passband: Int) {
        let r = try execute("m" + vfoArg())
        let mode = r.first(where: { $0.key == "Mode" })?.value ?? r.first(where: { $0.key == "" })?.value ?? "?"
        let pb = Int(r.first(where: { $0.key == "Passband" })?.value ?? "") ?? 0
        return (mode, pb)
    }

    /// Set mode; passband -1 keeps the current filter, 0 selects the rig's default.
    public func setMode(_ mode: String, passband: Int = -1) throws {
        try execute("M" + vfoArg() + " \(mode) \(passband)")
    }

    public func setPTT(_ on: Bool, command: PTTCommand = .tx) throws {
        try execute("T" + vfoArg() + " " + (on ? String(command.rawValue) : "0"))
    }

    public func getPTT() throws -> Bool {
        let r = try execute("t" + vfoArg())
        guard let v = value(r, preferring: ["PTT"]), let n = Int(v) else { throw RigctlError.protocolError("ptt") }
        return n != 0
    }

    /// S-meter level in dB relative to S9, or nil if the rig does not report it.
    public func getStrength() -> Int? {
        guard let r = try? execute("l" + vfoArg() + " STRENGTH"),
              let v = value(r, preferring: ["Level Value", "Level"]) else { return nil }
        return Int(Double(v) ?? .nan)
    }

    /// Poll frequency, mode, PTT and S-meter. Missing capabilities are left nil.
    public func status(includeStrength: Bool = true) throws -> RigStatus {
        var s = RigStatus()
        s.frequency = try getFrequency()
        if let m = try? getMode() {
            s.mode = m.mode
            s.passband = m.passband
        }
        s.ptt = try? getPTT()
        if includeStrength { s.strength = getStrength() }
        return s
    }
}

/// Wrappers that avoid name clashes with Foundation symbols.
private enum Glue {
    static func connect(_ s: Int32, _ addr: UnsafeMutablePointer<sockaddr>!, _ len: socklen_t) -> Int32 {
        #if canImport(Glibc)
        return Glibc.connect(s, addr, len)
        #else
        return Darwin.connect(s, addr, len)
        #endif
    }
}
