import Foundation
import SwiftUI
import Testing
@testable import Observatory

@MainActor
struct CoachPictures {
    nonisolated static let now = UtcTime.make(2026, 11, 15, 15)

    func ai(accepted: Bool) async throws -> (AiHelperModel, LoggerSettingsModel) {
        let settings = LoggerSettingsStore(url: nil)
        try settings.update {
            $0.ai.model = "claude-test"
            $0.ai.disclosureAccepted = accepted
        }
        let http = FakeHttpTransport { r in
            if r.url?.host() == "www.qrz.com" { return HttpResponse(status: 404, body: Data()) }
            let ask = String(decoding: r.httpBody ?? Data(), as: UTF8.self).contains("Generate 3-5")
            let text = ask ? "- Ask how the new 4-square on 40 m is working since you last spoke in March.\n- Mention you both chase POTA activations.\n- Compare notes on the K3 and its noise blanker."
                : "They run a K3 with a KPA500 into a 4-square on 40 m and a hex beam for the high bands."
            return HttpResponse(status: 200, body: Data(AiTests.anthropic(text).utf8))
        }
        let store = try LoggerTest.store()
        try await store.createBulk([
            LoggerTest.qso("DL6KVA", band: "40m", mode: "CW", date: UtcTime.make(2026, 3, 14, 20)) { $0.comment = "He is putting up a new 4-square for 40 m, hopes to finish it by the summer" },
            LoggerTest.qso("DL6KVA", band: "20m", mode: "SSB", date: UtcTime.make(2024, 7, 2, 18)) { $0.comment = "Axel, retired teacher. Visited Dayton in 2019." },
            LoggerTest.qso("DL6KVA", band: "20m", mode: "FT8", date: UtcTime.make(2021, 1, 5, 9)) { $0.comment = "FT8  Sent: -10  Rcvd: -05" },
        ])
        let book = AwardBook(store: store, reference: TestReference.data, station: OperatorStation(settings: settings))
        let secrets = MemorySecretStore([.aiApiKey: "sk-test-000"])
        let m = AiHelperModel(settings: settings, secrets: secrets, http: http, past: { try? await book.past(with: $0) },
                              lookup: FakeLookup(answers: ["DL6KVA": LogEntryModelTests.info("DL6KVA", "Axel")]), biography: { _ in .none }, pause: .zero, now: { Self.now })
        m.myCall = { "W1AW" }
        m.follow(call: "DL6KVA", band: "40m", mode: "CW")
        #expect(try await LoggerTest.eventually { m.lastTime != nil })
        if accepted {
            await m.suggestTalkPoints()
            await m.ask("What antennas do they use?")
        }
        return (m, LoggerSettingsModel(store: settings, secrets: secrets))
    }

