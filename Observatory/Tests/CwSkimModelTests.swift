import Testing
@testable import Observatory

/// The CW Skim panel's model fed from the engine (ticket 07).  The mock replays a short
/// recording of what the engine published while skimming the Nov 29 40 m capture.
@MainActor
struct CwSkimModelTests {
    private static func row(_ id: Int, _ hz: Double, _ text: String, heard: Int64, wpm: Int = 28) -> CwSkimRow {
        CwSkimRow(id: id, freqHz: hz, snrDb: 30, wpm: wpm, text: text, firstSeenMs: 1_000, lastHeardMs: heard)
    }
    private static func spot(_ call: String, _ hz: Double, heard: Int64) -> CwSkimSpot {
        CwSkimSpot(call: call, freqHz: hz, snrDb: 35, wpm: 30, lastHeardMs: heard)
    }

    /// Off, then loading, then three readings while skimming.
    private static let recording: [CwSkimState] = [
        CwSkimState(enabled: false, status: "off"),
        CwSkimState(enabled: true, status: "loading"),
        CwSkimState(enabled: true, status: "skimming",
                    rows: [row(1, 7_007_650, "CQ N6", heard: 2_000), row(2, 7_009_600, "TEST K0", heard: 2_000)]),
        CwSkimState(enabled: true, status: "skimming",
                    rows: [row(1, 7_007_650, "CQ N6XG N6XG", heard: 4_000), row(2, 7_009_600, "TEST K0EU", heard: 4_000),
                           row(3, 7_018_690, "WK4U", heard: 4_000)],
                    spots: [spot("N6XG", 7_007_650, heard: 4_000)]),
        CwSkimState(enabled: true, status: "skimming",
                    rows: [row(1, 7_007_650, "CQ N6XG N6XG CQ", heard: 6_000), row(3, 7_018_690, "WK4U", heard: 4_000)],
                    spots: [spot("N6XG", 7_007_650, heard: 6_000), spot("K0EU", 7_009_600, heard: 4_000)]),
    ]

    @Test func replayingTheEngineBuildsRowsAndSpots() {
        let mock = MockCwSkimBackend(Self.recording[0])
        let model = CwSkimModel(backend: mock)
        #expect(!model.state.enabled)
        for s in Self.recording.dropFirst() {
            mock.state = s
            model.reload()
        }
        // Row 2 went away; row 1's text grew; rows run by frequency.
        #expect(model.state.rows.map(\.id) == [1, 3])
        #expect(model.state.rows.first?.text == "CQ N6XG N6XG CQ")
        #expect(Set(model.state.spots.map(\.call)) == ["N6XG", "K0EU"])
        #expect(model.statusText == "Skimming")
    }

    @Test func statusReadsAsTheEngineSaysIt() {
        #expect(CwSkimMath.statusText("off") == "Off")
        #expect(CwSkimMath.statusText("loading") == "Loading Deep CW…")
        #expect(CwSkimMath.statusText("model not found") == "Deep CW model not found")
        #expect(CwSkimMath.statusText("outside CW segment") == "Outside the CW segment")
        #expect(CwSkimMath.statusText("paused for TX") == "Paused while transmitting")
        #expect(CwSkimMath.statusText("skimming") == "Skimming")
    }

    @Test func togglingFromSwiftFlipsTheEngineSwitch() {
        let mock = MockCwSkimBackend(CwSkimState(enabled: false, status: "off"))
        let model = CwSkimModel(backend: mock)
        model.setEnabled(true)
        #expect(mock.enabledCalls == [true])
        #expect(model.state.enabled)
        model.setEnabled(false)
        #expect(mock.enabledCalls == [true, false])
        #expect(!model.state.enabled)
    }

    @Test func clickingARowTunesToItsFrequency() {
        let mock = MockCwSkimBackend(Self.recording[3])
        let model = CwSkimModel(backend: mock)
        model.tune(Self.recording[3].rows[2])
        #expect(mock.tunedHz == [7_018_690])
    }

    @Test func clickingASpotActivatesItOnTheSpotBus() {
        let mock = MockCwSkimBackend(Self.recording[4])
        let model = CwSkimModel(backend: mock)
        model.tune(Self.recording[4].spots[1])
        #expect(mock.activated == ["K0EU"])
    }

    @Test func missingEngineReadsAsUnavailable() {
        let model = CwSkimModel(backend: MockCwSkimBackend(nil))
        #expect(!model.available)
    }
}
