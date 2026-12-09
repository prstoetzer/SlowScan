import AppKit
import HamlibControl
import SSTVCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            StationSettings()
                .tabItem { Label("Station", systemImage: "person.crop.circle") }
            AudioSettings()
                .tabItem { Label("Audio", systemImage: "speaker.wave.2") }
            ReceiveSettings()
                .tabItem { Label("Receive", systemImage: "arrow.down.circle") }
            TransmitSettings()
                .tabItem { Label("Transmit", systemImage: "arrow.up.circle") }
            RadioSettings()
                .tabItem { Label("Radio", systemImage: "antenna.radiowaves.left.and.right") }
        }
        .frame(width: 640, height: 560)
    }
}

// MARK: - Station

struct StationSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Keys.callsign) private var callsign = ""
    @AppStorage(Keys.operatorName) private var name = ""
    @AppStorage(Keys.grid) private var grid = ""

    var body: some View {
        Form {
            Section {
                TextField("Callsign", text: $callsign)
                TextField("Name", text: $name)
                TextField("Grid square", text: $grid)
            } footer: {
                Text(verbatim: "Used for the FSK ID, CW ID and the %c, %n and %g text macros.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: callsign) { model.refreshTXPreview() }
    }
}

// MARK: - Audio

struct AudioSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Keys.inputDeviceUID) private var inputUID = ""
    @AppStorage(Keys.outputDeviceUID) private var outputUID = ""
    @AppStorage(Keys.inputChannel) private var inputChannel = 0
    @AppStorage(Keys.txLevel) private var txLevel = 0.5
    @AppStorage(Keys.rxClockPPM) private var rxPPM = 0.0
    @AppStorage(Keys.txClockPPM) private var txPPM = 0.0
    @AppStorage(Keys.listenOnLaunch) private var listenOnLaunch = true

    var body: some View {
        Form {
            Section("Receive audio (from the radio)") {
                Picker("Input device", selection: $inputUID) {
                    Text("System default").tag("")
                    ForEach(model.inputDevices) { d in
                        Text("\(d.name) — \(d.inputChannels) ch, \(Int(d.sampleRate)) Hz").tag(d.uid)
                    }
                }
                Picker("Channel", selection: $inputChannel) {
                    Text("Left / first").tag(0)
                    Text("Right / second").tag(1)
                    Text("Mix left + right").tag(2)
                }
                Toggle("Start listening when SlowScan opens", isOn: $listenOnLaunch)
            }
            Section("Transmit audio (to the radio)") {
                Picker("Output device", selection: $outputUID) {
                    Text("System default").tag("")
                    ForEach(model.outputDevices) { d in
                        Text("\(d.name) — \(d.outputChannels) ch, \(Int(d.sampleRate)) Hz").tag(d.uid)
                    }
                }
                HStack {
                    Slider(value: $txLevel, in: 0.01...1) {
                        Text("Level")
                    }
                    Text(String(format: "%.0f dBFS", 20 * log10(max(txLevel, 0.0001))))
                        .monospacedDigit()
                        .frame(width: 70, alignment: .trailing)
                }
                Text("Use Tune to set the level: raise it until the radio's ALC just starts to move, then back off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Receive clock correction") {
                    TextField("ppm", value: $rxPPM, format: .number.precision(.fractionLength(0...1)))
                        .frame(width: 90)
                    Text("ppm")
                }
                LabeledContent("Transmit clock correction") {
                    TextField("ppm", value: $txPPM, format: .number.precision(.fractionLength(0...1)))
                        .frame(width: 90)
                    Text("ppm")
                }
            } header: {
                Text("Sound card clock")
            } footer: {
                Text("Automatic slant correction handles most receive clock errors. Use the transmit correction if other stations report slanted pictures from you; the slant SlowScan measures on stations with accurate clocks is a good starting value (with the sign reversed).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Refresh device list") { model.refreshDevices() }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshDevices() }
        .onChange(of: inputUID) { model.restartListening() }
    }
}

// MARK: - Receive

struct ReceiveSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Keys.autoSlant) private var autoSlant = true
    @AppStorage(Keys.afc) private var afc = true
    @AppStorage(Keys.syncAutoStart) private var syncAutoStart = true
    @AppStorage(Keys.rxFilter) private var filter = 1
    @AppStorage(Keys.visTolerance) private var visTolerance = 250.0
    @AppStorage(Keys.autoSave) private var autoSave = true
    @AppStorage(Keys.minSavePercent) private var minSave = 30
    @AppStorage(Keys.galleryFolder) private var folder = ""

    var body: some View {
        Form {
            Section("Decoding") {
                Toggle("Automatic slant correction", isOn: $autoSlant)
                Toggle("AFC (track tuning drift on the sync pulses)", isOn: $afc)
                Toggle("Start pictures from sync pulses when the VIS is missed", isOn: $syncAutoStart)
                Picker("Receive filter", selection: $filter) {
                    ForEach(RXFilter.allCases) { Text($0.label).tag($0.rawValue) }
                }
                LabeledContent("VIS tuning tolerance") {
                    Slider(value: $visTolerance, in: 50...400, step: 10)
                        .frame(width: 180)
                    Text("±\(Int(visTolerance)) Hz").monospacedDigit().frame(width: 70, alignment: .trailing)
                }
            }
            Section("Saving") {
                Toggle("Save received pictures automatically", isOn: $autoSave)
                Stepper("Save only if at least \(minSave) percent was received", value: $minSave, in: 0...100, step: 5)
                    .disabled(!autoSave)
                LabeledContent("Gallery folder") {
                    Text(folder).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Choose…") { chooseFolder() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
}

// MARK: - Transmit

struct TransmitSettings: View {
    @AppStorage(Keys.txPreamble) private var preamble = true
    @AppStorage(Keys.txBandpass) private var bandpass = true
    @AppStorage(Keys.fskID) private var fskID = true
    @AppStorage(Keys.cwID) private var cwID = false
    @AppStorage(Keys.cwText) private var cwText = "DE %c"
    @AppStorage(Keys.cwWPM) private var cwWPM = 20.0
    @AppStorage(Keys.cwTone) private var cwTone = 1000.0
    @AppStorage(Keys.pttLeadMs) private var lead = 150
    @AppStorage(Keys.pttTailMs) private var tail = 250
    @AppStorage(Keys.saveSent) private var saveSent = true
    @AppStorage(Keys.tuneFrequency) private var tuneFrequency = 1900.0

    var body: some View {
        Form {
            Section("Signal") {
                Toggle("Send VOX/calibration preamble before the VIS", isOn: $preamble)
                Toggle("Band-pass filter the transmit audio (500–3000 Hz)", isOn: $bandpass)
                Picker("Tune tone", selection: $tuneFrequency) {
                    Text("1500 Hz (black)").tag(1500.0)
                    Text("1900 Hz (leader)").tag(1900.0)
                    Text("2300 Hz (white)").tag(2300.0)
                }
            }
            Section("Identification") {
                Toggle("Send FSK ID (MMSSTV compatible) after each picture", isOn: $fskID)
                Toggle("Send CW ID after each picture", isOn: $cwID)
                TextField("CW text", text: $cwText)
                    .disabled(!cwID)
                HStack {
                    Stepper("Speed \(Int(cwWPM)) WPM", value: $cwWPM, in: 10...35, step: 1)
                    Spacer()
                    Stepper("Tone \(Int(cwTone)) Hz", value: $cwTone, in: 500...2000, step: 50)
                }
                .disabled(!cwID)
            }
            Section {
                Stepper("PTT lead time \(lead) ms", value: $lead, in: 0...1000, step: 25)
                Stepper("PTT tail time \(tail) ms", value: $tail, in: 0...1000, step: 25)
            } header: {
                Text("PTT timing")
            } footer: {
                Text("Lead time lets the radio switch to transmit before the preamble starts; tail time lets the audio buffers drain before unkeying.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Keep a copy of sent pictures in the gallery", isOn: $saveSent)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Radio

struct RadioSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Keys.rigConnection) private var connection = RigConnectionKind.off.rawValue
    @AppStorage(Keys.rigHost) private var host = "127.0.0.1"
    @AppStorage(Keys.rigPort) private var port = 4532
    @AppStorage(Keys.pttCommand) private var pttCommand = 1
    @AppStorage(Keys.pollInterval) private var pollInterval = 1.0
    @AppStorage(Keys.autoConnectRig) private var autoConnect = false
    @AppStorage(Keys.readMeter) private var readMeter = true
    @AppStorage(Keys.rigctldPath) private var rigctldPath = ""
    @AppStorage(Keys.rigModel) private var rigModel = 1
    @AppStorage(Keys.serialPort) private var serialPort = ""
    @AppStorage(Keys.baudRate) private var baud = 19200
    @AppStorage(Keys.civAddress) private var civ = ""
    @AppStorage(Keys.pttType) private var pttType = HamlibPTTType.rig.rawValue
    @AppStorage(Keys.pttPort) private var pttPort = ""
    @AppStorage(Keys.dataBits) private var dataBits = 8
    @AppStorage(Keys.stopBits) private var stopBits = 1
    @AppStorage(Keys.handshake) private var handshake = "None"
    @AppStorage(Keys.dtrState) private var dtr = "Unset"
    @AppStorage(Keys.rtsState) private var rts = "Unset"
    @AppStorage(Keys.rigctldPort) private var rigctldPort = 4532
    @AppStorage(Keys.extraArgs) private var extraArgs = ""

    @State private var ports: [String] = []
    @State private var showModels = false

    private var kind: RigConnectionKind { RigConnectionKind(rawValue: connection) ?? .off }

    var body: some View {
        let rig = model.rig
        Form {
            Section {
                Picker("Connection", selection: $connection) {
                    ForEach(RigConnectionKind.allCases) { Text($0.label).tag($0.rawValue) }
                }
                HStack {
                    Circle()
                        .fill(rig.isConnected ? Color.green : (rig.state == .connecting ? Color.yellow : Color.gray))
                        .frame(width: 9, height: 9)
                    Text(rig.state.label).lineLimit(2)
                    Spacer()
                    if rig.isConnected {
                        Button("Disconnect") { rig.disconnect() }
                    } else {
                        Button("Connect") { rig.connect() }
                            .disabled(kind == .off || rig.state == .connecting)
                    }
                }
            }

            if kind == .launch {
                Section("rigctld") {
                    LabeledContent("Program") {
                        if let found = rig.rigctldPath {
                            Text(found).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        } else {
                            Text("Not found — install Hamlib with Homebrew: brew install hamlib")
                                .foregroundStyle(.orange)
                        }
                    }
                    TextField("Custom path (optional)", text: $rigctldPath)
                        .onSubmit { rig.locateRigctld(); rig.loadModels(force: true) }
                    LabeledContent("Radio model") {
                        Text(rig.models.isEmpty ? "#\(rigModel)" : rig.modelName(rigModel))
                        Button("Choose…") { showModels = true }
                    }
                }
                Section("Serial port") {
                    HStack {
                        Picker("CAT port", selection: $serialPort) {
                            Text("None").tag("")
                            ForEach(portChoices(including: serialPort), id: \.self) { Text($0).tag($0) }
                        }
                        Button {
                            ports = RigctldProcess.serialPorts()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .help("Rescan serial ports")
                    }
                    Picker("Baud rate", selection: $baud) {
                        ForEach([1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200], id: \.self) { Text("\($0)").tag($0) }
                    }
                    TextField("CI-V address (Icom, hex, optional)", text: $civ)
                    Picker("Handshake", selection: $handshake) {
                        Text("None").tag("None")
                        Text("RTS/CTS (hardware)").tag("Hardware")
                        Text("XON/XOFF").tag("XONXOFF")
                    }
                    HStack {
                        Picker("Data bits", selection: $dataBits) {
                            Text("8").tag(8)
                            Text("7").tag(7)
                        }
                        Picker("Stop bits", selection: $stopBits) {
                            Text("1").tag(1)
                            Text("2").tag(2)
                        }
                    }
                    HStack {
                        Picker("DTR", selection: $dtr) {
                            ForEach(["Unset", "ON", "OFF"], id: \.self) { Text($0).tag($0) }
                        }
                        Picker("RTS", selection: $rts) {
                            ForEach(["Unset", "ON", "OFF"], id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                Section("PTT") {
                    Picker("PTT method", selection: $pttType) {
                        ForEach(HamlibPTTType.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    if HamlibPTTType(rawValue: pttType)?.usesPort == true {
                        Picker("PTT port", selection: $pttPort) {
                            Text("Same as CAT port").tag("")
                            ForEach(portChoices(including: pttPort), id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                Section {
                    Stepper("rigctld TCP port \(rigctldPort)", value: $rigctldPort, in: 1024...65535)
                    TextField("Extra rigctld arguments", text: $extraArgs)
                    Text(AppSettings().launchConfiguration.commandLine)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } header: {
                    Text("Advanced")
                }
            } else if kind == .network {
                Section("rigctld server") {
                    TextField("Host", text: $host)
                    Stepper("Port \(port)", value: $port, in: 1...65535)
                    Text("Run rigctld yourself (locally or on another computer), for example: rigctld -m 3081 -r /dev/cu.usbserial-XXXX -s 19200")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            if kind != .off {
                Section("Control") {
                    Picker("PTT command", selection: $pttCommand) {
                        ForEach(PTTCommand.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Stepper(String(format: "Poll every %.2g s", pollInterval), value: $pollInterval, in: 0.25...5, step: 0.25)
                    Toggle("Read the S-meter", isOn: $readMeter)
                    Toggle("Connect to the radio when SlowScan opens", isOn: $autoConnect)
                }
                Section("Log") {
                    ScrollView {
                        Text(rig.log.suffix(40).joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 90)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            ports = RigctldProcess.serialPorts()
            rig.locateRigctld()
            rig.loadModels()
        }
        .sheet(isPresented: $showModels) {
            RigModelPicker(selection: $rigModel).environment(model)
        }
    }

    private func portChoices(including current: String) -> [String] {
        var list = ports
        if !current.isEmpty && !list.contains(current) { list.append(current) }
        return list
    }
}

struct RigModelPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: Int
    @State private var search = ""
    @State private var picked: Int?

    private var filtered: [RigModelInfo] {
        let all = model.rig.models
        guard !search.isEmpty else { return all }
        let q = search.lowercased()
        return all.filter { $0.displayName.lowercased().contains(q) || String($0.id) == q }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Choose your radio").font(.headline)
                Spacer()
                TextField("Search (e.g. IC-9700, FT-991, TS-590)", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
            }
            .padding()
            if model.rig.modelsLoading {
                ProgressView("Loading Hamlib models…").padding()
            } else if model.rig.models.isEmpty {
                Text("No models loaded. Install Hamlib (brew install hamlib) or set the rigctld path.")
                    .foregroundStyle(.secondary)
                    .padding()
            }
            List(filtered, selection: $picked) { m in
                HStack {
                    Text(m.manufacturer).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                    Text(m.model)
                    Spacer()
                    Text(m.status).font(.caption).foregroundStyle(.secondary)
                    Text("#\(m.id)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .tag(m.id)
            }
            .frame(minHeight: 320)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Use This Radio") {
                    if let p = picked { selection = p }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked == nil)
            }
            .padding()
        }
        .frame(width: 560, height: 480)
        .onAppear { picked = selection }
    }
}
