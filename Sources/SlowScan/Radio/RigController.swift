import Foundation
import HamlibControl
import Observation

/// Hamlib radio control: launches or connects to rigctld, polls the radio and
/// switches PTT. All network I/O runs on a private serial queue; observable
/// state is updated on the main queue.
@Observable
final class RigController {
    enum State: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)

        var label: String {
            switch self {
            case .disconnected: return "Radio not connected"
            case .connecting: return "Connecting…"
            case .connected: return "Connected"
            case .failed(let m): return m
            }
        }
    }

    private(set) var state: State = .disconnected
    private(set) var status = RigStatus()
    private(set) var models: [RigModelInfo] = []
    private(set) var modelsLoading = false
    private(set) var rigctldPath: String?
    private(set) var log: [String] = []
    private(set) var pttActive = false
    private(set) var vfoMode = false

    private let client = RigctldClient()
    private let process = RigctldProcess()
    private let queue = DispatchQueue(label: "SlowScan.rig", qos: .userInitiated)
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var pollInFlight = false
    @ObservationIgnored private var kind: RigConnectionKind = .off
    @ObservationIgnored private var consecutiveFailures = 0

    init() {
        process.onOutput = { [weak self] line in
            DispatchQueue.main.async { self?.appendLog(line) }
        }
        process.onExit = { [weak self] code in
            DispatchQueue.main.async { self?.rigctldExited(code) }
        }
        locateRigctld()
    }

    var isConnected: Bool { state == .connected }

    func locateRigctld() {
        rigctldPath = RigctldProcess.locateExecutable(preferred: UserDefaults.standard.string(forKey: Keys.rigctldPath))
    }

    func appendLog(_ line: String) {
        log.append(line)
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    // MARK: Connection

    func connect() {
        let s = AppSettings()
        stopPolling()
        kind = s.rigConnection
        guard kind != .off else {
            state = .disconnected
            return
        }
        state = .connecting
        let launch = s.launchConfiguration
        let host = s.rigHost
        let port = s.rigPort
        let mode = kind
        let readMeter = s.readMeter
        if mode == .launch { appendLog("Starting: \(launch.commandLine)") }
        queue.async { [weak self] in
            guard let self else { return }
            self.client.disconnect()
            do {
                if mode == .launch {
                    self.process.stop()
                    try self.process.start(launch)
                    guard self.process.waitUntilListening(host: "127.0.0.1", port: launch.tcpPort, timeout: 10) else {
                        let tail = self.process.recentOutput.suffix(4).joined(separator: " | ")
                        self.process.stop()
                        throw RigctlError.connectFailed("rigctld did not start listening. \(tail)")
                    }
                    try self.client.connect(host: "127.0.0.1", port: launch.tcpPort)
                } else {
                    try self.client.connect(host: host, port: port)
                }
                let first = try? self.client.status(includeStrength: readMeter)
                let vfo = self.client.vfoMode
                DispatchQueue.main.async {
                    self.state = .connected
                    self.vfoMode = vfo
                    self.consecutiveFailures = 0
                    if let first { self.status = first }
                    self.appendLog("Connected to rigctld" + (vfo ? " (VFO mode)" : ""))
                    self.startPolling()
                }
            } catch {
                DispatchQueue.main.async {
                    self.state = .failed(error.localizedDescription)
                    self.appendLog("Connection failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func disconnect() {
        stopPolling()
        let wasKeyed = pttActive
        queue.async { [weak self] in
            guard let self else { return }
            if wasKeyed { try? self.client.setPTT(false) }
            self.client.disconnect()
            self.process.stop()
        }
        pttActive = false
        state = .disconnected
        status = RigStatus()
    }

    /// Synchronous unkey and shutdown for application termination.
    func shutdown() {
        stopPolling()
        queue.sync {
            if client.isConnected { try? client.setPTT(false) }
            client.disconnect()
            process.stop()
        }
    }

    private func rigctldExited(_ code: Int32) {
        appendLog("rigctld exited with status \(code)")
        if kind == .launch && (state == .connected || state == .connecting) {
            stopPolling()
            state = .failed("rigctld exited (status \(code)). See the Radio settings log.")
        }
    }

    // MARK: Polling

    private func startPolling() {
        stopPolling()
        let interval = AppSettings().pollInterval
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func poll() {
        guard isConnected, !pollInFlight else { return }
        pollInFlight = true
        let meter = AppSettings().readMeter
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result { try self.client.status(includeStrength: meter) }
            DispatchQueue.main.async {
                self.pollInFlight = false
                switch result {
                case .success(let s):
                    self.status = s
                    self.consecutiveFailures = 0
                case .failure(let e):
                    self.consecutiveFailures += 1
                    if let re = e as? RigctlError, re == .closed || re == .notConnected {
                        self.stopPolling()
                        self.state = .failed("Lost connection to rigctld.")
                    } else if self.consecutiveFailures == 3 {
                        self.appendLog("Polling error: \(e.localizedDescription)")
                    }
                }
            }
        }
    }

    // MARK: Commands

    func setFrequency(_ hz: Double, mode: String? = nil) {
        guard isConnected else { return }
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try self.client.setFrequency(hz)
                if let mode { try self.client.setMode(mode, passband: -1) }
            } catch {
                DispatchQueue.main.async { self.appendLog("Set frequency failed: \(error.localizedDescription)") }
            }
            DispatchQueue.main.async { self.poll() }
        }
    }

    func setMode(_ mode: String) {
        guard isConnected else { return }
        queue.async { [weak self] in
            guard let self else { return }
            do { try self.client.setMode(mode, passband: -1) } catch {
                DispatchQueue.main.async { self.appendLog("Set mode failed: \(error.localizedDescription)") }
            }
            DispatchQueue.main.async { self.poll() }
        }
    }

    /// Key or unkey the transmitter. Without a radio connection this is a no-op
    /// (VOX operation) and the completion is called immediately with nil.
    func setPTT(_ on: Bool, completion: ((Error?) -> Void)? = nil) {
        guard isConnected else {
            pttActive = false
            completion?(nil)
            return
        }
        let command = AppSettings().pttCommand
        queue.async { [weak self] in
            guard let self else { return }
            var failure: Error?
            do {
                try self.client.setPTT(on, command: command)
            } catch {
                failure = error
                if !on {
                    // Never leave a transmitter keyed: retry once.
                    Thread.sleep(forTimeInterval: 0.1)
                    if (try? self.client.setPTT(false, command: command)) != nil { failure = nil }
                }
            }
            let outcome = failure
            DispatchQueue.main.async {
                self.pttActive = on && outcome == nil
                if let outcome { self.appendLog("PTT \(on ? "on" : "off") failed: \(outcome.localizedDescription)") }
                completion?(outcome)
            }
        }
    }

    // MARK: Models

    func loadModels(force: Bool = false) {
        guard force || models.isEmpty, !modelsLoading else { return }
        locateRigctld()
        guard let path = rigctldPath else { return }
        modelsLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let list = (try? RigctldProcess.listModels(executable: path)) ?? []
            let sorted = list.sorted {
                ($0.manufacturer.lowercased(), $0.model.lowercased()) < ($1.manufacturer.lowercased(), $1.model.lowercased())
            }
            DispatchQueue.main.async {
                self.models = sorted
                self.modelsLoading = false
            }
        }
    }

    func modelName(_ id: Int) -> String {
        models.first(where: { $0.id == id })?.displayName ?? "Model \(id)"
    }

    var recentProcessOutput: [String] { process.recentOutput }
}
