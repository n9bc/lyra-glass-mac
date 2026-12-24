import Foundation
import Testing
@testable import Observatory

/// Contacts and operators the contest tests share.
enum ContestFixture {
    static func seed(_ id: String) -> ContestDefinition { ContestSeeds.all.first { $0.id == id }! }

    static func qso(
        _ call: String, _ band: String = "20M", _ mode: String = "CW", dxcc: Int? = nil, _ continent: String? = nil,
        country: String? = nil, zone: Int? = nil, contest: ContestInfo = ContestInfo()
    ) -> Qso {
        LoggerTest.qso(call, band: band, mode: mode) {
            ($0.dxcc, $0.continent, $0.country) = (dxcc, continent, country)
            $0.station = StationInfo(country: country, cqZone: zone, continent: continent)
            $0.contest = contest
        }
    }

    static func usa(_ call: String, _ state: String? = nil, _ band: String = "20M") -> Qso {
        qso(call, band, dxcc: 291, "NA", country: "United States", contest: ContestInfo(rcvdState: state))
    }
    static func canada(_ call: String, _ province: String? = nil, _ band: String = "20M") -> Qso {
        qso(call, band, dxcc: 1, "NA", country: "Canada", contest: ContestInfo(rcvdState: province))
    }
    static func mexico(_ call: String, _ band: String = "20M") -> Qso { qso(call, band, dxcc: 50, "NA", country: "Mexico") }
    static func germany(_ call: String, _ band: String = "20M", _ mode: String = "CW") -> Qso {
        qso(call, band, mode, dxcc: 230, "EU", country: "Germany")
    }

    static let ohio = ContestMyExchange(dxcc: 291, country: "United States", continent: "NA", cqZone: 5, state: "OH")

    static func evaluate(_ d: ContestDefinition, as me: ContestMyExchange = ohio, after log: [Qso] = [], _ q: Qso) -> ContestEvaluation {
        ContestTally(d, me: me, log: log).evaluate(q)
    }
    static func totals(_ d: ContestDefinition, as me: ContestMyExchange = ohio, _ log: [Qso]) -> ContestTotals {
        ContestTally(d, me: me, log: log).totals
    }

    /// Shaped like the Ohio QSO Party: Ohio works everyone, the rest work only Ohio.
    static let ohioParty = ContestDefinition(
        id: "oh-qp", name: "Ohio QSO Party", cabrilloName: "OH-QSO-PARTY", bands: ["80M", "40M", "20M"], modes: ["CW", "SSB"],
        sentExchange: [ContestField(key: "rst", type: .rst), ContestField(key: "state", type: .state)],
        rcvdExchange: [ContestField(key: "rst", type: .rst), ContestField(key: "state", type: .state)],
        qsoPoints: ContestPoints(default: 2), multiplierRules: [ContestMultRule(source: .state)],
        homeArea: ContestHomeArea(kind: .stateCounty, states: ["OH"]),
        roles: [
            .inArea: ContestRoleRules(
                sentExchange: [ContestField(key: "rst", type: .rst), ContestField(key: "county")],
                multiplierRules: [ContestMultRule(source: .state), ContestMultRule(source: .dxcc)]),
            .outArea: ContestRoleRules(multiplierRules: [ContestMultRule(source: .state)], worksForPoints: .inAreaOnly),
        ])
}

private typealias F = ContestFixture

/// Ported from ContestScoringEngineTests.
struct ContestScoringTests {
    @Test(arguments: [
        (ContestDupeRule.perBand, "20M", "CW", true), (.perBand, "40M", "CW", false), (.perBand, "20M", "SSB", true),
        (.perBandMode, "20M", "CW", true), (.perBandMode, "20M", "SSB", false), (.perContest, "40M", "SSB", true),
    ])
    func duplicates(rule: ContestDupeRule, band: String, mode: String, isDupe: Bool) {
        let e = F.evaluate(ContestDefinition(dupeRule: rule), after: [F.qso("N8SDR")], F.qso("n8sdr", band.lowercased(), mode))
        #expect(e.isDupe == isDupe && e.points == (isDupe ? 0 : 1))
    }

    @Test func pointsFollowTheRelation() {
        let d = ContestDefinition(qsoPoints: ContestPoints(default: 1, sameCountry: 0, sameContinent: 1, otherContinent: 3))
        #expect(F.evaluate(d, F.usa("W1AW")).points == 0)
        #expect(F.evaluate(d, F.canada("VE3XYZ")).points == 1)
        #expect(F.evaluate(d, F.germany("DL1ABC")).points == 3)
    }

