import XCTest
@testable import Observatory

/// Lyra Glass's held spectrum (CTUN) with RIT, and its filter pictures.
final class TuningAidsTests: XCTestCase {
    /// CW on 40 m with a 600 Hz pitch, the spectrum held 2 kHz below the dial, and RIT 300 Hz up.
    private func engine(ctun: Bool, rit: Int? = 300, mode: String = "CWU") -> EngineState {
        var e = EngineState.idle
        e.radio.rx1Hz = 7_030_000
        e.radio.ctuneEnabled = ctun
        e.radio.ctuneCenterHz = 7_028_000
        e.radio.ritEnabled = rit != nil
        e.radio.ritHz = rit ?? 0
        e.filter.mode = mode
        e.display.spanHz = 96_000
        let cw = mode == "CWU"
        e.radio.markerOffsetHz = cw ? 600 : 0
        e.display.passbandLowHz = cw ? 350 : 100
        e.display.passbandHighHz = cw ? 850 : 2700
        return e
    }

    private func snapshot(_ e: EngineState) -> RadioSnapshot {
        LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false, now: Date(timeIntervalSince1970: 0),
                                    timeZone: TimeZone(identifier: "UTC")!)
    }

    private func shown(_ e: EngineState) -> DisplaySnapshot {
        let s = snapshot(e)
        return s.display.movedByRit(s.heldRitHz)
    }

    func testAHeldSpectrumMarksTheSameFrequenciesAsOneThatFollows() {
        let held = shown(engine(ctun: true)), following = shown(engine(ctun: false))
        XCTAssertNotEqual(held.spanLowHz, following.spanLowHz)
        XCTAssertEqual(held.mainCarrierHz, 7_030_900)
        XCTAssertEqual(held.mainCarrierHz, following.mainCarrierHz)
        XCTAssertEqual(held.mainPassband, following.mainPassband)
        XCTAssertEqual(held.mainZeroBeatHz, following.mainZeroBeatHz)
    }

    func testNothingMovesWithoutRitOrWithoutCtun() {
        for e in [engine(ctun: true, rit: nil), engine(ctun: false)] {
            XCTAssertEqual(snapshot(e).heldRitHz, 0)
            XCTAssertEqual(shown(e), snapshot(e).display)
        }
    }

    func testAClickOnAHeldSpectrumPutsTheMarkerWhereItWasAimed() throws {
        var e = engine(ctun: true)
        let d = shown(e)
        let inputs = SpectrumGestureInputs(ctuneEnabled: true, subEnabled: false, splitEnabled: false, focused: .main,
                                           status: .available, send: { _ in })
        let c = try XCTUnwrap(SpectrumGestureModel.context(stack: .main, display: d, inputs: inputs, width: 960))
        var press = SpectrumGestureSession(startX: 700, startY: 60, context: c)
        let command = try XCTUnwrap(press.ended(atX: 700))
        guard case .tuneCarrier(.main, let aimed) = command else { return XCTFail("\(command)") }
        let calls = LiveCommandPlanner.calls(for: command.withoutRit(300), state: e, vfoLocked: false)
        guard case .setRx1Hz(let dial)? = calls.first else { return XCTFail("\(calls)") }
        e.radio.rx1Hz = dial
        XCTAssertEqual(shown(e).mainCarrierHz, aimed)
    }

    /// The edge's offset on the display, dragged nowhere, must give back the width it has.
    func testAPassbandEdgeOnAHeldSpectrumKeepsItsWidth() {
        let e = engine(ctun: true, mode: "USB"), d = shown(e)
        let offset = Double(d.mainPassband.upperBound - (d.spanLowHz + d.spanHighHz) / 2)
        let drag = RadioCommand.dragPassbandEdge(.high, offsetHz: offset).withoutRit(snapshot(e).heldRitHz)
        XCTAssertEqual(LiveCommandPlanner.calls(for: drag, state: e, vfoLocked: false), [.setRxBandwidthPref(2700)])
        XCTAssertEqual(RadioCommand.wheelTune(.main, ticks: 1).withoutRit(300), .wheelTune(.main, ticks: 1))
    }

    func testFilterScaleByMode() {
        XCTAssertEqual(FilterScale(mode: .cwu).widest, 1250)
        XCTAssertEqual(FilterScale(mode: .cwl).step, 10)
        XCTAssertEqual(FilterScale(mode: .am).widest, 15_000)
        for mode in [RadioMode.sam, .dsb] { XCTAssertEqual(FilterScale(mode: mode), FilterScale(mode: .am)) }
        XCTAssertEqual(FilterScale(mode: .usb).widths, FilterScale.voice)
        XCTAssertEqual(FilterScale(mode: .usb).widest, 4000)
        XCTAssertEqual(FilterScale.label(2700), "2.7k")
        XCTAssertEqual(FilterScale.label(500), "500")
    }

    // MARK: The main spectrum and VFO A

    /// VFO B has the arrow keys, RX2 is on and VFO B transmits.
    func testTheMainSpectrumTunesVfoAWhicheverIsChosen() throws {
        var e = engine(ctun: false, rit: nil, mode: "USB")
        e.radio.rx2Hz = 7_100_000
        e.radio.vfoBHz = 7_100_000
        e.radio.subEnabled = true
        e.radio.splitEnabled = true
        e.radio.focusedRx = 2
        for ctun in [false, true] {
            e.radio.ctuneEnabled = ctun
            let s = snapshot(e)
            XCTAssertEqual(s.session.focused, .sub)
            let inputs = SpectrumGestureInputs(ctuneEnabled: ctun, subEnabled: true, splitEnabled: true, focused: .main,
                                               status: .available, send: { _ in })
            let c = try XCTUnwrap(SpectrumGestureModel.context(stack: .main, display: s.display, inputs: inputs, width: 960))
            XCTAssertEqual(c.receiver, .main)
            XCTAssertEqual(c.carrierHz, s.display.mainCarrierHz)
            func plan(_ command: RadioCommand?) throws -> [EngineCall] {
                LiveCommandPlanner.calls(for: try XCTUnwrap(command), state: e, vfoLocked: false)
            }
            var click = SpectrumGestureSession(startX: 700, startY: 60, context: c)
            let clicked = try plan(click.ended(atX: 700))
            guard clicked.count == 1, case .setRx1Hz = clicked[0] else { return XCTFail("\(clicked)") }
            var drag = SpectrumGestureSession(startX: 500, startY: 60, context: c)
            let dragged = try plan(drag.moved(toX: 560, at: 0))
            guard dragged.count == 1, case .setRx1Hz = dragged[0] else { return XCTFail("\(dragged)") }
            let wheeled = try plan(.wheelTune(c.receiver, ticks: 1))
            guard wheeled.count == 1, case .setRx1Hz = wheeled[0] else { return XCTFail("\(wheeled)") }
            if ctun {
                var strip = SpectrumGestureSession(startX: 500, startY: 5, context: c)
                let panned = try plan(strip.moved(toX: 560, at: 0))
                guard panned.count == 1, case .setCtuneCenterHz = panned[0] else { return XCTFail("\(panned)") }
            }
        }
    }

    // MARK: Width lock

    private func widths(_ mode: String, rx: Int, tx: Int, locked: Bool, ctun: Bool = false) -> EngineState {
        var e = engine(ctun: ctun, rit: nil, mode: mode)
        e.filter.rxBandwidth = rx
        e.filter.txBandwidthHz = tx
        e.filter.bwLocked = locked
        return e
    }

    func testTheLockIsLitOnlyWhileTheWidthsMatch() {
        XCTAssertTrue(snapshot(widths("USB", rx: 2700, tx: 2700, locked: true)).widthsLocked)
        XCTAssertFalse(snapshot(widths("USB", rx: 2700, tx: 3000, locked: true)).widthsLocked)
        XCTAssertFalse(snapshot(widths("USB", rx: 2700, tx: 2700, locked: false)).widthsLocked)
        // While the band replays, the filter shown is the replay's.
        var replay = widths("USB", rx: 500, tx: 2700, locked: true)
        replay.radio.live = LiveReceiver(carrierHz: 7_030_000, mode: "USB", mainMode: "USB", mainFilterHz: 2700)
        XCTAssertTrue(snapshot(replay).widthsLocked)
    }

    func testAPressLocksUnlocksOrMatchesAgain() {
        XCTAssertEqual(snapshot(widths("USB", rx: 2700, tx: 3000, locked: false)).widthLockPress, [.setBandwidthLock(true)])
        XCTAssertEqual(snapshot(widths("USB", rx: 2700, tx: 2700, locked: true)).widthLockPress, [.setBandwidthLock(false)])
        // The engine copies the widths only as the lock goes on.
        XCTAssertEqual(snapshot(widths("USB", rx: 2700, tx: 3000, locked: true)).widthLockPress,
                       [.setBandwidthLock(false), .setBandwidthLock(true)])
    }

    func testLockingNeverTransmitsNarrowerThanAVoiceNeeds() {
        XCTAssertEqual(snapshot(widths("USB", rx: 300, tx: 2700, locked: false)).widthLockPress,
                       [.setFilter(.main, hz: 1000), .setBandwidthLock(true)])
        XCTAssertEqual(snapshot(widths("AM", rx: 300, tx: 2700, locked: true)).widthLockPress,
                       [.setFilter(.main, hz: 1000), .setBandwidthLock(false), .setBandwidthLock(true)])
        XCTAssertEqual(snapshot(widths("CWU", rx: 300, tx: 2700, locked: false)).widthLockPress, [.setBandwidthLock(true)])
    }

    /// The calls for dragging an edge to `off` Hz from the dial.
    private func drag(_ edge: PassbandEdge, to off: Double, _ e: EngineState) -> [EngineCall] {
        let dial = e.radio.ctuneEnabled ? Double(Int64(e.radio.rx1Hz) - Int64(e.radio.ctuneCenterHz)) : 0
        let command = snapshot(e).keepingTxWide(.dragPassbandEdge(edge, offsetHz: off + dial))
        return LiveCommandPlanner.calls(for: command, state: e, vfoLocked: false)
    }

    func testALockedEdgeDragStopsAtTheLeastTransmitWidth() {
        for ctun in [false, true] {
            let usb = widths("USB", rx: 2700, tx: 2700, locked: true, ctun: ctun)
            XCTAssertEqual(drag(.high, to: 50, usb), [.setRxBandwidth(1000)])
            XCTAssertEqual(drag(.high, to: 1800, usb), [.setRxBandwidthPref(1800)])
            let lsb = widths("LSB", rx: 2700, tx: 2700, locked: true, ctun: ctun)
            XCTAssertEqual(drag(.low, to: -50, lsb), [.setRxBandwidth(1000)])
            // Both sides of an AM filter move, so its edge is half the width away.
            let am = widths("AM", rx: 6000, tx: 6000, locked: true, ctun: ctun)
            XCTAssertEqual(drag(.high, to: 400, am), [.setRxBandwidth(1000)])
            XCTAssertEqual(drag(.high, to: 600, am), [.setRxBandwidthPref(1200)])
        }
    }

    func testOtherEdgeDragsAreLeftAlone() {
        // The low cut, an unlocked filter, and the modes whose transmit width is set elsewhere.
        XCTAssertEqual(drag(.low, to: 150, widths("USB", rx: 2700, tx: 2700, locked: true)), [.setFilterLowPref(150)])
        XCTAssertEqual(drag(.high, to: -150, widths("LSB", rx: 2700, tx: 2700, locked: true)), [.setFilterLowPref(150)])
        XCTAssertEqual(drag(.high, to: 300, widths("USB", rx: 2700, tx: 2700, locked: false)), [.setRxBandwidthPref(300)])
        XCTAssertEqual(drag(.high, to: 100, widths("FM", rx: 8000, tx: 8000, locked: true)), [.setRxBandwidthPref(200)])
        XCTAssertEqual(drag(.high, to: 700, widths("CWU", rx: 500, tx: 500, locked: true)), [.setRxBandwidthPref(200)])
        let s = snapshot(widths("USB", rx: 2700, tx: 2700, locked: true))
        XCTAssertEqual(s.keepingTxWide(.wheelTune(.main, ticks: 1)), .wheelTune(.main, ticks: 1))
    }

    func testPullingASideMovesBothAndStaysInRange() {
        let f = FilterScale(mode: .usb)
        XCTAssertEqual(f.width(from: 2700, out: 10, span: 200, least: 50), 3100)
        XCTAssertEqual(f.width(from: 2700, out: -10, span: 200, least: 50), 2300)
        XCTAssertEqual(f.width(from: 2700, out: 500, span: 200, least: 50), 4000)
        XCTAssertEqual(f.width(from: 2700, out: -500, span: 200, least: 1000), 1000)
        XCTAssertEqual(f.width(from: 2700, out: 10, span: 0, least: 50), 2700)
    }
}
