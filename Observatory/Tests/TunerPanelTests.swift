import Foundation
import Testing
@testable import Observatory

struct TunerMathTests {
    private func p(_ khz: Double) -> TunerPoint { TunerPoint(freqHz: khz * 1000) }

    @Test func swrBandsMatchTheQtPill() {
        #expect(TunerMath.swrTier(nil) == .none)
        #expect(TunerMath.swrTier(-1) == .none)
        #expect(TunerMath.swrTier(1.0) == .good)
        #expect(TunerMath.swrTier(1.5) == .good)
        #expect(TunerMath.swrTier(1.51) == .fair)
        #expect(TunerMath.swrTier(2.4) == .fair)
        #expect(TunerMath.swrTier(3.2) == .poor)
        #expect(TunerMath.swrText(nil) == "SWR —")
        #expect(TunerMath.swrText(1.26) == "SWR 1.3:1")
    }

    @Test func deltaIsSignedKilohertz() {
        #expect(TunerMath.deltaText(1500) == "+1.5 kHz")
        #expect(TunerMath.deltaText(-300) == "-0.3 kHz")
        #expect(TunerMath.deltaText(0) == "+0.0 kHz")
    }

    @Test func nearbyBracketsTheDial() {
        let pts = [p(7000), p(7100), p(7200), p(7300)]
        // Between two points: the one below and the one above, by their full-list index.
        let between = TunerMath.nearby(pts, currentHz: 7_150_000, matchIndex: 2, matchExact: false)
        #expect(between.map(\.index) == [1, 2])
        // On a stored point: it, plus one each side.
        let on = TunerMath.nearby(pts, currentHz: 7_200_000, matchIndex: 2, matchExact: true)
        #expect(on.map(\.index) == [1, 2, 3])
        // Below the lowest or above the highest: only the one neighbour there is.
        #expect(TunerMath.nearby(pts, currentHz: 3_500_000, matchIndex: 0, matchExact: false).map(\.index) == [0])
        #expect(TunerMath.nearby(pts, currentHz: 14_000_000, matchIndex: 3, matchExact: false).map(\.index) == [3])
        #expect(TunerMath.nearby([], currentHz: 7_000_000, matchIndex: -1, matchExact: false).isEmpty)
        // A wider window.
        #expect(TunerMath.nearby(pts, currentHz: 7_150_000, matchIndex: 1, matchExact: false, each: 2)
            .map(\.index) == [0, 1, 2, 3])
    }

    @Test func frequencyGroupsLikeTheModel() {
        #expect(TunerMath.freqText(28_550_774) == "28.550.774")
        #expect(TunerMath.freqText(7_074_000) == "7.074.000")
        #expect(TunerMath.freqText(475_500) == "0.475.500")
    }
}

@MainActor
struct TunerPanelStoreTests {
    @Test func storingAPointCallsTheModelWithItsArgumentOrder() {
        let b = MockPanelObjectBackend(values: ["tuner": ["currentFreqHz": .double(7_074_000)]])
        let store = PanelObjectStore(object: "tuner", backend: b)
        #expect(b.watched == ["tuner"])
        // TunerMemory::storePoint(freqHz, input, output, inductor, note): output before inductor.
        store.call("storePoint", .double(7_074_000), .string("44"), .string("61"), .string("3"), .string(""))
        #expect(b.calls.last?.method == "storePoint")
        #expect(b.calls.last?.args == [.double(7_074_000), .string("44"), .string("61"), .string("3"), .string("")])
    }
}
