import Foundation
import SSTVCore
import HamlibControl

/// UserDefaults keys. Views bind to these with @AppStorage; the model reads
/// them through `AppSettings` when it needs a consistent snapshot.
enum Keys {
    // Station
    static let callsign = "station.callsign"
    static let operatorName = "station.name"
    static let grid = "station.grid"

    // Audio
    static let inputDeviceUID = "audio.inputUID"
    static let outputDeviceUID = "audio.outputUID"
    static let inputChannel = "audio.inputChannel"
    static let txLevel = "audio.txLevel"
    static let rxClockPPM = "audio.rxClockPPM"
    static let txClockPPM = "audio.txClockPPM"
    static let listenOnLaunch = "audio.listenOnLaunch"

    // Receive
    static let autoSlant = "rx.autoSlant"
    static let afc = "rx.afc"
    static let syncAutoStart = "rx.syncAutoStart"
    static let rxFilter = "rx.filter"
    static let visTolerance = "rx.visTolerance"
    static let autoSave = "rx.autoSave"
    static let minSavePercent = "rx.minSavePercent"
    static let galleryFolder = "gallery.folder"

    // Transmit
    static let txMode = "tx.mode"
    static let txPreamble = "tx.preamble"
    static let txBandpass = "tx.bandpass"
    static let fskID = "tx.fskID"
    static let cwID = "tx.cwID"
    static let cwText = "tx.cwText"
    static let cwWPM = "tx.cwWPM"
    static let cwTone = "tx.cwTone"
    static let pttLeadMs = "tx.pttLeadMs"
    static let pttTailMs = "tx.pttTailMs"
    static let saveSent = "tx.saveSent"
    static let tuneFrequency = "tx.tuneFrequency"
    static let overlays = "tx.overlays"
    static let txFit = "tx.fit"

    // Radio
    static let rigConnection = "rig.connection"
    static let rigHost = "rig.host"
    static let rigPort = "rig.port"
    static let pttCommand = "rig.pttCommand"
    static let pollInterval = "rig.pollInterval"
    static let autoConnectRig = "rig.autoConnect"
    static let rigctldPath = "rig.rigctldPath"
    static let rigModel = "rig.model"
    static let serialPort = "rig.serialPort"
    static let baudRate = "rig.baud"
    static let civAddress = "rig.civ"
    static let pttType = "rig.pttType"
    static let pttPort = "rig.pttPort"
    static let dataBits = "rig.dataBits"
    static let stopBits = "rig.stopBits"
    static let handshake = "rig.handshake"
    static let dtrState = "rig.dtr"
    static let rtsState = "rig.rts"
    static let rigctldPort = "rig.rigctldPort"
    static let extraArgs = "rig.extraArgs"
    static let readMeter = "rig.readMeter"

    static func registerDefaults() {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        UserDefaults.standard.register(defaults: [
            callsign: "",
            operatorName: "",
            grid: "",
            inputChannel: 0,
            txLevel: 0.5,
            rxClockPPM: 0.0,
            txClockPPM: 0.0,
            listenOnLaunch: true,
            autoSlant: true,
            afc: true,
            syncAutoStart: true,
            rxFilter: 1,
            visTolerance: 250.0,
            autoSave: true,
            minSavePercent: 30,
            galleryFolder: pictures.appendingPathComponent("SlowScan").path,
            txMode: SSTVModeID.martin1.rawValue,
            txPreamble: true,
            txBandpass: true,
            fskID: true,
            cwID: false,
            cwText: "DE %c",
            cwWPM: 20.0,
            cwTone: 1000.0,
            pttLeadMs: 150,
            pttTailMs: 250,
            saveSent: true,
            tuneFrequency: 1900.0,
            txFit: TXFit.fill.rawValue,
            rigConnection: RigConnectionKind.off.rawValue,
            rigHost: "127.0.0.1",
            rigPort: 4532,
            pttCommand: PTTCommand.tx.rawValue,
            pollInterval: 1.0,
            autoConnectRig: false,
            rigctldPath: "",
            rigModel: 1,
            serialPort: "",
            baudRate: 19200,
            civAddress: "",
            pttType: HamlibPTTType.rig.rawValue,
            pttPort: "",
            dataBits: 8,
            stopBits: 1,
            handshake: "None",
            dtrState: "Unset",
            rtsState: "Unset",
            rigctldPort: 4532,
            extraArgs: "",
            readMeter: true,
        ])
    }
}

enum RigConnectionKind: String, CaseIterable, Identifiable {
    case off
    case launch
    case network

    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "No radio control (VOX)"
        case .launch: return "Hamlib: launch rigctld for my radio"
        case .network: return "Hamlib: connect to a running rigctld"
        }
    }
}

enum TXFit: String, CaseIterable, Identifiable {
    case fill, fit, stretch
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fill: return "Fill (crop)"
        case .fit: return "Fit (letterbox)"
        case .stretch: return "Stretch"
        }
    }
}

enum RXFilter: Int, CaseIterable, Identifiable {
    case wide = 0, normal = 1, narrow = 2
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .wide: return "Wide (sharpest, strong signals)"
        case .normal: return "Normal"
        case .narrow: return "Narrow (weak signals)"
        }
    }
    var bandwidth: Double {
        switch self {
        case .wide: return 900
        case .normal: return 600
        case .narrow: return 420
        }
    }
}