    @Test func eachPrefixCountsOnce() {
        let d = ContestDefinition(multiplierRules: [ContestMultRule(source: .wpxPrefix)], dupeRule: .perContest)
        #expect(F.totals(d, [F.qso("K1AA"), F.qso("K2BB"), F.qso("K1CC")]).multipliers == 2)
    }

    @Test func aZoneCountsOncePerBand() {
        let d = ContestDefinition(multiplierRules: [ContestMultRule(source: .cqZone, perBand: true)])
        let t = F.totals(d, [F.qso("DL1A", zone: 14), F.qso("DL2B", "40M", zone: 14), F.qso("DL3C", zone: 14)])
        #expect(t.multipliers == 2 && t.multsBySource == ["CqZone": ["14@20M", "14@40M"]])
    }

    @Test func aSpotIsCheckedAgainstTheLog() {
        let tally = ContestTally(ContestDefinition(multiplierRules: [ContestMultRule(source: .wpxPrefix)]), me: F.ohio, log: [F.qso("K1AA")])
        #expect(tally.evaluate(F.qso("K1AA")).isDupe)
        #expect(tally.evaluate(F.qso("K1BB")) == ContestEvaluation(points: 1))
        #expect(tally.evaluate(F.qso("W7XX")).mults == ["WpxPrefix:W7"])
    }

    @Test func dupesAreLeftOutAndScoreIsPointsTimesMultipliers() {
        let d = ContestDefinition(qsoPoints: ContestPoints(default: 1, sameCountry: 0, sameContinent: 1, otherContinent: 3),
                                  multiplierRules: [ContestMultRule(source: .dxcc, perBand: true)])
        let t = F.totals(d, [F.germany("DL1A"), F.qso("G3B", dxcc: 223, "EU"), F.germany("DL1A")])
        #expect((t.qsos, t.dupes, t.points, t.multipliers, t.score) == (2, 1, 6, 2, 12))
    }

    // MARK: Sides

    static let california = ContestMyExchange(country: "United States", continent: "NA", state: "CA")

    @Test func theOperatorsSide() {
        #expect(ContestTally.role(in: ContestDefinition(), of: F.ohio) == .all)
        #expect(ContestTally.role(in: F.ohioParty, of: F.ohio) == .inArea)
        #expect(ContestTally.role(in: F.ohioParty, of: Self.california) == .outArea)
        var chosen = Self.california
        chosen.roleOverride = .inArea
        #expect(ContestTally.role(in: F.ohioParty, of: chosen) == .inArea)
    }

    @Test func outsideTheStateOnlyTheStateCounts() {
        let county = F.evaluate(F.ohioParty, as: Self.california, F.usa("W8XYZ", "FRA"))
        #expect(county.points == 2 && county.mults.contains("State:FRA"))
        #expect(F.evaluate(F.ohioParty, as: Self.california, F.usa("K5AAA", "TX")) == ContestEvaluation())
    }

    @Test func insideTheStateEveryoneCounts() {
        var dx = F.germany("DL1CCC")
        dx.contest?.rcvdState = "DX"
        let t = F.totals(F.ohioParty, [F.usa("W8AAA", "ALL"), F.usa("K5BBB", "TX"), dx])
        #expect(t.qsos == 3 && t.points == 6)
        #expect(t.multsBySource["State"] == ["ALL", "DX", "TX"] && t.multsBySource["Dxcc"]?.contains("230") == true)
    }

    // MARK: The built-in contests

    @Test(arguments: [
        ("cq-ww-cw", F.canada("VE3X"), 2), ("cq-ww-cw", F.germany("DL1A"), 3), ("cq-ww-cw", F.usa("W1AW"), 0),
        ("cq-wpx-cw", F.germany("DL1A"), 3), ("cq-wpx-cw", F.germany("DL1A", "40M"), 6),
        ("cq-wpx-cw", F.canada("VE3X"), 2), ("cq-wpx-cw", F.canada("VE3X", nil, "40m"), 4),
        ("cq-wpx-cw", F.usa("W1AW", nil, "40M"), 1),
        ("cq-vhf", F.usa("W9X", nil, "6M"), 1), ("cq-vhf", F.usa("W9X", nil, "2m"), 2),
        ("arrl-vhf", F.usa("W9X", nil, "6M"), 1), ("arrl-vhf", F.usa("W9X", nil, "70cm"), 2),
        ("arrl-160m", F.mexico("XE1X", "160M"), 5), ("arrl-160m", F.germany("DL1A", "160M"), 5),
        ("arrl-160m", F.usa("W1AW", nil, "160M"), 2), ("arrl-160m", F.canada("VE3X", nil, "160M"), 2),
    ])
    func points(contest: String, qso: Qso, expected: Int) {
        #expect(F.evaluate(F.seed(contest), qso).points == expected)
    }

