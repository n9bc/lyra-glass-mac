import Foundation
import Testing
@testable import Observatory

/// The ledger writes. Ported from QslSyncRecorderTests, QslSyncRecorderConcurrencyTests and the
/// recorder part of QslPendingMarkerTests.
struct QslLedgerTests {
    let store: QsoStore
    let now = UtcTime.make(2026, 6, 1, 12)

    init() throws { store = try LoggerTest.store() }

    func logged(qrz: SyncStatus = .synced) async throws -> Qso {
        try await store.create(LoggerTest.qso { $0.qrzSyncStatus = qrz })
    }
    func entry(_ id: String, _ s: QslService) async throws -> QslServiceSync? { try await store.get(id)?.qslSync?[s] }

    @Test func aSuccessIsRecorded() async throws {
        let q = try await logged()
        #expect(try await store.recordUpload(q.id, .clubLog, .success, at: now))
        let e = try #require(try await entry(q.id, .clubLog))
        #expect(e.status == .synced && e.syncedAt == now && e.lastError == nil && e.attempts == 0)
    }

    @Test func aFailureIsRecordedWithItsKindAndMessage() async throws {
        let q = try await logged()
        try await store.recordUpload(q.id, .eqsl, .fail(.temporary, "eQSL: server error"), at: now)
        let e = try #require(try await entry(q.id, .eqsl))
        #expect(e.status == .notSynced && e.failureKind == .temporary && e.lastError == "eQSL: server error")
        #expect(e.attempts == 1 && e.syncedAt == nil && e.isRetryable)
    }

    @Test func aServiceThatIsOffIsNotRecorded() async throws {
        let q = try await logged()
        #expect(try await !store.recordUpload(q.id, .hrdLog, .notConfigured("off"), at: now))
        #expect(try await store.get(q.id)?.qslSync == nil, "a service that is off leaves the contact untracked, not failed")
    }

    @Test func loginAndRefusedFailuresAreNotRetryable() async throws {
        let q = try await logged()
        try await store.recordUpload(q.id, .clubLog, .fail(.auth, "403"), at: now)
        try await store.recordUpload(q.id, .eqsl, .fail(.rejected, "ERROR: bad record"), at: now)
        #expect(try await entry(q.id, .clubLog)?.isRetryable == false)
        #expect(try await entry(q.id, .eqsl)?.isRetryable == false)
    }

    @Test func attemptsAddUpAndSuccessClearsThem() async throws {
        let q = try await logged()
        for _ in 0..<3 { try await store.recordUpload(q.id, .clubLog, .fail(.temporary, "timeout"), at: now) }
        #expect(try await entry(q.id, .clubLog)?.attempts == 3)
        try await store.recordUpload(q.id, .clubLog, .success, at: now)
        let e = try #require(try await entry(q.id, .clubLog))
        #expect(e.status == .synced && e.lastError == nil && e.failureKind == .none && e.attempts == 0)
    }

    @Test func aFailureAfterASuccessKeepsTheDateItArrived() async throws {
        let q = try await logged()
        try await store.recordUpload(q.id, .clubLog, .success, at: now)
        try await store.recordUpload(q.id, .clubLog, .fail(.temporary, "timeout"), at: now + 3600)
        let e = try #require(try await entry(q.id, .clubLog))
        #expect(e.syncedAt == now && e.status == .notSynced)
    }

    @Test func servicesAreRecordedApart() async throws {
        let q = try await logged()
        try await store.recordUpload(q.id, .clubLog, .success, at: now)
        try await store.recordUpload(q.id, .eqsl, .fail(.temporary, "down"), at: now)
        let l = try #require(try await store.get(q.id)?.qslSync)
        #expect(l.clubLog?.status == .synced && l.eqsl?.status == .notSynced && l.hrdLog == nil)
    }

