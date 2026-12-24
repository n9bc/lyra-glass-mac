import Foundation
import Testing
@testable import Observatory

/// Split TX, RIT dial and XIT markers on the Main spectrum (ported from the Qt panadapter).
struct TxMarkerTests {
    private func snapshot(_ configure: (inout EngineState) -> Void) -> DisplaySnapshot {
        var e = EngineState.idle
        e.radio.rx1Hz = 14_200_000
        e.display.spanHz = 96_000
        e.display.iqRateHz = 192_000
        configure(&e)
        return LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                           now: Date(timeIntervalSince1970: 0),
                                           timeZone: TimeZone(identifier: "UTC")!).display
    }

    @Test func noMarkersInPlainSimplex() {
        let d = snapshot { _ in }
        #expect(d.splitTx == nil && d.ritDialHz == nil && d.xitTxHz == nil && !d.txKeyed)
    }

    /// The transmitter adds the CW pitch to VFO B, so the marker and the dial must show it added.
    @Test func inCWVfoBShowsTheCarrierItTransmitsOn() {
        var e = EngineState.idle
        e.radio.rx1Hz = 14_024_400
        e.radio.markerOffsetHz = 600
        e.radio.splitEnabled = true
        e.radio.vfoBHz = 14_026_400
        let s = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                            now: Date(timeIntervalSince1970: 0), timeZone: .gmt)
        #expect(s.main.frequencyHz == 14_025_000)
        #expect(s.sub.frequencyHz == 14_027_000)
        #expect(s.display.splitTx?.carrierHz == 14_027_000)
    }

    @Test func splitMarksVfoBWithTheTransmitWidth() {
        let d = snapshot {
            $0.radio.splitEnabled = true
            $0.radio.vfoBHz = 14_205_000
            $0.transmit.emissionLowOffsetHz = 100
            $0.transmit.emissionHighOffsetHz = 2_900
        }
        #expect(d.splitTx == SplitTxMarker(carrierHz: 14_205_000, passband: 14_205_100...14_207_900, offSpan: nil))
        // XIT is split's job while split is on.
        #expect(snapshot {
            $0.radio.splitEnabled = true
            $0.radio.vfoBHz = 14_205_000
            $0.radio.xitEnabled = true
            $0.radio.xitHz = 500
        }.xitTxHz == nil)
    }

    @Test func splitOutsideTheSpanBecomesAnEdgeCue() {
        let above = snapshot { $0.radio.splitEnabled = true; $0.radio.vfoBHz = 14_300_000 }
        #expect(above.splitTx?.offSpan == .right)
        let below = snapshot { $0.radio.splitEnabled = true; $0.radio.vfoBHz = 14_100_000 }
        #expect(below.splitTx?.offSpan == .left)
    }

    @Test func lsbWidthSitsBelowTheCarrier() {
        let d = snapshot {
            $0.radio.splitEnabled = true
            $0.radio.vfoBHz = 7_180_000
            $0.radio.rx1Hz = 7_180_000
            $0.transmit.emissionLowOffsetHz = -2_900
            $0.transmit.emissionHighOffsetHz = -100
        }
        #expect(d.splitTx?.passband == 7_177_100...7_179_900)
    }

    @Test func ritMarksTheDialAndXitTheTransmitFrequency() {
        let d = snapshot {
            $0.radio.ritEnabled = true
            $0.radio.ritHz = 600
            $0.radio.xitEnabled = true
            $0.radio.xitHz = -1_000
        }
        // The dial is the VFO, not where RIT listens; XIT transmits from the dial.
        #expect(d.ritDialHz == 14_200_000 && d.mainCarrierHz == 14_200_600)
        #expect(d.xitTxHz == 14_199_000)
        // A zero offset draws nothing, as the Qt markers did.
        let zero = snapshot { $0.radio.ritEnabled = true; $0.radio.xitEnabled = true }
        #expect(zero.ritDialHz == nil && zero.xitTxHz == nil)
    }

    @Test func cwDialIncludesTheMarkerOffset() {
        // In CW the DDS sits a pitch away from the VFO; the dial line is the VFO.
        let d = snapshot {
            $0.radio.markerOffsetHz = 600
            $0.radio.ritEnabled = true
            $0.radio.ritHz = 200
        }
        #expect(d.ritDialHz == 14_200_600)
    }

    @Test func keyedTurnsTheMarkersRed() {
        #expect(snapshot { $0.transmit.txDisplayActive = true }.txKeyed)
        #expect(SpectrumOverlays.txColor(keyed: true) == SpectrumOverlays.txKeyedColor)
        #expect(SpectrumOverlays.txColor(keyed: false) == SpectrumOverlays.txArmedColor)
        #expect(SpectrumOverlays.splitFillOpacity(keyed: true) > SpectrumOverlays.splitFillOpacity(keyed: false))
    }

    @Test func subStackDropsTheMainMarkers() {
        let d = snapshot {
            $0.radio.splitEnabled = true
            $0.radio.vfoBHz = 14_205_000
            $0.radio.ritEnabled = true
            $0.radio.ritHz = 600
        }.view(for: .sub)
        #expect(d.splitTx == nil && d.ritDialHz == nil && d.xitTxHz == nil)
    }
}
