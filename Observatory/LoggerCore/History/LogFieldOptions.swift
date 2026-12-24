import Foundation

/// The bands and modes offered for a contact, and the order lists show them in.
enum LogFieldOptions {
    static let bands = ["2200m", "630m", "160m", "80m", "60m", "40m", "30m", "20m", "17m", "15m", "12m", "10m", "6m", "4m",
                        "2m", "1.25m", "70cm", "33cm", "23cm", "13cm", "9cm", "6cm", "3cm"]
    /// Not every ADIF mode: `choices` keeps one that is missing.
    static let modes = ["SSB", "USB", "LSB", "CW", "AM", "FM", "FT8", "FT4", "JT65", "JT9", "JS8", "MFSK", "Q65", "MSK144",
                        "RTTY", "PSK31", "PSK", "OLIVIA", "HELL", "SSTV", "PKT", "DATA", "DIGITALVOICE", "FREEDV"]

    private static let bandRanks = Dictionary(uniqueKeysWithValues: bands.enumerated().map { ($1, $0) })

    /// Longest wavelength first; an unknown band comes last.
    static func bandRank(_ band: String) -> Int { bandRanks[band.trimmed.lowercased()] ?? bands.count }

    /// What a menu shows for a stored value: the known spelling when it is one we know, else the
    /// value itself as an extra choice. An unfamiliar mode is still the truth about that contact.
    static func choices(_ known: [String], stored: String) -> (value: String, options: [String]) {
        guard let stored = stored.nonBlank else { return ("", known) }
        if let match = known.first(where: { $0.equalsIgnoringCase(stored) }) { return (match, known) }
        return (stored, [stored] + known)
    }

    /// The bands in the log. Taken from the contacts, so no band can be logged and impossible to
    /// filter for.
    static func bands(in log: [Qso]) -> [String] {
        ordered(Set(log.lazy.map(\.band)).compactMap { $0.nonBlank?.lowercased() }, like: bands)
    }

    static func modes(in log: [Qso]) -> [String] {
        ordered(Set(log.lazy.map(\.mode)).compactMap { $0.nonBlank?.uppercased() }, like: modes)
    }

    private static func ordered(_ values: [String], like known: [String]) -> [String] {
        func rank(_ v: String) -> Int { known.firstIndex(of: v) ?? known.count }
        return Set(values).sorted { (rank($0), $0) < (rank($1), $1) }
    }
}
