import AppKit
import SSTVCore
import SwiftUI

struct WaterfallPanel: View {
    @Environment(AppModel.self) private var model

    private let markers: [(hz: Double, label: String, color: Color)] = [
        (1100, "1100", .orange.opacity(0.7)),
        (1200, "SYNC 1200", .yellow),
        (1300, "1300", .orange.opacity(0.7)),
        (1500, "BLK 1500", .cyan),
        (1900, "1900", .green),
        (2100, "2100", .green.opacity(0.6)),
        (2300, "WHT 2300", .white),
    ]

    var body: some View {
        let minHz = model.waterfallMinHz
        let maxHz = model.waterfallMaxHz
        let offset = model.rxInfo?.frequencyOffset ?? 0
        ZStack {
            Color.black
            if let wf = model.waterfall {
                Image(decorative: wf, scale: 1)
                    .resizable()
                    .interpolation(.low)
            } else {
                Text(model.isListening ? "" : "Waterfall (0.3–2.8 kHz) appears while listening")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Canvas { ctx, size in
                for m in markers {
                    let x = (m.hz + offset - minHz) / (maxHz - minHz) * size.width
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: 12))
                    p.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(p, with: .color(m.color.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    ctx.draw(Text(m.label).font(.system(size: 9, weight: .medium)).foregroundColor(m.color),
                             at: CGPoint(x: x, y: 1), anchor: .top)
                }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            Text(String(format: "%.1f–%.1f kHz", minHz / 1000, maxHz / 1000))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .padding(4)
        }
    }
}

struct RecentStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let items = Array(model.gallery.items.prefix(40))
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 8) {
                    if items.isEmpty {
                        Text("Received and sent pictures appear here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                    }
                    ForEach(items) { item in
                        VStack(spacing: 2) {
                            if let img = model.gallery.image(for: item) {
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(height: 58)
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                            }
                            HStack(spacing: 2) {
                                Image(systemName: item.kind == .sent ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                                    .foregroundStyle(item.kind == .sent ? .red : .green)
                                Text(item.title).lineLimit(1)
                            }
                            .font(.system(size: 9))
                        }
                        .frame(width: 92)
                        .onTapGesture { model.showGalleryItem(item) }
                        .contextMenu {
                            Button("Show in Receive View") { model.showGalleryItem(item) }
                            Button("Use as Transmit Picture") { model.useGalleryItemAsTX(item) }
                            Button("Show in Finder") { model.revealInFinder(item) }
                            Divider()
                            Button("Delete", role: .destructive) { model.gallery.delete(item) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            Divider()
            Button {
                openWindow(id: "gallery")
            } label: {
                VStack {
                    Image(systemName: "photo.on.rectangle.angled")
                    Text("Gallery").font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .frame(width: 70)
        }
    }
}
