import Foundation
import Testing
@testable import Observatory

/// Ported from LiteQsoRepositoryTests.
@Suite struct QsoStoreTests {
    let store: QsoStore
    let clock = TestClock()
    let missing = "000000000000000000000001"

    init() throws { store = try LoggerTest.store(now: clock.read) }

    // Creating

    @Test func createMintsAnIdWhenThereIsNone() async throws {
        #expect(try await store.create(LoggerTest.qso()).id.count == 24)
    }

    @Test func createKeepsAGivenId() async throws {
        let q = LoggerTest.qso { $0.id = "507f1f77bcf86cd799439011" }
        #expect(try await store.create(q).id == "507f1f77bcf86cd799439011")
    }

    @Test func createStampsBothTimes() async throws {
        let q = try await store.create(LoggerTest.qso())
        #expect(q.createdAt == clock.now && q.updatedAt == clock.now)
    }

    @Test func aCreatedContactReadsBackEqualToWhatWasReturned() async throws {
        let q = try await store.create(LoggerTest.qso("VE3ABC", date: Date()) {
            $0.frequency = 14074.123
            $0.adifExtra = ["PROP_MODE": "SAT", "app_x": "1"]
            $0.qsl = QslStatus(lotw: .init(rcvd: "Y", rcvdDate: Date()))
        })
        #expect(try await store.get(q.id) == q)
        #expect(q.callsign == "VE3ABC")
    }

    @Test func creatingTheSameIdAgainReturnsTheStoredContact() async throws {
        let first = try await store.create(LoggerTest.qso("W1AW") { $0.id = "507f1f77bcf86cd799439011" })
        let again = try await store.create(LoggerTest.qso("K1ABC") { $0.id = "507f1f77bcf86cd799439011" })
        #expect(again == first)
        #expect(try await store.count() == 1)
    }

    @Test func anUnknownIdReadsAsNil() async throws {
        #expect(try await store.get(missing) == nil)
    }

    // Recent

    @Test func recentIsNewestFirst() async throws {
        let day = UtcTime.make(2026, 5, 1)
        try await store.create(LoggerTest.qso("OLD", date: day, timeOn: "0900"))
        try await store.create(LoggerTest.qso("NEW", date: day + 86400, timeOn: "1200"))
        #expect(try await store.recent(10).map(\.callsign) == ["NEW", "OLD"])
    }

    @Test func recentRespectsItsLimit() async throws {
        for i in 0..<5 { try await store.create(LoggerTest.qso("W\(i)AW")) }
        #expect(try await store.recent(3).count == 3)
    }

    // Updating

    @Test func updateReplacesFields() async throws {
        var q = try await store.create(LoggerTest.qso())
        (q.band, q.mode) = ("40m", "CW")
        #expect(try await store.update(q))
        let after = try #require(try await store.get(q.id))
        #expect(after.band == "40m" && after.mode == "CW")
    }

    @Test func editingASyncedContactMarksItModified() async throws {
        let q = try await store.create(LoggerTest.qso())
        try await store.markQrzSynced(q.id, logId: "qrz-log-123")
        var synced = try #require(try await store.get(q.id))
        #expect(synced.qrzSyncStatus == .synced)
        synced.band = "40m"
        try await store.update(synced)
        #expect(try await store.get(q.id)?.qrzSyncStatus == .modified)
    }

    @Test func updatingAnUnknownIdInsertsNothing() async throws {
        #expect(try await store.update(LoggerTest.qso { $0.id = "000000000000000000000001" }) == false)
        #expect(try await store.count() == 0)
    }

    @Test func aConfirmationOnlyEditKeepsTheSyncStateAndUpdatedAt() async throws {
        var q = try await store.create(LoggerTest.qso { $0.qrzSyncStatus = .synced })
        clock.advance(60)
        q.qsl = QslStatus(lotw: .init(rcvd: "Y"))
        try await store.update(q, bumpSyncState: false)
        let after = try #require(try await store.get(q.id))
        #expect(after.qrzSyncStatus == .synced)
        #expect(after.updatedAt == q.updatedAt)
        #expect(after.qsl?.lotw?.rcvd == "Y")
        #expect(try await store.unsyncedToQrz().isEmpty)
    }

    // Deleting

    @Test func deleteRemovesTheContact() async throws {
        let q = try await store.create(LoggerTest.qso())
        #expect(try await store.delete(q.id))
        #expect(try await store.get(q.id) == nil)
        #expect(try await store.delete(missing) == false)
    }

