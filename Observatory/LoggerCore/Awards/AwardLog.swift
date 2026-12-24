import Foundation

/// The operator's own contacts, made ready for counting awards. Working out each contact's entity
/// and state is most of the work and does not depend on the filter, so it is done once here.
struct AwardLog: Sendable {
    /// Tells one reading of the log from the next.
    let id = UUID()
    let myCall: String?
    let cty: CtyDatabase
    private let counties: CountyDatabase
    private let ffmaGrids: FfmaGrids
    private let contacts: [Contact]

    private struct Contact: Sendable {
        var qso: Qso
        var band: String
        var modeGroup: AwardModeGroup?
        /// From the callsign alone.
        var entity: DxccEntity?
        var confirmation: AwardTally.Confirmation

        /// The logged country, else the callsign's.
        var country: String? { qso.country?.nonBlank ?? entity?.name }
        var usState: String? { UsStateResolver.resolve(state: qso.station?.state, qth: qso.station?.qth, country: country) }
        /// The station's grid first: a contact logged here has it only there.
        var grid: String? { Maidenhead.workedSquare(qso.station?.grid?.nonBlank ?? qso.grid, call: qso.callsign) }
        /// The grid typed for the satellite contact comes first.
        var satelliteGrid: String? { Maidenhead.workedSquare(qso.grid?.nonBlank ?? qso.station?.grid, call: qso.callsign) }
    }

    /// Contacts made under another call (a club, a special event) are left out.
    init(_ qsos: [Qso], myCall: String?, cty: CtyDatabase, counties: CountyDatabase, ffmaGrids: FfmaGrids) {
        self.myCall = myCall
        self.cty = cty
        self.counties = counties
        self.ffmaGrids = ffmaGrids
        var entities: [String: DxccEntity?] = [:]
        contacts = qsos.filter { QsoOwnership.isPersonal($0, myCall: myCall) }.map { q in
            let entity: DxccEntity?
            if let known = entities[q.callsign] {
                entity = known
            } else {
                entity = cty.lookup(q.callsign)
                entities[q.callsign] = .some(entity)
            }
            return Contact(qso: q, band: AwardBands.key(q.band), modeGroup: AwardModeGroup(mode: q.mode),
                           entity: entity, confirmation: .init(q))
        }
    }

    init(_ qsos: [Qso], myCall: String?, reference: ReferenceData) {
        self.init(qsos, myCall: myCall, cty: reference.cty, counties: reference.counties, ffmaGrids: reference.ffma)
    }

    /// The bands and modes in the log, for the filters to offer.
    var bands: [String] { AwardBands.sorted(Set(contacts.map(\.band)).subtracting([""])) }
    var modes: [String] { Set(contacts.compactMap { $0.qso.mode.nonBlank?.uppercased() }).sorted() }

    func result(for award: Award, _ filter: AwardFilter = .init()) -> AwardResult {
        switch award {
        case .dxcc: .init(award: award, table: dxcc(filter))
        case .was: .init(award: award, table: was(filter))
        case .waz: .init(award: award, table: waz(filter))
        case .wpx: .init(award: award, table: wpx(filter))
        case .wac: .init(award: award, table: wac(filter))
        case .vucc: .init(award: award, table: vucc(filter))
        case .ffma: .init(award: award, table: ffma(filter))
        case .counties: .init(award: award, table: usCounties(filter))
        case .iota: .init(award: award, table: iota(filter))
        case .pota: .init(award: award, table: pota(filter))
        case .sat: satellites(filter)
        }
    }

    /// Every grid square worked, by its four characters.
    func grids(_ filter: AwardFilter = .init()) -> [String: AwardTally] {
        matching(filter).reduce(into: [:]) { t, c in
            if let grid = c.grid { t[grid, default: .init()].add(c.qso.qsoDate, c.confirmation) }
        }
    }

