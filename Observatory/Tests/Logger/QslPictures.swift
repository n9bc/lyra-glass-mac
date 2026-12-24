import Foundation
import SwiftUI
import Testing
@testable import Observatory

@MainActor
struct QslPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func qsl() async throws {
        let f = QslFixture.allOn()
        f.set { $0.qrz.autoUpload = true; $0.lotw.username = "n9bc" }
        let web = QslFakeServices()
        web.reply("logbook.qrz.com", .text("RESULT=OK&COUNT=0"))
        let store = try LoggerTest.store()
        let center = QslCenter(store: store, account: f.account(web.transport), clubLogBlockFile: nil, lotwUploads: LoggerTest.temporaryFolder())
        let t = f.clock.now
        for (call, s, e) in [
            ("DL6KVA", QslService.eqsl, QslServiceSync(lastAttemptAt: t, lastError: "eQSL: server answered HTTP 503", failureKind: .temporary, attempts: 2)),
            ("JA1XYZ", .eqsl, QslServiceSync(lastAttemptAt: t, lastError: "ERROR: No match on eQSL_User/eQSL_Pswd/QTH nickname", failureKind: .rejected, attempts: 1)),
            ("VK2ABC", .clubLog, QslServiceSync(lastAttemptAt: t, lastError: "Club Log refused the contact: Frequency is outside the band", failureKind: .rejected, attempts: 1)),
            ("G4XYZ", .hrdLog, QslServiceSync(lastAttemptAt: t, failureKind: .pending)),
        ] {
            _ = try await store.create(LoggerTest.qso(call, band: "20m", mode: "FT8") { var l = QslSyncLedger(); l[s] = e; $0.qslSync = l })
        }
        await center.syncConfirmations(.qrz)
        let model = QslPanelModel(center: center)
        await model.refresh()
        try PanelPictures.draw(QslPanelView(model: model), name: "qsl", size: CGSize(width: 560, height: 1150))

        let settings = LoggerSettingsModel(store: f.settings, secrets: f.secrets)
        settings.checkSecrets()
        try PanelPictures.draw(LoggerPanelFrame(scrolls: true) { QslSettingsCards(model: settings, qsl: model) },
                               name: "qsl-settings", size: CGSize(width: 600, height: 1400))
    }
}
