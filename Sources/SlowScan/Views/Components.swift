import SSTVCore
import SwiftUI

/// A picture on black with optional transmit-progress line.
struct PictureView: View {
    let image: CGImage?
    let placeholder: String
    var aspect: CGFloat = 4.0 / 3.0
    var progressRow: Int? = nil
    var rows: Int = 0

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
            } else {
                Text(placeholder)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .overlay {
            if let row = progressRow, rows > 0 {
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.red.opacity(0.85))
                        .frame(height: 2)
                        .offset(y: geo.size.height * CGFloat(row) / CGFloat(rows))
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25))
        }
    }
}

/// Horizontal audio level bar (dBFS).
struct LevelMeter: View {
    let db: Float

    var body: some View {
        GeometryReader { geo in
            let frac = CGFloat(max(0, min(1, (db + 60) / 60)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(db > -6 ? Color.red : (db > -18 ? Color.yellow : Color.green))
                    .frame(width: max(2, geo.size.width * frac))
            }
        }
        .frame(height: 8)
        .help(String(format: "Input level %.0f dBFS", db))
    }
}

/// Mode picker grouped by family.
struct ModePicker: View {
    let title: String
    @Binding var selection: SSTVModeID

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(ModeFamily.allCases, id: \.self) { family in
                let modes = SSTVMode.all.filter { $0.family == family }
                if !modes.isEmpty {
                    Section(family.rawValue) {
                        ForEach(modes) { m in
                            Text("\(m.name)  ·  \(m.durationString)").tag(m.id)
                        }
                    }
                }
            }
        }
    }
}

enum Format {
    static func frequency(_ hz: Double?) -> String {
        guard let hz else { return "—" }
        let khz = Int((hz / 1000).rounded(.down))
        let hzPart = Int(hz.rounded()) % 1000
        let mhz = khz / 1000
        let k = khz % 1000
        return String(format: "%d.%03d.%03d", mhz, k, hzPart)
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