    @Test func recordingIsNotAnEdit() async throws {
        let q = try await logged(qrz: .synced)
        try await store.recordUpload(q.id, .clubLog, .success, at: now)
        try await store.markUploadPending(q.id, [.eqsl], at: now)
        let after = try #require(try await store.get(q.id))
        #expect(after.qrzSyncStatus == .synced, "a ledger write never queues a QRZ re-upload")
        #expect(after.updatedAt == q.updatedAt)
    }

    @Test func aDeletedContactIsQuietlySkipped() async throws {
        let q = try await logged()
        try await store.delete(q.id)
        #expect(try await !store.recordUpload(q.id, .clubLog, .success, at: now))
    }

    @Test func longErrorsAreCut() async throws {
        let q = try await logged()
        try await store.recordUpload(q.id, .eqsl, .fail(.rejected, String(repeating: "x", count: 5000)), at: now)
        #expect(try await entry(q.id, .eqsl)?.lastError?.count == 300)
    }

    @Test func theFailureListHasOnlyRetryableOnes() async throws {
        let (temporary, auth, ok, _) = (try await logged(), try await logged(), try await logged(), try await logged())
        try await store.recordUpload(temporary.id, .clubLog, .fail(.temporary, "timeout"), at: now)
        try await store.recordUpload(auth.id, .clubLog, .fail(.auth, "403"), at: now)
        try await store.recordUpload(ok.id, .clubLog, .success, at: now)
        #expect(try await store.qslFailures(.clubLog).map(\.id) == [temporary.id])
    }

    @Test func servicesReportingAtOnceAllSurvive() async throws {
        for _ in 0..<25 {
            let q = try await logged()
            async let a = store.recordUpload(q.id, .clubLog, .success, at: now)
            async let b = store.recordUpload(q.id, .hrdLog, .success, at: now)
            async let c = store.recordUpload(q.id, .eqsl, .fail(.temporary, "x"), at: now)
            _ = try await (a, b, c)
            let l = try #require(try await store.get(q.id)?.qslSync)
            #expect(l.clubLog?.status == .synced && l.hrdLog != nil && l.eqsl?.failureKind == .temporary)
        }
    }

    @Test func pendingKeepsHistorySkipsSyncedAndOnlyAPristineMarkIsWithdrawn() async throws {
        let q = try await store.create(LoggerTest.qso {
            $0.qslSync = QslSyncLedger(
                hrdLog: QslServiceSync(status: .synced, syncedAt: now),
                eqsl: QslServiceSync(lastError: "x", failureKind: .temporary, attempts: 3))
        })
        try await store.markUploadPending(q.id, [.eqsl, .hrdLog, .clubLog], at: now)
        var l = try #require(try await store.get(q.id)?.qslSync)
        #expect(l.eqsl?.isPending == true && l.eqsl?.attempts == 3 && l.eqsl?.lastError == "x")
        #expect(l.hrdLog?.status == .synced, "a synced entry is never reopened")
        #expect(l.clubLog?.isPending == true)
        try await store.clearUploadPending(q.id, .clubLog)
        try await store.clearUploadPending(q.id, .eqsl)
        l = try #require(try await store.get(q.id)?.qslSync)
        #expect(l.clubLog == nil, "a pristine mark is withdrawn")
        #expect(l.eqsl != nil, "a mark with a failure behind it stays for the retry pass")
    }
}

/// The schedule. Ported from QslRetryServiceTests (policy part).
struct QslRetryPolicyTests {
    @Test func theScheduleIs5m15m1h4hThen12h() {
        #expect([1, 2, 3, 4, 5, 7].map { QslRetryPolicy.backoff(attempts: $0) } == [300, 900, 3600, 14400, 43200, 43200])
    }

