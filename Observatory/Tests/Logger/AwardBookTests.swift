import Foundation
import Testing
@testable import Observatory

/// Keeping answers until something changes. Ported from AwardResultCacheTests.
@Suite struct AwardBookTests {
    let store: QsoStore
    let settings = LoggerSettingsStore(url: nil)
    let book: AwardBook

    init() throws {
        store = try LoggerTest.store()
        try settings.update { $0.station.callsign = "N8SDR" }
        book = AwardBook(store: store, reference: TestReference.data, station: OperatorStation(settings: settings))
    }

    private static let germany = AwardTest.qso("DL1ABC", country: "Germany", confirmed: [.eqsl])

    /// Waits until the book has seen the change made in `body`.
    private func changing(_ body: () async throws -> Void) async throws {
        var changes = book.changes.stream().makeAsyncIterator()
        try await body()
        await changes.next()
    }

    @Test func nothingIsCountedAgainWithoutAChange() async throws {
        try await changing { try await store.create(Self.germany) }
        let first = try await book.result(for: .dxcc)
        for _ in 0..<5 { #expect(try await book.result(for: .dxcc) == first) }
        #expect(await book.logReads == 1)
        #expect(await book.counts == 1)
        _ = try await book.result(for: .dxcc, AwardFilter(band: "40m"))
        _ = try await book.result(for: .was)
        _ = try await book.result(for: .was)
        #expect(await book.logReads == 1, "another question reads the same log")
        #expect(await book.counts == 3)
    }

    @Test func aNewContactIsCounted() async throws {
        try await changing { try await store.create(Self.germany) }
        #expect(try await book.result(for: .dxcc).table.worked() == 1)
        try await changing { try await store.create(AwardTest.qso("VP8ABC", country: "Falkland Islands")) }
        #expect(try await book.result(for: .dxcc).table.worked() == 2)
        #expect(await book.logReads == 2)
    }

    @Test func anotherStationCallIsAnotherCount() async throws {
        try await changing { try await store.create(AwardTest.qso("DL1ABC", country: "Germany") { $0.contest = ContestInfo(stationCallsign: "W8CLUB") }) }
        #expect(try await book.result(for: .dxcc).table.worked() == 0)
        try await changing { try settings.update { $0.station.callsign = "W8CLUB" } }
        #expect(try await book.result(for: .dxcc).table.worked() == 1)
    }

    /// The logbook's own call is usually empty in Lyra, which has one already.
    @Test func theCallSetInLyraIsUsedWhenTheLogbookHasNone() async throws {
        let blank = LoggerSettingsStore(url: nil)
        let book = AwardBook(store: store, reference: TestReference.data, station: OperatorStation(settings: blank, lyra: StationIdentity(callsign: "W8CLUB")))
        try await store.create(AwardTest.qso("DL1ABC", country: "Germany") { $0.contest = ContestInfo(stationCallsign: "W8CLUB") })
        #expect(try await book.result(for: .dxcc).table.worked() == 1)
        #expect(try await book.glance(typing: "W8CLUB")?.isMine == true)
    }

    @Test func otherSettingsChangeNothing() async throws {
        _ = try await book.result(for: .dxcc)
        try settings.update { $0.station.city = "Dayton" }
        #expect(try await book.result(for: .dxcc).table.worked() == 0)
        #expect(await book.logReads == 1)
    }

    @Test func aNewCountryFileIsUsed() async throws {
        let reference = try ReferenceData.load(from: ReferenceData.bundledFolder)
        let book = AwardBook(store: store, reference: reference, station: OperatorStation(settings: settings))
        _ = try await book.result(for: .waz)
        let file = try String(contentsOf: ReferenceData.bundledFolder.appending(path: "cty.dat"), encoding: .utf8)
        _ = try await reference.updateCty(using: FakeHttpTransport(status: 200, file))
        _ = try await book.result(for: .waz)
        #expect(await book.logReads == 2)
    }

    /// After any mix of writes, every kept answer is what a fresh count of the log gives.
    @Test func answersMatchAFreshCountThroughRandomWrites() async throws {
        var rng = SeededRandom(424242)
        var minute = 0
        func row() -> Qso {
            minute += 1
            return Self.randomContact(minute: minute, using: &rng)
        }
        try await changing { try await store.createBulk((0..<200).map { _ in row() }) }
        let filters = [AwardFilter(), AwardFilter(band: "20m"), AwardFilter(mode: .group(.cw)), AwardFilter(from: UtcTime.make(2024, 6, 1, 2))]
        for round in 0..<6 {
            let ids = try await store.all().map(\.id)
            let edited = ids.randomElement(using: &rng)!, deleted = ids.randomElement(using: &rng)!, new = row()
            try await changing { try await store.create(new) }
            try await changing {
                _ = try await store.mutate(edited) { q in
                    (q.band, q.grid) = ("6m", "FN31")
                    q.qsl = QslStatus(lotw: .init(rcvd: "Y"))
                    return true
                }
            }
            try await changing { try await store.delete(deleted) }

            let fresh = AwardLog(try await store.all(), myCall: "N8SDR", reference: TestReference.data)
            for award in Award.allCases {
                for filter in filters {
                    #expect(try await book.result(for: award, filter) == fresh.result(for: award, filter), "\(award) round \(round)")
                }
            }
            #expect(try await book.glance(typing: "K1JT") == fresh.glance(typing: "K1JT"))
        }
    }

    /// A contact that touches many awards at once.
    static func randomContact(minute: Int, using rng: inout SeededRandom) -> Qso {
        let (call, country) = [("W1AW", "United States"), ("K1JT", "United States"), ("DL1ABC", "Germany"), ("JA1XYZ", "Japan"),
                               ("VK2AB", "Australia"), ("G4ABC", "England"), ("ZS6XY", "South Africa"), ("PY2AA", "Brazil"),
                               ("VE3XX", "Canada"), ("KL7AA", "Alaska")].randomElement(using: &rng)!
        func chance(_ n: Int) -> Bool { Int.random(in: 0..<n, using: &rng) == 0 }
        var extra: AdifExtra = [:]
        if chance(4) { extra["POTA_REF"] = "US-000\(Int.random(in: 0..<5, using: &rng))" }
        if chance(4) { extra["MY_POTA_REF"] = "US-0001" }
        if chance(4) { extra["IOTA"] = "NA-00\(Int.random(in: 0..<5, using: &rng))" }
        if chance(5) { extra["PROP_MODE"] = "SAT"; extra["SAT_NAME"] = chance(2) ? "AO-91" : "SO-50" }
        if chance(3) { extra["CNTY"] = "CT,HARTFORD" }
        let isUs = country == "United States"
        return AwardTest.qso(
            call, ["20m", "40m", "6m", "2m", "80m", "10m"].randomElement(using: &rng)!, ["CW", "SSB", "FT8"].randomElement(using: &rng)!,
            country: country, state: isUs ? ["CT", "MA", "TX", "CA"].randomElement(using: &rng)! : nil,
            grid: "\(chance(2) ? "FN" : "EM")\(Int.random(in: 10..<44, using: &rng))",
            date: UtcTime.make(2024, 6, 1) + Double(minute * 60),
            confirmed: chance(3) ? [.lotw] : chance(3) ? [.eqsl] : [], extra: extra
        ) { q in
            if chance(6) { q.contest = ContestInfo(contestId: "CQ-WW", stationCallsign: chance(2) ? "N8SDR" : "W8CLUB") }
        }
    }
}

@Suite @MainActor struct AwardsModelTests {
    let store: QsoStore
    let settings = LoggerSettingsStore(url: nil)
    let book: AwardBook
    let model: AwardsModel