    @Test func pointsByMode() {
        let d = ContestDefinition(qsoPoints: ContestPoints(byMode: ["CW": 2, "PH": 1]))
        #expect(F.evaluate(d, F.qso("N8SDR")).points == 2)
        #expect(F.evaluate(d, F.qso("N8SDR", "20M", "SSB")).points == 1)
    }

    @Test(arguments: [("5678", 2), ("0", 1), ("", 1)])
    func tenTenMembersCountDouble(number: String, points: Int) {
        let q = F.qso("W5X", "10M", dxcc: 291, "NA", contest: ContestInfo(rcvdFields: ["nr": number]))
        #expect(F.evaluate(F.seed("ten-ten"), q).points == points)
    }

    @Test func pointsGrowWithDistance() {
        var me = F.ohio
        me.grid = "EN80"
        func points(_ grid: String) -> Int {
            F.evaluate(F.seed("stew-perry"), as: me, F.qso("W7X", "160M", contest: ContestInfo(rcvdGrid: grid))).points
        }
        #expect(points("EN80") == 1 && points("DM43") > 3 && points("JO31") > points("DM43"))
    }

    @Test func winterFieldDay() {
        var me = ContestMyExchange(country: "United States", continent: "NA", power: "QRP", bonusPoints: 1500)
        let d = F.seed("winter-field-day")
        // USB is the same multiplier as SSB, and RTTY the same as FT8.
        let t = F.totals(d, as: me, [F.qso("W1A", "40M"), F.qso("W2B"), F.qso("W3C", "20M", "SSB"), F.qso("W4D", "20M", "USB"),
                                 F.qso("W5E", "20M", "FT8"), F.qso("W6F", "20M", "RTTY")])
        #expect((t.qsos, t.points, t.multipliers, t.bonusPoints, t.score) == (6, 10, 4, 1500, 10 * 4 * 4 + 1500))

        me.power = "LOW"
        #expect(F.totals(d, as: me, []).score == 0 && F.totals(d, as: me, []).bonusPoints == 0)
        me.bonusPoints = nil
        let low = F.totals(d, as: me, [F.qso("W1A", "40M"), F.qso("W2B", "40M", "SSB")])
        #expect((low.points, low.multipliers, low.bonusPoints, low.score) == (3, 2, 0, 12))
    }

    @Test func tenMeterMultipliersCountOncePerMode() {
        let t = F.totals(F.seed("arrl-10m"), [F.germany("DL1A", "10M"), F.germany("DL2B", "10M", "USB"), F.germany("DL3C", "10M", "LSB")])
        #expect(t.points == 8 && t.multipliers == 2)
    }

    @Test(arguments: [("QRP", 20), ("HIGH", 4), (nil, 4)] as [(String?, Int)])
    func fieldDayPower(power: String?, score: Int) {
        let t = F.totals(F.seed("arrl-field-day"), as: ContestMyExchange(power: power), [F.qso("W1AW"), F.qso("K1ABC")])
        #expect(t.points == 4 && t.score == score)
    }
}

/// Ported from ArrlDxScoringTests, CqWw160ScoringTests and NaqpSprintScoringTests.
struct ContestSeedScoringTests {
    private static let german = ContestMyExchange(country: "Germany", continent: "EU")

    @Test func arrlDxSides() {
        let d = F.seed("arrl-dx-cw")
        let dx = F.evaluate(d, F.germany("DL1ABC"))
        #expect(dx.points == 3 && dx.mults.count == 1)
        #expect(F.evaluate(d, F.usa("W1AW", "CT")) == ContestEvaluation())
        let state = F.evaluate(d, as: Self.german, F.usa("W1AW", "CT"))
        #expect(state.points == 3 && state.mults == ["State:CT@20M"])
        #expect(F.evaluate(d, as: Self.german, F.germany("F5XYZ")).points == 0)
    }

