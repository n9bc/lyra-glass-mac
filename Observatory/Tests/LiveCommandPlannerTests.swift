import XCTest
@testable import Observatory

final class LiveCommandPlannerTests: XCTestCase {
    private func plan(_ c: RadioCommand, _ e: EngineState, locked: Bool = false) -> [EngineCall] {
        LiveCommandPlanner.calls(for: c, state: e, vfoLocked: locked)
    }

    private func state(rx1: UInt32 = 7_100_000, rx2: UInt32 = 14_200_000, vfoB: UInt32 = 7_105_000,
                       sub: Bool = false, split: Bool = false) -> EngineState {
        var e = EngineState.idle
        e.radio.rx1Hz = rx1
        e.radio.rx2Hz = rx2
        e.radio.vfoBHz = vfoB
        e.radio.subEnabled = sub
        e.radio.splitEnabled = split
        e.filter.mode = "USB"
        e.filter.modeRx2 = "CWU"
        e.filter.rxBandwidth = 2700
        e.filter.rx2Bandwidth = 500
        return e
    }

    func testTuneMain() {
        let e = state()
        XCTAssertEqual(plan(.tune(.main, deltaHz: 1000), e), [.setRx1Hz(7_101_000)])
        XCTAssertEqual(plan(.tune(.main, deltaHz: -8_000_000), e), [.setRx1Hz(0)])
    }

    func testTuneSubWithSplitMovesVfoB() {
        let e = state(sub: true, split: true)
        XCTAssertEqual(plan(.tune(.sub, deltaHz: 500), e), [.setVfoBHz(7_105_500)])
    }

    /// The engine adds the CW pitch to VFO B as it does to RX1, so what is asked for must come off it first.
    func testVfoBInCWTransmitsWhereItWasPut() {
        var e = state(split: true)
        e.filter.mode = "CWU"
        e.radio.markerOffsetHz = 600
        XCTAssertEqual(plan(.tuneCarrier(.sub, hz: 7_106_000), e), [.setVfoBHz(7_105_400)])
        e.radio.splitEnabled = false
        e.radio.vfoBHz = 0
        e.radio.splitShiftHz = 1000
        XCTAssertEqual(plan(.setSplit(true), e), [.setVfoBHz(7_101_000), .setSplitEnabled(true)])
    }

    func testStartSplitPutsVfoBInPlaceFirst() {
        var e = state(vfoB: 14_200_000)
        XCTAssertEqual(plan(.startSplit(txHz: 7_105_000), e), [.setVfoBHz(7_105_000), .setSplitEnabled(true)])
        e.radio.markerOffsetHz = 600
        XCTAssertEqual(plan(.startSplit(txHz: 7_105_000), e), [.setVfoBHz(7_104_400), .setSplitEnabled(true)])
        XCTAssertEqual(plan(.startSplit(txHz: 7_105_000), e, locked: true), [])
    }

    func testTuneSubOnNoSplit() {
        XCTAssertEqual(plan(.tune(.sub, deltaHz: -1000), state(sub: true)), [.setRx2Hz(14_199_000)])
    }

    func testTuneSubOffNoSplit() {
        XCTAssertEqual(plan(.tune(.sub, deltaHz: 1000), state()), [])
    }

    func testTuneSubWithSplitAndSubOffStillMovesVfoB() {
        XCTAssertEqual(plan(.tune(.sub, deltaHz: 1000), state(split: true)), [.setVfoBHz(7_106_000)])
    }

    func testLockedRefusesMoves() {
        var e = state(sub: true)
        e.bands = [EngineBand(name: "40m", lowHz: 7_000_000, highHz: 7_300_000, defaultHz: 7_074_000)]
        for c: RadioCommand in [.tune(.main, deltaHz: 1), .selectBand("40"), .copyAToB, .copyBToA, .swapAB] {
            XCTAssertEqual(plan(c, e, locked: true), [], "\(c)")
        }
        XCTAssertEqual(plan(.setVFOLock(true), e), [])
    }

    func testFocus() {
        XCTAssertEqual(plan(.focus(.sub), state()), [])
        XCTAssertEqual(plan(.focus(.sub), state(sub: true)), [.setFocusedRx(2)])
        XCTAssertEqual(plan(.focus(.main), state()), [.setFocusedRx(1)])
    }

    func testSplitOnSeedsVfoB() {
        var e = state(vfoB: 0)
        e.radio.splitShiftHz = 1000
        XCTAssertEqual(plan(.setSplit(true), e), [.setVfoBHz(7_101_000), .setSplitEnabled(true)])
        e.radio.markerOffsetHz = 600
        XCTAssertEqual(plan(.setSplit(true), e), [.setVfoBHz(7_101_000), .setSplitEnabled(true)])
        e.radio.vfoBHz = 7_105_000
        XCTAssertEqual(plan(.setSplit(true), e), [.setSplitEnabled(true)])
    }