    init() throws {
        store = try LoggerTest.store()
        book = AwardBook(store: store, reference: TestReference.data, station: OperatorStation(settings: settings))
        model = AwardsModel(book: book, settings: settings, pause: .zero)
    }

    @Test func followsTheLog() async throws {
        let following = Task { await model.follow() }
        defer { following.cancel() }
        #expect(try await LoggerTest.eventually { model.result != nil })
        #expect(model.result?.table.worked() == 0 && model.problem == nil)
        try await store.create(AwardTest.qso("DL1ABC", country: "Germany"))
        #expect(try await LoggerTest.eventually { model.result?.table.worked() == 1 })
        #expect(model.bands == ["20m"] && model.modes == ["SSB"])
    }

    @Test func choosingAnAwardOrFilterCountsIt() async throws {
        try await store.create(AwardTest.us("W1AW", "CT"))
        model.award = .was
        #expect(try await LoggerTest.eventually { model.result?.award == .was && model.result?.table.worked() == 1 })
        model.filter.band = "40m"
        #expect(try await LoggerTest.eventually { model.result?.table.worked() == 0 })
        model.filter.band = nil
        #expect(try await LoggerTest.eventually { model.result?.table.worked() == 1 })
    }

    @Test func showsTheRowsAskedFor() async throws {
        try await store.create(AwardTest.us("W1AW", "CT", confirmed: [.eqsl]))
        try await store.create(AwardTest.us("K5ABC", "TX"))
        model.award = .was
        #expect(try await LoggerTest.eventually { model.result?.table.worked() == 2 })
        for (show, rule, states) in [(.worked, .any, ["CT", "TX"]), (.confirmed, .any, ["CT"]), (.confirmed, .awardRules, []),
                                     (.unconfirmed, .awardRules, ["CT", "TX"]), (.unconfirmed, .any, ["TX"])]
            as [(AwardsModel.Show, ConfirmationRule, [String])] {
            (model.show, model.rule) = (show, rule)
            #expect(model.rows.map(\.id) == states, "\(show) \(rule)")
        }
        model.show = .needed
        #expect(model.rows.count == 48)
        model.show = .all
        #expect(model.rows.count == 50)
    }

