import Testing
@testable import Observatory

/// Country flags on cluster and skim spot labels, from the spot's ISO-2 country.
@Suite struct SpotFlagTests {
    @Test func anIsoCodeBecomesItsRegionalIndicatorPair() {
        #expect(SpotFlag.emoji(iso: "DE") == "\u{1F1E9}\u{1F1EA}")
        #expect(SpotFlag.emoji(iso: "us") == "\u{1F1FA}\u{1F1F8}")
    }

    @Test func anUnknownCountryHasNoFlag() {
        #expect(SpotFlag.emoji(iso: "") == nil)
        #expect(SpotFlag.emoji(iso: "D") == nil)
        #expect(SpotFlag.emoji(iso: "D1") == nil)
        #expect(SpotFlag.emoji(iso: "DEU") == nil)
        #expect(SpotFlag.emoji(iso: "ÄÖ") == nil)
    }

    @Test func onlyClusterAndSkimSpotsCarryAFlag() {
        #expect(Spot(call: "DL1ABC", frequencyHz: 7_010_000, kind: .dx, country: "DE").flag == "\u{1F1E9}\u{1F1EA}")
        #expect(Spot(call: "N9BC", frequencyHz: 7_010_000, kind: .own, country: "US").flag == nil)
        #expect(Spot(call: "FT8", frequencyHz: 7_074_000, kind: .watering, country: "US").flag == nil)
        #expect(Spot(call: "NCDXF", frequencyHz: 14_100_000, kind: .beacon, country: "US").flag == nil)
        #expect(Spot(call: "XX9XX", frequencyHz: 7_010_000, kind: .dx).flag == nil)
    }

    @Test func theCountryCrossesFromTheEngineToTheSpot() {
        let o = EngineOverlays(spots: [EngineSpot(call: "DL1ABC", hz: 7_080_000, mine: false, mode: "CW",
                                                   country: "DE", worked: true)])
        var e = EngineState.idle
        e.radio.rx1Hz = 7_100_000
        e.display.spanHz = 200_000
        let s = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                            now: .init(timeIntervalSinceReferenceDate: 0),
                                            timeZone: .init(identifier: "UTC")!, overlays: o).display.spots
        #expect(s.first?.country == "DE")
        #expect(s.first?.worked == true)
    }
}
