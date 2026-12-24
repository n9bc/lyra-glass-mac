import Foundation
import SwiftUI
import Testing
@testable import Observatory

/// The cursor frequency readout and the noise-floor line (ported from the Qt panadapter).
struct NoiseFloorTrackerTests {
    private func feed(_ tracker: inout NoiseFloorTracker, _ frame: [Float]) {
        frame.withUnsafeBufferPointer { tracker.feed($0) }
    }

    @Test func floorIsTheTwentiethPercentileNotTheSignals() {
        // 90 % noise at -100 dB, 10 % strong carriers: the floor stays on the noise.
        var frame = [Float](repeating: -100, count: 4096)
        for i in stride(from: 0, to: 4096, by: 10) { frame[i] = -40 }
        var t = NoiseFloorTracker()
        #expect(t.floorDb == nil)
        feed(&t, frame)
        #expect(t.floorDb == -100)
    }

    @Test func floorEasesTowardANewBandAndForgetsOnReset() {
        var t = NoiseFloorTracker()
        feed(&t, [Float](repeating: -100, count: 4096))
        feed(&t, [Float](repeating: -90, count: 4096))
        // One feed moves it by alpha of the step, not all the way.
        #expect(abs(t.floorDb! - (-100 + NoiseFloorTracker.alpha * 10)) < 1e-6)
        for _ in 0..<20 { feed(&t, [Float](repeating: -90, count: 4096)) }
        #expect(abs(t.floorDb! - -90) < 0.01)
        t.reset()
        #expect(t.floorDb == nil)
        feed(&t, [Float](repeating: -120, count: 4096))
        #expect(t.floorDb == -120)
    }

    @Test func nonFiniteBinsDoNotPoisonTheFloor() {
        var frame = [Float](repeating: -100, count: 4096)
        frame[5] = .nan
        frame[6] = -.infinity
        var t = NoiseFloorTracker()
        feed(&t, frame)
        #expect(t.floorDb == -100)
    }

    @Test func lineSitsInsideTheDrawnRangeOnly() {
        // -130...-20 over 110 pt: -75 is halfway.
        #expect(NoiseFloorTracker.lineY(floorDb: -75, dbFloor: -130, dbCeiling: -20, height: 110) == 55)
        #expect(NoiseFloorTracker.lineY(floorDb: -20, dbFloor: -130, dbCeiling: -20, height: 110) == 0)
        // The floor itself is drawn on the last row, not below the pane.
        #expect(NoiseFloorTracker.lineY(floorDb: -130, dbFloor: -130, dbCeiling: -20, height: 110) == 109)
        #expect(NoiseFloorTracker.lineY(floorDb: -140, dbFloor: -130, dbCeiling: -20, height: 110) == nil)
        #expect(NoiseFloorTracker.lineY(floorDb: -10, dbFloor: -130, dbCeiling: -20, height: 110) == nil)
        #expect(NoiseFloorTracker.lineY(floorDb: -75, dbFloor: -20, dbCeiling: -130, height: 110) == nil)
        #expect(NoiseFloorTracker.lineY(floorDb: -75, dbFloor: -130, dbCeiling: -20, height: 0) == nil)
    }

    @Test func labelReadsAsQtWroteIt() {
        #expect(NoiseFloorTracker.label(floorDb: -98.4) == "NF -98 dBFS")
        #expect(NoiseFloorTracker.label(floorDb: 3.2) == "NF +3 dBFS")
    }
}

struct CursorReadoutTests {
    private let axis = FrequencyAxis(lowHz: 14_000_000, highHz: 14_200_000, width: 1000)

