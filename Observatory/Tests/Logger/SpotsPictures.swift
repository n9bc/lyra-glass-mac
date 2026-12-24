import SwiftUI
import Testing
@testable import Observatory

@MainActor
struct SpotsPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func panels() async throws {
        let reference = try ReferenceData.load(from: ReferenceData.bundledFolder)
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.hotList = .init(enabled: true, speak: true, callsigns: ["3Y0K", "VK9CZ"], entities: ["Bouvet"]) }
        let store = try LoggerTest.store()
        try await store.createBulk([
            LoggerTest.qso("DL1ABC", band: "20m", mode: "CW"), LoggerTest.qso("K1JAK", band: "40m", mode: "SSB"),
            LoggerTest.qso("JA1XYZ", band: "15m", mode: "FT8"), LoggerTest.qso("G4ABC", band: "20m", mode: "SSB"),
        ])
        let cty: @Sendable () -> CtyDatabase = { reference.cty }
        let worked = WorkedLog(store: store, cty: cty, settings: settings, station: OperatorStation(settings: settings))
        await worked.rebuild()
        let hot = HotListModel(settings: settings, cty: cty, announcer: nil)
        let now = UtcTime.make(2026, 12, 21, 2, 45)
        let http = FakeHttpTransport { r in
            let name = switch r.url {
            case DxFeeds.potaSpotsUrl: "pota-activator.json"
            case DxFeeds.dxpeditionsUrl: "ng3k-adxoplain.html"
            case DxFeeds.newsUrl: "dxworld-feed.xml"
            default: "contestcalendar.rss"
            }
            return HttpResponse(status: 200, body: try DxFeedTests.fixture(name))
        }
        let feeds = DxFeeds(http: http, now: { now })
        let board = FakeSpotBoard()
        let model = SpotsModel(board: board, radio: FakeRadio(), worked: worked, hotList: hot, settings: settings, cty: cty, feeds: feeds)
        model.start()
        try PanelPictures.draw(SpotsPanelView(model: model), name: "spots-empty", size: CGSize(width: 720, height: 360))
        let t = now
        board.spots = [
            BoardSpot(call: "3Y0K", frequencyHz: 14_025_000, mode: "CW", comment: "UP 2 big pileup", spottedAt: t),
            BoardSpot(call: "DL2XYZ", frequencyHz: 14_030_500, mode: "CW", comment: "", spottedAt: t - 60),
            BoardSpot(call: "DL5ABC", frequencyHz: 7_012_000, mode: "CW", comment: "cq dx", spottedAt: t - 120),
            BoardSpot(call: "W2XYZ", frequencyHz: 14_250_000, mode: "USB", comment: "", spottedAt: t - 200),
            BoardSpot(call: "K1JAK", frequencyHz: 7_185_000, mode: "LSB", comment: "tnx QSO", spottedAt: t - 300),
            BoardSpot(call: "VK2ABC", frequencyHz: 21_074_000, mode: "FT8", comment: "", spottedAt: t - 400),
            BoardSpot(call: "TK4TH", frequencyHz: 28_096_000, mode: "RTTY", comment: "Corsica", spottedAt: t - 500),
            BoardSpot(call: "G4XYZ", frequencyHz: 14_210_000, mode: "SSB", comment: "", spottedAt: t - 600),
        ]
        try PanelPictures.draw(SpotsPanelView(model: model), name: "spots", size: CGSize(width: 720, height: 600))
        try PanelPictures.draw(SpotsPanelView(model: model), name: "spots-narrow", size: CGSize(width: 560, height: 480))
        model.source = .pota
        _ = try await LoggerTest.eventually { !model.rows.isEmpty }
        try PanelPictures.draw(SpotsPanelView(model: model), name: "spots-pota", size: CGSize(width: 720, height: 360))

        let info = DxInfoModel(feeds: feeds)
        await info.refresh()
        try PanelPictures.draw(HotListPanelView(hotList: hot, info: info), name: "hotlist", size: CGSize(width: 640, height: 1300))
        try PanelPictures.draw(HotListPanelView(hotList: hot, info: info), name: "hotlist-narrow", size: CGSize(width: 520, height: 700))

        let m = LoggerSettingsModel(store: settings, secrets: MemorySecretStore())
        try PanelPictures.draw(LoggerPanelFrame { SpotsSettingsCards(model: m) }, name: "spots-settings", size: CGSize(width: 600, height: 720))
    }
}
