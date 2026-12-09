import AppKit
import Foundation
import Observation

struct GalleryItem: Identifiable, Codable, Hashable {
    enum Kind: String, Codable {
        case received, sent
    }

    var id = UUID()
    var kind: Kind
    var fileName: String
    var modeShortName: String
    var modeName: String
    var date: Date
    var frequency: Double?
    var callsign: String?
    var completion: String?
    var slantPPM: Double?
    var offsetHz: Double?
    var trigger: String?

    var title: String {
        if let c = callsign, !c.isEmpty { return "\(c) · \(modeShortName)" }
        return modeShortName
    }

    var subtitle: String {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        var parts = [f.string(from: date)]
        if let fr = frequency { parts.append(String(format: "%.3f MHz", fr / 1e6)) }
        return parts.joined(separator: " · ")
    }
}

/// Received and sent pictures stored as PNG files plus a JSON index.
@Observable
final class GalleryStore {
    private(set) var items: [GalleryItem] = []
    private(set) var folder: URL
    @ObservationIgnored private var thumbnails: [UUID: NSImage] = [:]

    init(folder: URL) {
        self.folder = folder
        load()
    }

    private var indexURL: URL { folder.appendingPathComponent("gallery.json") }

    func subfolder(_ kind: GalleryItem.Kind) -> URL {
        folder.appendingPathComponent(kind == .received ? "Received" : "Sent", isDirectory: true)
    }

    func url(for item: GalleryItem) -> URL {
        subfolder(item.kind).appendingPathComponent(item.fileName)
    }

    func setFolder(_ url: URL) {
        guard url != folder else { return }
        folder = url
        thumbnails.removeAll()
        load()
    }

    func load() {
        let fm = FileManager.default
        try? fm.createDirectory(at: subfolder(.received), withIntermediateDirectories: true)
        try? fm.createDirectory(at: subfolder(.sent), withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: indexURL) else {
            items = []
            return
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let loaded = (try? dec.decode([GalleryItem].self, from: data)) ?? []
        items = loaded.filter { fm.fileExists(atPath: url(for: $0).path) }.sorted { $0.date > $1.date }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    @discardableResult
    func add(_ image: CGImage, item: GalleryItem) throws -> GalleryItem {
        var it = item
        let stamp: String = {
            let f = DateFormatter()
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyyMMdd_HHmmss'Z'"
            return f.string(from: item.date)
        }()
        let safeMode = item.modeShortName.replacingOccurrences(of: "/", with: "-")
        var name = "\(stamp)_\(safeMode).png"
        if let c = item.callsign, !c.isEmpty {
            name = "\(stamp)_\(safeMode)_\(c.replacingOccurrences(of: "/", with: "-")).png"
        }
        it.fileName = name
        try FileManager.default.createDirectory(at: subfolder(it.kind), withIntermediateDirectories: true)
        try ImageConversion.writePNG(image, to: url(for: it))
        items.insert(it, at: 0)
        thumbnails[it.id] = ImageConversion.nsImage(image)
        save()
        return it
    }

    func update(_ item: GalleryItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i] = item
        save()
    }

    /// Replace the stored picture (after a manual slant adjustment, for example).
    func replaceImage(_ image: CGImage, for item: GalleryItem) {
        try? ImageConversion.writePNG(image, to: url(for: item))
        thumbnails[item.id] = ImageConversion.nsImage(image)
        if let i = items.firstIndex(where: { $0.id == item.id }) {
            items[i] = item  // triggers observers
        }
    }

    func delete(_ item: GalleryItem) {
        try? FileManager.default.removeItem(at: url(for: item))
        items.removeAll { $0.id == item.id }
        thumbnails[item.id] = nil
        save()
    }

    func image(for item: GalleryItem) -> NSImage? {
        if let t = thumbnails[item.id] { return t }
        guard let img = NSImage(contentsOf: url(for: item)) else { return nil }
        thumbnails[item.id] = img
        return img
    }

    func cgImage(for item: GalleryItem) -> CGImage? {
        ImageConversion.loadImage(url: url(for: item), maxPixelSize: 4096)
    }
}
