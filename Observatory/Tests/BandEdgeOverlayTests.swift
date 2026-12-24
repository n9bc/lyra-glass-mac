import Foundation
import Testing
@testable import Observatory

/// Band-edge and licence-class lines, and the transmit out-of-band banner (ported from the Qt
/// panadapter).
struct BandEdgeOverlayTests {
    @Test func edgeLabelsReadAsTheQtOnesDid() {
        #expect(SpectrumOverlays.bandEdgeLabel("40m") == "40m EDGE")
        // Class labels sit above band-edge labels, so the two never overlap.
        #expect(SpectrumOverlays.classEdgeLabelLift > SpectrumOverlays.bandEdgeLabelLift)
    }

    @Test func bannerSpeaksTheWarning() {
        let w = TxBandWarning(title: "TRANSMITTING OUT OF BAND",
                              detail: "10.000 MHz — outside the US amateur bands")
        #expect(TxBandWarningBanner.spokenText(w)
            == "Transmit warning: Transmitting Out Of Band. 10.000 MHz — outside the US amateur bands")
    }

    @MainActor @Test func mapperGatesEdgesByTheirFlags() {
        var e = EngineState.idle
        e.display.spanHz = 200_000
        e.display.bandPlanEdges = false
        e.display.bandPlanClassEdges = true
        let o = EngineOverlays(bandEdges: [EngineBandEdge(hz: 7_000_000, label: "40m")],
                               classEdges: [EngineBandEdge(hz: 7_125_000, label: "EXT/ADV")])
        let snap = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                               now: Date(timeIntervalSince1970: 0),
                                               timeZone: TimeZone(identifier: "UTC")!, overlays: o)
        #expect(snap.display.bandEdges.isEmpty)
        #expect(snap.display.classEdges == [BandEdgeMarker(hz: 7_125_000, label: "EXT/ADV")])
        #expect(snap.display.txBandWarning == nil)
    }
}