    func testSplitOffResetsStrandedFocus() {
        var e = state(split: true)
        e.radio.focusedRx = 2
        XCTAssertEqual(plan(.setSplit(false), e), [.setSplitEnabled(false), .setFocusedRx(1)])
        e.radio.subEnabled = true
        XCTAssertEqual(plan(.setSplit(false), e), [.setSplitEnabled(false)])
        e.radio.subEnabled = false
        e.radio.focusedRx = 1
        XCTAssertEqual(plan(.setSplit(false), e), [.setSplitEnabled(false)])
    }

    func testCopyAToB() {
        XCTAssertEqual(plan(.copyAToB, state(split: true)), [
            .requireJumpAllowed(fromHz: 7_105_000, toHz: 7_100_000), .setRptActive(false),
            .setVfoBHz(7_100_000)])
        XCTAssertEqual(plan(.copyAToB, state(sub: true)), [
            .requireJumpAllowed(fromHz: 14_200_000, toHz: 7_100_000), .setRx2Hz(7_100_000),
            .setModeRx2("USB"), .setRx2Bandwidth(2700)])
        XCTAssertEqual(plan(.copyAToB, state()), [.setVfoBHz(7_100_000)])
    }

    /// The engine refuses to move VFO B while the band replays, and says so. RX2 must not be left with
    /// the mode and filter of a copy that never happened.
    func testCopyToBAndSwapOnlyAskTheEngineInABandReplay() {
        for (sub, split) in [(true, false), (true, true), (false, true), (false, false)] {
            var e = state(sub: sub, split: split)
            e.radio.live = LiveReceiver(carrierHz: 7_100_000, mode: "USB")
            XCTAssertEqual(plan(.copyAToB, e), [.setVfoBHz(7_100_000)])
            XCTAssertEqual(plan(.swapAB, e), [.setVfoBHz(7_100_000)])
        }
    }

