import AppKit
import SSTVCore
import SwiftUI

struct GalleryView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: GalleryItem.ID?
    @State private var filter = Filter.all
    @State private var search = ""

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", received = "Received", sent = "Sent"
        var id: String { rawValue }
    }

    private var items: [GalleryItem] {
        model.gallery.items.filter { item in
            switch filter {
            case .all: break
            case .received: if item.kind != .received { return false }
            case .sent: if item.kind != .sent { return false }
            }
            if search.isEmpty { return true }
            let q = search.lowercased()
            return item.modeName.lowercased().contains(q) || item.modeShortName.lowercased().contains(q)
                || (item.callsign ?? "").lowercased().contains(q)
        }
    }

    private var selected: GalleryItem? {
        guard let s = selection else { return nil }
        return model.gallery.items.first { $0.id == s }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 230)
                    TextField("Search mode or call", text: $search)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        NSWorkspace.shared.open(model.gallery.folder)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("Open the gallery folder in Finder")
                }
                .padding(8)
                Divider()
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        ForEach(items) { item in
                            GalleryCell(item: item, selected: item.id == selection)
                                .onTapGesture { selection = item.id }
                                .contextMenu { menu(for: item) }
                        }
                    }
                    .padding(10)
                }
            }
            .frame(minWidth: 360, idealWidth: 520)

            Group {
                if let item = selected {
                    detail(item)
                } else {
                    Text("Select a picture")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 320, idealWidth: 420)
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    @ViewBuilder private func menu(for item: GalleryItem) -> some View {
        Button("Show in Receive View") { model.showGalleryItem(item) }
        Button("Use as Transmit Picture") { model.useGalleryItemAsTX(item) }
        Button("Show in Finder") { model.revealInFinder(item) }
        Divider()
        Button("Delete", role: .destructive) {
            if selection == item.id { selection = nil }
            model.gallery.delete(item)
        }
    }

    @ViewBuilder private func detail(_ item: GalleryItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let img = model.gallery.image(for: item) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                row("Direction", item.kind == .sent ? "Sent" : "Received")
                row("Mode", item.modeName)
                row("Date", item.date.formatted(date: .abbreviated, time: .standard))
                if let f = item.frequency { row("Frequency", String(format: "%.4f MHz", f / 1e6)) }
                if let c = item.callsign { row("Callsign", c) }
                if let t = item.trigger { row("Started by", t) }
                if let c = item.completion { row("Result", c) }
                if let s = item.slantPPM { row("Slant", String(format: "%+.0f ppm", s)) }
                if let o = item.offsetHz { row("Tuning offset", String(format: "%+.0f Hz", o)) }
                row("File", item.fileName)
            }
            .font(.callout)
            HStack {
                Button("Use for Transmit") { model.useGalleryItemAsTX(item) }
                Button("Show in Finder") { model.revealInFinder(item) }
                Spacer()
                Button("Delete", role: .destructive) {
                    selection = nil
                    model.gallery.delete(item)
                }
            }
            Spacer()
        }
        .padding(12)
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled)
        }
    }
}

struct GalleryCell: View {
    @Environment(AppModel.self) private var model
    let item: GalleryItem
    let selected: Bool

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Color.black
                if let img = model.gallery.image(for: item) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
            }
            .frame(height: 110)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack(spacing: 4) {
                Image(systemName: item.kind == .sent ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .foregroundStyle(item.kind == .sent ? .red : .green)
                Text(item.title).lineLimit(1)
            }
            .font(.caption)
            Text(item.subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ModeTableView: View {
    var body: some View {
        Table(SSTVMode.all) {
            TableColumn("Mode") { (m: SSTVMode) in Text(m.name) }
            TableColumn("Short") { (m: SSTVMode) in Text(m.shortName) }
            TableColumn("Family") { (m: SSTVMode) in Text(m.family.rawValue) }
            TableColumn("VIS") { (m: SSTVMode) in Text(m.visDisplay).monospacedDigit() }
            TableColumn("Size") { (m: SSTVMode) in Text(m.resolutionString) }
            TableColumn("Time") { (m: SSTVMode) in Text(m.durationString) }
            TableColumn("Colour") { (m: SSTVMode) in Text(m.isColor ? "Colour" : "Mono") }
            TableColumn("Line") { (m: SSTVMode) in Text(String(format: "%.3f ms", m.linePeriod)).monospacedDigit() }
        }
        .frame(minWidth: 720, minHeight: 480)
    }
}
