import Foundation

/// The US counties that count for USA-CA, by state. The list comes from the Census and is close
/// to, not the same as, the award's official one, so totals are a guide.
struct CountyDatabase: Sendable {
    private let names: [String: [String]]
    private let spelling: [String: [String: String]]

    /// Lines of "ST,County"; "#" starts a comment.
    init(text: String) {
        var spelling: [String: [String: String]] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.trimmed.hasPrefix("#") {
            let pair = line.split(separator: ",", maxSplits: 1).map(\.trimmed)
            guard pair.count == 2, pair[0].count == 2 else { continue }
            let key = CountyName.key(pair[1])
            // A county listed twice must not raise the state's target.
            guard !key.isEmpty, spelling[pair[0].uppercased()]?[key] == nil else { continue }
            spelling[pair[0].uppercased(), default: [:]][key] = pair[1]
        }
        self.spelling = spelling
        names = spelling.mapValues { $0.values.sorted { $0.uppercased() < $1.uppercased() } }
    }

    var states: [String] { names.keys.sorted() }
    var total: Int { names.values.reduce(0) { $0 + $1.count } }
    /// A state's counties in order; empty for an unknown state.
    func counties(in state: String) -> [String] { names[state.uppercased()] ?? [] }

    /// The list's own spelling of a county; nil when that state has no such county.
    func canonicalName(state: String?, county: String?) -> String? {
        state.flatMap { spelling[$0.uppercased()]?[CountyName.key(county)] }
    }

    struct Placement: Hashable, Sendable {
        var state: String
        var county: String
    }

    /// The county a contact counts for. `state` is what `UsStateResolver` made of the contact, so
    /// that USA-CA and WAS agree; nil means it is not a US contact. A misspelt county is nil,
    /// never a guess at its neighbour.
    func placement(_ q: Qso, state: String?) -> Placement? {
        guard let state, !SatelliteContact.isSatellite(q),
              let raw = q.station?.county?.nonBlank ?? q.adifExtra.trimmed("CNTY"),
              // The "ST," prefix is dropped: where it disagrees with the state, the state wins.
              let name = canonicalName(state: state, county: CountyName.split(raw).county)
        else { return nil }
        return Placement(state: state, county: name)
    }

    /// A card or eQSL confirms a county. LoTW does not: it seldom carries the county.
    static func isConfirmed(_ q: Qso) -> Bool {
        ConfirmationPolicy.card(q) || ConfirmationPolicy.received(q.qsl?.eqsl?.rcvd)
    }
}

enum CountyName {
    /// "MN,Hennepin" to its state and name. Only two letters before the comma are a state.
    static func split(_ raw: String?) -> (state: String?, county: String) {
        let value = (raw ?? "").trimmed
        guard let comma = value.firstIndex(of: ",") else { return (nil, value) }
        let state = String(value[..<comma]).trimmed, county = String(value[value.index(after: comma)...]).trimmed
        guard state.count == 2, state.allSatisfy(\.isLetter), !county.isEmpty else { return (nil, value) }
        return (state.uppercased(), county)
    }

    /// What two spellings of one county share: no case, punctuation or "County". A misspelling
    /// stays different, so that it shows up instead of counting for the wrong place.
    static func key(_ name: String?) -> String {
        var value = (name ?? "").trimmed.lowercased()
        // Longest first, and only one of them comes off.
        for kind in ["census area", "city and borough", "borough", "parish", "county", "municipality"]
        where value.hasSuffix(" " + kind) && value.count > kind.count + 1 {
            value.removeLast(kind.count + 1)
            break
        }
        return value.filter { $0.isASCIILetter || $0.isASCIIDigit }
    }
}

/// Whether a contact went through a satellite, and which one. The QSO has no field for it; ADIF's
/// PROP_MODE and SAT_NAME are among its extra fields.
enum SatelliteContact {
    /// A named satellite is enough: some programs leave PROP_MODE out.
    static func isSatellite(_ q: Qso) -> Bool {
        "SAT".equalsIgnoringCase(q.adifExtra.trimmed("PROP_MODE")) || name(q) != nil
    }
    static func name(_ q: Qso) -> String? { q.adifExtra.trimmed("SAT_NAME")?.uppercased() }
}

private extension Substring {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