    @Test func theNextAttemptFollowsTheLastOne() {
        let last = UtcTime.make(2026, 6, 1, 12)
        #expect(QslRetryPolicy.nextAttempt(QslServiceSync(lastAttemptAt: last, failureKind: .temporary, attempts: 2)) == last + 900)
        #expect(QslRetryPolicy.nextAttempt(QslServiceSync(lastAttemptAt: last, failureKind: .pending)) == last + QslRetryPolicy.pendingGrace)
        #expect(QslRetryPolicy.nextAttempt(QslServiceSync(status: .synced)) == nil)
        #expect(QslRetryPolicy.nextAttempt(QslServiceSync(lastAttemptAt: last, failureKind: .auth, attempts: 1)) == nil)
        #expect(QslRetryPolicy.nextAttempt(QslServiceSync(lastAttemptAt: last, failureKind: .temporary, attempts: 8)) == nil)
    }
}

/// The retry pass, "send again", and the upload made when a contact is logged. Ported from
/// QslRetryServiceTests, QslPendingMarkerTests and QsoServiceLedgerWiringTests.
struct QslCenterTests {
    let f = QslFixture.allOn()
    let web = QslFakeServices()
    let store: QsoStore
    let center: QslCenter

    init() async throws {
        store = try LoggerTest.store()
        center = QslCenter(store: store, account: f.account(web.transport), clubLogBlockFile: nil,
                           lotwUploads: LoggerTest.temporaryFolder())
        await center.setSpacing(.zero)
    }

    var now: Date { f.clock.now }

    func pending(age: TimeInterval, attempts: Int = 0, error: String? = nil) -> QslServiceSync {
        QslServiceSync(lastAttemptAt: now - age, lastError: error, failureKind: .pending, attempts: attempts)
    }
    func failed(age: TimeInterval, attempts: Int, _ kind: QslFailureKind = .temporary) -> QslServiceSync {
        QslServiceSync(lastAttemptAt: now - age, lastError: "boom", failureKind: kind, attempts: attempts)
    }
    func log(_ call: String = "W1AW", _ service: QslService? = nil, _ e: QslServiceSync? = nil, stationCall: String? = nil,
             qrz: SyncStatus = .synced) async throws -> Qso {
        try await store.create(LoggerTest.qso(call) {
            $0.qrzSyncStatus = qrz
            if let service { var l = QslSyncLedger(); l[service] = e; $0.qslSync = l }
            if let stationCall { $0.contest = ContestInfo(stationCallsign: stationCall) }
        })
    }
    func entry(_ id: String, _ s: QslService) async throws -> QslServiceSync? { try await store.get(id)?.qslSync?[s] }

    // MARK: What it picks up

    @Test func aPendingMarkOlderThanTheGraceIsSentAndSuccessClearsIt() async throws {
        let q = try await log("W1AW", .clubLog, pending(age: QslRetryPolicy.pendingGrace + 60, attempts: 2, error: "earlier"))
        #expect(await center.retryPass() == 1)
        #expect(web.calls("clublog.org") == 1)
        let e = try #require(try await entry(q.id, .clubLog))
        #expect(e.status == .synced && e.failureKind == .none && e.lastError == nil && e.attempts == 0 && e.syncedAt != nil)
    }

    @Test func aPendingMarkInsideTheGraceIsLeftAlone() async throws {
        let q = try await log("W1AW", .clubLog, pending(age: 60))
        #expect(await center.retryPass() == 0)
        #expect(web.total == 0)
        #expect(try await entry(q.id, .clubLog)?.isPending == true)
    }

    @Test func aTemporaryFailureWaitsForItsBackoff() async throws {
        let q = try await log("W1AW", .eqsl, failed(age: 240, attempts: 1))
        #expect(await center.retryPass() == 0)
        f.clock.advance(120)
        #expect(await center.retryPass() == 1)
        #expect(try await entry(q.id, .eqsl)?.status == .synced)
    }