    func totals(now: Date) -> LogTotals {
        var t = LogTotals()
        let today = UtcTime.startOfDay(now), thisYear = UtcTime.components(now).year
        var calls = Set<String>(), bands: [String: Int] = [:], modes: [String: Int] = [:], years: [Int: Int] = [:]
        var continents: [String: Int] = [:], countries: [String: Int] = [:]
        for c in contacts {
            let year = UtcTime.components(c.qso.qsoDate).year
            t.contacts += 1
            if UtcTime.startOfDay(c.qso.qsoDate) == today { t.today += 1 }
            if year == thisYear { t.thisYear += 1 }
            if c.confirmation.any { t.confirmed += 1 }
            if c.confirmation.awardRules { t.confirmedForAwards += 1 }
            calls.insert(c.qso.callsign.trimmed.uppercased())
            years[year, default: 0] += 1
            if !c.band.isEmpty { bands[c.band, default: 0] += 1 }
            if let mode = c.qso.mode.nonBlank { modes[Self.modeName(mode), default: 0] += 1 }
            // The number settles which of a country's spellings is meant.
            let entity = dxccNumber(c).flatMap(cty.entity(dxcc:))
            if let name = entity?.name ?? c.country, !"NON-DXCC".equalsIgnoringCase(name) { countries[name, default: 0] += 1 }
            if let continent = entity?.continent ?? c.qso.displayContinent?.nonBlank { continents[continent.uppercased(), default: 0] += 1 }
        }
        func ranked(_ counts: [String: Int]) -> [LogTotals.Count] {
            counts.map { .init(name: $0.key, contacts: $0.value) }.sorted { ($1.contacts, $0.name) < ($0.contacts, $1.name) }
        }
        (t.calls, t.countries, t.grids) = (calls.count, countries.count, grids().count)
        t.bands = AwardBands.sorted(bands.keys).map { .init(name: $0, contacts: bands[$0] ?? 0) }
        (t.modes, t.continents, t.topCountries) = (ranked(modes), ranked(continents), Array(ranked(countries).prefix(15)))
        // A mistyped date must not make a list of a thousand empty years.
        if let first = years.keys.filter({ $0 >= 1900 }).min(), let last = years.keys.max(), last - first < 150 {
            t.years = (first...last).map { .init(name: String($0), contacts: years[$0] ?? 0) }
        }
        return t
    }

    /// Sidebands are one mode, however the contact was written down.
    private static func modeName(_ mode: String) -> String {
        let m = mode.trimmed.uppercased()
        return ["USB", "LSB"].contains(m) ? "SSB" : m
    }

    // MARK: Awards counted by band

    /// Counts a contact only when it carries a country, as Log History shows it.
    private func dxcc(_ filter: AwardFilter) -> AwardTable {
        func shown(_ continent: String?) -> Bool { filter.continent.map { $0.equalsIgnoringCase(continent) } ?? true }
        let current = cty.entities.filter { !$0.waeOnly && shown($0.continent) }
        var count = Counter(current.map(Self.row))
        var withoutCountry = 0
        for c in matching(filter) {
            guard let country = c.qso.country?.nonBlank, !"NON-DXCC".equalsIgnoringCase(country) else {
                withoutCountry += 1
                continue
            }
            let number = dxccNumber(c), entity = number.flatMap(cty.entity(dxcc:))
            let continent = entity?.continent ?? (c.qso.continent?.nonBlank ?? c.qso.station?.continent)?.uppercased()
            guard shown(continent) else { continue }
            let row = entity.map(Self.row)
                ?? AwardRow(id: number.map(String.init) ?? country.uppercased(), name: country, group: continent ?? "", standing: .unlisted)
            count.add(c, to: row)
        }
        var table = count.table(target: current.count)
        table.rows.sort { ($0.name, $0.id) < ($1.name, $1.id) }
        table.goals = AwardBands.fiveBand.map { .init(column: $0, target: 100) }
        table.withoutCountry = withoutCountry
        return table
    }

    private static func row(_ e: DxccEntity) -> AwardRow {
        AwardRow(id: e.dxcc.map(String.init) ?? e.primaryPrefix, name: e.name, detail: e.primaryPrefix, group: e.continent)
    }

