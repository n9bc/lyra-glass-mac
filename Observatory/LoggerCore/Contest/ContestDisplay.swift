import Foundation

/// How fast contacts are being made.
struct ContestRates: Equatable, Sendable {
    /// Contacts in the last 60 minutes.
    var lastHour = 0
    /// Per hour over the last ten contacts.
    var lastTen = 0.0
    /// Per hour since the start, without the duplicates.
    var average = 0
    /// Since the start: "4:07" or "1:04:07".
    var elapsed = "0:00"

    /// `times` are the times of the contacts made by now, oldest first and without the duplicates (`ContestRateLog.rates`).
    init(times: some RandomAccessCollection<Date>, qsos: Int, startedAt: Date, now: Date) {
        // From the newest back, as this is done every second.
        lastHour = times.reversed().prefix { now.timeIntervalSince($0) <= 3600 }.count
        let recent = times.suffix(10)
        if recent.count >= 2 {
            // Up to now, not to the last contact, so the rate falls while nothing is logged.
            let hours = now.timeIntervalSince(recent.first!) / 3600
            if hours > 0.0005 { lastTen = (Double(recent.count) / hours * 10).rounded() / 10 }
        }
        let seconds = max(0, now.timeIntervalSince(startedAt))
        // The first half minute would show a wild number.
        if seconds > 30 { average = Int((Double(qsos) / (seconds / 3600)).rounded()) }
        let s = Int(seconds)
        elapsed = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// One kind of multiplier, as the multiplier card shows it: what is worked and, where the full list
/// is known, what is still needed.
struct ContestMultTable: Equatable, Sendable, Identifiable {
    let source: ContestMultRule.Source
    /// What the multiplier counts separately: bands, modes, both ("20m CW"), or one blank column.
    let columns: [String]
    /// Every value there is; nil when the list has no end, as with prefixes.
    let all: [String]?
    /// Worked values by column.
    let worked: [String: Set<String>]

    var id: String { source.rawValue }

    /// Some contests count countries by their DXCC number; `countries` gives the names to show.
    init(_ rule: ContestMultRule, definition d: ContestDefinition, totals: ContestTotals, countries: [String: String] = [:]) {
        source = rule.source
        let bands = d.bands.map { $0.lowercased() }
        let modes = d.modes.map(ContestTally.multModeClass).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        columns = switch (rule.perBand, rule.perMode) {
        case (true, true): bands.flatMap { b in modes.map { "\(b) \($0)" } }
        case (true, false): bands
        case (false, true): modes
        case (false, false): [""]
        }
        all = switch rule.source {
        case .cqZone: (1...40).map(String.init)
        case .state: ContestPlaces.statesAndProvinces
        case .section: ContestPlaces.sections
        case .continent: ["AF", "AN", "AS", "EU", "NA", "OC", "SA"]
        case .bandMode: modes
        default: nil
        }
        var worked: [String: Set<String>] = [:]
        for entry in totals.multsBySource[rule.source.rawValue] ?? [] {
            // "14@20m+CW"
            let mode = entry.split(separator: "+", maxSplits: 1), band = mode[0].split(separator: "@", maxSplits: 1)
            var column: [String] = []
            if band.count > 1 { column.append(band[1].lowercased()) }
            if mode.count > 1 { column.append(mode[1].uppercased()) }
            worked[column.joined(separator: " "), default: []].insert(countries[String(band[0])] ?? String(band[0]))
        }
        self.worked = worked
    }

    /// The values to show for a column, each with whether it is worked. A worked value that is not
    /// on the list, such as a county, comes last. Calls are only counted: there are too many to show.
    func values(in column: String) -> [(name: String, worked: Bool)] {
        guard source != .callsign else { return [] }
        let done = worked[column] ?? [], list = all ?? []
        let extra = done.subtracting(list).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return list.map { ($0, done.contains($0)) } + extra.map { ($0, true) }
    }

    /// "12 of 40", or "12" when the list has no end.
    func count(in column: String) -> String {
        let done = worked[column] ?? []
        return all.map { "\(done.intersection($0).count) of \($0.count)" } ?? String(done.count)
    }

    var title: String {
        switch source {
        case .dxcc, .dxccExceptHome: "Countries"
        case .naCountryExceptHome: "North American countries"
        case .cqZone: "CQ zones"
        case .ituZone: "ITU zones"
        case .state: "States and provinces"
        case .section: "Sections"
        case .wpxPrefix: "Prefixes"
        case .grid: "Grids"
        case .continent: "Continents"
        case .bandMode: "Modes"
        case .callsign: "Different callsigns"
        }
    }
}

/// A station heard, from whatever finds them: a cluster, skimmer or decoder.
struct ContestSpot: Equatable, Sendable {
    var callsign: String
    var frequencyHz: Int64
    /// Nil when the source does not say; the radio's mode then stands in.
    var mode: String?
    var time: Date
}

/// One line of the band map.
struct ContestBandRow: Equatable, Sendable, Identifiable {
    var spot: ContestSpot
    var isDupe = false
    var isNewMult = false
    var age: TimeInterval
    var id: String { spot.callsign }
    /// 1 for a fresh spot, fading to 0.4.
    var freshness: Double { max(0.4, 1 - age / ContestBandRow.lifetime) }

    static let lifetime: TimeInterval = 15 * 60

    /// The newest spot of each call on a band, by frequency.
    static func rows(_ spots: [ContestSpot], band: String, now: Date, check: (ContestSpot) -> ContestService.Check?) -> [ContestBandRow] {
        var newest: [String: ContestSpot] = [:]
        for var s in spots where BandHelper.band(hz: s.frequencyHz) == band && now.timeIntervalSince(s.time) < lifetime {
            s.callsign = s.callsign.trimmed.uppercased()
            if let known = newest[s.callsign], known.time >= s.time { continue }
            newest[s.callsign] = s
        }
        return newest.values.sorted { ($0.frequencyHz, $0.callsign) < ($1.frequencyHz, $1.callsign) }.map { s in
            let c = check(s)
            return ContestBandRow(spot: s, isDupe: c?.evaluation.isDupe ?? false, isNewMult: c?.isNewMult ?? false,
                                  age: max(0, now.timeIntervalSince(s.time)))
        }
    }
}