    @Test func seedDetails() {
        #expect(F.seed("cq-ww-rtty").bands == ["80M", "40M", "20M", "15M", "10M"])
        let top = F.seed("cq-160-cw").qsoPoints
        #expect(top.sameCountry == 2 && top.otherContinent == 10 && top.default == 5)
        #expect(F.seed("arrl-10m").qsoPoints.byMode == ["PH": 2, "CW": 4])
        #expect(F.seed("arrl-field-day").qsoPoints.byMode == ["PH": 1, "CW": 2, "RTTY": 2, "DIGI": 2])
        #expect(!F.seed("naqp-rtty").bands.contains("160M") && F.seed("naqp-cw").bands.contains("160M"))
        #expect(F.seed("na-sprint-cw").bands == ["80M", "40M", "20M"])
        #expect(F.seed("ten-ten").multiplierRules.isEmpty && F.seed("ten-ten").dupeRule == .perContest)
    }

    /// The USA and Canada count by their states and provinces, and not again as countries.
    @Test func cq160CountsHomeStationsOnce() {
        let log = [F.usa("W1AW", "CT", "160M"), F.canada("VE3ABC", "ON", "160M"), F.germany("DL1ABC", "160M")]
        #expect(F.totals(F.seed("cq-160-cw"), log).multsBySource == ["State": ["CT", "ON"], "DxccExceptHome": ["Germany"]])
    }

    @Test(arguments: ["naqp-cw", "na-sprint-cw"])
    func northAmericanContestsCountNoOtherDx(id: String) {
        let d = F.seed(id), log = [F.usa("W1AW", "CT"), F.canada("VE3ABC", "ON"), F.mexico("XE1ABC"), F.germany("DL1ABC")]
        let mults = log.indices.map { F.evaluate(d, after: Array(log[..<$0]), log[$0]).mults }
        #expect(mults.map(\.count) == [1, 1, 1, 0])
        #expect(F.evaluate(d, F.germany("DL1ABC")).points > 0)
    }
}

/// Ported from ContestConditionalExchangeTests.
struct ContestExchangeTests {
    @Test(arguments: ["arrl-rtty-roundup", "arrl-10m", "arrl-160m"])
    func sidesOfTheWorkedStation(id: String) {
        #expect(ContestTally.role(in: F.seed(id), worked: F.usa("W1AW")) == .inArea)
        #expect(ContestTally.role(in: F.seed(id), worked: F.germany("DL1ABC")) == .dx)
        #expect(ContestTally.role(in: F.seed("cq-ww-cw"), worked: F.germany("DL1ABC")) == .all)
    }

    @Test func fieldsByTheWorkedStation() {
        func keys(_ id: String, _ role: ContestRole) -> [String] {
            F.seed(id).rcvdExchange.filter { $0.applies(to: role) }.map(\.key)
        }
        #expect(keys("arrl-rtty-roundup", .inArea) == ["rst", "state"] && keys("arrl-rtty-roundup", .dx) == ["rst", "serial"])
        #expect(keys("arrl-10m", .inArea) == ["rst", "state"] && keys("arrl-10m", .dx) == ["rst", "serial"])
        #expect(keys("arrl-160m", .inArea) == ["rst", "section"] && keys("arrl-160m", .dx) == ["rst"])
    }

    private static func entity(_ call: String) throws -> DxccEntity? {
        try ReferenceData.load(from: ReferenceData.bundledFolder).cty.lookup(call)
    }

    /// A state typed before the call turned out to be DX must not claim a multiplier.
    @Test func aStaleStateIsDroppedFromDx() throws {
        let d = F.seed("arrl-rtty-roundup")
        var q = LoggerTest.qso("DL1ABC", mode: "RTTY")
        ContestExchange.apply(["state": "OH", "serial": "007"], to: &q, definition: d, entity: try Self.entity("DL1ABC"))
        #expect(q.contest?.rcvdState == nil && q.contest?.rcvdFields == ["serial": "007"] && q.station?.state == nil)
        #expect(F.evaluate(d, q) == ContestEvaluation(points: 1, mults: ["Dxcc:230"]))
    }

