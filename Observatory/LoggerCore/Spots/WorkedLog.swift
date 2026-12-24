import Foundation

/// What the operator's own log has worked, as sets of keys, so that a spot or decode is judged by
/// a few lookups. Contest contacts made under another call are left out.
struct WorkedIndex: Sendable {
    private var countries = Set<String>()
    private var countryBands = Set<String>()
    private var countryBandModes = Set<String>()
    private var zones = Set<Int>()
    private var zoneBands = Set<String>()
    private var grids = Set<String>()
    private var gridBands = Set<String>()
    /// "CALL|band": this station is in the log on this band, confirmed or not.
    private var callBands = Set<String>()
    /// The grid each call was last worked in, confirmed or not.
    private var lastGrids: [String: (grid: String, date: Date)] = [:]

    private let cty: CtyDatabase
    private let myCall: String?
    /// Nil: a worked contact takes an entity, zone or grid off the needed list. Otherwise only a
    /// contact confirmed by this rule does.
    private let rule: ConfirmationRule?

    init(_ qsos: [Qso], cty: CtyDatabase, myCall: String?, rule: ConfirmationRule?) {
        self.cty = cty
        self.myCall = myCall
        self.rule = rule
        add(qsos)
    }

    mutating func add(_ qsos: [Qso]) {
        for q in qsos where QsoOwnership.isPersonal(q, myCall: myCall) { add(q) }
    }

    private mutating func add(_ q: Qso) {
        let call = q.callsign.trimmed.uppercased(), band = q.band.trimmed
        guard !call.isEmpty, !band.isEmpty else { return }
        callBands.insert("\(call)|\(band)")
        if let grid = (q.station?.grid ?? q.grid)?.trimmed, Maidenhead.workedSquare(grid, call: call) != nil, lastGrids[call].map({ $0.date < q.qsoDate }) ?? true {
            lastGrids[call] = (grid, q.qsoDate)
        }
        if let rule, !ConfirmationPolicy.isConfirmed(q, by: rule) { return }

        if let grid = Self.grid(q.station?.grid ?? q.grid) {
            grids.insert(grid)
            gridBands.insert("\(grid)|\(band)")
        }
        let entity = cty.lookup(call)
        // The zone logged wins; older contacts without one take cty.dat's.
        if let zone = q.station?.cqZone ?? entity?.cqZone {
            zones.insert(zone)
            zoneBands.insert("\(zone)|\(band)")
        }
        // Under the logged name and under cty.dat's, which can differ ("Germany", "Fed. Rep. of
        // Germany"), so a spot named either way is matched.
        let mode = Self.mode(q.mode)
        for name in Set([q.displayCountry, entity?.name].compactMap(Self.country)) {
            countries.insert(name)
            countryBands.insert("\(name)|\(band)")
            if let mode { countryBandModes.insert("\(name)|\(band)|\(mode)") }
        }
    }

    func verdict(callsign: String, country: String?, frequencyHz: Int64?, mode: String?, grid: String?) -> WorkedVerdict {
        let band = frequencyHz.map(BandHelper.band(hz:)) ?? BandHelper.unknown
        let known = band != BandHelper.unknown
        let entity = cty.lookup(callsign)
        var v = WorkedVerdict()

        // Feeds spell countries their own way ("United States of America"), so the call's own
        // entity is asked as well as the feed's name.
        let names = Set([country, entity?.name].compactMap(Self.country))
        if !names.isEmpty, known {
            if !names.contains(where: countries.contains) {
                v.entity = .newDxcc
            } else if !names.contains(where: { countryBands.contains("\($0)|\(band)") }) {
                v.entity = .newBand
            } else if let mode = Self.mode(mode) {
                v.entity = names.contains { countryBandModes.contains("\($0)|\(band)|\(mode)") } ? .worked : .newMode
            }
        }
        if let zone = entity?.cqZone, known {
            if !zones.contains(zone) { v.zone = .new } else if !zoneBands.contains("\(zone)|\(band)") { v.zone = .newOnBand }
        }
        if let grid = Self.grid(grid) {
            if !grids.contains(grid) { v.grid = .new } else if known, !gridBands.contains("\(grid)|\(band)") { v.grid = .newOnBand }
        }
        return v
    }

    /// Where the log last had this very call.
    func place(_ callsign: String) -> SpotPlace? {
        guard let grid = lastGrids[callsign.trimmed.uppercased()]?.grid, let p = Maidenhead.center(of: grid) else { return nil }
        return SpotPlace(point: p, source: .log(grid: grid))
    }

    /// The station is in the log on the band holding `frequencyHz`.
    func isWorked(callsign: String, frequencyHz: Int64) -> Bool {
        let band = BandHelper.band(hz: frequencyHz), call = callsign.trimmed.uppercased()
        return band != BandHelper.unknown && !call.isEmpty && callBands.contains("\(call)|\(band)")
    }

    private static func country(_ name: String?) -> String? {
        name?.nonBlank.map { CtyDatabase.normalizeCountryName($0).uppercased() }
    }

    /// Phone is SSB whichever sideband; PSK speeds are one mode. A rig's digital mode says nothing
    /// about which digital mode it is.
    static func mode(_ mode: String?) -> String? {
        guard let m = mode?.nonBlank?.uppercased() else { return nil }
        switch m {
        case "USB", "LSB": return "SSB"
        case "CWU", "CWL": return "CW"
        case "PSK31", "PSK63", "PSK125": return "PSK"
        case "DIGU", "DIGL": return nil
        default: return m
        }
    }