    /// The entity's number, so that contacts logged with a number, a name in either spelling, or
    /// only a callsign to go by all count as one entity. ADIF's 0 means no entity.
    private func dxccNumber(_ c: Contact) -> Int? {
        if let n = c.qso.displayDxcc, n > 0 { return n }
        let country = c.qso.country?.nonBlank ?? c.qso.station?.country?.nonBlank
        return country.flatMap(cty.entity(named:))?.dxcc ?? c.entity?.dxcc
    }

    private func was(_ filter: AwardFilter) -> AwardTable {
        var count = Counter(counties.states.map { AwardRow(id: $0, name: $0) })
        for c in matching(filter) {
            if let state = c.usState { count.add(c, to: AwardRow(id: state, name: state)) }
        }
        var table = count.table(target: counties.states.count)
        table.goals = AwardBands.fiveBand.map { .init(column: $0, target: 50) }
        return table
    }

    private func waz(_ filter: AwardFilter) -> AwardTable {
        let zones = 1...40
        var count = Counter(zones.map { AwardRow(id: String($0), name: "Zone \($0)") })
        for c in matching(filter) {
            guard let zone = c.qso.station?.cqZone ?? c.entity?.cqZone, zones.contains(zone) else { continue }
            count.add(c, to: AwardRow(id: String(zone), name: "Zone \(zone)"), example: c.country)
        }
        return count.table(target: zones.count, examples: 10)
    }

    private func wpx(_ filter: AwardFilter) -> AwardTable {
        var count = Counter()
        for c in matching(filter) {
            guard let prefix = WpxPrefix.extract(c.qso.callsign) else { continue }
            count.add(c, to: AwardRow(id: prefix, name: prefix), example: c.qso.callsign.trimmed.uppercased())
        }
        return count.table(examples: 5)
    }

    private func wac(_ filter: AwardFilter) -> AwardTable {
        let names = ["NA": "North America", "SA": "South America", "EU": "Europe", "AS": "Asia", "AF": "Africa",
                     "OC": "Oceania", "AN": "Antarctica"]
        let six = ["NA", "SA", "EU", "AS", "AF", "OC"]
        var count = Counter(six.map { AwardRow(id: $0, name: names[$0]!) })
        for c in matching(filter) {
            guard let code = (c.qso.continent?.nonBlank ?? c.qso.station?.continent?.nonBlank ?? c.entity?.continent)?.uppercased(),
                  let name = names[code] else { continue }
            count.add(c, to: AwardRow(id: code, name: name, standing: code == "AN" ? .extra : .listed), example: c.country)
        }
        return count.table(target: six.count, examples: 8)
    }

    // MARK: Grids

    private func vucc(_ filter: AwardFilter) -> AwardTable {
        var count = Counter()
        for c in matching(filter) {
            var columns: [String: [String]] = [:]
            if AwardBands.vucc.contains(c.band), let grid = c.grid { columns[grid] = [c.band] }
            // The satellite award takes a contact whatever its uplink band, so one on 70 cm earns both.
            if SatelliteContact.isSatellite(c.qso), let grid = c.satelliteGrid { columns[grid, default: []].append(AwardBands.satellite) }
            for (grid, columns) in columns { count.add(c, to: AwardRow(id: grid, name: grid), columns: columns) }
        }
        var table = count.table()
        table.goals = [.init(column: "6m", target: 100), .init(column: "2m", target: 100), .init(column: "70cm", target: 50),
                       .init(column: "23cm", target: 25), .init(column: AwardBands.satellite, target: 100)]
        table.columns = table.goals.map(\.column)
        return table
    }

    /// Any mode on 6 m, confirmed by LoTW or card only.
    private func ffma(_ filter: AwardFilter) -> AwardTable {
        func row(_ grid: String) -> AwardRow { AwardRow(id: grid, name: grid, group: String(grid.prefix(2))) }
        var count = Counter(ffmaGrids.required.sorted().map(row))
        for c in matching(AwardFilter(band: "6m", from: filter.from, to: filter.to)) {
            guard let grid = c.grid, ffmaGrids.required.contains(grid) else { continue }
            count.add(c, to: row(grid), confirmation: .init(fixed: c.confirmation.awardRules))
        }
        return count.table(target: ffmaGrids.required.count)
    }