    @Test func aHomeStationKeepsItsState() throws {
        var q = LoggerTest.qso("W1AW", mode: "RTTY")
        ContestExchange.apply(["rst": "599", "state": "ma", "serial": "007"], to: &q, definition: F.seed("arrl-rtty-roundup"),
                              entity: try Self.entity("W1AW"))
        #expect(q.contest?.rcvdState == "MA" && q.contest?.serialRcvd == nil && q.contest?.exchange == "599 MA")
        #expect(q.station?.state == "MA" && q.rstRcvd == "599" && q.country == "United States")
    }

    /// The zone they sent beats the country file's guess.
    @Test func theSentZoneWins() throws {
        var q = LoggerTest.qso("W1AW")
        ContestExchange.apply(["zone": "3"], to: &q, definition: F.seed("cq-ww-cw"), entity: try Self.entity("W1AW"))
        #expect(q.station?.cqZone == 3)
    }

    @Test func placesAreChecked() {
        let fields = F.seed("naqp-cw").rcvdExchange
        #expect(ContestExchange.problem(["state": "oh"], fields: fields) == nil)
        #expect(ContestExchange.problem(["state": "DX"], fields: fields) == nil)
        #expect(ContestExchange.problem(["state": "FRA"], fields: fields) == nil)
        #expect(ContestExchange.problem(["state": "XQ"], fields: fields)?.contains("XQ") == true)
        #expect(ContestExchange.isKnownSection("sdg") && !ContestExchange.isKnownSection("ZZZ"))
        #expect(ContestPlaces.statesAndProvinces.count == 51 + 13 && ContestPlaces.sections.count == ContestPlaces.sections.uniqued)
    }
}

private extension [String] {
    var uniqued: Int { Set(self).count }
}

/// Ported from ContestReplayTests: rescoring a log in one pass gives what judging each contact
/// against the ones before it does, for every built-in contest.
struct ContestRescoreTests {
    private static let entities: [(dxcc: Int?, country: String, continent: String, zone: Int)] = [
        (291, "United States", "NA", 5), (291, "United States", "NA", 4), (1, "Canada", "NA", 4), (50, "Mexico", "NA", 6),
        (230, "Fed. Rep. of Germany", "EU", 14), (339, "Japan", "AS", 25), (nil, "Bermuda", "NA", 5), (150, "Australia", "OC", 30),
        (108, "Brazil", "SA", 11),
    ]
    private static let states = ["OH", "MI", "CA", "ON", "QC", "DX", "TX", "HAM", "CUY", "ALB", nil]
    private static let grids = ["EN80", "EN82", "FN31", "JO62", "PM95", "DM13", "XX", nil]
    static let operators = [
        ContestMyExchange(dxcc: 291, country: "United States", continent: "NA", cqZone: 5, ituZone: 8, state: "OH", county: "CUY",
                          section: "OH", grid: "EN81", power: "LOW"),
        ContestMyExchange(dxcc: 230, country: "Fed. Rep. of Germany", continent: "EU", cqZone: 14, ituZone: 28, grid: "JO62", power: "QRP"),
        ContestMyExchange(dxcc: 1, country: "Canada", continent: "NA", cqZone: 4, state: "ON", grid: "FN03", roleOverride: .outArea),
    ]

    /// Few calls, so that duplicates are common; some in lower case.
    private static func call(_ r: inout SeededRandom) -> String {
        ["K0AB", "K1AB", "W8AX", "W8BX", "VE3A", "VE3B", "DL0ZZ", "DL1ZZ", "JA1A", "XE2A", "n8sdr", "n8sds", "VK2A"].randomElement(using: &r)!
    }

    static func randomLog(_ seed: UInt64, _ d: ContestDefinition, _ count: Int) -> [Qso] {
        var r = SeededRandom(seed)
        return (0..<count).map { i in
            let e = entities.randomElement(using: &r)!
            let modes = Int.random(in: 0..<4, using: &r) > 0 ? d.modes : ["CW", "USB", "LSB", "SSB", "RTTY", "FT8", "FM"]
            let state = states.randomElement(using: &r)!
            var q = LoggerTest.qso(call(&r), band: d.bands.randomElement(using: &r)!, mode: modes.randomElement(using: &r)!,
                                   date: UtcTime.make(2026, 5, 30).addingTimeInterval(Double(i) * 60))
            q.id = String(format: "%024x", i + 1)
            (q.dxcc, q.country, q.continent) = (e.dxcc, e.country, Int.random(in: 0..<10, using: &r) == 0 ? nil : e.continent)
            q.grid = grids.randomElement(using: &r)!
            q.station = StationInfo(country: e.country, cqZone: Int.random(in: 0..<6, using: &r) == 0 ? nil : e.zone,
                                    ituZone: Int.random(in: 1..<4, using: &r), state: state?.count == 2 ? state : nil, continent: e.continent)
            q.contest = ContestInfo(sessionId: "s1", rcvdFields: ["nr": String(Int.random(in: 0..<3, using: &r))], rcvdState: state,
                                    rcvdSection: ["OH", "MI", "EMA", "ONE", nil].randomElement(using: &r)!, rcvdGrid: grids.randomElement(using: &r)!)
            return q
        }
    }

