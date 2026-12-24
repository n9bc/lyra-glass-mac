import Foundation
import Testing
@testable import Observatory

/// Ported from LiteQsoRepositorySearchPagingTests: every page of every filter is compared with a
/// plain filter-and-sort over the whole log.
@Suite struct QsoStoreSearchTests {
    static let calls = ["W1AW", "K1ABC", "w1lower", "VE3XYZ", "DL1ABC/P", "W1AW/4", "JA1AB"]
    static let names: [String?] = ["Bob", "alice", "BOBBY", nil, "Ann Bobson", nil]
    static let bands = ["20m", "40m", "40M", "6m"]
    static let modes = ["SSB", "FT8", "cw", "CW"]
    static let times = ["0000", "0959", "1200", "123045", "2359", "235959", ""]

    let store: QsoStore
    let log: [Qso]

    init() async throws {
        var rnd = SeededRandom(20240601)
        var instants: [Date] = []
        for d in 1...4 {
            instants += [UtcTime.make(2024, 3, d), UtcTime.make(2024, 3, d, 9, 59), UtcTime.make(2024, 3, d, 12), UtcTime.make(2024, 3, d, 23, 59, 59)]
        }
        let rows = (1...520).map { i in
            LoggerTest.qso(Self.calls.randomElement(using: &rnd)!, band: Self.bands.randomElement(using: &rnd)!,
                           mode: Self.modes.randomElement(using: &rnd)!, date: instants.randomElement(using: &rnd)!,
                           timeOn: Self.times.randomElement(using: &rnd)!) {
                $0.id = String(format: "%024x", i)
                $0.name = Self.names.randomElement(using: &rnd)!
                $0.dxcc = [291, 223, nil].randomElement(using: &rnd)!
            }
        }
        store = try LoggerTest.store()
        log = try await store.createBulk(rows)
    }

    func expected(_ s: QsoSearch) -> [Qso] {
        log.filter { q in
            (s.callsign.map { q.callsign.uppercased().contains($0.uppercased()) } ?? true)
                && (s.name.map { q.name?.uppercased().contains($0.uppercased()) ?? false } ?? true)
                && (s.band.map { q.band.uppercased() == $0.uppercased() } ?? true)
                && (s.mode.map { q.mode.uppercased() == $0.uppercased() } ?? true)
                && (s.fromDate.map { UtcTime.isoDay(q.qsoDate) >= UtcTime.isoDay($0) } ?? true)
                && (s.toDate.map { UtcTime.isoDay(q.qsoDate) <= UtcTime.isoDay($0) } ?? true)
                && (s.dxcc.map { q.dxcc == $0 } ?? true)
        }.sorted {
            ($1.qsoDate, $1.timeOn, $0.id) < ($0.qsoDate, $0.timeOn, $1.id)
        }
    }

    static let filters: [QsoSearch] = [
        .init(), .init(callsign: "W1"), .init(callsign: "w1"), .init(callsign: "/P"), .init(callsign: "ZZZ"),
        .init(name: "bob"), .init(name: "BOB"), .init(band: "40m"), .init(band: "40M"), .init(mode: "CW"), .init(dxcc: 291),
        .init(fromDate: UtcTime.make(2024, 3, 2)), .init(toDate: UtcTime.make(2024, 3, 2)),
        .init(fromDate: UtcTime.make(2024, 3, 2), toDate: UtcTime.make(2024, 3, 3)),
        .init(callsign: "ab", band: "20m"),
        .init(name: "bo", mode: "FT8", fromDate: UtcTime.make(2024, 3, 1), toDate: UtcTime.make(2024, 3, 3)),
        .init(callsign: "1", name: "a", band: "40m", mode: "SSB", fromDate: UtcTime.make(2024, 3, 1), toDate: UtcTime.make(2024, 3, 4), dxcc: 223),
    ]

