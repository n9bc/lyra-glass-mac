import CoreGraphics
import Testing
@testable import Observatory

/// The CW Skim panel's Live tab (ticket 09): layout math and the row lifecycle.
@MainActor
struct CwSkimLiveTests {
    private static let span = (lo: 7_000_000.0, hi: 7_060_000.0)

    private static func slice(vfo: Double, offset: Double = 0, width: Double = CwSkimLive.defaultWidthHz) -> CwSkimSlice {
        CwSkimLive.slice(vfoHz: vfo, offsetHz: offset, widthHz: width, spanLowHz: span.lo, spanHighHz: span.hi)
    }

    // MARK: Frequency to y

    @Test func frequencyRunsUpTheScreen() {
        let s = Self.slice(vfo: 7_030_000)            // 7027.5 ... 7032.5 kHz
        #expect(CwSkimLive.y(hz: 7_032_500, slice: s, height: 500) == 0)
        #expect(CwSkimLive.y(hz: 7_027_500, slice: s, height: 500) == 500)
        #expect(CwSkimLive.y(hz: 7_030_000, slice: s, height: 500) == 250)
        #expect(CwSkimLive.hz(y: 100, slice: s, height: 500) == 7_031_500)
    }

    // MARK: The slice

    @Test func theSliceIsFiveKilohertzCentredOnTheVfo() {
        let s = Self.slice(vfo: 7_030_000)
        #expect(s.lowHz == 7_027_500)
        #expect(s.highHz == 7_032_500)
    }

    @Test func theSliceFollowsTheVfoKeepingTheDragOffset() {
        let a = Self.slice(vfo: 7_030_000, offset: 1_000)
        let b = Self.slice(vfo: 7_040_000, offset: 1_000)
        #expect(a.centreHz == 7_031_000)
        #expect(b.centreHz == 7_041_000)
    }

    @Test func theSliceStaysInsideTheSkimSpan() {
        #expect(Self.slice(vfo: 7_001_000).lowHz == Self.span.lo)
        #expect(Self.slice(vfo: 7_030_000, offset: 50_000).highHz == Self.span.hi)
        // A span narrower than the slice: centred on the span.
        let narrow = CwSkimLive.slice(vfoHz: 7_030_000, offsetHz: 0, widthHz: 5_000,
                                      spanLowHz: 7_029_000, spanHighHz: 7_031_000)
        #expect(narrow.centreHz == 7_030_000)
    }

    @Test func zoomStaysBetweenOneAndTwentyKilohertz() {
        #expect(CwSkimLive.zoomed(widthHz: 5_000, by: 0.5) == 2_500)
        #expect(CwSkimLive.zoomed(widthHz: 1_200, by: 0.5) == CwSkimLive.minWidthHz)
        #expect(CwSkimLive.zoomed(widthHz: 15_000, by: 2) == CwSkimLive.maxWidthHz)
    }

    @Test func dragMovesTheSliceByTheFrequencyUnderThePointer() {
        // Dragging down 100 px of a 500 px, 5 kHz slice moves the view up 1 kHz.
        #expect(CwSkimLive.dragOffsetHz(from: 0, dragY: 100, widthHz: 5_000, height: 500) == 1_000)
    }

    // MARK: Leader lines

    @Test func labelsSitAtTheirSignalWhenThereIsRoom() {
        #expect(CwSkimLive.labelYs(ideal: [50, 200, 400], rowHeight: 20, height: 500) == [50, 200, 400])
    }

    @Test func crowdedLabelsSpreadApartInFrequencyOrder() {
        let ys = CwSkimLive.labelYs(ideal: [100, 105, 110], rowHeight: 20, height: 500)
        #expect(ys == [85, 105, 125])          // centred on the cluster, one row apart
    }

    @Test func labelsNeverLeaveThePanel() {
        #expect(CwSkimLive.labelYs(ideal: [2, 4], rowHeight: 20, height: 500) == [10, 30])
        #expect(CwSkimLive.labelYs(ideal: [496, 498], rowHeight: 20, height: 500) == [470, 490])
    }

    // MARK: Row lifecycle

