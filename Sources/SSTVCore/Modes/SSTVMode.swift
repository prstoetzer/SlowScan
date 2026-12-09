import Foundation

/// Identifier for every analog SSTV mode SlowScan can send and receive.
public enum SSTVModeID: String, CaseIterable, Codable, Sendable, Identifiable {
    // Robot / B&W
    case robot36, robot72, robot24, bw8, bw12, bw24
    // Martin
    case martin1, martin2, martin3, martin4
    // Scottie
    case scottie1, scottie2, scottieDX, scottie3, scottie4
    // Wraase SC2
    case sc2_60, sc2_120, sc2_180
    // PD (Paul Turner G4IJE / Don Rotier K0HEO)
    case pd50, pd90, pd120, pd160, pd180, pd240, pd290
    // Pasokon
    case p3, p5, p7
    // MMSSTV MR / MP / ML
    case mr73, mr90, mr115, mr140, mr175
    case mp73, mp115, mp140, mp175
    case ml180, ml240, ml280, ml320
    // MMSSTV narrow-band modes
    case mn73, mn110, mn140, mc110, mc140, mc180
    // Amiga Video Transceiver
    case avt90
    // FAX480
    case fax480

    public var id: String { rawValue }
    public var mode: SSTVMode { SSTVMode.mode(for: self) }
}

/// How the VIS (or equivalent) header of a mode is transmitted.
public enum VISCode: Sendable, Hashable {
    /// Standard 8-bit VIS (7 data bits plus parity bit as transmitted, LSB first).
    case standard(UInt8)
    /// MMSSTV 16-bit extended VIS (low byte 0x23 sent first).
    case extended(UInt16)
    /// MMSSTV narrow-mode FSK header carrying this mode code.
    case narrow(UInt8)
    /// AVT: standard VIS sent three times followed by a 32-frame digital header.
    case avt(UInt8)
    /// No VIS (FAX480 uses a phasing preamble instead).
    case none

    public var displayString: String {
        switch self {
        case .standard(let v): return String(format: "%d (0x%02X)", Int(v & 0x7F), Int(v))
        case .extended(let v): return String(format: "0x%04X", Int(v))
        case .narrow(let v): return String(format: "N-0x%02X", Int(v))
        case .avt(let v): return String(format: "%d (0x%02X)", Int(v & 0x7F), Int(v))
        case .none: return "—"
        }
    }
}

/// The picture channel carried by a scan segment.
public enum ScanChannel: Sendable, Hashable {
    case red, green, blue
    /// Luminance of the line's first (or only) picture row.
    case luma
    /// Luminance of the line's second picture row (PD, MP and MN modes).
    case luma2
    /// R-Y colour difference (Cr).
    case chromaR
    /// B-Y colour difference (Cb).
    case chromaB
    /// Robot 36: R-Y on even lines, B-Y on odd lines. The preceding parity
    /// separator tells the receiver which one it is.
    case chromaAlternating
}

/// One timed piece of a transmitted scan line.
public enum SegmentKind: Sendable, Hashable {
    /// Sync pulse at the mode's sync frequency.
    case sync
    /// Fixed tone (porch, separator, gap).
    case tone(Double)
    /// Tone whose frequency depends on the line's parity (Robot 36 separator).
    case parityTone(even: Double, odd: Double)
    /// Picture data for a channel.
    case scan(ScanChannel)
    /// Continue the previous frequency (MMSSTV MR/ML inter-channel gap).
    case hold
    /// No output.
    case silence
}

public struct Segment: Sendable, Hashable {
    public var kind: SegmentKind
    /// Duration in milliseconds.
    public var duration: Double
    public init(_ kind: SegmentKind, _ duration: Double) {
        self.kind = kind
        self.duration = duration
    }
}

/// How transmitted lines map onto picture rows.
public enum RowLayout: Sendable, Hashable {
    /// One transmitted line per picture row.
    case single
    /// One transmitted line drawn as two identical rows (Robot 24, B/W 8/12, Martin 3/4, Scottie 3/4).
    case doubled
    /// One transmitted line carries two rows with separate luminance and shared chroma (PD, MP, MN).
    case pairedLuma
}

