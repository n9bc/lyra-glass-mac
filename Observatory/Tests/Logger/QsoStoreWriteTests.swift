import Foundation
import Testing
@testable import Observatory

/// Ported from LiteQsoRepositoryBulkWriteTests, FieldLevelWriteRaceTests, QsoSnapshotDeltaTests and
/// DirectModeDurabilityTests.
@Suite struct QsoStoreWriteTests {
    let clock = TestClock()
    let store: QsoStore
    let day = UtcTime.make(2026, 3, 10)

    init() throws { store = try LoggerTest.store(now: clock.read) }

    func seed(_ n: Int, qrz: SyncStatus = .synced) async throws -> [Qso] {
        try await store.createBulk((0..<n).map { i in
            LoggerTest.qso("W\(i % 10)AW\(i)", date: day) {
                $0.qrzSyncStatus = qrz
                $0.qrzLogId = qrz == .synced ? "log-\(i)" : nil
                $0.country = "Old"
            }
        })
    }

    @Test func updateManyWritesEveryRow() async throws {
        let rows = try await seed(1201).map { q in var q = q; q.name = "bulk"; return q }
        #expect(try await store.updateMany(rows, bumpSyncState: false) == 1201)
        #expect(try await store.all().allSatisfy { $0.name == "bulk" })
    }

    @Test func updateManyWithABumpRequeuesSyncedContacts() async throws {
        var rows = try await seed(2)
        rows[1].qrzSyncStatus = .notSynced
        clock.advance(5)
        try await store.updateMany(rows, bumpSyncState: true)
        let a = try #require(try await store.get(rows[0].id))
        #expect(a.qrzSyncStatus == .modified && a.updatedAt == clock.now && a.createdAt == rows[0].createdAt)
        #expect(try await store.get(rows[1].id)?.qrzSyncStatus == .notSynced)
    }

    @Test func updateManySkipsMissingAndBlankIds() async throws {
        let rows = try await seed(2)
        let ghost = LoggerTest.qso { $0.id = "no-such-row" }, blank = LoggerTest.qso()
        #expect(try await store.updateMany([rows[0], ghost, blank], bumpSyncState: false) == 1)
        #expect(try await store.count() == 2)
    }

    @Test func markingQrzSyncedTouchesOnlyTheIdsGiven() async throws {
        let rows = try await seed(1201, qrz: .notSynced)
        #expect(try await store.markQrzSynced(rows.prefix(1100).map { ($0.id, "qrz-\($0.id)") }) == 1100)
        #expect(try await store.pendingQrzCount() == 101)
        #expect(try await store.get(rows[0].id)?.qrzLogId == "qrz-\(rows[0].id)")
        #expect(try await store.markAllQrzSynced() == 101)
        #expect(try await store.pendingQrzCount() == 0)
    }

    @Test func aDateRepairKeepsEveryFlag() async throws {
        let rows = try await seed(3)
        clock.advance(60)
        #expect(try await store.repairDates(rows.map { ($0.id, day + 3600) }) == 3)
        let after = try #require(try await store.get(rows[2].id))
        #expect(after.qsoDate == day + 3600 && after.qrzSyncStatus == .synced && after.qrzLogId == "log-2")
        #expect(after.updatedAt == rows[2].updatedAt)
    }

    @Test func aCountryRepairSetsBothCopiesAndKeepsFlags() async throws {
        let rows = try await seed(2)
        try await store.mutate(rows[0].id) { $0.station = StationInfo(country: "Old"); return true }
        #expect(try await store.repairCountries(rows.map { ($0.id, "United States") } + [("no-such-row", "x")]) == 2)
        let a = try #require(try await store.get(rows[0].id))
        #expect(a.country == "United States" && a.station?.country == "United States" && a.qrzSyncStatus == .synced)
        #expect(try await store.get(rows[1].id)?.station == nil)
    }

