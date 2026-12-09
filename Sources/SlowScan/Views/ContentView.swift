import HamlibControl
import SSTVCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar()
            Divider()
            HSplitView {
                RXPanel()
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                TXPanel()
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            WaterfallPanel()
                .frame(height: 140)
            Divider()
            RecentStrip()
                .frame(height: 96)
        }
        .alert("Audio", isPresented: Binding(get: { model.audioError != nil },
                                             set: { if !$0 { model.audioError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.audioError ?? "")
        }
        .alert("Transmit", isPresented: Binding(get: { model.txError != nil },
                                                set: { if !$0 { model.txError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.txError ?? "")
        }
    }
}

struct HeaderBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Button {
                model.toggleListening()
            } label: {
                Label(model.isListening ? "Listening" : "Listen",
                      systemImage: model.isListening ? "ear.fill" : "ear")
            }
            .help(model.isListening ? "Stop listening (⌘L)" : "Start listening (⌘L)")

            LevelMeter(db: model.inputLevelDB)
                .frame(width: 90)
                .opacity(model.isListening ? 1 : 0.3)

            if model.isRecording {
                Label("REC", systemImage: "record.circle")
                    .foregroundStyle(.red)
                    .font(.caption.bold())
            }

            Divider().frame(height: 22)
            RigStatusView()
            Spacer(minLength: 8)

            if model.txState.onAir {
                Text("ON AIR")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.red, in: Capsule())
                    .foregroundStyle(.white)
            }
            Text(model.txState.label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct RigStatusView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Keys.rigConnection) private var connection = RigConnectionKind.off.rawValue
    @State private var showTune = false

    private var stateColor: Color {
        switch model.rig.state {
        case .connected: return model.rig.pttActive ? .red : .green
        case .connecting: return .yellow
        case .failed: return .orange
        case .disconnected: return .gray
        }
    }

    var body: some View {
        let rig = model.rig
        HStack(spacing: 10) {
            Circle().fill(stateColor).frame(width: 9, height: 9)
            if rig.isConnected {
                Button {
                    showTune = true
                } label: {
                    Text(Format.frequency(rig.status.frequency))
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                }
                .buttonStyle(.plain)
                .help("Change frequency or band")
                .popover(isPresented: $showTune, arrowEdge: .bottom) {
                    FrequencyPopover().environment(model)
                }
                Text(rig.status.mode ?? "")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                if let s = rig.status.sMeterText {
                    Text(s).font(.callout.monospaced())
                }
                Menu {
                    ForEach(SSTVFrequency.presets) { p in
                        Button(p.label) { rig.setFrequency(p.hertz, mode: p.mode) }
                    }
                } label: {
                    Label("Bands", systemImage: "list.bullet")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
                Button("Disconnect") { rig.disconnect() }
                    .controlSize(.small)
            } else {
                Text(rig.state.label)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 260, alignment: .leading)
                if connection != RigConnectionKind.off.rawValue {
                    Button("Connect Radio") { rig.connect() }
                        .controlSize(.small)
                        .disabled(rig.state == .connecting)
                } else {
                    SettingsLink {
                        Text("Set Up Radio…")
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

struct FrequencyPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var mhz = ""
    @State private var mode = "USB"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Frequency").font(.headline)
            HStack {
                TextField("MHz", text: $mhz)
                    .frame(width: 120)
                    .onSubmit(apply)
                Text("MHz")
                Picker("", selection: $mode) {
                    ForEach(hamlibModeNames, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(width: 100)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Set") { apply() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 330)
        .onAppear {
            if let f = model.rig.status.frequency { mhz = String(format: "%.6f", f / 1e6) }
            mode = model.rig.status.mode ?? "USB"
        }
    }

    private func apply() {
        let text = mhz.replacingOccurrences(of: ",", with: ".")
        if let v = Double(text), v > 0 {
            model.rig.setFrequency(v * 1e6, mode: mode)
        }
        dismiss()
    }
}