    /// The four-character square an award counts; nil for anything that is not a locator.
    static func grid(_ text: String?) -> String? {
        guard let g = text?.trimmed.uppercased(), g.count >= 4 else { return nil }
        let c = Array(g.prefix(4).unicodeScalars)
        guard ("A"..."R").contains(c[0]), ("A"..."R").contains(c[1]), ("0"..."9").contains(c[2]), ("0"..."9").contains(c[3])
        else { return nil }
        return String(g.prefix(4))
    }
}

/// The log's worked index, kept in step with the log. Every spot and decode is judged from memory:
/// the index is rebuilt off the main thread when the log, the station call or the rule changes,
/// and a contact just logged counts at once.
final class WorkedLog: WorkedStatus {
    /// Sent after the index changes.
    let updated = Broadcaster<Int>()

    private let store: QsoStore
    private let cty: @Sendable () -> CtyDatabase
    private let settings: LoggerSettingsStore
    private let station: OperatorStation

    private struct State {
        var index: WorkedIndex?
        var generation = 0
        var rebuilding = false
        var again = false
        /// Contacts added while a rebuild was reading the log, put into its result too.
        var lateAdds: [Qso] = []
    }
    private let state = Locked(State())
    private let followers = Locked<[Task<Void, Never>]>([])

    /// Contest contacts logged under a call other than the station's do not count.
    init(store: QsoStore, cty: @escaping @Sendable () -> CtyDatabase, settings: LoggerSettingsStore,
         station: OperatorStation) {
        self.store = store
        self.cty = cty
        self.settings = settings
        self.station = station
    }

    deinit { followers.withLock { $0.forEach { $0.cancel() } } }

    /// True once the log has been read. Until then every verdict is empty rather than a wrong
    /// "new DXCC" for everything.
    var isReady: Bool { state.withLock { $0.index != nil } }

    func verdict(callsign: String, country: String?, frequencyHz: Int64?, mode: String?, grid: String?) -> WorkedVerdict {
        state.withLock { $0.index }?.verdict(callsign: callsign, country: country, frequencyHz: frequencyHz, mode: mode, grid: grid)
            ?? WorkedVerdict()
    }

    func isWorked(callsign: String, frequencyHz: Int64) -> Bool {
        state.withLock { $0.index }?.isWorked(callsign: callsign, frequencyHz: frequencyHz) ?? false
    }

    func place(_ callsign: String) -> SpotPlace? { state.withLock { $0.index }?.place(callsign) }

    /// Reads the log, then follows it, the station call and the rule for what is worked.
    func start() {
        let changes = store.changes.stream(), settingsChanges = settings.changes.stream()
        let stationChanges = station.changes.stream()
        let startRule = settings.current.spots.needUntil, startCall = station.current.callsign
        followers.withLock {
            $0.append(Task { [weak self] in
                await self?.rebuild()
                for await change in changes {
                    guard let self else { return }
                    await self.apply(change)
                }
            })
            $0.append(Task { [weak self] in
                var last = startRule
                for await s in settingsChanges where s.spots.needUntil != last {
                    last = s.spots.needUntil
                    await self?.rebuild()
                }
            })
            $0.append(Task { [weak self, station] in
                var last = startCall
                for await _ in stationChanges {
                    let call = station.current.callsign
                    guard call != last else { continue }
                    last = call
                    await self?.rebuild()
                }
            })
        }
    }

    /// A new contact is added to the index as it is; anything else reads the log again.
    func apply(_ change: LogChange) async {
        guard case .added(let qsos) = change else { return await rebuild() }
        enum Next { case sent(Int), waiting, readAll }
        let next: Next = state.withLock { s in
            if s.rebuilding { s.lateAdds += qsos }
            // No index and no build running: the last read failed, so this is the moment to try again.
            guard s.index != nil else { return s.rebuilding ? .waiting : .readAll }
            s.index?.add(qsos)
            s.generation += 1
            return .sent(s.generation)
        }
        switch next {
        case .sent(let generation): updated.send(generation)
        case .readAll: await rebuild()
        case .waiting: break
        }
    }

    /// Reads the whole log into a new index. A call made while one is running makes it read again.
    func rebuild() async {
        let first = state.withLock { s -> Bool in
            if s.rebuilding { s.again = true; return false }
            s.rebuilding = true
            return true
        }
        guard first else { return }
        var generation: Int?
        repeat {
            state.withLock { ($0.again, $0.lateAdds) = (false, []) }
            let call = station.current.callsign.nonBlank, rule = ConfirmationRule(rawValue: settings.current.spots.needUntil), cty = cty()
            guard let qsos = try? await store.all() else {
                // The old index stays; the next change of the log tries again.
                state.withLock { $0.rebuilding = false }
                return
            }
            var built = await Task.detached { WorkedIndex(qsos, cty: cty, myCall: call, rule: rule) }.value
            generation = state.withLock { s -> Int? in
                built.add(s.lateAdds)
                guard !s.again else { return nil }
                s.index = built
                s.rebuilding = false
                s.generation += 1
                return s.generation
            }
        } while generation == nil
        if let generation { updated.send(generation) }
    }
}