    @Test func repeatedFailuresFollowTheScheduleThenStop() async throws {
        web.reply("www.eqsl.cc", .text("", status: 503))
        let q = try await log("W1AW", .eqsl, QslServiceSync(lastAttemptAt: now, lastError: "first", failureKind: .temporary, attempts: 1))
        for (i, minutes) in [5, 15, 60, 240, 720, 720].enumerated() {
            f.clock.advance(Double(minutes - 1) * 60)
            #expect(await center.retryPass() == 0, "attempt \(i + 2) is not due a minute early")
            f.clock.advance(60)
            #expect(await center.retryPass() == 1, "attempt \(i + 2) is due on time")
        }
        var e = try #require(try await entry(q.id, .eqsl))
        #expect(e.attempts == 7 && e.isRetryable)
        f.clock.advance(12 * 3600)
        #expect(await center.retryPass() == 1)
        e = try #require(try await entry(q.id, .eqsl))
        #expect(e.attempts == QslRetryPolicy.maxAttempts && e.failureKind == .exhausted && !e.isRetryable)
        let calls = web.total
        f.clock.advance(30 * 86400)
        #expect(await center.retryPass() == 0, "an exhausted entry is never retried on its own")
        #expect(web.total == calls)
    }

    @Test func theNextAttemptIsThereForTheHistoryPanel() async throws {
        let q = try await log("W1AW", .eqsl, failed(age: 60, attempts: 2))
        #expect(center.nextAttempt(for: q, .eqsl) == now - 60 + 900)
        #expect(center.nextAttempt(for: q, .clubLog) == nil)
        let club = try await log("W1AW", .eqsl, failed(age: 60, attempts: 2), stationCall: "W1CLUB")
        #expect(center.nextAttempt(for: club, .eqsl) == nil, "a club contact is never sent on its own")
    }

    // MARK: What it leaves alone