public enum ColorEncoding: Sendable, Hashable {
    case rgb
    /// ITU-R BT.601 studio range Y/Cb/Cr, as MMSSTV and QSSTV use.
    case ycbcr
    /// Studio-range luminance only.
    case grayStudio
    /// Full-range luminance (FAX480).
    case grayFull
}

public enum ModeFamily: String, Sendable, CaseIterable {
    case robot = "Robot"
    case blackAndWhite = "B/W"
    case martin = "Martin"
    case scottie = "Scottie"
    case wraase = "Wraase SC2"
    case pd = "PD"
    case pasokon = "Pasokon"
    case mmsstvMR = "MMSSTV MR"
    case mmsstvMP = "MMSSTV MP"
    case mmsstvML = "MMSSTV ML"
    case narrow = "MMSSTV Narrow"
    case avt = "AVT"
    case fax = "FAX"
}

/// Complete description of an SSTV mode: picture geometry, frequencies and line timing.
public struct SSTVMode: Sendable, Hashable, Identifiable {
    public let id: SSTVModeID
    public let name: String
    public let shortName: String
    public let family: ModeFamily
    public let vis: VISCode
    /// Picture width in pixels.
    public let width: Int
    /// Number of transmitted scan lines.
    public let lineCount: Int
    public let rowLayout: RowLayout
    public let colorEncoding: ColorEncoding
    public let syncFrequency: Double
    public let blackFrequency: Double
    public let whiteFrequency: Double
    /// Segments sent once after the VIS, before line 0 (for example the Scottie starting sync).
    public let header: [Segment]
    /// Segments of one scan line.
    public let line: [Segment]
    /// Whether every line carries a sync pulse (false for AVT).
    public let hasLineSync: Bool
    /// Whether the receiver may start this mode from sync pulses alone (no VIS).
    public let syncAutoDetect: Bool

    /// Picture height in rows.
    public var height: Int { rowLayout == .single ? lineCount : lineCount * 2 }
    /// Line period in milliseconds.
    public var linePeriod: Double { line.reduce(0) { $0 + $1.duration } }
    /// Header duration in milliseconds.
    public var headerDuration: Double { header.reduce(0) { $0 + $1.duration } }
    /// Duration of the picture (header plus all lines) in seconds.
    public var imageDuration: Double { (headerDuration + linePeriod * Double(lineCount)) / 1000 }

    /// Offset of the first sync segment from the start of the line, in milliseconds.
    public var syncOffset: Double {
        var t = 0.0
        for s in line {
            if case .sync = s.kind { return t }
            t += s.duration
        }
        return 0
    }

    /// Duration of the line's sync pulse in milliseconds (0 when the mode has none).
    public var syncDuration: Double {
        for s in line { if case .sync = s.kind { return s.duration } }
        return 0
    }

    public var isNarrow: Bool { family == .narrow }

    public var isColor: Bool {
        colorEncoding == .rgb || colorEncoding == .ycbcr
    }

    public var visDisplay: String { vis.displayString }

    public var resolutionString: String { "\(width)×\(height)" }

    public var durationString: String {
        let s = Int(imageDuration.rounded())
        return s >= 60 ? String(format: "%d:%02d", s / 60, s % 60) : "\(s) s"
    }

    public static func == (lhs: SSTVMode, rhs: SSTVMode) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Mode catalog

extension SSTVMode {
    private static let standardSync = 1200.0
    private static let black = 1500.0
    private static let white = 2300.0
    private static let narrowSync = 1900.0
    private static let narrowBlack = 2044.0
    private static let narrowWhite = 2300.0

    private static func make(
        _ id: SSTVModeID, _ name: String, _ short: String, _ family: ModeFamily, vis: VISCode,
        width: Int, lines: Int, layout: RowLayout = .single, color: ColorEncoding,
        narrow: Bool = false, header: [Segment] = [], line: [Segment],
        hasLineSync: Bool = true, autoDetect: Bool = true
    ) -> SSTVMode {
        SSTVMode(
            id: id, name: name, shortName: short, family: family, vis: vis,
            width: width, lineCount: lines, rowLayout: layout, colorEncoding: color,
            syncFrequency: narrow ? narrowSync : standardSync,
            blackFrequency: narrow ? narrowBlack : black,
            whiteFrequency: narrow ? narrowWhite : white,
            header: header, line: line, hasLineSync: hasLineSync, syncAutoDetect: autoDetect)
    }

