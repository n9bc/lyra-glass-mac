import Foundation
import Testing
@testable import Observatory

@MainActor
struct QslPanelModelTests {
    let f = QslFixture.allOn()
    let web = QslFakeServices()
    let store: QsoStore
    let center: QslCenter
    let model: QslPanelModel

    init() async throws {
        store = try LoggerTest.store()
        center = QslCenter(store: store, account: f.account(web.transport), clubLogBlockFile: nil, lotwUploads: LoggerTest.temporaryFolder())
        await center.setSpacing(.zero)
        model = QslPanelModel(center: center)
    }

    func log(_ call: String, _ s: QslService, _ e: QslServiceSync) async throws -> Qso {
        try await store.create(LoggerTest.qso(call) { var l = QslSyncLedger(); l[s] = e; $0.qslSync = l })
    }

    @Test func eachServiceShowsWaitingFailedAndWhyNotReady() async throws {
        let t = f.clock.now
        _ = try await log("K1AA", .eqsl, QslServiceSync(lastAttemptAt: t, lastError: "down", failureKind: .temporary, attempts: 1))
        _ = try await log("K2BB", .eqsl, QslServiceSync(lastAttemptAt: t, lastError: "ERROR: bad record", failureKind: .rejected, attempts: 1))
        _ = try await log("K3CC", .eqsl, QslServiceSync(lastAttemptAt: t, failureKind: .pending))
        await model.refresh()
        let eqsl = try #require(model.rows.first { $0.service == .eqsl })
        #expect(eqsl.notReady == nil && eqsl.waiting == 2)
        #expect(eqsl.failed.map(\.callsign) == ["K2BB"] && eqsl.failed.first?.reason == "ERROR: bad record")
        #expect(eqsl.nextAttempt == t + 300)
        #expect(model.rows.first { $0.service == .qrz }?.notReady == "QRZ upload is off")
        #expect(model.rows.first { $0.service == .lotw }?.notReady == "LoTW upload is off")
        #expect(model.downloads.map(\.ready) == [false, true, true], "LoTW needs its website user name")
    }

    @Test func sendAgainAndNextAttemptAreThereForTheHistoryPanel() async throws {
        let q = try await log("K2BB", .eqsl, QslServiceSync(lastAttemptAt: f.clock.now, failureKind: .temporary, attempts: 2))
        #expect(model.nextAttempt(for: q, .eqsl) == f.clock.now + 900)
        let r = await model.retryUpload([q.id], .eqsl)
        #expect(r.first?.attempted == true && model.message?.good == true)
        #expect(try await store.get(q.id)?.qslSync?.eqsl?.status == .synced)
        #expect(model.nextAttempt(for: try #require(try await store.get(q.id)), .eqsl) == nil)
    }

    @Test func sendNowAndFetchReport() async throws {
        _ = try await log("K1AA", .clubLog, QslServiceSync(lastAttemptAt: f.clock.now, failureKind: .temporary, attempts: 1))
        await model.sendNow(.clubLog)
        #expect(model.message?.text == "Club Log: 1 of 1 sent.")
        await model.fetch(.lotw)
        #expect(model.message?.good == false)
    }

    @Test func aNewTokenOrCallClearsClubLogsStop() async throws {
        web.reply("clublog.org", .text(#"{"error":{"message":"bad"}}"#, status: 401))
        _ = await center.clubLog.upload(LoggerTest.qso())
        await model.refresh()
        #expect(model.clubLogStopped != nil)
        model.secretChanged(.clubLogToken)
        #expect(try await LoggerTest.eventually { await !center.clubLog.isBlocked })
        _ = await center.clubLog.upload(LoggerTest.qso())
        #expect(await center.clubLog.isBlocked)
        f.set { $0.clubLog.callsign = "K9ZZ" }
        #expect(try await LoggerTest.eventually { await !center.clubLog.isBlocked })
        // Other settings leave the stop in place: the refused login has not changed.
        _ = await center.clubLog.upload(LoggerTest.qso())
        f.set { $0.eqsl.qthNickname = "Home" }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await center.clubLog.isBlocked)
    }
}