    // MARK: Counties, islands and parks

    private func usCounties(_ filter: AwardFilter) -> AwardTable {
        func row(_ state: String, _ county: String) -> AwardRow {
            AwardRow(id: "\(state),\(county)", name: county, group: state)
        }
        var count = Counter(counties.states.flatMap { state in counties.counties(in: state).map { row(state, $0) } })
        for c in matching(filter) {
            guard let place = counties.placement(c.qso, state: c.usState) else { continue }
            count.add(c, to: row(place.state, place.county), confirmation: .init(fixed: CountyDatabase.isConfirmed(c.qso)))
        }
        return count.table(target: counties.total)
    }

    private func iota(_ filter: AwardFilter) -> AwardTable {
        var count = Counter()
        for c in matching(filter) {
            guard let island = c.qso.adifExtra.trimmed("IOTA")?.uppercased() else { continue }
            let continent = String(island.prefix(2))
            if let wanted = filter.continent, !wanted.equalsIgnoringCase(continent) { continue }
            count.add(c, to: AwardRow(id: island, name: island, group: continent))
        }
        return count.table()
    }

    static let hunted = "Hunted", activated = "Activated"

    private func pota(_ filter: AwardFilter) -> AwardTable {
        var count = Counter()
        for c in matching(AwardFilter(from: filter.from, to: filter.to)) {
            for (field, column) in [("POTA_REF", Self.hunted), ("MY_POTA_REF", Self.activated)] {
                // One contact can be with, or from, several parks at once.
                for park in (c.qso.adifExtra[field] ?? "").split(separator: ",").compactMap({ String($0).nonBlank?.uppercased() }) {
                    count.add(c, to: AwardRow(id: park, name: park), columns: [column])
                }
            }
        }
        var table = count.table()
        table.columns = [Self.hunted, Self.activated]
        return table
    }

    // MARK: Satellites

    private func satellites(_ filter: AwardFilter) -> AwardResult {
        var count = Counter()
        var birds: [String: AwardResult.Bird] = [:], birdGrids: [String: Set<String>] = [:]
        var states: Set<String> = [], entities: Set<String> = []
        for c in matching(filter) where SatelliteContact.isSatellite(c.qso) {
            let grid = c.satelliteGrid
            if let grid { count.add(c, to: AwardRow(id: grid, name: grid)) }
            if let state = c.usState { states.insert(state) }
            if let country = c.country { entities.insert(country.uppercased()) }
            if let name = SatelliteContact.name(c.qso) {
                birds[name, default: .init(name: name)].total.add(c.qso.qsoDate, c.confirmation)
                if let grid { birdGrids[name, default: []].insert(grid) }
            }
        }
        for (name, grids) in birdGrids { birds[name]!.grids = grids.count }
        return AwardResult(award: .sat, table: count.table(target: 100), satellites: .init(
            birds: birds.values.sorted { ($1.total.qsos, $0.name) < ($0.total.qsos, $1.name) },
            states: states.count, entities: entities.count))
    }

    // MARK: The DXCC glance

    /// Where the entity of a call being typed stands; nil while the text could still be more than one.
    func glance(typing text: String) -> DxccGlance? {
        guard var entity = cty.entity(typing: text) else { return nil }
        // Sicily and Shetland are Italy and Scotland for DXCC.
        if entity.waeOnly, let dxcc = entity.dxcc.flatMap(cty.entity(dxcc:)) { entity = dxcc }

        let used = Set(contacts.map(\.band))
        let bands = contacts.isEmpty ? AwardBands.glance : AwardBands.glance.filter(used.contains)
        var rows = AwardModeGroup.allCases.map { DxccGlance.Row(mode: $0, cells: bands.map { _ in .init() }) }
        let station = CallsignHelper.station(text), home = CallsignHelper.baseCall(text)
        var elsewhere = 0, made = 0
        for c in contacts {
            let here = CallsignHelper.station(c.qso.callsign) == station
            if !here, CallsignHelper.baseCall(c.qso.callsign) == home { elsewhere += 1 }
            if here { made += 1 }
            guard let mode = c.modeGroup, let column = bands.firstIndex(of: c.band),
                  let row = rows.firstIndex(where: { $0.mode == mode }) else { continue }
            // The station counts as worked even when its country was logged wrongly.
            if here { rows[row].cells[column].station.add(c.qso.qsoDate, c.confirmation) }
            if belongs(c, to: entity) { rows[row].cells[column].tally.add(c.qso.qsoDate, c.confirmation) }
        }
        return DxccGlance(entity: entity, bands: bands, rows: rows, call: station, contacts: made, elsewhere: elsewhere,
                          isMine: myCall.map { CallsignHelper.baseCall($0) == home } ?? false)
    }