    // Line builders. Timings follow MMSSTV's transmitter, which is the de facto
    // reference for interoperability; Martin 3/4, Scottie 3/4 and B/W 24 follow
    // the N7CXI/KB4YZ descriptions.

    private static func martinLine(_ scan: Double) -> [Segment] {
        [Segment(.sync, 4.862), Segment(.tone(black), 0.572),
         Segment(.scan(.green), scan), Segment(.tone(black), 0.572),
         Segment(.scan(.blue), scan), Segment(.tone(black), 0.572),
         Segment(.scan(.red), scan), Segment(.tone(black), 0.572)]
    }

    private static func scottieLine(_ scan: Double) -> [Segment] {
        [Segment(.tone(black), 1.5), Segment(.scan(.green), scan),
         Segment(.tone(black), 1.5), Segment(.scan(.blue), scan),
         Segment(.sync, 9.0), Segment(.tone(black), 1.5),
         Segment(.scan(.red), scan)]
    }

    private static func sc2Line(sync: Double, scan: Double) -> [Segment] {
        [Segment(.sync, sync), Segment(.tone(black), 0.5),
         Segment(.scan(.red), scan), Segment(.scan(.green), scan), Segment(.scan(.blue), scan)]
    }

    private static func pdLine(_ scan: Double) -> [Segment] {
        [Segment(.sync, 20.0), Segment(.tone(black), 2.08),
         Segment(.scan(.luma), scan), Segment(.scan(.chromaR), scan),
         Segment(.scan(.chromaB), scan), Segment(.scan(.luma2), scan)]
    }

    private static func pasokonLine(sync: Double, porch: Double, scan: Double) -> [Segment] {
        [Segment(.sync, sync), Segment(.tone(black), porch),
         Segment(.scan(.red), scan), Segment(.tone(black), porch),
         Segment(.scan(.green), scan), Segment(.tone(black), porch),
         Segment(.scan(.blue), scan), Segment(.tone(black), porch)]
    }

    private static func mrLine(_ scan: Double) -> [Segment] {
        [Segment(.sync, 9.0), Segment(.tone(black), 1.0),
         Segment(.scan(.luma), scan), Segment(.hold, 0.1),
         Segment(.scan(.chromaR), scan / 2), Segment(.hold, 0.1),
         Segment(.scan(.chromaB), scan / 2), Segment(.hold, 0.1)]
    }

    private static func mpLine(_ scan: Double) -> [Segment] {
        [Segment(.sync, 9.0), Segment(.tone(black), 1.0),
         Segment(.scan(.luma), scan), Segment(.scan(.chromaR), scan),
         Segment(.scan(.chromaB), scan), Segment(.scan(.luma2), scan)]
    }

    private static func mnLine(_ scan: Double) -> [Segment] {
        [Segment(.sync, 9.0), Segment(.tone(narrowBlack), 1.0),
         Segment(.scan(.luma), scan), Segment(.scan(.chromaR), scan),
         Segment(.scan(.chromaB), scan), Segment(.scan(.luma2), scan)]
    }

    private static func mcLine(_ scan: Double) -> [Segment] {
        [Segment(.sync, 8.0), Segment(.tone(narrowBlack), 0.5),
         Segment(.scan(.red), scan), Segment(.scan(.green), scan), Segment(.scan(.blue), scan)]
    }

    private static func bwLine(sync: Double, scan: Double) -> [Segment] {
        [Segment(.sync, sync), Segment(.tone(black), sync / 3), Segment(.scan(.luma), scan)]
    }

