import SwiftUI
import Testing
@testable import Observatory

@MainActor
struct WsjtxPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func panel() async throws {
        let clock = TestClock(Date())
        let settings = LoggerSettingsStore(url: nil)
        var rule = LoggerSettings.DecodeAlerts.Rule()
        (rule.name, rule.newDxcc, rule.newGrid, rule.continents, rule.bands) = ("Needed in Europe", true, true, ["EU"], ["20m", "40m"])
        try settings.update {
            $0.decodeAlerts = .init(enabled: true, rules: [rule])
            ($0.wsjtx.source1.enabled, $0.wsjtx.source1.port, $0.wsjtx.source2.enabled, $0.wsjtx.source2.port) = (true, 42_237, true, 42_333)
            $0.wsjtx.source1.multicastGroup = "239.255.0.1"
            $0.wsjtx.source2.allowOtherComputers = true
        }
        let worked = FakeWorkedStatus(["3Y0J": .init(entity: .newDxcc), "OH2BH": .init(entity: .newBand), "K6JGL": .init(entity: .worked, zone: .newOnBand),
                                       "DL1XYZ": .init(entity: .worked, grid: .new), "JA1ABC": .init(entity: .newMode), "W9XYZ": .init(entity: .worked)])
        let model = WsjtxModel(settings: settings, book: LogBook(store: try LoggerTest.store(now: clock.read), now: clock.read),
                               reference: try ReferenceData.load(from: ReferenceData.bundledFolder), worked: worked)
        try PanelPictures.draw(WsjtxPanelView(model: model), name: "wsjtx-empty", size: CGSize(width: 620, height: 420))
        model.reconcile()
        func hear(_ data: Data) throws { model.handle(try #require(WsjtxMessage(datagram: data)), from: WsjtxPeer(port: 9), link: 0) }
        try hear(WsjtxDatagram.heartbeat(id: "WSJT-X", version: "2.7.0"))
        try hear(WsjtxDatagram.status(dial: 14_074_000))
        for (n, text) in ["CQ JA1ABC PM95", "JA1ABC W9XYZ -15", "CQ VK2DEF QF56", "CQ DL1XYZ JO31", "K1ABC OH2BH R-07", "CQ POTA K6JGL CM87",
                          "CQ DX 3Y0J JD15", "CQ SV2/DL9ABC/P KN10", "CQ PJ4/K1ABC FK52"].enumerated() {
            try hear(WsjtxDatagram.decode(text, audio: UInt32(400 + n * 210), snr: Int32(n * 5 - 24), mode: "~"))
        }
        try hear(WsjtxDatagram.logged("DL1XYZ", off: clock.now))
        _ = try await LoggerTest.eventually { model.pendingContacts == 0 }
        try PanelPictures.draw(WsjtxPanelView(model: model), name: "wsjtx", size: CGSize(width: 620, height: 640))
        try PanelPictures.draw(WsjtxPanelView(model: model), name: "wsjtx-narrow", size: CGSize(width: 560, height: 520))
        model.stop()
        let m = LoggerSettingsModel(store: settings, secrets: MemorySecretStore())
        try PanelPictures.draw(LoggerPanelFrame { WsjtxSettingsCards(model: m) }, name: "wsjtx-settings", size: CGSize(width: 600, height: 1180))
    }
}