    /// The contacts with a station, by the same rule as the glance.
    func past(with callsign: String) -> PastContacts {
        let station = CallsignHelper.station(callsign), home = CallsignHelper.baseCall(callsign)
        var past = PastContacts()
        for c in contacts {
            if CallsignHelper.station(c.qso.callsign) == station {
                past.contacts.append(c.qso)
            } else if CallsignHelper.baseCall(c.qso.callsign) == home {
                past.elsewhere += 1
            }
        }
        past.contacts.sort { $0.qsoDate > $1.qsoDate }
        return past
    }

    private func belongs(_ c: Contact, to entity: DxccEntity) -> Bool {
        guard c.qso.country?.nonBlank ?? c.qso.station?.country?.nonBlank != nil else { return false }
        guard let number = entity.dxcc else { return c.entity?.primaryPrefix == entity.primaryPrefix }
        return c.entity?.dxcc == number || dxccNumber(c) == number
    }

    // MARK: Filtering and counting

    private func matching(_ f: AwardFilter) -> [Contact] {
        let from = f.from.map(UtcTime.startOfDay), end = f.to.map { UtcTime.startOfDay($0) + 86_400 }
        let band = f.band.map(AwardBands.key)
        return contacts.filter { c in
            if let band, c.band != band { return false }
            switch f.mode {
            case .group(let g): if c.modeGroup != g { return false }
            case .exact(let m): if !m.equalsIgnoringCase(c.qso.mode.trimmed) { return false }
            case nil: break
            }
            if let from, c.qso.qsoDate < from { return false }
            if let end, c.qso.qsoDate >= end { return false }
            return true
        }
    }

    /// Adds contacts up into rows. It starts with everything on the award's list, so that what is
    /// still needed is there too.
    private struct Counter {
        private var order: [String]
        private var rows: [String: AwardRow]
        private var examples: [String: Set<String>] = [:]

        init(_ listed: [AwardRow] = []) {
            order = listed.map(\.id)
            rows = Dictionary(uniqueKeysWithValues: listed.map { ($0.id, $0) })
        }

        /// `row` is used when it is the first of its kind. The column is the contact's band unless given.
        mutating func add(_ c: Contact, to row: AwardRow, columns: [String]? = nil,
                          confirmation: AwardTally.Confirmation? = nil, example: String? = nil) {
            let confirmation = confirmation ?? c.confirmation, date = c.qso.qsoDate, columns = columns ?? (c.band.isEmpty ? [] : [c.band])
            func count(_ row: inout AwardRow) {
                row.total.add(date, confirmation)
                for column in columns { row.cells[column, default: .init()].add(date, confirmation) }
                if let mode = c.modeGroup { row.modes[mode, default: .init()].add(date, confirmation) }
            }
            count(&rows[row.id, default: row])
            if let example { examples[row.id, default: []].insert(example) }
        }

        /// Listed rows in the list's order, then the others by name. `examples` is how many to name.
        func table(target: Int? = nil, examples limit: Int = 0) -> AwardTable {
            var rows = rows
            for (id, names) in examples { rows[id]!.detail = names.sorted().prefix(limit).joined(separator: ", ") }
            let listed = Set(order)
            let others = rows.keys.filter { !listed.contains($0) }.sorted()
            return AwardTable(columns: AwardBands.sorted(rows.values.reduce(into: Set<String>()) { $0.formUnion($1.cells.keys) }),
                              rows: (order + others).map { rows[$0]! }, target: target)
        }
    }
}
