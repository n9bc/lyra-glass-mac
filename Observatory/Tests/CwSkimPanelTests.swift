import Testing
@testable import Observatory

/// The CW Skim panel's Spots tab and its switches (ticket 08).
@MainActor
struct CwSkimPanelTests {
    private static let spots = [
        CwSkimSpot(call: "N6XG", freqHz: 7_007_650, snrDb: 39, wpm: 31, lastHeardMs: 3_000),
        CwSkimSpot(call: "K0EU", freqHz: 7_009_600, snrDb: 49, wpm: 26, lastHeardMs: 5_000),
        CwSkimSpot(call: "AI5IN", freqHz: 7_022_500, snrDb: 46, wpm: 34, lastHeardMs: 1_000),
    ]

    private static func calls(_ s: [CwSkimSpot]) -> [String] { s.map(\.call) }

    @Test func newestHeardComesFirstByDefault() {
        let model = CwSkimModel(backend: MockCwSkimBackend(CwSkimState(enabled: true, status: "skimming", spots: Self.spots)))
        #expect(model.spotSort == CwSkimSpotSort(column: .lastHeard, ascending: false))
        #expect(Self.calls(model.sortedSpots) == ["K0EU", "N6XG", "AI5IN"])
    }

    @Test func sortsByEachColumnBothWays() {
        func by(_ c: CwSkimSpotColumn, _ up: Bool) -> [String] {
            Self.calls(CwSkimMath.sorted(Self.spots, by: CwSkimSpotSort(column: c, ascending: up)))
        }
        #expect(by(.call, true) == ["AI5IN", "K0EU", "N6XG"])
        #expect(by(.call, false) == ["N6XG", "K0EU", "AI5IN"])
        #expect(by(.frequency, true) == ["N6XG", "K0EU", "AI5IN"])
        #expect(by(.frequency, false) == ["AI5IN", "K0EU", "N6XG"])
        #expect(by(.wpm, true) == ["K0EU", "N6XG", "AI5IN"])
        #expect(by(.wpm, false) == ["AI5IN", "N6XG", "K0EU"])
        #expect(by(.snr, true) == ["N6XG", "AI5IN", "K0EU"])
        #expect(by(.snr, false) == ["K0EU", "AI5IN", "N6XG"])
        #expect(by(.lastHeard, true) == ["AI5IN", "N6XG", "K0EU"])
    }

    @Test func clickingAColumnAgainReversesIt() {
        let model = CwSkimModel(backend: MockCwSkimBackend(CwSkimState(enabled: true, status: "skimming", spots: Self.spots)))
        model.sortSpots(by: .call)
        #expect(model.spotSort == CwSkimSpotSort(column: .call, ascending: true))
        model.sortSpots(by: .call)
        #expect(model.spotSort == CwSkimSpotSort(column: .call, ascending: false))
        model.sortSpots(by: .snr)          // a new column starts strongest / newest / fastest first
        #expect(model.spotSort == CwSkimSpotSort(column: .snr, ascending: false))
    }

    @Test func theSwitchShowsAndChangesTheEngineState() {
        let mock = MockCwSkimBackend(CwSkimState(enabled: true, status: "skimming"))
        let model = CwSkimModel(backend: mock)
        #expect(model.state.enabled)
        model.setEnabled(false)
        #expect(mock.enabledCalls == [false])
        #expect(!model.state.enabled)
        #expect(model.statusText == "Off")
        // The engine turned it on from elsewhere (the other switch): the panel follows.
        mock.state = CwSkimState(enabled: true, status: "outside CW segment")
        model.reload()
        #expect(model.state.enabled)
        #expect(model.statusText == "Outside the CW segment")
    }

    @Test func spotRowsReadLikeTheDesign() {
        let s = Self.spots[0]
        #expect(CwSkimMath.freqText(s.freqHz) == "7007.65")
        #expect(CwSkimMath.snrText(s.snrDb) == "39 dB")
        #expect(CwSkimMath.wpmText(0) == "—")
        #expect(CwSkimMath.ageText(nowMs: 65_000, lastHeardMs: 3_000) == "1 min")
        #expect(CwSkimMath.ageText(nowMs: 12_000, lastHeardMs: 3_000) == "9 s")
    }

    @Test func cwSkimIsASwiftOnlyNativePanel() {
        #expect(NativePanels.nativeNames.contains("CW Skim"))
        #expect(NativePanels.swiftOnlyTools.contains("CW Skim"))
    }
}