/// A consistent snapshot of the settings the engine needs.
struct AppSettings {
    private static var d: UserDefaults { .standard }

    var callsign: String { Self.d.string(forKey: Keys.callsign)?.uppercased().trimmingCharacters(in: .whitespaces) ?? "" }
    var operatorName: String { Self.d.string(forKey: Keys.operatorName) ?? "" }
    var grid: String { Self.d.string(forKey: Keys.grid)?.uppercased() ?? "" }

    var inputChannel: Int { Self.d.integer(forKey: Keys.inputChannel) }
    var txLevel: Double { Self.d.double(forKey: Keys.txLevel) }
    var pttLeadMs: Int { Self.d.integer(forKey: Keys.pttLeadMs) }
    var pttTailMs: Int { Self.d.integer(forKey: Keys.pttTailMs) }
    var autoSave: Bool { Self.d.bool(forKey: Keys.autoSave) }
    var saveSent: Bool { Self.d.bool(forKey: Keys.saveSent) }
    var minSavePercent: Int { Self.d.integer(forKey: Keys.minSavePercent) }
    var tuneFrequency: Double { Self.d.double(forKey: Keys.tuneFrequency) }
    var pttCommand: PTTCommand { PTTCommand(rawValue: Self.d.integer(forKey: Keys.pttCommand)) ?? .tx }
    var pollInterval: Double { max(0.25, Self.d.double(forKey: Keys.pollInterval)) }
    var readMeter: Bool { Self.d.bool(forKey: Keys.readMeter) }
    var rigConnection: RigConnectionKind {
        RigConnectionKind(rawValue: Self.d.string(forKey: Keys.rigConnection) ?? "") ?? .off
    }
    var rigHost: String { Self.d.string(forKey: Keys.rigHost) ?? "127.0.0.1" }
    var rigPort: UInt16 { UInt16(clamping: Self.d.integer(forKey: Keys.rigPort)) }
    var galleryFolder: URL { URL(fileURLWithPath: (Self.d.string(forKey: Keys.galleryFolder) ?? "") as String) }

    var receiverConfiguration: ReceiverConfiguration {
        var c = ReceiverConfiguration()
        c.autoSlant = Self.d.bool(forKey: Keys.autoSlant)
        c.afc = Self.d.bool(forKey: Keys.afc)
        c.syncAutoStart = Self.d.bool(forKey: Keys.syncAutoStart)
        c.visTolerance = Self.d.double(forKey: Keys.visTolerance)
        c.clockCorrectionPPM = Self.d.double(forKey: Keys.rxClockPPM)
        c.demodulatorBandwidth = (RXFilter(rawValue: Self.d.integer(forKey: Keys.rxFilter)) ?? .normal).bandwidth
        return c
    }

    func transmitOptions(sampleRate: Double) -> TransmitOptions {
        var o = TransmitOptions()
        o.sampleRate = sampleRate
        o.amplitude = min(1, max(0, txLevel))
        o.clockCorrectionPPM = Self.d.double(forKey: Keys.txClockPPM)
        o.preamble = Self.d.bool(forKey: Keys.txPreamble)
        o.bandpass = Self.d.bool(forKey: Keys.txBandpass)
        if Self.d.bool(forKey: Keys.fskID), !callsign.isEmpty { o.fskID = callsign }
        if Self.d.bool(forKey: Keys.cwID) {
            let text = (Self.d.string(forKey: Keys.cwText) ?? "DE %c").replacingOccurrences(of: "%c", with: callsign)
            o.cwID = text.trimmingCharacters(in: .whitespaces)
            o.cwWPM = Self.d.double(forKey: Keys.cwWPM)
            o.cwToneHz = Self.d.double(forKey: Keys.cwTone)
        }
        return o
    }

    var launchConfiguration: RigctldLaunchConfiguration {
        var c = RigctldLaunchConfiguration()
        c.executablePath = Self.d.string(forKey: Keys.rigctldPath) ?? ""
        c.model = Self.d.integer(forKey: Keys.rigModel)
        c.serialPort = Self.d.string(forKey: Keys.serialPort) ?? ""
        c.baudRate = Self.d.integer(forKey: Keys.baudRate)
        c.civAddress = Self.d.string(forKey: Keys.civAddress) ?? ""
        c.pttType = HamlibPTTType(rawValue: Self.d.string(forKey: Keys.pttType) ?? "") ?? .rig
        c.pttPort = Self.d.string(forKey: Keys.pttPort) ?? ""
        c.dataBits = Self.d.integer(forKey: Keys.dataBits)
        c.stopBits = Self.d.integer(forKey: Keys.stopBits)
        c.handshake = Self.d.string(forKey: Keys.handshake) ?? "None"
        c.dtrState = Self.d.string(forKey: Keys.dtrState) ?? "Unset"
        c.rtsState = Self.d.string(forKey: Keys.rtsState) ?? "Unset"
        c.tcpPort = UInt16(clamping: Self.d.integer(forKey: Keys.rigctldPort))
        c.extraArguments = Self.d.string(forKey: Keys.extraArgs) ?? ""
        return c
    }
}