    @Test func readsTheFrequencyUnderThePointer() {
        #expect(CursorReadoutLabel.text(atX: 370, axis: axis) == "14.074.000")
        #expect(CursorReadoutLabel.text(atX: 0, axis: axis) == "14.000.000")
        // A point just past either edge reads the edge, not beyond the span.
        #expect(CursorReadoutLabel.text(atX: 1003, axis: axis) == "14.200.000")
        #expect(CursorReadoutLabel.text(atX: 370, axis: FrequencyAxis(lowHz: 7_000_000, highHz: 7_000_000, width: 1000)) == nil)
        #expect(CursorReadoutLabel.text(atX: 0, axis: FrequencyAxis(lowHz: 14_000_000, highHz: 14_200_000, width: 0)) == nil)
    }

    @Test func labelFloatsUpRightAndFlipsAtTheEdges() {
        let label = CGSize(width: 77, height: CursorReadoutLabel.labelHeight)
        // Mid-pane: right of and above the pointer, as in Qt.
        #expect(CursorReadoutLabel.origin(for: CGPoint(x: 300, y: 100), label: label, width: 1000, height: 200)
                == CGPoint(x: 312, y: 82))
        // Near the right edge it moves to the pointer's left instead of covering it.
        let right = CursorReadoutLabel.origin(for: CGPoint(x: 980, y: 100), label: label, width: 1000, height: 200)
        #expect(right.x + label.width <= 980)
        // Near the top it drops below the pointer.
        let top = CursorReadoutLabel.origin(for: CGPoint(x: 300, y: 5), label: label, width: 1000, height: 200)
        #expect(top.y > 5)
        // Always inside the pane.
        let corner = CursorReadoutLabel.origin(for: CGPoint(x: 999, y: 199), label: label, width: 1000, height: 200)
        #expect(corner.x >= 2 && corner.x + label.width <= 998 && corner.y + label.height <= 198)
    }

    @MainActor @Test func modelOnlyChangesOnANewPoint() {
        let m = CursorReadoutModel()
        m.update(CGPoint(x: 1, y: 2))
        #expect(m.point == CGPoint(x: 1, y: 2))
        m.update(nil)
        #expect(m.point == nil)
    }
}

@MainActor
struct DisplayAidsPlumbingTests {
    @Test func prefsReachTheDisplayAndTheSpectrum() {
        var e = EngineState.idle
        #expect(e.display.noiseFloorEnabled && e.display.cursorReadout)  // the Prefs defaults
        e.display.noiseFloorEnabled = false
        e.display.noiseFloorRGB = 0x112233
        e.display.cursorReadout = false
        let snap = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                               now: Date(timeIntervalSince1970: 0),
                                               timeZone: TimeZone(identifier: "UTC")!)
        #expect(!snap.display.noiseFloorVisible && snap.display.noiseFloorRGB == 0x112233)
        #expect(!snap.display.cursorReadout)
        let bridge = SpectrumBridge.mock()
        bridge.apply(snap.display)
        #expect(!bridge.noiseFloorVisible && bridge.noiseFloorRGB == 0x112233)
    }

    @Test func bridgePublishesOnlyRealMovesAndClearsWhenHidden() {
        let bridge = SpectrumBridge.mock()
        bridge.publishNoiseFloor(-100)
        #expect(bridge.noiseFloorDb == -100)
        bridge.publishNoiseFloor(-100.1)
        #expect(bridge.noiseFloorDb == -100)
        bridge.publishNoiseFloor(-99)
        #expect(bridge.noiseFloorDb == -99)
        var off = LiveSnapshotMapper.snapshot(from: .idle, phase: .streaming, vfoLocked: false,
                                              now: Date(timeIntervalSince1970: 0),
                                              timeZone: TimeZone(identifier: "UTC")!).display
        off.noiseFloorVisible = false
        bridge.apply(off)
        #expect(bridge.noiseFloorDb == nil)
        bridge.publishNoiseFloor(nil)
        #expect(bridge.noiseFloorDb == nil)
    }

    @Test func noiseFloorColourIsTheRgbValue() {
        #expect(NoiseFloorLine.color(rgb: 0x78C88C) == Color(.sRGB, red: 0x78 / 255.0, green: 0xC8 / 255.0, blue: 0x8C / 255.0))
    }
}
