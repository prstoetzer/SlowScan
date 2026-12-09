import SSTVCore
import SwiftUI

struct TXPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let mode = model.txModeInfo
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Transmit", systemImage: "dot.radiowaves.right")
                    .font(.headline)
                Spacer()
                ModePicker(title: "Mode", selection: $model.txMode)
                    .labelsHidden()
                    .frame(width: 230)
                    .disabled(model.txState != .idle)
            }

            PictureView(image: model.txPreview, placeholder: "",
                        aspect: CGFloat(mode.width) / CGFloat(mode.height),
                        progressRow: model.txRow, rows: mode.height)
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first else { return false }
                    model.loadTXImage(url: url)
                    return true
                }
                .help("Drop an image here")

            HStack(spacing: 6) {
                Button {
                    model.openTXImagePanel()
                } label: {
                    Label("Open…", systemImage: "photo")
                }
                Button("Paste") { model.pasteTXImage() }
                Button("Last RX") { model.useLastReceivedAsTX() }
                    .disabled(model.rxImage == nil)
                    .help("Reply with the last received picture")
                Button {
                    model.clearTXImage()
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .help("Use the built-in test card")
                Picker("", selection: $model.txFit) {
                    ForEach(TXFit.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 130)
                Spacer()
                Text("\(mode.resolutionString) · \(mode.durationString)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                TextField("Their call", text: $model.theirCall)
                    .frame(width: 110)
                TextField("RST", text: $model.rst)
                    .frame(width: 56)
                Menu("Templates") {
                    ForEach(TextOverlay.presets.indices, id: \.self) { i in
                        Button(TextOverlay.presets[i].name) { model.applyPreset(TextOverlay.presets[i].overlays) }
                    }
                }
                .fixedSize()
                Spacer()
            }

            ScrollView {
                OverlayEditor(overlays: $model.overlays)
            }
            .frame(minHeight: 60, maxHeight: 150)

            HStack(spacing: 8) {
                Button {
                    model.transmit()
                } label: {
                    Label("Transmit", systemImage: "antenna.radiowaves.left.and.right")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(model.txState != .idle)
                .help("Send the picture (⌘T)")

                Button {
                    model.stopTransmit()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(model.txState == .idle)
                .help("Stop transmitting and unkey (⌘.)")

                Button("Tune") { model.tune() }
                    .disabled(model.txState != .idle)
                    .help("Send a steady tone for up to 10 s to set audio and ALC levels")

                if model.txState != .idle {
                    ProgressView(value: model.txProgress)
                        .frame(minWidth: 80)
                    Text(Format.duration(model.txRemaining))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(12)
        .onChange(of: model.txMode) { model.txSettingsChanged() }
        .onChange(of: model.txFit) { model.txSettingsChanged() }
        .onChange(of: model.overlays) { model.txSettingsChanged() }
        .onChange(of: model.theirCall) { model.refreshTXPreview() }
        .onChange(of: model.rst) { model.refreshTXPreview() }
    }
}

struct OverlayEditor: View {
    @Binding var overlays: [TextOverlay]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach($overlays) { $o in
                HStack(spacing: 6) {
                    TextField("Text", text: $o.text)
                        .textFieldStyle(.roundedBorder)
                    Picker("", selection: $o.position) {
                        ForEach(OverlayPosition.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    ColorPicker("", selection: Binding(
                        get: { Color(hex: o.colorHex) },
                        set: { o.colorHex = $0.hexString }))
                        .labelsHidden()
                        .frame(width: 44)
                    Slider(value: $o.size, in: 0.05...0.25)
                        .frame(width: 70)
                        .help("Text size")
                    Toggle("Box", isOn: $o.box)
                        .toggleStyle(.checkbox)
                        .help("Dark box behind the text")
                    Button {
                        let id = o.id
                        overlays.removeAll { $0.id == id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this line")
                }
            }
            HStack {
                Button {
                    overlays.append(TextOverlay(text: "", position: .center))
                } label: {
                    Label("Add text", systemImage: "plus.circle")
                }
                .buttonStyle(.borderless)
                Spacer()
            }
            Text(OverlayMacros.help)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.trailing, 4)
    }
}
