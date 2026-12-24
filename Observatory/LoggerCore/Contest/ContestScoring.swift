import Foundation

/// The verdict on one contact.
struct ContestEvaluation: Equatable, Sendable {
    /// 0 for a duplicate.
    var points = 0
    var isDupe = false
    /// The multipliers this contact is the first to claim, such as "CqZone:14@20m".
    var mults: [String] = []
}

/// The running totals of a log.
struct ContestTotals: Equatable, Sendable {
    /// Without the duplicates.
    var qsos = 0
    var dupes = 0
    var points = 0
    var multipliers = 0
    /// Claimed by the operator, and part of `score`.
    var bonusPoints = 0
    var score = 0
    /// What was worked, by source: ["CqZone": ["14@20m", ...]].
    var multsBySource: [String: [String]] = [:]
}

/// Scores a contest log, one contact after another in the order they were made. A contact's worth
/// depends on the ones before it, so everything that scores goes through this one pass.
struct ContestTally: Sendable {
    let definition: ContestDefinition
    let me: ContestMyExchange

    // The rules for the operator's side.
    private let points: ContestPoints
    let mults: [ContestMultRule]
    private let target: ContestRoleRules.Target

    // Upper case, because calls and exchanges are typed in any case.
    private var seenContacts: Set<String> = []
    private var seenMults: Set<String> = []
    private var claimed: [String: [String]] = [:]
    private var qsos = 0, dupes = 0, pointSum = 0

    init(_ definition: ContestDefinition, me: ContestMyExchange, log: [Qso] = []) {
        self.definition = definition
        self.me = me
        let own = definition.roles?[Self.role(in: definition, of: me)]
        points = own?.qsoPoints ?? definition.qsoPoints
        mults = own?.multiplierRules ?? definition.multiplierRules
        target = own?.worksForPoints ?? .everyone
        for q in log { add(q) }
    }

    /// What a contact would be worth now. A station this side may not work is worth nothing, yet
    /// it is no duplicate.
    func evaluate(_ q: Qso) -> ContestEvaluation {
        if seenContacts.contains(dupeKey(q)) { return ContestEvaluation(isDupe: true) }
        guard counts(q) else { return ContestEvaluation() }
        return ContestEvaluation(points: points(for: q), mults: multKeys(q).filter { !seenMults.contains($0.uppercased()) })
    }

    @discardableResult mutating func add(_ q: Qso) -> ContestEvaluation {
        let e = evaluate(q)
        guard !e.isDupe else {
            dupes += 1
            return e
        }
        seenContacts.insert(dupeKey(q))
        qsos += 1
        pointSum += e.points
        for key in e.mults where seenMults.insert(key.uppercased()).inserted {
            let colon = key.firstIndex(of: ":")!
            claimed[String(key[..<colon]), default: []].append(String(key[key.index(after: colon)...]))
        }
        return e
    }

    var totals: ContestTotals {
        var t = ContestTotals(qsos: qsos, dupes: dupes, points: pointSum, multipliers: seenMults.count)
        t.score = mults.isEmpty ? pointSum : pointSum * max(seenMults.count, 1)
        if let power = me.power?.nonBlank?.uppercased(), let factor = definition.powerMultipliers?[power] {
            t.score = Int((Double(t.score) * factor).rounded())
        }
        // Bonus points need at least one contact to stand on.
        if definition.bonusPointsHint != nil, let bonus = me.bonusPoints, bonus > 0, qsos > 0 {
            t.bonusPoints = bonus
            t.score += bonus
        }
        t.multsBySource = claimed.mapValues { $0.sorted() }
        return t
    }

    /// Scores a whole log again and writes each verdict on its contact. Returns the ones that
    /// changed, which are all that needs saving.
    static func rescore(_ log: inout [Qso], _ definition: ContestDefinition, me: ContestMyExchange)
        -> (tally: ContestTally, changed: [ContestScore]) {
        var tally = ContestTally(definition, me: me)
        var changed: [ContestScore] = []
        for i in log.indices {
            let e = tally.add(log[i])
            guard let c = log[i].contest else { continue }
            let mults = e.mults.isEmpty ? nil : e.mults
            if c.qsoPoints != e.points || c.isDupe != e.isDupe || (c.mults ?? []) != e.mults {
                changed.append(ContestScore(id: log[i].id, qsoPoints: e.points, isDupe: e.isDupe, mults: mults))
            }
            (log[i].contest!.qsoPoints, log[i].contest!.isDupe, log[i].contest!.mults) = (e.points, e.isDupe, mults)
        }
        return (tally, changed)
    }

    // MARK: Sides

    /// The operator's side: the one they chose, else by where they are.
    static func role(in definition: ContestDefinition, of me: ContestMyExchange) -> ContestRole {
        guard let home = definition.homeArea, home.kind != .none else { return .all }
        if let chosen = me.roleOverride, chosen != .all { return chosen }
        if home.kind == .wve { return isUsOrCanada(me.country) ? .inArea : .dx }
        return home.states.contains { $0.equalsIgnoringCase(me.state?.trimmed) } ? .inArea : .outArea
    }