    public static let all: [SSTVMode] = [
        // Robot
        make(.robot36, "Robot 36", "R36", .robot, vis: .standard(0x88), width: 320, lines: 240, color: .ycbcr,
             line: [Segment(.sync, 9.0), Segment(.tone(black), 3.0), Segment(.scan(.luma), 88.0),
                    Segment(.parityTone(even: black, odd: white), 4.5), Segment(.tone(1900), 1.5),
                    Segment(.scan(.chromaAlternating), 44.0)]),
        make(.robot72, "Robot 72", "R72", .robot, vis: .standard(0x0C), width: 320, lines: 240, color: .ycbcr,
             line: [Segment(.sync, 9.0), Segment(.tone(black), 3.0), Segment(.scan(.luma), 138.0),
                    Segment(.tone(black), 4.5), Segment(.tone(1900), 1.5), Segment(.scan(.chromaR), 69.0),
                    Segment(.tone(white), 4.5), Segment(.tone(1900), 1.5), Segment(.scan(.chromaB), 69.0)]),
        make(.robot24, "Robot 24", "R24", .robot, vis: .standard(0x84), width: 320, lines: 120, layout: .doubled, color: .ycbcr,
             line: [Segment(.sync, 6.0), Segment(.tone(black), 2.0), Segment(.scan(.luma), 92.0),
                    Segment(.tone(black), 3.0), Segment(.tone(1900), 1.0), Segment(.scan(.chromaR), 46.0),
                    Segment(.tone(white), 3.0), Segment(.tone(1900), 1.0), Segment(.scan(.chromaB), 46.0)]),
        make(.bw8, "B/W 8", "BW8", .blackAndWhite, vis: .standard(0x82), width: 320, lines: 120, layout: .doubled,
             color: .grayStudio, line: bwLine(sync: 6.0, scan: 58.89709)),
        make(.bw12, "B/W 12", "BW12", .blackAndWhite, vis: .standard(0x86), width: 320, lines: 120, layout: .doubled,
             color: .grayStudio, line: bwLine(sync: 6.0, scan: 92.0)),
        make(.bw24, "B/W 24", "BW24", .blackAndWhite, vis: .standard(0x0A), width: 320, lines: 240,
             color: .grayStudio, line: bwLine(sync: 6.0, scan: 92.0), autoDetect: false),

        // Martin
        make(.martin1, "Martin 1", "M1", .martin, vis: .standard(0xAC), width: 320, lines: 256, color: .rgb,
             line: martinLine(146.432)),
        make(.martin2, "Martin 2", "M2", .martin, vis: .standard(0x28), width: 320, lines: 256, color: .rgb,
             line: martinLine(73.216)),
        make(.martin3, "Martin 3", "M3", .martin, vis: .standard(0x24), width: 320, lines: 128, layout: .doubled,
             color: .rgb, line: martinLine(146.432), autoDetect: false),
        make(.martin4, "Martin 4", "M4", .martin, vis: .standard(0xA0), width: 320, lines: 128, layout: .doubled,
             color: .rgb, line: martinLine(73.216), autoDetect: false),

        // Scottie
        make(.scottie1, "Scottie 1", "S1", .scottie, vis: .standard(0x3C), width: 320, lines: 256, color: .rgb,
             header: [Segment(.sync, 9.0)], line: scottieLine(138.24)),
        make(.scottie2, "Scottie 2", "S2", .scottie, vis: .standard(0xB8), width: 320, lines: 256, color: .rgb,
             header: [Segment(.sync, 9.0)], line: scottieLine(88.064)),
        make(.scottieDX, "Scottie DX", "SDX", .scottie, vis: .standard(0xCC), width: 320, lines: 256, color: .rgb,
             header: [Segment(.sync, 9.0)], line: scottieLine(345.6)),
        make(.scottie3, "Scottie 3", "S3", .scottie, vis: .standard(0xB4), width: 320, lines: 128, layout: .doubled,
             color: .rgb, header: [Segment(.sync, 9.0)], line: scottieLine(138.24), autoDetect: false),
        make(.scottie4, "Scottie 4", "S4", .scottie, vis: .standard(0x30), width: 320, lines: 128, layout: .doubled,
             color: .rgb, header: [Segment(.sync, 9.0)], line: scottieLine(88.064), autoDetect: false),

        // Wraase SC2
        make(.sc2_60, "Wraase SC2-60", "SC2-60", .wraase, vis: .standard(0xBB), width: 320, lines: 256, color: .rgb,
             line: sc2Line(sync: 5.5006, scan: 78.128)),
        make(.sc2_120, "Wraase SC2-120", "SC2-120", .wraase, vis: .standard(0x3F), width: 320, lines: 256, color: .rgb,
             line: sc2Line(sync: 5.52248, scan: 156.5)),
        make(.sc2_180, "Wraase SC2-180", "SC2-180", .wraase, vis: .standard(0xB7), width: 320, lines: 256, color: .rgb,
             line: sc2Line(sync: 5.5437, scan: 235.0)),

        // PD
        make(.pd50, "PD 50", "PD50", .pd, vis: .standard(0xDD), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, line: pdLine(91.52)),
        make(.pd90, "PD 90", "PD90", .pd, vis: .standard(0x63), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, line: pdLine(170.24)),
        make(.pd120, "PD 120", "PD120", .pd, vis: .standard(0x5F), width: 640, lines: 248, layout: .pairedLuma,
             color: .ycbcr, line: pdLine(121.6)),
        make(.pd160, "PD 160", "PD160", .pd, vis: .standard(0xE2), width: 512, lines: 200, layout: .pairedLuma,
             color: .ycbcr, line: pdLine(195.584)),
        make(.pd180, "PD 180", "PD180", .pd, vis: .standard(0x60), width: 640, lines: 248, layout: .pairedLuma,
             color: .ycbcr, line: pdLine(183.04)),
        make(.pd240, "PD 240", "PD240", .pd, vis: .standard(0xE1), width: 640, lines: 248, layout: .pairedLuma,
             color: .ycbcr, line: pdLine(244.48)),
        make(.pd290, "PD 290", "PD290", .pd, vis: .standard(0xDE), width: 800, lines: 308, layout: .pairedLuma,
             color: .ycbcr, line: pdLine(228.8)),

        // Pasokon
        make(.p3, "Pasokon P3", "P3", .pasokon, vis: .standard(0x71), width: 640, lines: 496, color: .rgb,
             line: pasokonLine(sync: 5.208, porch: 1.042, scan: 133.333)),
        make(.p5, "Pasokon P5", "P5", .pasokon, vis: .standard(0x72), width: 640, lines: 496, color: .rgb,
             line: pasokonLine(sync: 7.813, porch: 1.562375, scan: 200.0)),
        make(.p7, "Pasokon P7", "P7", .pasokon, vis: .standard(0xF3), width: 640, lines: 496, color: .rgb,
             line: pasokonLine(sync: 10.417, porch: 2.083, scan: 266.667)),

        // MMSSTV MR
        make(.mr73, "MR 73", "MR73", .mmsstvMR, vis: .extended(0x4523), width: 320, lines: 256, color: .ycbcr,
             line: mrLine(138.0)),
        make(.mr90, "MR 90", "MR90", .mmsstvMR, vis: .extended(0x4623), width: 320, lines: 256, color: .ycbcr,
             line: mrLine(171.0)),
        make(.mr115, "MR 115", "MR115", .mmsstvMR, vis: .extended(0x4923), width: 320, lines: 256, color: .ycbcr,
             line: mrLine(220.0)),
        make(.mr140, "MR 140", "MR140", .mmsstvMR, vis: .extended(0x4A23), width: 320, lines: 256, color: .ycbcr,
             line: mrLine(269.0)),
        make(.mr175, "MR 175", "MR175", .mmsstvMR, vis: .extended(0x4C23), width: 320, lines: 256, color: .ycbcr,
             line: mrLine(337.0)),

        // MMSSTV MP
        make(.mp73, "MP 73", "MP73", .mmsstvMP, vis: .extended(0x2523), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, line: mpLine(140.0)),
        make(.mp115, "MP 115", "MP115", .mmsstvMP, vis: .extended(0x2923), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, line: mpLine(223.0)),
        make(.mp140, "MP 140", "MP140", .mmsstvMP, vis: .extended(0x2A23), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, line: mpLine(270.0)),
        make(.mp175, "MP 175", "MP175", .mmsstvMP, vis: .extended(0x2C23), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, line: mpLine(340.0)),

        // MMSSTV ML
        make(.ml180, "ML 180", "ML180", .mmsstvML, vis: .extended(0x8523), width: 640, lines: 496, color: .ycbcr,
             line: mrLine(176.5)),
        make(.ml240, "ML 240", "ML240", .mmsstvML, vis: .extended(0x8623), width: 640, lines: 496, color: .ycbcr,
             line: mrLine(236.5)),
        make(.ml280, "ML 280", "ML280", .mmsstvML, vis: .extended(0x8923), width: 640, lines: 496, color: .ycbcr,
             line: mrLine(277.5)),
        make(.ml320, "ML 320", "ML320", .mmsstvML, vis: .extended(0x8A23), width: 640, lines: 496, color: .ycbcr,
             line: mrLine(317.5)),

        // MMSSTV narrow
        make(.mn73, "MN 73 (MP73-N)", "MN73", .narrow, vis: .narrow(0x02), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, narrow: true, line: mnLine(140.0), autoDetect: false),
        make(.mn110, "MN 110 (MP110-N)", "MN110", .narrow, vis: .narrow(0x04), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, narrow: true, line: mnLine(212.0), autoDetect: false),
        make(.mn140, "MN 140 (MP140-N)", "MN140", .narrow, vis: .narrow(0x05), width: 320, lines: 128, layout: .pairedLuma,
             color: .ycbcr, narrow: true, line: mnLine(270.0), autoDetect: false),
        make(.mc110, "MC 110 (MC110-N)", "MC110", .narrow, vis: .narrow(0x14), width: 320, lines: 256,
             color: .rgb, narrow: true, line: mcLine(140.0), autoDetect: false),
        make(.mc140, "MC 140 (MC140-N)", "MC140", .narrow, vis: .narrow(0x15), width: 320, lines: 256,
             color: .rgb, narrow: true, line: mcLine(180.0), autoDetect: false),
        make(.mc180, "MC 180 (MC180-N)", "MC180", .narrow, vis: .narrow(0x16), width: 320, lines: 256,
             color: .rgb, narrow: true, line: mcLine(232.0), autoDetect: false),

        // AVT 90: RGB, no line sync. Timing comes from the digital header.
        make(.avt90, "AVT 90", "AVT90", .avt, vis: .avt(0x44), width: 320, lines: 240, color: .rgb,
             line: [Segment(.scan(.red), 125.0), Segment(.scan(.green), 125.0), Segment(.scan(.blue), 125.0)],
             hasLineSync: false, autoDetect: false),

        // FAX480 (QSSTV compatible): no VIS, 5 s phasing preamble, 512 px B/W.
        make(.fax480, "FAX480", "FAX480", .fax, vis: .none, width: 512, lines: 500, color: .grayFull,
             line: [Segment(.sync, 5.12), Segment(.scan(.luma), 262.146)]),
    ]