    @Test func aRowDimsAfterThirtySecondsOfSilenceAndGoesAfterTwoMinutes() {
        #expect(CwSkimLive.opacity(nowMs: 29_000, lastHeardMs: 0) == 1)
        #expect(CwSkimLive.opacity(nowMs: 31_000, lastHeardMs: 0) == CwSkimLive.dimOpacity)
        #expect(CwSkimLive.opacity(nowMs: 121_000, lastHeardMs: 0) == 0)
    }

    @Test func onlyLiveRowsInsideTheSliceAreShownByFrequency() {
        func row(_ id: Int, _ hz: Double, heard: Int64) -> CwSkimRow {
            CwSkimRow(id: id, freqHz: hz, snrDb: 20, wpm: 28, text: "CQ", firstSeenMs: 0, lastHeardMs: heard)
        }
        let rows = [row(1, 7_031_000, heard: 100_000), row(2, 7_029_000, heard: 100_000),
                    row(3, 7_045_000, heard: 100_000), row(4, 7_030_000, heard: 0)]
        let shown = CwSkimLive.shownRows(rows, slice: Self.slice(vfo: 7_030_000), nowMs: 125_000, capacity: 10)
        #expect(shown.map(\.id) == [1, 2])     // high frequency at the top; 3 is outside, 4 has gone
    }

    @Test func whenRowsOverflowTheStrongestStay() {
        let rows = (0..<5).map { i in
            CwSkimRow(id: i, freqHz: 7_029_000 + Double(i) * 100, snrDb: Double(i * 10), wpm: 0, text: "",
                      firstSeenMs: 0, lastHeardMs: 0)
        }
        let shown = CwSkimLive.shownRows(rows, slice: Self.slice(vfo: 7_030_000), nowMs: 0, capacity: 2)
        #expect(shown.map(\.id) == [4, 3])
    }

    // MARK: The model

    private static func live(vfo: Double) -> CwSkimState {
        CwSkimState(enabled: true, status: "skimming", vfoHz: vfo, spanLowHz: span.lo, spanHighHz: span.hi)
    }

    @Test func theModelsSliceFollowsTheVfoAndKeepsTheOperatorsZoomAndDrag() {
        let mock = MockCwSkimBackend(Self.live(vfo: 7_030_000))
        let model = CwSkimModel(backend: mock)
        #expect(model.liveSlice == CwSkimSlice(centreHz: 7_030_000, widthHz: 5_000))
        model.zoomLive(by: 0.5)
        model.setLiveOffset(500)
        mock.state = Self.live(vfo: 7_040_000)
        model.reload()
        #expect(model.liveSlice == CwSkimSlice(centreHz: 7_040_500, widthHz: 2_500))
        // Outside the CW segment there is no slice.
        mock.state = CwSkimState(enabled: true, status: "outside CW segment")
        model.reload()
        #expect(model.liveSlice == nil)
    }

    @Test func turningSkimOffEmptiesTheLiveTab() {
        let mock = MockCwSkimBackend(Self.live(vfo: 7_030_000))
        let model = CwSkimModel(backend: mock)
        let view = NSObject()
        model.waterfallShown(true, in: view)
        mock.columns = [CwSkimColumn(serial: 1, lowHz: Self.span.lo, binHz: 12, db: [0, 10])]
        model.columnsArrived()
        #expect(!model.waterfall.isEmpty)
        // The engine keeps reporting the VFO and span after it stops; the Live tab must not.
        var off = Self.live(vfo: 7_030_000)
        off.enabled = false
        off.status = "off"
        mock.state = off
        model.reload()
        #expect(model.liveSlice == nil)
        #expect(model.waterfall.isEmpty)
    }

    // MARK: Callsigns in the Skim colour

    @Test func spottedCallsInTheTextAreMarked() {
        let parts = CwSkimLive.textRuns("CQ TEST K0EU K0EU TEST", calls: ["K0EU"])
        #expect(parts == [.init(text: "CQ TEST ", isCall: false), .init(text: "K0EU", isCall: true),
                          .init(text: " ", isCall: false), .init(text: "K0EU", isCall: true),
                          .init(text: " TEST", isCall: false)])
    }
}
