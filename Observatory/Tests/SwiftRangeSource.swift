import Foundation

/// Reads a control's range, step and fallback default out of a Swift view's source text.
///
/// The Settings panes and panels declare their ranges inline in `body` (`SettingsNumberField`,
/// `PanelSliderRow`), so there is no runtime metadata to query. The range tests scan the source
/// instead and compare what the views declare with what the engine's C++ clamps accept.
/// A control that moves, or a range that is edited, shows up as a test failure either way.
enum SwiftRangeSource {
    struct Found: Equatable {
        var lo: Double
        var hi: Double
        var step: Double
        /// The fallback literal in `pageInt("key", 25)`; nil when the control binds an engine value.
        var fallback: Double?
    }

    /// The Observatory package directory, found from this file's path.
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    static func source(_ relativePath: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private static let number = #"-?[0-9][0-9_]*(?:\.[0-9_]+)?"#

    private static func value(_ text: Substring) -> Double? {
        Double(text.replacingOccurrences(of: "_", with: ""))
    }

    /// The first control whose source mentions `anchor` (a string literal such as `"cw.pitchHz"`,
    /// quotes included) followed by `range:` or `in:` with `lo...hi`. The search does not cross
    /// into the next control.
    static func find(anchor: String, in relativePath: String) -> Found? {
        guard let text = source(relativePath) else { return nil }
        let guardAgainstNext = #"(?:(?!SettingsNumberField\(|PanelSliderRow\(|dbRow\()[\s\S]){0,450}?"#
        let pattern = NSRegularExpression.escapedPattern(for: anchor)
            + #"(?:,\s*("# + number + #")\))?"#
            + guardAgainstNext
            + #"(?:range|in): ("# + number + #")\.\.\.("# + number + #")([^\n]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> Substring? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : Substring(ns.substring(with: r))
        }
        guard let lo = group(2).flatMap(value), let hi = group(3).flatMap(value) else { return nil }
        var step = 1.0
        if let tail = group(4),
           let s = tail.range(of: #"step: ("# + number + ")", options: .regularExpression) {
            let literal = tail[s].dropFirst("step: ".count)
            step = value(literal) ?? 1
        }
        return Found(lo: lo, hi: hi, step: step, fallback: group(1).flatMap(value))
    }
}
