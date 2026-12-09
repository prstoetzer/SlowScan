import Foundation

/// Hamlib `ptt_t` values used with the `T` (set_ptt) command.
public enum PTTCommand: Int, CaseIterable, Codable, Sendable, Identifiable {
    case tx = 1
    case txMic = 2
    case txData = 3

    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .tx: return "TX (T 1)"
        case .txMic: return "TX mic (T 2)"
        case .txData: return "TX data / rear audio (T 3)"
        }
    }
}

/// rigctld `--ptt-type` values.
public enum HamlibPTTType: String, CaseIterable, Codable, Sendable, Identifiable {
    case rig = "RIG"
    case rigMicData = "RIGMICDATA"
    case dtr = "DTR"
    case rts = "RTS"
    case cm108 = "CM108"
    case parallel = "PARALLEL"
    case none = "NONE"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .rig: return "CAT (rig command)"
        case .rigMicData: return "CAT, mic/data aware"
        case .dtr: return "Serial DTR"
        case .rts: return "Serial RTS"
        case .cm108: return "CM108 GPIO (USB sound)"
        case .parallel: return "Parallel port"
        case .none: return "None (VOX)"
        }
    }
    /// Whether this PTT method uses a separate device path.
    public var usesPort: Bool { self == .dtr || self == .rts || self == .cm108 || self == .parallel }
}

/// One entry of `rigctld -l`.
public struct RigModelInfo: Identifiable, Hashable, Codable, Sendable {
    public let id: Int
    public let manufacturer: String
    public let model: String
    public let version: String
    public let status: String

    public init(id: Int, manufacturer: String, model: String, version: String = "", status: String = "") {
        self.id = id
        self.manufacturer = manufacturer
        self.model = model
        self.version = version
        self.status = status
    }

    public var displayName: String { "\(manufacturer) \(model)" }
}

/// Snapshot of the radio state.
public struct RigStatus: Equatable, Sendable {
    public var frequency: Double?
    public var mode: String?
    public var passband: Int?
    public var ptt: Bool?
    /// S-meter in dB relative to S9 (Hamlib STRENGTH level).
    public var strength: Int?

    public init(frequency: Double? = nil, mode: String? = nil, passband: Int? = nil, ptt: Bool? = nil, strength: Int? = nil) {
        self.frequency = frequency
        self.mode = mode
        self.passband = passband
        self.ptt = ptt
        self.strength = strength
    }

    /// S-units string from the STRENGTH level (S9 = 0 dB, 6 dB per S-unit).
    public var sMeterText: String? {
        guard let s = strength else { return nil }
        if s > 0 { return "S9+\(s)" }
        let units = max(0, 9 + Int((Double(s) / 6).rounded()))
        return "S\(units)"
    }
}

public enum RigctlError: Error, LocalizedError, Equatable {
    case notConnected
    case connectFailed(String)
    case timeout
    case closed
    case protocolError(String)
    case rigError(Int)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to rigctld."
        case .connectFailed(let s): return "Could not connect to rigctld: \(s)"
        case .timeout: return "rigctld did not answer in time."
        case .closed: return "rigctld closed the connection."
        case .protocolError(let s): return "Unexpected rigctld reply: \(s)"
        case .rigError(let code): return "Hamlib error \(code): \(RigctlError.hamlibErrorText(code))"
        }
    }

    /// Hamlib `rig_errcode_e` descriptions (negated codes are returned by rigctld).
    public static func hamlibErrorText(_ code: Int) -> String {
        switch abs(code) {
        case 1: return "invalid parameter"
        case 2: return "invalid configuration"
        case 3: return "memory shortage"
        case 4: return "function not implemented"
        case 5: return "communication timed out"
        case 6: return "I/O error"
        case 7: return "internal Hamlib error"
        case 8: return "protocol error"
        case 9: return "command rejected by the rig"
        case 10: return "argument truncated"
        case 11: return "function not available"
        case 12: return "VFO not targetable"
        case 13: return "bus error"
        case 14: return "bus collision"
        case 15: return "NULL rig handle or invalid pointer"
        case 16: return "invalid VFO"
        case 17: return "argument out of domain"
        case 18: return "function deprecated"
        case 19: return "security error"
        case 20: return "rig is not powered on"
        default: return "unknown error"
        }
    }
}

/// Common SSTV calling frequencies.
public struct SSTVFrequency: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let label: String
    public let hertz: Double
    public let mode: String

    public static let presets: [SSTVFrequency] = [
        SSTVFrequency(label: "80 m – 3.845 LSB (NA)", hertz: 3_845_000, mode: "LSB"),
        SSTVFrequency(label: "80 m – 3.735 LSB (EU)", hertz: 3_735_000, mode: "LSB"),
        SSTVFrequency(label: "40 m – 7.171 LSB", hertz: 7_171_000, mode: "LSB"),
        SSTVFrequency(label: "40 m – 7.165 LSB", hertz: 7_165_000, mode: "LSB"),
        SSTVFrequency(label: "20 m – 14.230 USB", hertz: 14_230_000, mode: "USB"),
        SSTVFrequency(label: "20 m – 14.233 USB", hertz: 14_233_000, mode: "USB"),
        SSTVFrequency(label: "17 m – 18.160 USB", hertz: 18_160_000, mode: "USB"),
        SSTVFrequency(label: "15 m – 21.340 USB", hertz: 21_340_000, mode: "USB"),
        SSTVFrequency(label: "12 m – 24.975 USB", hertz: 24_975_000, mode: "USB"),
        SSTVFrequency(label: "10 m – 28.680 USB", hertz: 28_680_000, mode: "USB"),
        SSTVFrequency(label: "6 m – 50.680 USB", hertz: 50_680_000, mode: "USB"),
        SSTVFrequency(label: "2 m – 145.800 FM (ISS)", hertz: 145_800_000, mode: "FM"),
        SSTVFrequency(label: "2 m – 144.500 USB", hertz: 144_500_000, mode: "USB"),
    ]
}

/// Hamlib mode names offered in the UI.
public let hamlibModeNames = ["USB", "LSB", "PKTUSB", "PKTLSB", "FM", "PKTFM", "AM", "CW", "RTTY"]
