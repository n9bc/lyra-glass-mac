import CoreGraphics
import Testing
@testable import Observatory

@MainActor
struct FreqCalPanelTests {
    private static func backend(measuring: Bool = false, valid: Bool = false) -> MockSettingsBackend {
        let b = MockSettingsBackend()
        b.pageValues["cal.correction"] = .double(1.0000012)
        b.pageValues["cal.stationMHz"] = .double(10)
        b.pageValues["cal.status"] = .map([
            "available": .bool(true), "measuring": .bool(measuring), "valid": .bool(valid),
            "suggested": .double(1.00000084), "errorHz": .double(0.4), "expectedHz": .double(1000)])
        b.actionResults["cal.stations"] = .list([
            .map(["label": .string("WWV 10"), "freqHz": .double(10_000_000)]),
            .map(["label": .string("WWV 15"), "freqHz": .double(15_000_000)])])
        return b
    }

    @Test func scaleClampsToFiftyHertz() {
        #expect(FreqCalMath.xFraction(0) == 0.5)
        #expect(FreqCalMath.xFraction(25) == 0.75)
        #expect(FreqCalMath.xFraction(-500) == 0)
        #expect(FreqCalMath.xFraction(500) == 1)
    }

    @Test func wording() {
        #expect(FreqCalMath.errorText(0.4) == "+0.4")
        #expect(FreqCalMath.errorText(-12) == "−12.0")
        #expect(FreqCalMath.suggestionText(1.00000084) == "→ 1.00000084  (+0.84 ppm)")
    }

    @Test func selectedChipIsTheStationBeingMeasured() {
        #expect(FreqCalMath.isSelected(stationHz: 10_000_000, measuring: true, stationMHz: 10))
        #expect(!FreqCalMath.isSelected(stationHz: 10_000_000, measuring: false, stationMHz: 10))
        #expect(!FreqCalMath.isSelected(stationHz: 15_000_000, measuring: true, stationMHz: 10))
    }

    @Test func openingReadsTheRegionsStations() {
        let b = Self.backend()
        let m = FreqCalPanelModel(backend: b)
        #expect(m.stations.isEmpty)
        m.opened()
        #expect(m.stations.map(\.label) == ["WWV 10", "WWV 15"])
        #expect(m.correction == 1.0000012)
    }

    @Test func pickRunsTheSettingsMeasurement() {
        let b = Self.backend()
        let m = FreqCalPanelModel(backend: b)
        m.pick(15_000_000)
        #expect(b.actions.last?.name == "cal.pickStation")
        #expect(b.actions.last?.argument == .double(15_000_000))
    }

    @Test func applyOnlyWithAValidReading() {
        let invalid = Self.backend(measuring: true, valid: false)
        FreqCalPanelModel(backend: invalid).apply()
        #expect(!invalid.actions.contains { $0.name == "cal.applySuggested" })
        let valid = Self.backend(measuring: true, valid: true)
        FreqCalPanelModel(backend: valid).apply()
        #expect(valid.actions.contains { $0.name == "cal.applySuggested" })
    }

    @Test func closingStopsAMeasurementSoTheDialComesBack() {
        let idle = Self.backend(measuring: false)
        FreqCalPanelModel(backend: idle).closed()
        #expect(idle.pageValues["cal.measuring"] == nil)
        let busy = Self.backend(measuring: true)
        let m = FreqCalPanelModel(backend: busy)
        m.opened()
        m.closed()
        #expect(busy.pageValues["cal.measuring"] == .bool(false))
        #expect(!m.isOpen)
    }
}

struct FlowLayoutTests {
    @Test func wrapsWhenTheNextChildDoesNotFit() {
        let sizes = Array(repeating: CGSize(width: 60, height: 26), count: 5)
        let r = FlowLayout.arrange(sizes, width: 200, spacing: 6)
        // 60 + 6 + 60 + 6 + 60 = 192 fits; the fourth wraps.
        #expect(r.origins.map(\.y) == [0, 0, 0, 32, 32])
        #expect(r.origins[3].x == 0)
        #expect(r.size == CGSize(width: 192, height: 58))
    }

    @Test func aChildWiderThanTheRowStillGetsItsOwnRow() {
        let r = FlowLayout.arrange([CGSize(width: 300, height: 20), CGSize(width: 40, height: 20)], width: 200, spacing: 6)
        #expect(r.origins == [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 26)])
        #expect(FlowLayout.arrange([], width: 200, spacing: 6).size == .zero)
    }
}