    @Test func aWriteThatFailsPartWayChangesNothing() async throws {
        struct Boom: Error {}
        let rows = try await seed(600)
        await #expect(throws: Boom.self) {
            var seen = 0
            try await store.mutate(ids: rows.map(\.id)) { q in
                seen += 1
                if seen == 550 { throw Boom() }
                q.name = "written"
                return true
            }
        }
        #expect(try await store.all().allSatisfy { $0.name == nil })
        #expect(try await store.updateMany([rows[0]], bumpSyncState: false) == 1)
    }

    // A service's write must not undo an edit made after the service read the contact.

    @Test func serviceWritesKeepALaterEdit() async throws {
        let stale = try await store.create(LoggerTest.qso("K1AAA") { $0.contest = ContestInfo(sessionId: "s1", serialRcvd: "001", qsoPoints: 1) })
        try await store.mutate(stale.id, bumpSyncState: true) { $0.comment = "edited"; return true }

        try await store.setQslSync(stale.id, .clubLog, QslServiceSync(status: .synced))
        try await store.markQrzSynced(stale.id, logId: "QRZ-1")
        #expect(try await store.applyConfirmations(.lotw, [.init(id: stale.id, rcvdDate: day)]) == 1)
        try await store.markLotwSent([stale.id], at: day)
        #expect(try await store.updateContestScores([.init(id: stale.id, qsoPoints: 3, isDupe: true, mults: ["CqZone:5@20M"])]) == 1)

        let q = try #require(try await store.get(stale.id))
        #expect(q.comment == "edited")
        #expect(q.qslSync?.clubLog?.status == .synced && q.qrzLogId == "QRZ-1")
        #expect(q.qsl?.lotw == .init(sent: "Y", sentDate: day, rcvd: "Y", rcvdDate: day))
        #expect(q.contest?.qsoPoints == 3 && q.contest?.isDupe == true && q.contest?.serialRcvd == "001")
        // Already confirmed: not rewritten and not counted.
        #expect(try await store.applyConfirmations(.lotw, [.init(id: stale.id, rcvdDate: nil)]) == 0)
        #expect(try await store.get(stale.id)?.qsl?.lotw?.rcvdDate == day)
    }

    @Test func aContactOutsideAContestTakesNoScore() async throws {
        let q = try await store.create(LoggerTest.qso())
        #expect(try await store.updateContestScores([.init(id: q.id, qsoPoints: 3, isDupe: false, mults: nil)]) == 0)
        #expect(try await store.get(q.id)?.contest == nil)
    }

    @Test func markingAllAsAlreadyOnClubLogTouchesOnlyTheOperatorsUnsentContacts() async throws {
        let untracked = try await store.create(LoggerTest.qso("K1UN")), failed = try await store.create(LoggerTest.qso("K2FL"))
        let sent = try await store.create(LoggerTest.qso("K3OK"))
        let club = try await store.create(LoggerTest.qso("K4CL") { $0.contest = ContestInfo(stationCallsign: "W8CLUB") })
        try await store.setQslSync(failed.id, .clubLog, QslServiceSync(lastAttemptAt: day, lastError: "bad", failureKind: .rejected, attempts: 1))
        try await store.setQslSync(sent.id, .clubLog, QslServiceSync(status: .synced, syncedAt: day))

        #expect(try await store.markAllQslSynced(.clubLog) { QsoOwnership.isPersonal($0, myCall: "N8SDR") } == 2)
        let u = try #require(try await store.get(untracked.id))
        #expect(u.qslSync?.clubLog?.status == .synced && u.qslSync?.clubLog?.syncedAt == nil)
        #expect(u.qslSync?.hrdLog == nil && u.qrzSyncStatus == .notSynced && u.updatedAt == untracked.updatedAt)
        let f = try #require(try await store.get(failed.id)?.qslSync?.clubLog)
        #expect(f.status == .synced && f.lastError == nil && f.failureKind == .none && f.lastAttemptAt == day)
        #expect(try await store.get(sent.id)?.qslSync?.clubLog?.syncedAt == day)
        #expect(try await store.get(club.id)?.qslSync?.clubLog == nil)
        #expect(try await store.markAllQslSynced(.clubLog) { _ in true } == 1)
    }

    @Test func readersOfTheWholeLogSeeEveryWrite() async throws {
        let q = try await store.create(LoggerTest.qso("K1ABC"))
        #expect(try await store.all().count == 1)
        try await store.applyConfirmations(.lotw, [.init(id: q.id, rcvdDate: nil)])
        #expect(try await store.all().first?.qsl?.lotw?.rcvd == "Y")
        try await store.create(LoggerTest.qso("K2ABC"))
        #expect(try await store.all().count == 2)
        try await store.delete(q.id)
        #expect(try await store.all().map(\.callsign) == ["K2ABC"])
    }

    // On disk

    @Test func aContactIsInTheFileAsSoonAsItIsLogged() async throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "log.sqlite")
        let first = try QsoStore(url: url)
        let q = try await first.create(LoggerTest.qso("K1ABC"))
        // Nothing is closed first: a second reader stands in for the next start after a crash.
        let second = try QsoStore(url: url)
        #expect(try await second.get(q.id) == q)
        // And a write by either is seen by the other's whole-log read.
        #expect(try await first.all().count == 1)
        try await second.create(LoggerTest.qso("K2ABC"))
        #expect(try await first.all().count == 2)
    }

    @Test func aCopyIsCompleteAndReplacesAnOlderOne() async throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appending(path: "copies/log's copy.sqlite")
        try await store.create(LoggerTest.qso("K1ABC"))
        try await store.copy(to: copy)
        try await store.create(LoggerTest.qso("K2ABC"))
        try await store.copy(to: copy)
        #expect(try await QsoStore(url: copy).count() == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: copy.deletingLastPathComponent().path).filter { $0.hasSuffix(".partial") }.isEmpty)
    }

    @Test func aLogFromANewerVersionIsNotOpened() async throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "log.sqlite")
        _ = try QsoStore(url: url)
        let db = try SQLiteConnection(path: url.path)
        try db.execute("PRAGMA user_version = 99")
        db.close()
        #expect(throws: SQLiteError.self) { try QsoStore(url: url) }
    }
}