    @Test func deleteAllEmptiesTheLog() async throws {
        try await store.create(LoggerTest.qso("W1AW"))
        try await store.create(LoggerTest.qso("VE3ABC"))
        #expect(try await store.deleteAll() == 2)
        #expect(try await store.count() == 0)
        #expect(try await store.all().isEmpty)
    }

    // Exists: call + UTC minute + band, the one identity rule

    @Test func findMatchesOnCallMinuteAndBand() async throws {
        let at = UtcTime.make(2026, 11, 20, 23, 30)
        try await store.create(LoggerTest.qso("VO1AW", band: "40m", mode: "FT8", date: at, timeOn: "2330"))
        #expect(try await store.find(callsign: "vo1aw", at: at + 15, band: "40M") != nil)
        #expect(try await store.find(callsign: "VO1AW", at: at + 60, band: "40m") == nil)
        #expect(try await store.find(callsign: "VO1AW", at: at, band: "20m") == nil)
        #expect(try await store.find(callsign: "O1AW", at: at, band: "40m") == nil)
    }

    @Test func manyIdsReadBackTogether() async throws {
        let a = try await store.create(LoggerTest.qso("W1AW")), b = try await store.create(LoggerTest.qso("VE3ABC"))
        try await store.create(LoggerTest.qso("K1ABC"))
        #expect(Set(try await store.get(ids: [a.id, b.id]).map(\.id)) == [a.id, b.id])
    }

    // QRZ state

    @Test func markingQrzSyncedStampsTheContact() async throws {
        let q = try await store.create(LoggerTest.qso())
        #expect(try await store.markQrzSynced(q.id, logId: "qrz-12345"))
        let after = try #require(try await store.get(q.id))
        #expect(after.qrzSyncStatus == .synced && after.qrzLogId == "qrz-12345" && after.qrzSyncedAt != nil)
        #expect(try await store.markQrzSynced(missing, logId: "x") == false)
    }

    @Test func unsyncedIsNotSyncedAndModified() async throws {
        let never = try await store.create(LoggerTest.qso("A1A")), done = try await store.create(LoggerTest.qso("B1B"))
        let edited = try await store.create(LoggerTest.qso("C1C"))
        try await store.markQrzSynced([(done.id, "1"), (edited.id, "2")])
        var e = try #require(try await store.get(edited.id))
        e.band = "40m"
        try await store.update(e)
        #expect(Set(try await store.unsyncedToQrz().map(\.id)) == [never.id, edited.id])
        #expect(try await store.pendingQrzCount() == 2)
    }

    // Recent duplicate

    @Test func recentDuplicateMatchesCallBandAndModeInAnyCase() async throws {
        try await store.create(LoggerTest.qso("K1ABC", mode: "FT8"))
        let since = clock.now - 1800
        #expect(try await store.recentDuplicate(callsign: "k1abc", band: "20M", mode: "ft8", createdSince: since) != nil)
        #expect(try await store.recentDuplicate(callsign: "K1ABC", band: "40m", mode: "FT8", createdSince: since) == nil)
        #expect(try await store.recentDuplicate(callsign: "K1ABC", band: "20m", mode: "CW", createdSince: since) == nil)
    }

    @Test func recentDuplicateIgnoresAnOlderContact() async throws {
        try await store.create(LoggerTest.qso("K1ABC", mode: "FT8"))
        clock.advance(45 * 60)
        #expect(try await store.recentDuplicate(callsign: "K1ABC", band: "20m", mode: "FT8", createdSince: clock.now - 1800) == nil)
    }

    @Test func recentDuplicateIsTheNewestLogged() async throws {
        try await store.create(LoggerTest.qso("K1ABC", mode: "FT8", timeOn: "1200"))
        clock.advance(600)
        let newer = try await store.create(LoggerTest.qso("K1ABC", mode: "FT8", timeOn: "1210"))
        #expect(try await store.recentDuplicate(callsign: "K1ABC", band: "20m", mode: "FT8", createdSince: clock.now - 1800)?.id == newer.id)
    }

    // Statistics

    @Test func statisticsOfAnEmptyLogAreZero() async throws {
        #expect(try await store.statistics() == QsoStatistics())
    }

    @Test func todayIsTheUtcDay() async throws {
        try await store.create(LoggerTest.qso(date: clock.now))
        try await store.create(LoggerTest.qso(date: clock.now - 86400))
        let s = try await store.statistics()
        #expect(s.totalQsos == 2 && s.qsosToday == 1)
    }