    func coach(_ settings: LoggerSettingsStore) -> DxCoachModel {
        let c = DxCoachModel(settings: settings, heardMe: nil, now: { Self.now })
        c.home = { StationIdentity(callsign: "W1AW", grid: "EM79") }
        c.sfi = 110
        c.kIndex = 1
        c.rigBand = "20m"
        func spot(_ call: String, _ khz: Double, _ need: DxCoach.Need?, zone: DxCoach.ZoneNeed? = nil, dx: Maidenhead.Point,
                  spotter: StationPlace? = nil, region: Bool = false) -> DxCoach.Spot {
            DxCoach.Spot(dxCall: call, spotter: "W8XX", frequencyKhz: khz, time: Self.now.addingTimeInterval(-240), need: need, zoneNeed: zone,
                         cqZone: 38, dx: dx, spotterPlace: spotter, spotterContinent: region ? "NA" : "EU", heardFromMyContinent: region)
        }
        c.spots = [
            spot("ZS6CCY", 14025, .newDxcc, zone: .newZone, dx: .init(latitude: -26, longitude: 28), spotter: StationPlace(latitude: 40, longitude: -83, precise: true)),
            spot("3B8CW", 21012, .newDxcc, dx: .init(latitude: -20, longitude: 57)),
            spot("F5IN", 28025, .newBand, dx: .init(latitude: 47, longitude: 2), region: true),
            spot("JA1XYZ", 7012, nil, zone: .newZoneBand, dx: .init(latitude: 35, longitude: 139)),
        ]
        return c
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func coachPanel() async throws {
        let (first, firstSettings) = try await ai(accepted: false)
        try PanelPictures.draw(CoachPanelView(ai: first, coach: coach(LoggerSettingsStore(url: nil)), settings: firstSettings),
                               name: "coach-disclosure", size: CGSize(width: 520, height: 620))
        let (m, settings) = try await ai(accepted: true)
        try PanelPictures.draw(CoachPanelView(ai: m, coach: coach(LoggerSettingsStore(url: nil)), settings: settings),
                               name: "coach-talk", size: CGSize(width: 520, height: 620))
        try PanelPictures.draw(CoachPanelView(ai: m, coach: coach(LoggerSettingsStore(url: nil)), settings: settings, page: .coach, pick: { _ in }),
                               name: "coach-dx", size: CGSize(width: 520, height: 720))
        try PanelPictures.draw(LoggerPanelFrame(scrolls: true) { AiSettingsCards(settings: settings, ai: m) },
                               name: "ai-settings", size: CGSize(width: 600, height: 560))
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func rbnPanels() async throws {
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.rbn.enabled = true }
        let feed = RbnFeed(settings: settings, station: LoggerTest.station("W1AW"))
        func place(_ lat: Double, _ lon: Double) -> CallsignInfo {
            var i = CallsignInfo(callsign: "X")
            (i.latitude, i.longitude, i.grid) = (lat, lon, Maidenhead.grid(.init(latitude: lat, longitude: lon)))
            return i
        }
        let lookup = FakeLookup(answers: ["W3LPL": place(39.2, -77.3), "DK8NE": place(50.8, 7.1), "VE2WU": place(46.8, -71.2),
                                          "W8NEAR": place(40.1, -83.1)])
        let heard = HeardMeModel(feed: feed, lookup: lookup, now: { Self.now })
        heard.myCall = { "W1AW" }
        heard.home = { StationIdentity(callsign: "W1AW", grid: "EM79") }
        for (i, (s, khz, snr)) in [("W3LPL-#", 14025.0, 28), ("DK8NE-#", 14025.1, 9), ("VE2WU-#", 7025.0, 17), ("KM3T-2-#", 14025.0, 22)].enumerated() {
            await heard.add(RbnSpot(skimmer: s, frequencyKhz: khz, dxCall: "W1AW", mode: "CW", snr: snr, speed: 24, time: Self.now.addingTimeInterval(Double(-90 * i))))
        }
        try PanelPictures.draw(HeardMePanelView(model: heard), name: "heardme", size: CGSize(width: 480, height: 460))

        // With PSK Reporter on, its receivers join the skimmers.
        try settings.update { $0.rbn.pskReporter = true }
        let t = Int(Self.now.timeIntervalSince1970)
        let xml = """
            <receptionReports>
            <receptionReport receiverCallsign="EA8BFK" receiverLocator="IL18qi" senderCallsign="W1AW" frequency="14075800" flowStartSeconds="\(t - 120)" mode="FT8" sNR="-14"/>
            <receptionReport receiverCallsign="G4ABC" receiverLocator="IO91" senderCallsign="W1AW" frequency="14074600" flowStartSeconds="\(t - 400)" mode="FT8" sNR="-7"/>
            </receptionReports>
            """
        let both = HeardMeModel(feed: feed, lookup: lookup, psk: PskReporterClient(http: FakeHttpTransport(xml), settings: settings, now: { Self.now }),
                                now: { Self.now })
        both.myCall = { "W1AW" }
        both.home = { StationIdentity(callsign: "W1AW", grid: "EM79") }
        for (i, (s, khz, snr)) in [("W3LPL-#", 14025.0, 28), ("VE2WU-#", 7025.0, 17)].enumerated() {
            await both.add(RbnSpot(skimmer: s, frequencyKhz: khz, dxCall: "W1AW", mode: "CW", snr: snr, speed: 24, time: Self.now.addingTimeInterval(Double(-200 * i - 30))))
        }
        await both.pollPsk()
        try PanelPictures.draw(HeardMePanelView(model: both, settings: LoggerSettingsModel(store: settings, secrets: MemorySecretStore())),
                               name: "heardme-psk", size: CGSize(width: 480, height: 560))

        let openings = OpeningsModel(feed: feed, settings: settings, lookup: lookup, now: { Self.now })
        openings.home = { StationIdentity(callsign: "W1AW", grid: "EM79") }
        await openings.consider(RbnSpot(skimmer: "W8NEAR-#", frequencyKhz: 50096, dxCall: "K5XYZ", mode: "CW", snr: 24, time: Self.now))
        await openings.consider(RbnSpot(skimmer: "W8NEAR-#", frequencyKhz: 144200, dxCall: "N0ABC", mode: "FT8", snr: 11, time: Self.now))
        try PanelPictures.draw(OpeningsPanelView(model: openings, settings: LoggerSettingsModel(store: settings, secrets: MemorySecretStore())),
                               name: "openings", size: CGSize(width: 520, height: 620))
    }
}