    @Test(arguments: filters) func everyPageAndTotalMatchAPlainSort(filter: QsoSearch) async throws {
        let all = expected(filter)
        for size in [5, 50, 1000] {
            for skip in stride(from: 0, to: all.count + size, by: size) {
                var s = filter
                (s.limit, s.skip) = (size, skip)
                let page = try await store.search(s)
                #expect(page.total == all.count)
                #expect(page.items.map(\.id) == all.dropFirst(skip).prefix(size).map(\.id))
            }
        }
        for skip in [0, 1, 33] {
            var s = filter
            (s.limit, s.skip) = (nil, skip)
            #expect(try await store.search(s).items.map(\.id) == all.dropFirst(skip).map(\.id))
        }
    }

    @Test func theWholeLogComesBackInTheSameOrder() async throws {
        #expect(try await store.search(.everything).items.map(\.id) == store.all().map(\.id))
        #expect(try await store.all().count == 520)
    }

    @Test func aZeroOrNegativeLimitGivesOnlyTheTotal() async throws {
        #expect(try await store.search(.init(limit: 0)) == QsoPage(items: [], total: 520))
        #expect(try await store.search(.init(limit: -5)).items.isEmpty)
        #expect(try await store.search(.init(skip: 520)) == QsoPage(items: [], total: 520))
        #expect(try await store.search(.init(limit: 5, skip: -3)).items.count == 5)
    }

    @Test func aPageWalksTheOrderIndexWithoutSorting() async throws {
        let plan = try await store.queryPlan("SELECT data FROM qsos ORDER BY date DESC, time_on DESC, id LIMIT 50")
        #expect(plan.contains("qsos_order"))
        #expect(!plan.contains("TEMP B-TREE"))
        let session = try await store.queryPlan("SELECT data FROM qsos WHERE contest_session = 'x'")
        #expect(session.contains("qsos_session"))
        #expect(try await store.queryPlan("SELECT data FROM qsos WHERE id = 'x'").contains("SEARCH"))
    }

    @Test func aContestSessionReturnsOnlyItsOwnInOrder() async throws {
        let day = UtcTime.make(2024, 3, 1)
        for (call, hour, session) in [("K1B", 13, "s-1"), ("K1A", 12, "s-1"), ("K1C", 14, "s-2")] {
            try await store.create(LoggerTest.qso(call, date: day + Double(hour) * 3600) { $0.contest = ContestInfo(sessionId: session) })
        }
        #expect(try await store.contacts(inSession: "s-1").map(\.callsign) == ["K1A", "K1B"])
        #expect(try await store.contacts(inSession: "nope").isEmpty)
    }
}

@Suite struct QsoStoreSizeTests {
    /// M1's "done when": every page of a 25,000 contact log inside a second.
    @Test func aLogOf25000PagesInUnderASecond() async throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try QsoStore(url: folder.appending(path: "log.sqlite"))
        var rnd = SeededRandom(1)
        let start = UtcTime.make(2015, 1, 1)
        try await store.createBulk((0..<25_000).map { i in
            LoggerTest.qso(QsoStoreSearchTests.calls.randomElement(using: &rnd)! + "\(i % 1000)",
                           band: QsoStoreSearchTests.bands.randomElement(using: &rnd)!, mode: "CW",
                           date: start + Double(Int.random(in: 0..<(60 * 24 * 3650), using: &rnd)) * 60) {
                $0.name = QsoStoreSearchTests.names.randomElement(using: &rnd)!
                $0.station = StationInfo(name: $0.name, qth: "Somewhere", grid: "FN31", country: "United States")
            }
        })
        let clock = ContinuousClock()
        for s in [QsoSearch(limit: 50, skip: 0), .init(limit: 50, skip: 24_900), .init(callsign: "AW", name: "bob", band: "20m", limit: 100, skip: 100)] {
            let took = try await clock.measure { _ = try await store.search(s) }
            #expect(took < .seconds(1), "\(took)")
        }
        #expect(try await store.all().count == 25_000)
    }
}
