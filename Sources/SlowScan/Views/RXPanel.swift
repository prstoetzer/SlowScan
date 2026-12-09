import SSTVCore
import SwiftUI

struct RXPanel: View {
    @Environment(AppModel.self) private var model

    private var aspect: CGFloat {
        if let m = model.rxInfo?.mode ?? model.lastPicture?.info.mode {
            return CGFloat(m.width) / CGFloat(m.height)
        }
        if let img = model.rxImage { return CGFloat(img.width) / CGFloat(max(1, img.height)) }
        return 320.0 / 256.0
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Receive", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.headline)
                Spacer()
                Text(model.rxStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            PictureView(image: model.rxImage,
                        placeholder: model.isListening
                            ? "Listening for SSTV…\nPictures start automatically from the VIS header or line syncs."
                            : "Click Listen to start receiving.",
                        aspect: aspect)
                .contextMenu {
                    Button("Copy Picture") { model.copyRXImage() }
                    Button("Save Picture As…") { model.saveRXImageAs() }
                    Button("Use as Transmit Picture") { model.useLastReceivedAsTX() }
                }

            if let info = model.rxInfo {
                ProgressView(value: info.progress)
                    .progressViewStyle(.linear)
            }

            infoLine

            HStack(spacing: 8) {
                ModePicker(title: "Mode", selection: $model.manualMode)
                    .labelsHidden()
                    .frame(width: 210)
                    .help("Mode used when you start reception manually")
                Button {
                    model.forceStart()
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .help("Start decoding the selected mode now (⌘R)")
                Button {
                    model.stopReception()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(model.rxInfo == nil)
                Spacer()
                Button {
                    model.saveRXImageAs()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .help("Save picture as PNG")
                .disabled(model.rxImage == nil)
            }

            if model.canAdjustLast {
                adjustRow
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    @ViewBuilder private var infoLine: some View {
        HStack(spacing: 14) {
            if let i = model.rxInfo ?? model.lastPicture?.info {
                Text(i.mode.name).bold()
                Text(i.trigger)
                Text(String(format: "%+.0f Hz", i.frequencyOffset))
                    .help("Tuning offset (AFC)")
                if let s = i.slantPPM {
                    Text(String(format: "slant %+.0f ppm", s))
                        .help("Measured clock difference between the sending and receiving sound cards")
                }
                Text(String(format: "sync %.0f%%", i.syncLockRatio * 100))
            } else if let h = model.lastHeader {
                Text(h)
            }
            Spacer()
            if let call = model.lastFSKID {
                HStack(spacing: 4) {
                    Image(systemName: "person.wave.2")
                    Text(call).bold()
                    Button("Use") { model.useFSKIDAsTheirCall() }
                        .controlSize(.mini)
                        .help("Copy this FSK ID into Their call")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private var adjustRow: some View {
        @Bindable var model = model
        HStack(spacing: 8) {
            Text("Slant").font(.caption)
            Slider(value: $model.slantAdjust, in: -5000...5000, step: 25, onEditingChanged: { editing in
                if !editing { model.applyAdjustment() }
            })
            .frame(minWidth: 90)
            Text(String(format: "%+.0f ppm", model.slantAdjust))
                .font(.caption.monospacedDigit())
                .frame(width: 70, alignment: .trailing)
            Text("Shift").font(.caption)
            Slider(value: $model.shiftAdjust, in: -20...20, step: 0.1, onEditingChanged: { editing in
                if !editing { model.applyAdjustment() }
            })
            .frame(minWidth: 70)
            Text(String(format: "%+.1f ms", model.shiftAdjust))
                .font(.caption.monospacedDigit())
                .frame(width: 60, alignment: .trailing)
            Button("Reset") { model.resetAdjustment() }
                .controlSize(.small)
        }
        .help("Fine-tune the slant and horizontal position of the last picture")
    }
}