    private static func onePerOne(_ log: [Qso], _ d: ContestDefinition, _ me: ContestMyExchange) -> [ContestEvaluation] {
        log.indices.map { ContestTally(d, me: me, log: Array(log[..<$0])).evaluate(log[$0]) }
    }
    private static func stored(_ log: [Qso]) -> [ContestEvaluation] {
        log.map { ContestEvaluation(points: $0.contest!.qsoPoints!, isDupe: $0.contest!.isDupe, mults: $0.contest!.mults ?? []) }
    }

    @Test(arguments: ContestSeeds.all.map(\.id))
    func matchesJudgingOneByOne(id: String) {
        let d = F.seed(id)
        var dupes = 0, mults = 0
        for me in Self.operators {
            for seed in UInt64(1)...4 {
                var log = Self.randomLog(seed, d, 20 + Int(seed) * 11)
                #expect(ContestTally.rescore(&log, d, me: me).changed.count == log.count)
                #expect(Self.stored(log) == Self.onePerOne(log, d, me))

                // The operator corrects some contacts in the middle of the log.
                var r = SeededRandom(seed * 7919 + 1)
                log.remove(at: Int.random(in: 1..<log.count - 1, using: &r))
                log[Int.random(in: 1..<log.count, using: &r)].callsign = Self.call(&r)
                log[Int.random(in: 1..<log.count, using: &r)].band = d.bands.randomElement(using: &r)!
                log[Int.random(in: 1..<log.count, using: &r)].contest!.rcvdState = "TX"
                let before = Self.stored(log)
                let changed = ContestTally.rescore(&log, d, me: me).changed
                let after = Self.stored(log)
                #expect(after == Self.onePerOne(log, d, me))
                #expect(changed.map(\.id) == log.indices.filter { before[$0] != after[$0] }.map { log[$0].id })
                dupes += after.count(where: \.isDupe)
                mults += after.count { !$0.mults.isEmpty }
            }
        }
        #expect(dupes > 0 && (mults > 0) == (!d.multiplierRules.isEmpty))
    }

    @Test func onlyChangedScoresAreWritten() async throws {
        let store = try LoggerTest.store(), d = F.seed("cq-ww-cw")
        var log = Self.randomLog(7, d, 80)
        _ = ContestTally.rescore(&log, d, me: Self.operators[0])
        for i in log.indices { log[i].qrzSyncStatus = .synced }
        try await store.createBulk(log)
        var read = try await store.contacts(inSession: "s1")
        #expect(ContestTally.rescore(&read, d, me: Self.operators[0]).changed.isEmpty)

        // The first contact becomes the same as a later one, which is then the duplicate.
        let later = read.dropFirst().first { !$0.contest!.isDupe }!
        (read[0].callsign, read[0].band, read[0].mode) = (later.callsign, later.band, later.mode)
        let changed = ContestTally.rescore(&read, d, me: Self.operators[0]).changed
        #expect(changed.contains { $0.id == later.id && $0.isDupe } && changed.count < log.count)
        #expect(try await store.updateContestScores(changed) == changed.count)
        // A new score is no edit: nothing is queued for upload again.
        let after = try #require(try await store.get(later.id))
        #expect(after.contest?.isDupe == true && after.qrzSyncStatus == .synced && after.updatedAt == later.updatedAt)
    }

    @Test func storedEmptyMultipliersAreNoChange() {
        var log = [F.qso("K1AB", contest: ContestInfo(qsoPoints: 1, mults: []))]
        #expect(ContestTally.rescore(&log, ContestDefinition(), me: F.ohio).changed.isEmpty && log[0].contest?.mults == nil)
    }
}