    /// The side of a worked station, which decides what it sends.
    static func role(in definition: ContestDefinition, worked q: Qso) -> ContestRole {
        guard let home = definition.homeArea, home.kind != .none else { return .all }
        let isHome = isUsOrCanada(q.displayCountry)
        if home.kind == .wve { return isHome ? .inArea : .dx }
        // In a QSO party the home side sends its county, three letters or more, and the rest send
        // two: a state, a province or "DX".
        let place = (q.contest?.rcvdState ?? q.station?.state ?? "").trimmed
        if place.isEmpty { return isHome ? .outArea : .dx }
        if home.states.contains(where: { $0.equalsIgnoringCase(place) }) { return .inArea }
        return place.count >= 3 ? .inArea : place.count == 2 ? .outArea : isHome ? .outArea : .dx
    }

    private func counts(_ q: Qso) -> Bool {
        switch target {
        case .everyone: true
        case .inAreaOnly: Self.role(in: definition, worked: q) == .inArea
        case .outAreaOnly: Self.role(in: definition, worked: q) != .inArea
        }
    }

    private static func isUsOrCanada(_ country: String?) -> Bool {
        guard let c = country?.uppercased() else { return false }
        return c == "UNITED STATES" || c == "CANADA" || c.contains("USA")
    }

    // MARK: Duplicates

    private func dupeKey(_ q: Qso) -> String {
        switch definition.dupeRule {
        case .perContest: q.callsign.uppercased()
        case .perBand: "\(q.callsign)|\(q.band)".uppercased()
        case .perBandMode: "\(q.callsign)|\(q.band)|\(q.mode)".uppercased()
        }
    }

    // MARK: Points

    private func points(for q: Qso) -> Int {
        if let p = points.byBand?[q.band.uppercased()] { return p }
        if let km = points.distanceKmPerPoint, km > 0 {
            guard let here = Maidenhead.center(of: me.grid ?? ""),
                  let there = Maidenhead.center(of: q.contest?.rcvdGrid ?? q.grid ?? "") else { return 1 }
            return 1 + Int(Maidenhead.distanceKm(from: here, to: there) / Double(km))
        }
        if let field = points.memberField, let member = points.memberPoints {
            let number = q.contest?.rcvdFields?[field]?.nonBlank
            return number == nil || number == "0" ? points.default : member
        }
        if let dx = points.dxPoints, definition.homeArea?.kind == .wve, !Self.isUsOrCanada(q.displayCountry) { return dx }
        if let p = points.sameCountry, isSameCountry(q) { return p }
        let isLowBand = ["160M", "80M", "40M"].contains(q.band.uppercased())
        return pointsByDistance(q) * (isLowBand ? points.lowBandFactor ?? 1 : 1)
    }

    /// By zone, continent, then mode.
    private func pointsByDistance(_ q: Qso) -> Int {
        if let p = points.sameZone, let zone = me.cqZone, q.station?.cqZone == zone { return p }
        if let theirs = q.continent?.nonBlank {
            if theirs.equalsIgnoringCase(me.continent) {
                if let p = points.sameContinentNa, theirs.equalsIgnoringCase("NA") { return p }
                if let p = points.sameContinent { return p }
            } else if let p = points.otherContinent {
                return p
            }
        }
        return points.byMode?[Self.modeClass(q.mode)] ?? points.default
    }

    private func isSameCountry(_ q: Qso) -> Bool {
        if let mine = me.dxcc, let theirs = q.dxcc { return mine == theirs }
        return me.country?.nonBlank?.equalsIgnoringCase(q.country) ?? false
    }

    /// "CW", "PH", "RTTY" or "DIGI".
    private static func modeClass(_ mode: String) -> String {
        let m = mode.uppercased()
        if m.hasPrefix("CW") { return "CW" }
        if ["SSB", "USB", "LSB", "PH", "AM", "FM", "NFM"].contains(m) { return "PH" }
        return m == "RTTY" || m == "RY" ? "RTTY" : "DIGI"
    }

    /// Multipliers know only phone, CW and digital: USB and LSB are one, and RTTY is digital.
    static func multModeClass(_ mode: String) -> String {
        let c = modeClass(mode)
        return c == "RTTY" ? "DIGI" : c
    }

    // MARK: Multipliers

    private func multKeys(_ q: Qso) -> [String] {
        mults.compactMap { rule in
            guard let value = Self.multValue(rule, q)?.nonBlank else { return nil }
            return "\(rule.source.rawValue):\(value)" + (rule.perBand ? "@\(q.band)" : "")
                + (rule.perMode ? "+\(Self.multModeClass(q.mode))" : "")
        }
    }

    private static func multValue(_ rule: ContestMultRule, _ q: Qso) -> String? {
        // A WAE country shares its number with the DXCC entity it is part of, so it goes by name.
        let country = rule.wae == true ? q.country ?? q.dxcc.map(String.init) : q.dxcc.map(String.init) ?? q.country
        switch rule.source {
        case .dxcc: return country
        case .dxccExceptHome: return isUsOrCanada(q.displayCountry) ? nil : country
        case .naCountryExceptHome:
            return "NA".equalsIgnoringCase(q.displayContinent) && !isUsOrCanada(q.displayCountry) ? country : nil
        case .cqZone: return q.station?.cqZone.map(String.init)
        case .ituZone: return q.station?.ituZone.map(String.init)
        case .state: return q.contest?.rcvdState ?? q.station?.state
        case .section: return q.contest?.rcvdSection
        case .wpxPrefix: return WpxPrefix.extract(q.callsign)
        case .grid: return (q.contest?.rcvdGrid ?? q.grid).map { String($0.prefix(4)) }
        case .continent: return q.continent
        case .bandMode: return multModeClass(q.mode)
        case .callsign: return q.callsign.uppercased()
        }
    }
}
