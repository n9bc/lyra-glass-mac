import Foundation

/// What was done to one field of an imported record.
struct AdifFieldIssue: Equatable, Sendable {
    enum Action: String, Sendable {
        /// Rewritten to the canonical spelling with no loss of meaning.
        case corrected
        /// Not a value this app knows: stored as it came, and shown for review.
        case flagged
    }
    /// "band" or "mode".
    var field: String
    var original: String
    /// What was stored; the original when flagged.
    var result: String
    var action: Action
    var note: String
}

/// Canonical spellings for band and mode. A rewrite must lose nothing: band case is safe, and a
/// mode is rewritten only when its spelling has one meaning. Anything else is kept and flagged.
enum AdifFieldNormalizer {
    /// ADIF modes, plus the submodes programs write into MODE. Permissive on purpose: accepting
    /// an odd but real mode costs nothing, and "correcting" one loses data.
    private static let modes: Set<String> = [
        "AM", "ARDOP", "ATV", "C4FM", "CHIP", "CLO", "CONTESTI", "CW", "DIGITALVOICE",
        "DOMINO", "DYNAMIC", "FAX", "FM", "FREEDV", "FSK441", "FT4", "FT8", "HELL",
        "ISCAT", "JS8", "JT4", "JT6M", "JT9", "JT44", "JT65", "JT65B", "JT65C",
        "MFSK", "MSK144", "MT63", "OLIVIA", "OPERA", "PAC", "PAX", "PKT", "PSK",
        "PSK31", "PSK63", "PSK125", "PSK2K", "Q65", "QRA64", "ROS", "RTTY", "RTTYM",
        "SSB", "SSTV", "T10", "THOR", "THRB", "TOR", "V4", "VOI", "WINMOR", "WSPR",
        "VARA HF", "VARA FM", "VARA SATELLITE",
        "USB", "LSB",
    ]

    /// Spellings with exactly one meaning. Truncations ("FT2", "PSK3") are not here: the guess
    /// would be ours, not the operator's.
    private static let modeAliases = ["PH": "SSB", "PHONE": "SSB", "SSB/USB": "SSB", "SSB/LSB": "SSB"]

    static let bands = [
        "2200m", "630m", "160m", "80m", "60m", "40m", "30m", "20m", "17m", "15m",
        "12m", "10m", "6m", "4m", "2m", "1.25m", "70cm", "33cm", "23cm", "13cm",
        "9cm", "6cm", "3cm", "1.25cm",
    ]
    private static let bandLookup = Dictionary(uniqueKeysWithValues: bands.map { ($0, $0) })

    static func normalizeBand(_ band: String?) -> (value: String?, issue: AdifFieldIssue?) {
        guard let raw = band?.nonBlank else { return (band, nil) }
        if let canonical = bandLookup[raw.lowercased()] {
            if canonical == raw { return (canonical, nil) }
            return (canonical, AdifFieldIssue(
                field: "band", original: raw, result: canonical, action: .corrected,
                note: "Band case normalised to '\(canonical)'. ADIF treats band as case-insensitive, "
                    + "so this is the same band spelled differently."))
        }
        return (raw, AdifFieldIssue(field: "band", original: raw, result: raw, action: .flagged,
                                    note: "'\(raw)' is not a band this app recognises. Stored unchanged."))
    }

    static func normalizeMode(_ mode: String?) -> (value: String?, issue: AdifFieldIssue?) {
        guard let raw = mode?.nonBlank else { return (mode, nil) }
        let upper = raw.uppercased()
        if let mapped = modeAliases[upper] {
            return (mapped, AdifFieldIssue(field: "mode", original: raw, result: mapped, action: .corrected,
                                           note: "'\(raw)' is not an ADIF mode; it means \(mapped) and was stored as such."))
        }
        if modes.contains(upper) {
            if upper == raw { return (upper, nil) }
            return (upper, AdifFieldIssue(field: "mode", original: raw, result: upper, action: .corrected,
                                          note: "Mode case normalised to '\(upper)'."))
        }
        return (raw, AdifFieldIssue(field: "mode", original: raw, result: raw, action: .flagged,
                                    note: "'\(raw)' is not a mode the ADIF enumeration defines. Stored unchanged — "
                                        + "check the source log, it may be a truncated field."))
    }

    static func isKnownMode(_ mode: String?) -> Bool {
        guard let m = mode?.nonBlank?.uppercased() else { return false }
        return modes.contains(m) || modeAliases[m] != nil
    }

    static func isKnownBand(_ band: String?) -> Bool {
        guard let b = band?.nonBlank else { return false }
        return bandLookup[b.lowercased()] != nil
    }

    /// The spelling identity comparisons use: the canonical band, else the upper-cased original.
    static func canonicalBandKey(_ band: String?) -> String {
        guard let raw = band?.nonBlank else { return "" }
        return bandLookup[raw.lowercased()] ?? raw.uppercased()
    }
}