    @Test func aStoppedClubLogGetsNothingAndSpendsNoAttempt() async throws {
        web.reply("clublog.org", .text(clubLogAuthError, status: 401))
        let first = try await log("K1AA", .clubLog, pending(age: 3600))
        #expect(await center.retryPass() == 1)
        #expect(await center.clubLog.isBlocked)
        web.reply("clublog.org", .text(#"{"status":"created"}"#, status: 201))
        let q = try await log("W1AW", .clubLog, failed(age: 86400, attempts: 2))
        #expect(await center.retryPass() == 0)
        #expect(web.calls("clublog.org") == 1, "after the stop, no request at all")
        #expect(try await entry(q.id, .clubLog)?.attempts == 2)
        #expect(await center.retryUpload([q.id], .clubLog).first?.attempted == false, "send again respects the stop too")
        #expect(try await entry(first.id, .clubLog)?.failureKind == .auth)
    }

    private var clubLogAuthError: String { #"{"error":{"code":"unauthorized","message":"bad"}}"# }

    @Test func aServiceThatIsOffIsSkippedWithoutSpendingAnAttempt() async throws {
        f.set { $0.eqsl.enabled = false }
        let q = try await log("W1AW", .eqsl, failed(age: 86400, attempts: 2))
        #expect(await center.retryPass() == 0)
        #expect(web.total == 0)
        let e = try #require(try await entry(q.id, .eqsl))
        #expect(e.attempts == 2 && e.isRetryable, "it carries on when the service is turned on again")
    }

    @Test func contactsWithNoEntryAreNeverTouched() async throws {
        for i in 0..<25 { _ = try await log("K\(i)ABC") }
        _ = try await store.create(LoggerTest.qso("N1LED") { $0.qslSync = QslSyncLedger() })
        #expect(await center.retryPass() == 0)
        #expect(web.total == 0)
    }

    @Test(arguments: [QslFailureKind.auth, .rejected, .exhausted])
    func failuresARetryCannotFixAreLeft(kind: QslFailureKind) async throws {
        _ = try await log("W1AW", .eqsl, failed(age: 10 * 86400, attempts: 1, kind))
        #expect(await center.retryPass() == 0)
        #expect(web.total == 0)
    }

    @Test func aSyncedEntryIsNeverRetried() async throws {
        _ = try await log("W1AW", .eqsl, QslServiceSync(status: .synced, syncedAt: now - 3 * 86400))
        #expect(await center.retryPass() == 0)
    }

    @Test func aClubContactIsNotSent() async throws {
        _ = try await log("W1AW", .eqsl, failed(age: 86400, attempts: 1), stationCall: "W1CLUB")
        #expect(await center.retryPass() == 0)
        #expect(web.total == 0)
    }

    @Test func onePassSendsAtMostTwenty() async throws {
        for i in 0..<30 { _ = try await log("K\(i)ABC", .eqsl, failed(age: 86400, attempts: 1)) }
        #expect(await center.retryPass() == 20)
        #expect(await center.retryPass() == 10)
    }

    @Test func retryWritesAreNotEdits() async throws {
        let q = try await log("W1AW", .eqsl, pending(age: 3600), qrz: .synced)
        _ = await center.retryPass()
        let after = try #require(try await store.get(q.id))
        #expect(after.updatedAt == q.updatedAt && after.qrzSyncStatus == .synced)
        #expect(after.qslSync?.eqsl?.status == .synced)
    }

    // MARK: QRZ

    @Test func aQrzFailureIsRecordedAndQrzStaysNotSynced() async throws {
        f.set { $0.qrz.autoUpload = true }
        web.reply("logbook.qrz.com", .text("<html>timeout</html>", status: 504))
        let q = try await log("W1AW", .qrz, pending(age: 3600), qrz: .notSynced)
        #expect(await center.retryPass() == 1)
        let after = try #require(try await store.get(q.id))
        #expect(after.qslSync?.qrz?.failureKind == .temporary && after.qslSync?.qrz?.attempts == 1)
        #expect(after.qrzSyncStatus == .notSynced && after.qrzLogId == nil)
    }

    @Test func aQrzSuccessMarksQrzAndClosesTheEntry() async throws {
        f.set { $0.qrz.autoUpload = true }
        let q = try await log("W1AW", .qrz, failed(age: 86400, attempts: 2), qrz: .notSynced)
        _ = await center.retryPass()
        let after = try #require(try await store.get(q.id))
        #expect(after.qrzSyncStatus == .synced && after.qrzLogId == "777")
        #expect(after.qslSync?.qrz?.status == .synced && after.qslSync?.qrz?.lastError == nil)
    }

    @Test func qrzWithUploadOffIsSkipped() async throws {
        _ = try await log("W1AW", .qrz, failed(age: 86400, attempts: 1), qrz: .notSynced)
        #expect(await center.retryPass() == 0)
        #expect(web.total == 0)
    }

    @Test func aContactAlreadyOnQrzIsClosedWithoutSendingAgain() async throws {
        f.set { $0.qrz.autoUpload = true }
        let q = try await log("W1AW", .qrz, failed(age: 86400, attempts: 1), qrz: .synced)
        _ = await center.retryPass()
        #expect(web.total == 0)
        #expect(try await entry(q.id, .qrz)?.status == .synced)
    }

    // MARK: Send again

    @Test func sendAgainIgnoresTheClock() async throws {
        let q = try await log("W1AW", .eqsl, failed(age: 5, attempts: 3))
        let r = await center.retryUpload([q.id], .eqsl)
        #expect(r.first?.attempted == true)
        #expect(try await entry(q.id, .eqsl)?.status == .synced)
    }

    @Test func sendAgainTakesASelectionIncludingNeverSentAndSkipsWhatIsThere() async throws {
        let failedOne = try await log("K1AA", .hrdLog, failed(age: 5, attempts: 1, .rejected))
        let neverSent = try await log("K2BB")
        let there = try await log("K3CC", .hrdLog, QslServiceSync(status: .synced))
        let club = try await log("K4DD", stationCall: "W1CLUB")
        let r = await center.retryUpload([failedOne.id, neverSent.id, there.id, club.id], .hrdLog)
        #expect(r.map(\.attempted) == [true, true, false, false])
        #expect(web.calls("robot.hrdlog.net") == 2)
        #expect(try await entry(neverSent.id, .hrdLog)?.status == .synced)
    }

    @Test func sendNowSendsEverythingWaitingForAService() async throws {
        _ = try await log("K1AA", .eqsl, failed(age: 5, attempts: 1))
        _ = try await log("K2BB", .eqsl, failed(age: 5, attempts: 1, .rejected))
        _ = try await log("K3CC", .clubLog, failed(age: 5, attempts: 1))
        #expect(await center.sendNow(.eqsl).filter(\.attempted).count == 2)
        #expect(web.calls("clublog.org") == 0)
    }

    // MARK: Upload on log

    @Test func loggingSendsToEveryServiceThatIsOnAndRecordsEachOutcome() async throws {
        web.reply("robot.hrdlog.net", .text("", status: 503))
        let book = LogBook(store: store, uploads: center, now: f.clock.read)
        let q = try await book.log(LoggerTest.qso())
        #expect(try await LoggerTest.eventually {
            let l = try await store.get(q.id)?.qslSync
            return [l?.clubLog, l?.eqsl, l?.hrdLog].allSatisfy { $0 != nil && $0?.isPending == false }
        })
        let l = try #require(try await store.get(q.id)?.qslSync)
        #expect(l.clubLog?.status == .synced && l.eqsl?.status == .synced)
        #expect(l.hrdLog?.failureKind == .temporary && l.hrdLog?.isRetryable == true)
        #expect(l.qrz == nil && l.lotw == nil, "QRZ is off, and LoTW goes through TQSL in batches")
    }

    @Test func aClubContactIsNotSentWhenLogged() async throws {
        #expect(await center.services(for: LoggerTest.qso { $0.contest = ContestInfo(stationCallsign: "W1CLUB") }).isEmpty)
        #expect(await center.services(for: LoggerTest.qso { $0.contest = ContestInfo(stationCallsign: "n9bc") }) == [.clubLog, .hrdLog, .eqsl])
    }

    @Test func theMarkIsOnDiskBeforeTheUploadFinishesAndAQuitIsFinishedAfterRestart() async throws {
        // First run: the request never comes back (the app is quit). Only the mark remains.
        let hang = FakeHttpTransport { _ in try await Task.sleep(for: .seconds(3600)); return .text("") }
        let firstRun = QslCenter(store: store, account: f.account(hang), clubLogBlockFile: nil, lotwUploads: LoggerTest.temporaryFolder())
        f.set { $0.hrdLog.enabled = false; $0.eqsl.enabled = false }
        let q = try await LogBook(store: store, uploads: firstRun, now: f.clock.read).log(LoggerTest.qso())
        let mark = try #require(try await entry(q.id, .clubLog))
        #expect(mark.isPending && mark.lastAttemptAt != nil && !mark.isRetryable)
        // The restart: a new center, inside and then past the grace.
        #expect(await center.retryPass() == 0)
        f.clock.advance(QslRetryPolicy.pendingGrace + 1)
        #expect(await center.retryPass() == 1)
        #expect(try await entry(q.id, .clubLog)?.status == .synced)
    }

    @Test func aServiceTurnedOffBeforeItsUploadLeavesNoMark() async throws {
        let q = try await log("W1AW", .eqsl, QslServiceSync(lastAttemptAt: now, failureKind: .pending))
        f.set { $0.eqsl.enabled = false }
        await center.uploadNew(q.id, [.eqsl])
        #expect(try await store.get(q.id)?.qslSync?.eqsl == nil)
        #expect(web.total == 0)
    }

    @Test func aFailedUploadDoesNotFailLogging() async throws {
        let broken = FakeHttpTransport { _ in throw URLError(.notConnectedToInternet) }
        let c = QslCenter(store: store, account: f.account(broken), clubLogBlockFile: nil, lotwUploads: LoggerTest.temporaryFolder())
        let q = try await LogBook(store: store, uploads: c, now: f.clock.read).log(LoggerTest.qso())
        #expect(q.callsign == "W1AW")
        #expect(try await LoggerTest.eventually { try await entry(q.id, .clubLog)?.failureKind == .temporary })
    }
}