    private static let byID: [SSTVModeID: SSTVMode] = {
        var d: [SSTVModeID: SSTVMode] = [:]
        for m in all { d[m.id] = m }
        return d
    }()

    public static func mode(for id: SSTVModeID) -> SSTVMode {
        guard let m = byID[id] else { fatalError("Missing mode definition for \(id)") }
        return m
    }

    /// Look up a mode by its standard 8-bit VIS value (as transmitted, parity included).
    public static func mode(standardVIS code: UInt8) -> SSTVMode? {
        all.first {
            switch $0.vis {
            case .standard(let v), .avt(let v): return v == code
            default: return false
            }
        }
    }

    public static func mode(extendedVIS code: UInt16) -> SSTVMode? {
        all.first { if case .extended(let v) = $0.vis { return v == code } else { return false } }
    }

    public static func mode(narrowCode code: UInt8) -> SSTVMode? {
        all.first { if case .narrow(let v) = $0.vis { return v == code } else { return false } }
    }

    /// Find a mode by short name, long name or identifier (case-insensitive).
    public static func find(_ text: String) -> SSTVMode? {
        let t = text.lowercased().replacingOccurrences(of: " ", with: "")
        return all.first {
            $0.shortName.lowercased() == t
                || $0.id.rawValue.lowercased() == t
                || $0.name.lowercased().replacingOccurrences(of: " ", with: "") == t
        }
    }
}