    func testCopyBToA() {
        XCTAssertEqual(plan(.copyBToA, state(split: true)), [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 7_105_000), .setRptActive(false),
            .setRx1Hz(7_105_000)])
        XCTAssertEqual(plan(.copyBToA, state(sub: true)), [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 14_200_000), .setRx1Hz(14_200_000),
            .setMode("CWU"), .setRxBandwidth(500)])
        XCTAssertEqual(plan(.copyBToA, state()), [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 7_105_000), .setRx1Hz(7_105_000)])
    }

    func testSwapAB() {
        XCTAssertEqual(plan(.swapAB, state(split: true)), [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 7_105_000),
            .requireJumpAllowed(fromHz: 7_105_000, toHz: 7_100_000),
            .setRptActive(false), .setVfoBHz(7_100_000), .setRx1Hz(7_105_000)])
        XCTAssertEqual(plan(.swapAB, state(sub: true)), [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 14_200_000),
            .requireJumpAllowed(fromHz: 14_200_000, toHz: 7_100_000),
            .setRx2Hz(7_100_000), .setRx1Hz(14_200_000),
            .setMode("CWU"), .setModeRx2("USB"), .setRxBandwidth(500), .setRx2Bandwidth(2700)])
        XCTAssertEqual(plan(.swapAB, state()), [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 7_105_000),
            .setVfoBHz(7_100_000), .setRx1Hz(7_105_000)])
    }

    func testJumpGuardsUseDialFrequenciesNotMarkerCarrier() {
        var e = state(sub: true)
        e.radio.markerOffsetHzRx2 = 600
        XCTAssertEqual(plan(.copyAToB, e).first,
                       .requireJumpAllowed(fromHz: 14_200_000, toHz: 7_100_000))
        XCTAssertEqual(plan(.swapAB, e)[1],
                       .requireJumpAllowed(fromHz: 14_200_000, toHz: 7_100_000))
    }

    func testSplitWinsOverSubForTargetButModesStillCopy() {
        let e = state(sub: true, split: true)
        XCTAssertEqual(plan(.copyAToB, e), [
            .requireJumpAllowed(fromHz: 7_105_000, toHz: 7_100_000), .setRptActive(false),
            .setVfoBHz(7_100_000), .setModeRx2("USB"), .setRx2Bandwidth(2700)])
        XCTAssertEqual(plan(.copyBToA, e), [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 7_105_000), .setRptActive(false),
            .setRx1Hz(7_105_000), .setMode("CWU"), .setRxBandwidth(500)])
        XCTAssertEqual(plan(.swapAB, e), [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 7_105_000),
            .requireJumpAllowed(fromHz: 7_105_000, toHz: 7_100_000),
            .setRptActive(false), .setVfoBHz(7_100_000), .setRx1Hz(7_105_000),
            .setMode("CWU"), .setModeRx2("USB"), .setRxBandwidth(500), .setRx2Bandwidth(2700)])
    }

    func testCopyAbortsWhenJumpBlocked() {
        for c: RadioCommand in [.copyAToB, .copyBToA, .swapAB] {
            guard case .requireJumpAllowed = plan(c, state(sub: true)).first else {
                return XCTFail("\(c) must begin with a jump guard")
            }
        }
    }

    func testRitXitCtun() {
        XCTAssertEqual(plan(.setRIT(true), state()), [.setRitEnabled(true)])
        XCTAssertEqual(plan(.setXIT(false), state()), [.setXitEnabled(false)])
        XCTAssertEqual(plan(.setCTUN(true), state()), [.setCtuneEnabled(true)])
    }

    func testModeAndFilter() {
        XCTAssertEqual(plan(.setMode(.main, .cwu), state()), [.setMode("CWU")])
        XCTAssertEqual(plan(.setMode(.sub, .lsb), state()), [.setModeRx2("LSB")])
        XCTAssertEqual(plan(.setFilter(.main, hz: 1800), state()), [.setRxBandwidth(1800)])
        XCTAssertEqual(plan(.setFilter(.sub, hz: 2400), state()), [.setRx2Bandwidth(2400)])
        XCTAssertEqual(plan(.setBandwidthLock(true), state()), [.setBwLocked(true)])
    }

    private func bandState() -> EngineState {
        var e = state()
        e.bands = [EngineBand(name: "40m", lowHz: 7_000_000, highHz: 7_300_000, defaultHz: 7_074_000)]
        return e
    }

    func testBandClickUnderTXOnlyUnkeys() {
        var e = bandState()
        e.transmit.txDisplayActive = true
        XCTAssertEqual(plan(.selectBand("40"), e), [.stopTxForBlockedJump])
    }

    func testBandRecall() {
        var e = bandState()
        XCTAssertEqual(plan(.selectBand("40"), e),
                       [.recallBand(name: "40m", defaultHz: 7_074_000, rx2: false)])
        e.radio.subEnabled = true
        e.radio.focusedRx = 2
        XCTAssertEqual(plan(.selectBand("40"), e),
                       [.recallBand(name: "40m", defaultHz: 7_074_000, rx2: true)])
        XCTAssertEqual(plan(.selectBand("99"), e), [])
    }

    /// Focus on VFO B under split without Sub: the console shows Main focused, so a band click
    /// acts on Main and brings the engine's focus back to RX1 to match.
    func testBandWithFocusOnVfoBUnderSplitActsOnMain() {
        var e = bandState()
        e.radio.splitEnabled = true
        e.radio.focusedRx = 2
        XCTAssertEqual(plan(.selectBand("40"), e),
                       [.setFocusedRx(1), .recallBand(name: "40m", defaultHz: 7_074_000, rx2: false)])
    }

    /// Applies the calls these console steps produce, as the engine does. `setSubEnabled(false)`
    /// keeps VFO-B focus under split (`HL2Stream::setSubEnabled`).
    private func apply(_ calls: [EngineCall], to e: inout EngineState) {
        for call in calls {
            switch call {
            case .setSubEnabled(let on):
                e.radio.subEnabled = on
                if !on && !e.radio.splitEnabled { e.radio.focusedRx = 1 }
            case .setFocusedRx(let rx): e.radio.focusedRx = rx
            case .setSplitEnabled(let on): e.radio.splitEnabled = on
            case .setVfoBHz(let hz): e.radio.vfoBHz = hz
            default: break
            }
        }
    }

    /// Final review, Important 3: SUB RX on, focus Sub, SPLIT on, SUB RX off. The console then
    /// shows Main focused; band clicks and arrows must act on Main, not be refused.
    func testBandClickAfterSubOffUnderSplitActsOnMain() {
        var e = bandState()
        for command: RadioCommand in [.setSubEnabled(true), .focus(.sub), .setSplit(true),
                                      .setSubEnabled(false)] {
            apply(plan(command, e), to: &e)
        }
        XCTAssertEqual(e.radio.focusedRx, 2)
        XCTAssertTrue(e.radio.splitEnabled)
        XCTAssertFalse(e.radio.subEnabled)
        let shown = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                                now: Date(timeIntervalSince1970: 0), timeZone: .gmt)
        XCTAssertEqual(shown.session.focused, .main)

        XCTAssertEqual(plan(.selectBand("40"), e),
                       [.setFocusedRx(1), .recallBand(name: "40m", defaultHz: 7_074_000, rx2: false)])
        XCTAssertEqual(plan(.tune(shown.session.focused, deltaHz: 1000), e), [.setRx1Hz(7_101_000)])
    }

    func testAgcAndDsp() {
        var e = state()
        XCTAssertEqual(plan(.setAGC(.med), e), [.setAgcMode("med")])
        XCTAssertEqual(plan(.setDSP(.snb, true), e), [.setDsp(.snb, true)])
        XCTAssertEqual(plan(.setDSP(.nnr, true), e), [])
        e.dsp.nnrAvailable = true
        XCTAssertEqual(plan(.setDSP(.nnr, true), e), [.setDsp(.nnr, true)])
        XCTAssertEqual(plan(.setDSP(.nb, true), e), [.setDsp(.nb, true)])
    }

    // MARK: - DSP and AGC levels (M5a Task 2)

    func testDspLevelClamps() {
        let e = state()
        XCTAssertEqual(plan(.setDSPLevel(.nb, 1.4), e), [.setNbStrength(1)])
        XCTAssertEqual(plan(.setDSPLevel(.nb, -0.2), e), [.setNbStrength(0)])
        XCTAssertEqual(plan(.setDSPLevel(.lms, 0.4), e), [.setLmsStrength(0.4)])
        XCTAssertEqual(plan(.setDSPLevel(.anf, 0.6), e), [.setAnfStrength(0.6)])
        XCTAssertEqual(plan(.setDSPLevel(.anf, 1.5), e), [.setAnfStrength(1)])
        XCTAssertEqual(plan(.setDSPLevel(.squelch, 2), e), [.setSquelchThreshold(1)])
        XCTAssertEqual(plan(.setDSPLevel(.binDepth, 0.7), e), [.setBinDepth(0.7)])
        XCTAssertEqual(plan(.setDSPLevel(.apfGainDb, 30), e), [.setApfGainDb(24)])
        XCTAssertEqual(plan(.setDSPLevel(.apfGainDb, -3), e), [.setApfGainDb(0)])
        XCTAssertEqual(plan(.setDSPLevel(.nb, .nan), e), [], "a NaN is never written")
    }

    func testNnrFloorRounds() {
        let e = state()
        XCTAssertEqual(plan(.setDSPLevel(.nnrMaskFloorDb, -33.6), e), [.setNnrMaskFloorDb(-34)])
        XCTAssertEqual(plan(.setDSPLevel(.nnrMaskFloorDb, -80), e), [.setNnrMaskFloorDb(-50)])
        XCTAssertEqual(plan(.setDSPLevel(.nnrMaskFloorDb, 0), e), [.setNnrMaskFloorDb(-10)])
    }

    func testNrAndNnrModeClamp() {
        let e = state()
        XCTAssertEqual(plan(.setNRMode(9), e), [.setNrMode(4)])
        XCTAssertEqual(plan(.setNRMode(0), e), [.setNrMode(1)])
        XCTAssertEqual(plan(.setNNRModel(5), e), [.setNnrModel(1)])
        XCTAssertEqual(plan(.setNNRModel(-1), e), [.setNnrModel(0)])
    }

    func testAgcThresholdClamp() {
        let e = state()
        XCTAssertEqual(plan(.setAGCThreshold(-200), e), [.setAgcThreshDb(-160)])
        XCTAssertEqual(plan(.setAGCThreshold(10), e), [.setAgcThreshDb(2)])
        XCTAssertEqual(plan(.setAGCThreshold(-92), e), [.setAgcThreshDb(-92)])
        XCTAssertEqual(plan(.setAGCThreshold(.nan), e), [])
    }

    /// The engine itself releases Auto on a manual threshold (map section 2); the planner must
    /// not also send `setAutoAgcThresh(false)`.
    func testAgcThresholdSendsOnlyTheThreshold() {
        var e = state()
        e.dsp.autoAgcThresh = true
        XCTAssertEqual(plan(.setAGCThreshold(-100), e), [.setAgcThreshDb(-100)])
    }

    func testAutoAgcAndMargin() {
        let e = state()
        XCTAssertEqual(plan(.setAutoAGC(true), e), [.setAutoAgcThresh(true)])
        XCTAssertEqual(plan(.setAutoAGCMargin(45), e), [.setAutoAgcMarginDb(30)])
        XCTAssertEqual(plan(.setAutoAGCMargin(-31), e), [.setAutoAgcMarginDb(-30)])
    }

    func testConnect() {
        XCTAssertEqual(plan(.connect, state()), [.connect])
        XCTAssertEqual(plan(.disconnect, state()), [.disconnect])
    }

    // MARK: - Spectrum gestures

    private func cw() -> EngineState {
        var e = state(rx1: 7_030_000)
        e.filter.mode = "CWU"
        e.radio.markerOffsetHz = 700
        e.radio.markerOffsetHzRx2 = -600
        return e
    }

    func testClickSubtractsMarkerAndRit() {
        var e = cw()
        e.radio.ritEnabled = true
        e.radio.ritHz = 200
        XCTAssertEqual(plan(.tuneCarrier(.main, hz: 7_030_700), e), [.setRx1Hz(7_029_800)])
        e.radio.ritEnabled = false
        XCTAssertEqual(plan(.tuneCarrier(.main, hz: 7_030_700), e), [.setRx1Hz(7_030_000)])
        XCTAssertEqual(plan(.tuneCarrier(.main, hz: -5), e), [.setRx1Hz(0)])
        XCTAssertEqual(plan(.tuneCarrier(.main, hz: 9_000_000_000), e), [.setRx1Hz(UInt32.max)])
    }

    func testSplitTuneOnSubMovesVfoB() {
        var e = cw()
        e.radio.splitEnabled = true
        XCTAssertEqual(plan(.tuneCarrier(.sub, hz: 7_040_000), e), [.setVfoBHz(7_039_300)])
        e.radio.splitEnabled = false
        e.radio.subEnabled = true
        XCTAssertEqual(plan(.tuneCarrier(.sub, hz: 7_040_000), e), [.setRx2Hz(7_040_600)])
        e.radio.subEnabled = false
        XCTAssertEqual(plan(.tuneCarrier(.sub, hz: 7_040_000), e), [])
    }

    func testGesturesObeyVfoLock() {
        XCTAssertEqual(plan(.tuneCarrier(.main, hz: 7_030_700), cw(), locked: true), [])
        XCTAssertEqual(plan(.wheelTune(.main, ticks: 1), cw(), locked: true), [])
        XCTAssertEqual(plan(.grabVfo(deltaHz: 100), cw(), locked: true), [])
    }

    func testWheelTuneSticky() {
        var e = cw()                       // carrier 7_030_700, step 1000 sticky
        XCTAssertEqual(plan(.wheelTune(.main, ticks: 1), e), [.setRx1Hz(7_030_300)])   // carrier 7_031_000
        XCTAssertEqual(plan(.wheelTune(.main, ticks: -1), e), [.setRx1Hz(7_029_300)])
        e.display.stickyWheel = false
        XCTAssertEqual(plan(.wheelTune(.main, ticks: 2), e), [.setRx1Hz(7_032_000)])
        e.display.stickyWheel = true
        e.display.round100 = true
        e.display.scrollStepHz = 10                     // round100 raises the step to 100
        XCTAssertEqual(plan(.wheelTune(.main, ticks: 1), e), [.setRx1Hz(7_030_100)])
    }

    func testWheelTuneSub() {
        var e = cw()
        e.radio.subEnabled = true
        e.radio.rx2Hz = 14_200_000                      // carrier 14_199_400
        XCTAssertEqual(plan(.wheelTune(.sub, ticks: 1), e), [.setRx2Hz(14_200_600)])
        e.radio.splitEnabled = true
        e.radio.vfoBHz = 7_105_200                      // carrier 7_105_900
        XCTAssertEqual(plan(.wheelTune(.sub, ticks: 1), e), [.setVfoBHz(7_105_300)])
    }

    func testCtunPanAndGrab() {
        var e = cw()
        e.radio.ctuneEnabled = true
        e.radio.ctuneCenterHz = 7_030_000
        XCTAssertEqual(plan(.ctunPan(deltaHz: 9_600), e), [.setCtuneCenterHz(7_020_400)])
        XCTAssertEqual(plan(.ctunPan(deltaHz: 9_000_000), e), [.setCtuneCenterHz(0)])
        XCTAssertEqual(plan(.grabVfo(deltaHz: -500), e), [.setRx1Hz(7_029_500)])
        XCTAssertEqual(plan(.grabVfo(deltaHz: -9_000_000), e), [.setRx1Hz(0)])
        XCTAssertEqual(plan(.ctunPan(deltaHz: 9_600), e, locked: true), [.setCtuneCenterHz(7_020_400)])
    }

    func testSpectrumFocusToggle() {
        var e = cw()
        e.radio.subEnabled = true
        e.radio.focusedRx = 2
        XCTAssertEqual(plan(.spectrumFocusToggle(hz: 7_040_000), e), [.setFocusedRx(1)])
        e.radio.focusedRx = 1
        XCTAssertEqual(plan(.spectrumFocusToggle(hz: 7_040_000), e),
                       [.setVfoBHz(7_039_300), .setRx2Hz(7_040_600), .setFocusedRx(2)])
        e.radio.subEnabled = false
        XCTAssertEqual(plan(.spectrumFocusToggle(hz: 7_040_000), e),
                       [.setVfoBHz(7_039_300), .setFocusedRx(2)])
        // Sub off, split on, focus 2: the wheel/click receiver is Sub, so the toggle returns to Main.
        e.radio.splitEnabled = true
        e.radio.focusedRx = 2
        XCTAssertEqual(plan(.spectrumFocusToggle(hz: 7_040_000), e), [.setFocusedRx(1)])
    }

    func testFocusToggleBlockedByVfoLock() {
        var e = cw()
        e.radio.subEnabled = true
        e.radio.focusedRx = 1
        XCTAssertEqual(plan(.spectrumFocusToggle(hz: 7_040_000), e, locked: true), [])
        e.radio.focusedRx = 2
        XCTAssertEqual(plan(.spectrumFocusToggle(hz: 7_040_000), e, locked: true), [])
    }

    func testNotchCommands() {
        var e = cw()
        e.dsp.notches = [NotchInfo(offsetHz: 100, widthHz: 200, active: true),
                         NotchInfo(offsetHz: -900, widthHz: 80, active: true)]
        XCTAssertEqual(plan(.addNotch(offsetHz: -1_250), e),
                       [.addNotch(offsetHz: -1_250, widthHz: 200)])
        XCTAssertEqual(plan(.moveNotch(index: 1, offsetHz: 333), e), [.moveNotch(index: 1, offsetHz: 333)])
        XCTAssertEqual(plan(.removeNotch(index: 0), e), [.removeNotch(index: 0)])
        // The VFO lock does not stop notch edits.
        XCTAssertEqual(plan(.removeNotch(index: 0), e, locked: true), [.removeNotch(index: 0)])
    }

    func testNotchWidthClamp() {
        var e = cw()
        e.dsp.notches = [NotchInfo(offsetHz: 0, widthHz: 200, active: true)]
        XCTAssertEqual(plan(.setNotchWidth(index: 0, widthHz: 5), e), [.setNotchWidth(index: 0, widthHz: 10)])
        XCTAssertEqual(plan(.setNotchWidth(index: 0, widthHz: 30_000), e),
                       [.setNotchWidth(index: 0, widthHz: 20_000)])
    }

    func testNotchCommandsRefuseStaleIndicesAndNonFiniteValues() {
        var e = cw()
        e.dsp.notches = [NotchInfo(offsetHz: 0, widthHz: 200, active: true)]
        XCTAssertEqual(plan(.moveNotch(index: 1, offsetHz: 5), e), [])
        XCTAssertEqual(plan(.moveNotch(index: -1, offsetHz: 5), e), [])
        XCTAssertEqual(plan(.setNotchWidth(index: 3, widthHz: 100), e), [])
        XCTAssertEqual(plan(.removeNotch(index: 1), e), [])
        XCTAssertEqual(plan(.moveNotch(index: 0, offsetHz: .nan), e), [])
        XCTAssertEqual(plan(.setNotchWidth(index: 0, widthHz: .infinity), e), [])
        XCTAssertEqual(plan(.addNotch(offsetHz: .nan), e), [])
    }

    // MARK: - Passband edges and the dB range (M5a Task 4)

    private func usb(ctune: Bool = false) -> EngineState {
        var e = state(rx1: 14_200_000)
        e.filter.mode = "USB"
        e.radio.ctuneEnabled = ctune
        e.radio.ctuneCenterHz = 14_190_000
        return e
    }

    func testInnerEdgeSetsFilterLowUSB() {
        XCTAssertEqual(plan(.dragPassbandEdge(.low, offsetHz: 180), usb()), [.setFilterLowPref(180)])
        // The negative side of the dial is just as far from it.
        XCTAssertEqual(plan(.dragPassbandEdge(.low, offsetHz: -179.6), usb()), [.setFilterLowPref(180)])
    }

    func testInnerEdgeLSBIsHighEdge() {
        var e = usb()
        e.filter.mode = "LSB"
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: -150), e), [.setFilterLowPref(150)])
        XCTAssertEqual(plan(.dragPassbandEdge(.low, offsetHz: -2600), e), [.setRxBandwidthPref(2600)])
        e.filter.mode = "DIGL"
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: -90), e), [.setFilterLowPref(90)])
        e.filter.mode = "DIGU"
        XCTAssertEqual(plan(.dragPassbandEdge(.low, offsetHz: 90), e), [.setFilterLowPref(90)])
    }

    func testFilterLowClamp() {
        XCTAssertEqual(plan(.dragPassbandEdge(.low, offsetHz: 620), usb()), [.setFilterLowPref(500)])
        XCTAssertEqual(plan(.dragPassbandEdge(.low, offsetHz: 0.2), usb()), [.setFilterLowPref(0)])
    }

    func testOuterEdgeSetsBandwidth() {
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: 2700), usb()), [.setRxBandwidthPref(2700)])
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: 20), usb()), [.setRxBandwidthPref(50)])
        var am = usb()
        am.filter.mode = "AM"
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: 3000), am), [.setRxBandwidthPref(6000)])
        XCTAssertEqual(plan(.dragPassbandEdge(.low, offsetHz: -3000), am), [.setRxBandwidthPref(6000)])
        // CW uses the engine's pitch, which the marker offset carries.
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: 1000), cw()), [.setRxBandwidthPref(600)])
    }

    func testEdgeOffsetSubtractsCtunDialOffset() {
        // CTUN: the dial sits 10 kHz above the locked display centre, so an edge 10_180 Hz from the
        // centre is 180 Hz from the dial.
        XCTAssertEqual(plan(.dragPassbandEdge(.low, offsetHz: 10_180), usb(ctune: true)),
                       [.setFilterLowPref(180)])
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: 12_700), usb(ctune: true)),
                       [.setRxBandwidthPref(2700)])
        // Without CTUN the offset is used as is.
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: 12_700), usb()), [.setRxBandwidthPref(12_700)])
    }

    func testEdgeDragIsNotBlockedByVfoLockAndRefusesNonFinite() {
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: 2700), usb(), locked: true),
                       [.setRxBandwidthPref(2700)])
        XCTAssertEqual(plan(.dragPassbandEdge(.high, offsetHz: .nan), usb()), [])
    }

    func testDbRangeAndAutoPlan() {
        XCTAssertEqual(plan(.setDbRange(floor: -120, ceiling: -30), usb()),
                       [.setDbMinPref(-120), .setDbMaxPref(-30)])
        XCTAssertEqual(plan(.setDbAuto(false), usb()), [.setDbAutoPref(false)])
        XCTAssertEqual(plan(.setDbAuto(true), usb()), [.setDbAutoPref(true)])
        // The engine's own limits: floor -150...-3, ceiling floor + 3 ... 30.
        XCTAssertEqual(plan(.setDbRange(floor: -200, ceiling: 90), usb()),
                       [.setDbMinPref(-150), .setDbMaxPref(30)])
        XCTAssertEqual(plan(.setDbRange(floor: -2, ceiling: -50), usb()),
                       [.setDbMinPref(-3), .setDbMaxPref(0)])
        XCTAssertEqual(plan(.setDbRange(floor: .nan, ceiling: -30), usb()), [])
    }

    func testZoomClamped() {
        XCTAssertEqual(plan(.setZoom(40), cw()), [.setZoomPref(16)])
        XCTAssertEqual(plan(.setZoom(0.5), cw()), [.setZoomPref(1)])
        XCTAssertEqual(plan(.setZoom(2.5), cw()), [.setZoomPref(2.5)])
    }

    // MARK: - Display toolbar settings

    func testPeakOptionsMapToPrefs() {
        let e = EngineState.idle
        XCTAssertEqual(plan(.setPeakHold(.off), e), [.setPeakPref(enabled: false, secs: 0)])
        XCTAssertEqual(plan(.setPeakHold(.hold), e), [.setPeakPref(enabled: true, secs: -1)])
        XCTAssertEqual(plan(.setPeakHold(.live), e), [.setPeakPref(enabled: true, secs: -2)])
        for secs in [0.5, 2, 5] {
            XCTAssertEqual(plan(.setPeakHold(.seconds(secs)), e), [.setPeakPref(enabled: true, secs: secs)])
        }
    }

    func testAveragingRestoresLastSmoothing() {
        let e = EngineState.idle
        XCTAssertEqual(LiveCommandPlanner.calls(for: .setAveraging(false), state: e, vfoLocked: false,
                                                lastSmoothing: 7), [.setSmoothingPref(0)])
        XCTAssertEqual(LiveCommandPlanner.calls(for: .setAveraging(true), state: e, vfoLocked: false,
                                                lastSmoothing: 7), [.setSmoothingPref(7)])
    }

    func testAveragingDefaultsToFive() {
        XCTAssertEqual(plan(.setAveraging(true), .idle), [.setSmoothingPref(5)])
        XCTAssertEqual([-1, 0, 4, 11].flatMap { plan(.setSmoothing($0), .idle) }, [0, 0, 4, 10].map { .setSmoothingPref($0) })
    }

    func testWheelStepAndExact() {
        XCTAssertEqual(plan(.setWheelStep(500), .idle), [.setScrollStepPref(500)])
        XCTAssertEqual(plan(.setExactTuning(true), .idle), [.setRound100Pref(true)])
        XCTAssertEqual(plan(.setExactTuning(false), .idle), [.setRound100Pref(false)])
    }

    func testBandPlanAndSpotsToggles() {
        XCTAssertEqual(plan(.setBandPlanVisible(false), .idle), [.setBandPlanSegmentsPref(false)])
        XCTAssertEqual(plan(.setSpotsVisible(true), .idle), [.setShowSpotsPref(true)])
    }

    func testSpotLabelMaximumGoesToTheSpotStore() {
        XCTAssertEqual(plan(.setSpotMaxLabels(50), .idle), [.setSpotDisplayMaxPref(50)])
        XCTAssertEqual(plan(.setSpotMaxLabels(0), .idle), [.setSpotDisplayMaxPref(0)])
    }

    func testStepChipTargetsItsReceiver() {
        XCTAssertEqual(plan(.setTuningStep(.main, 50), .idle), [.setStepPref(.main, 50)])
        XCTAssertEqual(plan(.setTuningStep(.sub, 5000), .idle), [.setStepPref(.sub, 5000)])
    }

    // MARK: - Audio

    func testAfGainClampsToEngineRange() {
        XCTAssertEqual(plan(.setAFGain(55), .idle), [.setAfGainDb(40)])
        XCTAssertEqual(plan(.setAFGain(-5), .idle), [.setAfGainDb(0)])
        XCTAssertEqual(plan(.setAFGain(12), .idle), [.setAfGainDb(12)])
        XCTAssertEqual(plan(.setAFGain(.nan), .idle), [.setAfGainDb(0)])
    }

    func testVolumeTargetsReceiver() {
        XCTAssertEqual(plan(.setVolume(.main, 0.7), .idle), [.setVolume(0.7)])
        XCTAssertEqual(plan(.setVolume(.sub, 0.4), .idle), [.setVolumeRx2(0.4)])
        XCTAssertEqual(plan(.setVolume(.main, 1.5), .idle), [.setVolume(1)])
        XCTAssertEqual(plan(.setVolume(.sub, -1), .idle), [.setVolumeRx2(0)])
    }

    func testMuteTargetsReceiver() {
        XCTAssertEqual(plan(.setMute(.main, true), .idle), [.setMuted(true)])
        XCTAssertEqual(plan(.setMute(.sub, false), .idle), [.setMutedRx2(false)])
    }

    func testBalanceSnapsToCentre() {
        XCTAssertEqual(plan(.setBalance(0.05), .idle), [.setBalance(0)])
        XCTAssertEqual(plan(.setBalance(-0.059), .idle), [.setBalance(0)])
        XCTAssertEqual(plan(.setBalance(0.07), .idle), [.setBalance(0.07)])
        XCTAssertEqual(plan(.setBalance(-3), .idle), [.setBalance(-1)])
    }

    func testMonitorCommands() {
        XCTAssertEqual(plan(.setMonitor(true), .idle), [.setMonEnabled(true)])
        XCTAssertEqual(plan(.setMonitorLevel(2), .idle), [.setMonVolume(1)])
        XCTAssertEqual(plan(.setMonitorLevel(0.3), .idle), [.setMonVolume(0.3)])
    }

    func testBinauralChipSharesTheBinDspPath() {
        XCTAssertEqual(plan(.setDSP(.bin, true), .idle), [.setDsp(.bin, true)])
    }

    func testOutputDeviceIndex() {
        XCTAssertEqual(plan(.setOutputDevice(2), .idle), [.setAudioOutputDevice(2)])
        XCTAssertEqual(plan(.setOutputDevice(-1), .idle), [])
    }

    // MARK: - Band plan, landmarks and spots

    func testLandmarkClickGuardsThenSetsModeThenFreq() {
        let e = state(rx1: 7_100_000)
        XCTAssertEqual(plan(.tuneLandmark(hz: 7_074_000, mode: "DIGU"), e),
                       [.requireJumpAllowed(fromHz: 7_100_000, toHz: 7_074_000),
                        .setMode("DIGU"), .setRx1Hz(7_074_000)])
    }

    /// A station clicked in the logger's band map, a park or a beacon is on its carrier, so the readout
    /// must land on the frequency clicked, from any mode, at any pitch.
    func testAListedStationLandsOnItsFrequencyInCW() {
        for (from, offset) in [("USB", 0), ("CWU", 700), ("CWL", -700)] {
            for (mode, dial) in [("CWU", UInt32(14_033_300)), ("CWL", 14_034_700), ("USB", 14_034_000),
                                 ("", UInt32(14_034_000 - offset))] {
                var e = state(rx1: 14_050_000)
                e.filter.mode = from
                e.radio.cwPitchHz = 700
                e.radio.markerOffsetHz = offset
                let calls = plan(.tuneLandmark(hz: 14_034_000, mode: mode), e)
                XCTAssertEqual(calls.first, .requireJumpAllowed(fromHz: 14_050_000, toHz: dial))
                XCTAssertEqual(calls.last, .setRx1Hz(dial), "\(from) to \(mode)")
                e.radio.rx1Hz = dial
                if let m = RadioMode(rawValue: mode) {
                    e.filter.mode = mode
                    e.radio.markerOffsetHz = e.radio.markerOffset(in: m)
                }
                let shown = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false, now: Date(), timeZone: .gmt)
                XCTAssertEqual(shown.main.frequencyHz, 14_034_000, "\(from) to \(mode)")
            }
        }
    }

    func testLandmarkWithUnknownModeOmitsSetMode() {
        XCTAssertEqual(plan(.tuneLandmark(hz: 7_074_000, mode: "ZZZ"), state()),
                       [.requireJumpAllowed(fromHz: 7_100_000, toHz: 7_074_000), .setRx1Hz(7_074_000)])
    }

    func testChannelClickSetsUSBAndQsy() {
        XCTAssertEqual(plan(.tuneChannel(qsyHz: 5_330_500), state(rx1: 7_100_000)),
                       [.requireJumpAllowed(fromHz: 7_100_000, toHz: 5_330_500),
                        .setMode("USB"), .setRx1Hz(5_330_500)])
    }

    func testSpotClickActivates() {
        XCTAssertEqual(plan(.activateSpot(call: "K1ABC"), state()), [.activateSpot("K1ABC")])
    }

    func testOverlayClicksDoNothingWhileVfoLocked() {
        XCTAssertEqual(plan(.tuneLandmark(hz: 7_074_000, mode: "DIGU"), state(), locked: true), [])
        XCTAssertEqual(plan(.tuneChannel(qsyHz: 5_330_500), state(), locked: true), [])
        XCTAssertEqual(plan(.activateSpot(call: "K1ABC"), state(), locked: true), [])
    }
}
