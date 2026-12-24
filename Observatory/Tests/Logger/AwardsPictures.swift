import SwiftUI
import Testing
@testable import Observatory

@MainActor
struct AwardsPictures {
    private static func sample() -> [Qso] {
        var rng = SeededRandom(7)
        let r = TestReference.data
        let entities = r.cty.entities.filter { !$0.waeOnly }
        let bands = ["160m", "80m", "40m", "40m", "30m", "20m", "20m", "20m", "17m", "15m", "12m", "10m", "6m"]
        let modes = ["CW", "SSB", "FT8", "FT8", "RTTY"]
        let grids = r.ffma.required.sorted()
        func confirmed() -> [ConfirmationSource] { [[.lotw], [.lotw], [.eqsl], [.card], []].randomElement(using: &rng)! }
        var log: [Qso] = []
        for i in 0..<2400 {
            let date = UtcTime.make(2023, 1, 1) + Double(i * 40_000)
            // Squared, so that a few entities have most of the contacts.
            let e = entities[Int(pow(Double.random(in: 0..<1, using: &rng), 1.8) * 230)]
            log.append(AwardTest.qso(e.primaryPrefix.split(separator: "/")[0] + "1ABC", bands.randomElement(using: &rng)!, modes.randomElement(using: &rng)!,
                                     country: e.name, date: date, confirmed: confirmed(),
                                     extra: i % 40 == 0 ? ["IOTA": "\(e.continent)-0\(i / 40 + 10)"] : [:]) { $0.dxcc = e.dxcc })
            let state = r.counties.states.randomElement(using: &rng)!, county = r.counties.counties(in: state).randomElement(using: &rng)!
            var extra: AdifExtra = [:]
            if i % 9 == 0 { extra["POTA_REF"] = "US-\(1000 + i % 170)" }
            if i % 30 == 0 { extra["MY_POTA_REF"] = "US-\(1000 + i % 7)" }
            if i % 12 == 0 { extra = ["PROP_MODE": "SAT", "SAT_NAME": ["RS-44", "SO-50", "IO-117", "AO-7"].randomElement(using: &rng)!] }
            log.append(AwardTest.qso("K\(i % 10)ABC", i % 12 == 0 ? "70cm" : i % 3 == 0 ? "6m" : bands.randomElement(using: &rng)!, modes.randomElement(using: &rng)!,
                                     country: "United States", state: state, grid: grids.randomElement(using: &rng)!, date: date,
                                     confirmed: confirmed(), extra: extra) { $0.station?.county = county })
        }
        return log
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func everyAward() async throws {
        let store = try LoggerTest.store()
        try await store.createBulk(Self.sample())
        let settings = LoggerSettingsStore(url: nil)
        let model = AwardsModel(book: AwardBook(store: store, reference: TestReference.data, station: OperatorStation(settings: settings)), settings: settings)
        func draw(_ name: String, width: CGFloat = 780) async throws {
            await model.refresh()
            try PanelPictures.draw(AwardsPanelView(model: model), name: "awards-\(name)", size: CGSize(width: width, height: 680))
        }
        for award in Award.allCases {
            model.award = award
            try await draw(award.rawValue)
        }
        model.award = .dxcc
        model.glanceCall = "DL1ABC"
        model.show = .needed
        model.filter.from = UtcTime.make(2024, 1, 1)
        try await draw("dxcc-lookup", width: 700)
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func emptyLog() async throws {
        let settings = LoggerSettingsStore(url: nil)
        let model = AwardsModel(book: AwardBook(store: try LoggerTest.store(), reference: TestReference.data, station: OperatorStation(settings: settings)), settings: settings)
        model.award = .vucc
        await model.refresh()
        try PanelPictures.draw(AwardsPanelView(model: model), name: "awards-empty", size: CGSize(width: 780, height: 420))
    }
}