    @Test func sortsTheRows() async throws {
        for (call, country, day) in [("JA1ABC", "Japan", 1), ("JA2ABC", "Japan", 2), ("DL1ABC", "Germany", 5), ("F5ABC", "France", 3)] {
            try await store.create(AwardTest.qso(call, country: country, date: UtcTime.make(2026, 1, day)))
        }
        model.show = .worked
        await model.refresh()
        for (sort, prefixes) in [(.award, ["DL", "F", "JA"]), (.prefix, ["DL", "F", "JA"]), (.continent, ["JA", "DL", "F"]),
                                 (.contacts, ["JA", "DL", "F"]), (.latest, ["DL", "F", "JA"])] as [(AwardsModel.Sort, [String])] {
            model.sort = sort
            #expect(model.rows.map(\.detail) == prefixes, "\(sort)")
        }
    }

    @Test func parksAreShownWhateverIsChosen() async throws {
        try await store.create(AwardTest.qso("W1AW", extra: ["POTA_REF": "US-0001"]))
        (model.award, model.show) = (.pota, .needed)
        await model.refresh()
        #expect(model.rows.map(\.id) == ["US-0001"])
    }

    @Test func theRuleIsRememberedAndNeedsNoRecount() async throws {
        #expect(model.rule == .awardRules)
        await model.refresh()
        model.rule = .any
        await model.refresh()
        #expect(await book.counts == 1)
        #expect(AwardsModel(book: book, settings: settings).rule == .any)
    }

    @Test func aTypedCallShowsItsEntity() async throws {
        try await store.create(AwardTest.qso("DL1ABC", country: "Germany"))
        model.glanceCall = "DL"
        #expect(try await LoggerTest.eventually { model.glance?.entity.name == "Fed. Rep. of Germany" })
        model.glanceCall = ""
        #expect(try await LoggerTest.eventually { model.glance == nil })
    }
}
