import Foundation

/// The S-Meter card's faces that Lyra Glass can draw. The numbers are the engine's own (src/meter_styles.h); the
/// other faces were drawn by the Qt windows and went with them.
enum MeterCardStyle: Int, CaseIterable, Sendable {
    case arc = 0, bar = 1, ladder = 2

    nonisolated init(engine: Int) { self = Self(rawValue: engine) ?? .arc }

    var title: String {
        switch self {
        case .arc: "Horizon Arc"
        case .bar: "Plasma Bar"
        case .ladder: "Vertical Ladder"
        }
    }
}

/// What the engine's meter shows now, following Settings > Meters: the source, face, readouts and held peaks. There is
/// none until the operator picks a face, and the card is then the S reading it always was.
struct MeterCardReading: Equatable, Sendable {
    struct Mark: Equatable, Sendable { var position: Double, label: String, major: Bool }
    struct Row: Equatable, Sendable { var label: String, value: String, level: Double, danger: Double }

    var style = MeterCardStyle.arc
    /// `MeterModel::Source`.
    var source = 0
    /// All along the scale, 0...1. `most` is the slow high-water mark, nil while that is off.
    var level = 0.0
    var peak = 0.0
    var most: Double?
    /// Where the scale turns red.
    var danger = 1.0
    var text = "\u{2014}"
    /// The small readouts under it.
    var lines: [String] = []
    var marks: [Mark] = []
    var rows: [Row] = []

    nonisolated init() {}

    /// The bridge's "meterCard.reading"; nil when no face is picked.
    nonisolated init?(_ v: SettingValue?) {
        guard let v, let style = v["style"]?.intValue else { return nil }
        self.style = MeterCardStyle(engine: style)
        source = v["source"]?.intValue ?? 0
        level = Self.unit(v["level"])
        peak = Self.unit(v["peak"])
        most = v["maxPeakOn"]?.boolValue == true ? Self.unit(v["maxPeak"]) : nil
        danger = v["danger"] == nil ? 1 : Self.unit(v["danger"])
        text = Self.text(v["text"]) ?? "\u{2014}"
        lines = ["dbm", "second", "third"].compactMap { Self.text(v[$0]) }.filter { $0 != "\u{2014}" }
        marks = (v["marks"]?.listValue ?? []).compactMap { m in
            Self.text(m["label"]).map { Mark(position: Self.unit(m["pos"]), label: $0, major: m["major"]?.boolValue ?? false) }
        }
        rows = (v["rows"]?.listValue ?? []).compactMap { r in
            Self.text(r["label"]).map { Row(label: $0, value: Self.text(r["value"]).map(Self.bare) ?? "\u{2014}", level: Self.unit(r["level"]), danger: Self.unit(r["danger"])) }
        }
    }

    /// The card on a meter tick, from the bridge's "meterCard.levels", which leaves the marks out: they are kept from
    /// `last` while its source and face are the same. `full` is the whole "meterCard.reading".
    nonisolated static func tick(after last: MeterCardReading, _ levels: SettingValue?, full: () -> SettingValue?) -> MeterCardReading? {
        guard var now = MeterCardReading(levels) else { return nil }
        guard now.style == last.style, now.source == last.source else { return MeterCardReading(full()) }
        now.marks = last.marks
        return now
    }

    /// The same meter with nothing on it, for a radio that is not answering.
    nonisolated var quiet: MeterCardReading {
        var m = self
        (m.level, m.peak, m.text, m.lines) = (0, 0, "\u{2014}", [])
        if m.most != nil { m.most = 0 }
        for i in m.rows.indices { (m.rows[i].value, m.rows[i].level) = ("\u{2014}", 0) }
        return m
    }

    /// The source, for the card. The S-meter says so itself ("S9").
    nonisolated var name: String {
        switch source {
        case 1: "Power"
        case 2: "SWR"
        case 3: "PA current"
        case 4: "Supply"
        case 5: "Temperature"
        case 6: "ALC gain"
        case 7: "Mic"
        case 8: "Leveler gain"
        case 9: "Leveler"
        case 13: "ALC"
        case 14: "ALC sum"
        default: ""
        }
    }

    private nonisolated static func unit(_ v: SettingValue?) -> Double {
        guard let d = v?.doubleValue, d.isFinite else { return 0 }
        return min(max(d, 0), 1)
    }

    /// "ALC G 1.0 dB" without the name, which its row has already: from the first word with a figure in it, or the dash.
    private nonisolated static func bare(_ text: String) -> String {
        let words = text.split(separator: " ")
        guard let first = words.firstIndex(where: { $0 == "\u{2014}" || $0.contains(where: \.isNumber) }) else { return text }
        return words[first...].joined(separator: " ")
    }

    private nonisolated static func text(_ v: SettingValue?) -> String? {
        guard let s = v?.stringValue, !s.isEmpty else { return nil }
        return s
    }
}