    @Test func theHistoryCountsSquaresAndCountriesAsTheAwardsDo() async throws {
        try await store.create(LoggerTest.qso("DL1ABC") { $0.grid = "JN58td"; $0.country = "Germany"; $0.dxcc = 230 })
        try await store.create(LoggerTest.qso("DL2ABC") { $0.grid = "JN58aa"; $0.country = "Fed. Rep. of Germany"; $0.dxcc = 230 })
        try await store.create(LoggerTest.qso("W1AW") { $0.grid = "JJ00AA"; $0.country = "United States"; $0.dxcc = 291 })
        try await store.create(LoggerTest.qso("T3ST") { $0.country = "NON-DXCC"; $0.qsl = QslStatus(lotw: .init(rcvd: "V")) })
        let s = try await store.statistics()
        #expect(s.uniqueGrids == 1 && s.uniqueCountries == 2 && s.lotwConfirmed == 1)
    }

    @Test func statisticsCountDistinctCallsGridsAndCountries() async throws {
        try await store.create(LoggerTest.qso("W1AW") { $0.grid = "FN31"; $0.country = "United States" })
        try await store.create(LoggerTest.qso("w1aw") { $0.grid = "FN31"; $0.country = "United States" })
        try await store.create(LoggerTest.qso("VE3ABC") { $0.grid = "EN90"; $0.country = "Canada" })
        try await store.create(LoggerTest.qso("K1ABC"))
        let s = try await store.statistics()
        #expect(s.uniqueCallsigns == 3 && s.uniqueGrids == 2 && s.uniqueCountries == 2)
    }

    @Test func statisticsSplitByBandAndMode() async throws {
        for (b, m) in [("20m", "SSB"), ("20M", "cw"), ("40m", "CW")] { try await store.create(LoggerTest.qso(band: b, mode: m)) }
        let s = try await store.statistics()
        #expect(s.byBand == ["20m": 2, "40m": 1] && s.byMode == ["SSB": 1, "CW": 2])
    }

    @Test func onlyLotwConfirmationsCountAsLotwConfirmed() async throws {
        try await store.create(LoggerTest.qso("K1ABC") { $0.qsl = QslStatus(lotw: .init(rcvd: "Y")) })
        try await store.create(LoggerTest.qso("K2ABC") { $0.qsl = QslStatus(lotw: .init(rcvd: "y")) })
        try await store.create(LoggerTest.qso("K3ABC") { $0.qsl = QslStatus(lotw: .init(sent: "Y")) })
        try await store.create(LoggerTest.qso("K4ABC") { $0.qsl = QslStatus(rcvd: "Y") })
        try await store.create(LoggerTest.qso("K5ABC"))
        let s = try await store.statistics()
        #expect(s.totalQsos == 5 && s.lotwConfirmed == 2)
    }

    @Test func statisticsLeaveOutContactsMadeUnderAnotherCall() async throws {
        try await store.create(LoggerTest.qso("K1ABC"))
        try await store.create(LoggerTest.qso("K2ABC") { $0.contest = ContestInfo(stationCallsign: "w1aw") })
        try await store.create(LoggerTest.qso("K3ABC") { $0.contest = ContestInfo(stationCallsign: "n9bc") })
        #expect(try await store.statistics(myCall: "N9BC").totalQsos == 2)
    }

    // Changes and documents

    @Test func everyCommittedWriteIsAnnounced() async throws {
        var changes = store.changes.stream().makeAsyncIterator()
        let q = try await store.create(LoggerTest.qso())
        guard case .added(let added)? = await changes.next() else { return #expect(Bool(false), "no added") }
        #expect(added == [q])
        try await store.mutate(q.id) { $0.comment = "x"; return true }
        guard case .updated(let updated)? = await changes.next() else { return #expect(Bool(false), "no updated") }
        #expect(updated.first?.comment == "x")
        try await store.delete(q.id)
        guard case .deleted(let ids)? = await changes.next() else { return #expect(Bool(false), "no deleted") }
        #expect(ids == [q.id])
    }

    @Test func documentsKeepOneValuePerKindAndId() async throws {
        try await store.putDocument(["a": 1], kind: "k", id: "1")
        try await store.putDocument(["a": 2], kind: "k", id: "1")
        try await store.putDocument(["b": 3], kind: "other", id: "1")
        #expect(try await store.document([String: Int].self, kind: "k", id: "1") == ["a": 2])
        #expect(try await store.documents([String: Int].self, kind: "k").count == 1)
        #expect(try await store.deleteDocument(kind: "k", id: "1"))
        #expect(try await store.document([String: Int].self, kind: "k", id: "1") == nil)
    }
}
