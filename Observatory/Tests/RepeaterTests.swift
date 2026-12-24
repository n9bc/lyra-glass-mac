import XCTest
@testable import Observatory

/// Working a repeater in FM: what the engine is asked for, where the radio then transmits, and that the input follows
/// the dial.
@MainActor
final class RepeaterTests: XCTestCase {
    private func state(_ rx1: UInt32 = 29_620_000, vfoB: UInt32 = 0, on: Bool = false, mode: String = "FM") -> EngineState {
        var e = EngineState.idle
        e.bands = [EngineBand(name: "10m", lowHz: 28_000_000, highHz: 29_700_000, defaultHz: 28_400_000),
                   EngineBand(name: "cb_11m", lowHz: 26_965_000, highHz: 27_405_000, defaultHz: 27_185_000)]
        e.radio.rx1Hz = rx1
        e.radio.vfoBHz = vfoB
        e.radio.splitEnabled = on
        e.radio.rptActive = on
        e.filter.mode = mode
        return e
    }
    private func plan(_ c: RadioCommand, _ e: EngineState, locked: Bool = false) -> [EngineCall] {
        LiveCommandPlanner.calls(for: c, state: e, vfoLocked: locked)
    }

    func testTheInputIsSetBeforeTheSplit() {
        XCTAssertEqual(plan(.setRepeater(shiftHz: -100_000), state()), [.setVfoBHz(29_520_000), .setSplitEnabled(true), .setRptActive(true)])
        XCTAssertEqual(plan(.setRepeater(shiftHz: 50_000), state()), [.setVfoBHz(29_670_000), .setSplitEnabled(true), .setRptActive(true)])
    }

    func testOffTransmitsOnTheDialAgain() {
        XCTAssertEqual(plan(.setRepeater(shiftHz: 0), state(vfoB: 29_520_000, on: true)), [.setSplitEnabled(false), .setVfoBHz(29_620_000)],
                       "and VFO B does not stay on the old input")
        var own = state(vfoB: 29_520_000, on: true); own.radio.rptActive = false
        XCTAssertEqual(plan(.setRepeater(shiftHz: 0), own), [.setSplitEnabled(false)], "a split of the operator's own keeps its VFO B")
        var keyed = state(vfoB: 29_520_000, on: true); keyed.transmit.moxActive = true
        XCTAssertEqual(plan(.setRepeater(shiftHz: 0), keyed), [])
    }

    func testRefusedWhereItCouldPutASignalSomewhereElse() {
        XCTAssertEqual(plan(.setRepeater(shiftHz: 100_000), state()), [], "the input would be above 10 m")
        XCTAssertEqual(plan(.setRepeater(shiftHz: -100_000), state(mode: "USB")), [])
        XCTAssertEqual(plan(.setRepeater(shiftHz: -100_000), state(27_185_000)), [], "11 m is only for listening")
        XCTAssertEqual(plan(.setRepeater(shiftHz: -1_000_000), state(28_200_000)), [], "the input would be on 11 m")
        XCTAssertEqual(plan(.setRepeater(shiftHz: -100_000), state(), locked: true), [])
        var keyed = state(); keyed.transmit.moxActive = true
        XCTAssertEqual(plan(.setRepeater(shiftHz: -100_000), keyed), [])
        var replay = state(); replay.radio.live = LiveReceiver(carrierHz: 0, mode: "FM", mainMode: "FM", mainFilterHz: 0)
        XCTAssertEqual(plan(.setRepeater(shiftHz: -100_000), replay), [.setVfoBHz(29_620_000)], "the engine says why; nothing else goes ahead")
    }

    func testAnOrdinarySplitIsNoLongerARepeaters() {
        XCTAssertEqual(plan(.startSplit(txHz: 29_600_000), state(vfoB: 29_520_000, on: true)),
                       [.setRptActive(false), .setVfoBHz(29_600_000), .setSplitEnabled(true)])
    }

    func testSaysWhereItTransmits() {
        var e = state(vfoB: 29_520_000, on: true)
        XCTAssertEqual(Repeater.snapshot(e), RepeaterSnapshot(band: "10", on: true, shiftHz: -100_000, txHz: 29_520_000, dialHz: 29_620_000, edges: 28_000_000...29_700_000))
        e.radio.xitEnabled = true
        e.radio.xitHz = 1_500
        XCTAssertEqual(Repeater.snapshot(e).txHz, 29_521_500, "XIT moves it too")
        // A split of the operator's own is not a repeater, but it is still where the radio transmits.
        e.radio.rptActive = false
        XCTAssertFalse(Repeater.snapshot(e).on)
        XCTAssertEqual(Repeater.snapshot(e).txHz, 29_521_500)
        e.radio.splitEnabled = false
        XCTAssertEqual(Repeater.snapshot(e).txHz, 29_621_500)
        XCTAssertFalse(Repeater.snapshot(state(mode: "USB")).offered)
        XCTAssertFalse(Repeater.snapshot(state(27_185_000)).offered)
    }

    func testATransverterHasItsOwnOffset() {
        var e = state(146_940_000)
        XCTAssertFalse(Repeater.snapshot(e).offered)
        e.transverters = [Transverter(slot: 3, name: "2 m", lowHz: 144_000_000, highHz: 148_000_000)]
        XCTAssertEqual(Repeater.usualHz(at: 146_940_000), 600_000)
        XCTAssertEqual(plan(.setRepeater(shiftHz: -600_000), e).first, .setVfoBHz(146_340_000))
    }

    // MARK: Following the dial

    func testTheInputFollowsTheDial() {
        var t = RepeaterTracker(), e = state(vfoB: 29_520_000, on: true)
        XCTAssertEqual(t.observe(e), [])
        e.radio.rx1Hz = 29_640_000
        XCTAssertEqual(t.observe(e), [.setVfoBHz(29_540_000)])
        e.radio.vfoBHz = 29_540_000
        XCTAssertEqual(t.observe(e), [], "the engine's answer to that is not a new offset")
        // The operator moves the input itself.
        e.radio.vfoBHz = 29_550_000
        XCTAssertEqual(t.observe(e), [])
        e.radio.rx1Hz = 29_650_000
        XCTAssertEqual(t.observe(e), [.setVfoBHz(29_560_000)])
    }

    func testAnOrdinarySplitIsLeftAlone() {
        var t = RepeaterTracker(), e = state(vfoB: 29_520_000, on: true)
        e.radio.rptActive = false
        XCTAssertEqual(t.observe(e), [])
        e.radio.rx1Hz = 29_640_000
        XCTAssertEqual(t.observe(e), [])
        e.filter.mode = "USB"
        XCTAssertEqual(t.observe(e), [])
    }

    func testNothingMovesDuringATransmission() {
        var t = RepeaterTracker(), e = state(vfoB: 29_520_000, on: true)
        _ = t.observe(e)
        e.transmit.txDisplayActive = true
        e.radio.rx1Hz = 29_640_000
        XCTAssertEqual(t.observe(e), [])
        e.filter.mode = "USB"
        XCTAssertEqual(t.observe(e), [])
        e.filter.mode = "FM"
        e.transmit.txDisplayActive = false
        XCTAssertEqual(t.observe(e), [.setVfoBHz(29_540_000)], "it catches up afterwards, with the same offset")
    }

    func testLeavingFMEndsIt() {
        var t = RepeaterTracker(), e = state(vfoB: 29_520_000, on: true)
        _ = t.observe(e)
        e.filter.mode = "USB"
        XCTAssertEqual(t.observe(e), [.setSplitEnabled(false), .setVfoBHz(29_620_000)])
    }

    func testAReplayHasADialOfItsOwn() {
        var t = RepeaterTracker(), e = state(vfoB: 29_520_000, on: true)
        _ = t.observe(e)
        e.radio.live = LiveReceiver(carrierHz: 0, mode: "FM", mainMode: "FM", mainFilterHz: 0)
        e.radio.rx1Hz = 7_100_000
        e.filter.mode = "LSB"
        XCTAssertEqual(t.observe(e), [])
    }

    /// Through the backend, with an engine that reports each change before the call returns.
    func testTheBackendFollowsOnlyWhereAsked() {
        for follows in [true, false] {
            let facade = FakeEngineFacade()
            facade.state = state(vfoB: 29_520_000, on: true)
            facade.onPerform = { f, calls in
                for case .setVfoBHz(let hz) in calls { f.state.radio.vfoBHz = hz; f.fire(.radio) }
            }
            let backend = LiveRadioBackend(facade: facade, startTimer: false)
            backend.tracksRepeater = follows
            facade.fire(.radio)
            facade.state.radio.rx1Hz = 29_640_000
            facade.fire(.radio)
            XCTAssertEqual(facade.applied, follows ? [.setVfoBHz(29_540_000)] : [])
            XCTAssertEqual(backend.snapshot.repeater.txHz, follows ? 29_540_000 : 29_520_000)
            XCTAssertEqual(backend.snapshot.repeater.shiftHz, follows ? -100_000 : -120_000)
        }
    }

    // MARK: Never outside the band

    /// A 2 m transverter, listening on `dial` with the input 600 kHz below it.
    private func two(_ dial: UInt32 = 145_000_000, xit: Int? = nil) -> EngineState {
        var e = state(dial, vfoB: dial - 600_000, on: true)
        e.transverters = [Transverter(slot: 3, name: "2 m", lowHz: 144_000_000, highHz: 148_000_000)]
        if let xit { (e.radio.xitEnabled, e.radio.xitHz) = (true, xit) }
        return e
    }

    /// Does what HL2Stream does with each call, in its order, and notes where it would transmit after every step.
    @MainActor private final class Engine {
        let facade = FakeEngineFacade()
        let backend: LiveRadioBackend
        var tx: [Int64] = []

        @MainActor init(_ e: EngineState) {
            facade.state = e
            backend = LiveRadioBackend(facade: facade, startTimer: false)
            backend.tracksRepeater = true
            facade.onPerform = { [unowned self] _, calls in calls.forEach(run) }
            facade.fire(.radio)
        }
        @MainActor var radio: EngineState.Radio { facade.state.radio }
        @MainActor private func push() {
            let r = facade.state.radio
            tx.append(Int64(r.splitEnabled ? r.vfoBHz : r.rx1Hz) + (r.xitEnabled ? Int64(r.xitHz) : 0))
        }
        @MainActor func run(_ call: EngineCall) {
            let f = facade
            switch call {
            case .setRx1Hz(let hz): f.state.radio.rx1Hz = hz; push(); f.fire(.radio)
            case .setVfoBHz(let hz):
                guard hz != f.state.radio.vfoBHz else { return }
                f.state.radio.vfoBHz = hz; push(); f.fire(.radio)
            case .setSplitEnabled(let on):
                guard on != f.state.radio.splitEnabled else { return }
                f.state.radio.splitEnabled = on
                if !on, f.state.radio.rptActive { f.state.radio.rptActive = false; f.fire(.radio) }
                push(); f.fire(.radio)
            case .setRptActive(let on):
                guard on != f.state.radio.rptActive else { return }
                f.state.radio.rptActive = on; f.fire(.radio)
            case .setXitEnabled(let on): f.state.radio.xitEnabled = on; push(); f.fire(.radio)
            case .nudgeXitOffsetHz(let hz): f.state.radio.xitHz += hz; push(); f.fire(.radio)
            case .setXitOffsetHz(let hz): f.state.radio.xitHz = hz; push(); f.fire(.radio)
            case .tuneTransverter(_, rx2: true), .recallBand(_, _, rx2: true):
                f.state.radio.rx2Hz = 432_100_000
                if f.state.radio.splitEnabled { f.state.radio.vfoBHz = 432_100_000; push() }
                f.fire(.radio)
            default: break
            }
        }
        @MainActor func key(_ on: Bool) { facade.state.transmit.moxActive = on; facade.state.transmit.txDisplayActive = on; facade.fire(.radio) }
    }
    private let twoMeters: ClosedRange<Int64> = 144_000_000...148_000_000

    private func check(_ e: Engine, line: UInt = #line) {
        for hz in e.tx { XCTAssertTrue(twoMeters.contains(hz), "\(hz)", line: line) }
    }
    private func ended(_ e: Engine, line: UInt = #line) {
        XCTAssertFalse(e.radio.splitEnabled, line: line)
        XCTAssertFalse(e.radio.rptActive, line: line)
        XCTAssertEqual(e.radio.vfoBHz, e.radio.rx1Hz, line: line)
        check(e, line: line)
    }

    func testTheShiftEndsWhereItsInputWouldLeaveTheBand() {
        let e = Engine(two())
        e.backend.send(.tune(.main, deltaHz: -200_000))
        XCTAssertEqual(e.radio.vfoBHz, 144_200_000, "still inside, so it follows")
        XCTAssertNil(e.backend.snapshot.repeater.note)
        e.backend.send(.tune(.main, deltaHz: -300_000))
        ended(e)
        XCTAssertEqual(e.radio.rx1Hz, 144_500_000)
        XCTAssertEqual(e.tx.last, 144_500_000)
        XCTAssertEqual(e.backend.snapshot.repeater.note, "Shift ended: input outside the band")
        XCTAssertFalse(e.backend.snapshot.repeater.txOutside)
        // It says so until the operator does something about it.
        e.facade.fire(.stats)
        XCTAssertNotNil(e.backend.snapshot.repeater.note)
        e.backend.send(.setRepeater(shiftHz: 600_000))
        XCTAssertTrue(e.radio.rptActive)
        XCTAssertNil(e.backend.snapshot.repeater.note)
        check(e)
    }

    func testTheNoteGoesWithTheBandOrTheMode() {
        for change in [{ $0.radio.rx1Hz = 29_600_000 }, { $0.filter.mode = "USB" }] as [(inout EngineState) -> Void] {
            let e = Engine(two(144_600_000))
            e.backend.send(.tune(.main, deltaHz: -1_000))
            XCTAssertNotNil(e.backend.snapshot.repeater.note)
            change(&e.facade.state)
            e.facade.fire(.radio)
            XCTAssertNil(e.backend.snapshot.repeater.note)
        }
        let e = Engine(two(144_600_000))
        e.backend.send(.tune(.main, deltaHz: -1_000))
        e.backend.send(.setRepeater(shiftHz: 0))
        XCTAssertNil(e.backend.snapshot.repeater.note, "Simplex is an answer to it")
    }

    func testNothingHappensUntilTheKeyIsUp() {
        let e = Engine(two())
        e.key(true)
        e.tx = []
        e.backend.send(.tune(.main, deltaHz: -500_000))
        XCTAssertTrue(e.radio.splitEnabled)
        XCTAssertEqual(e.radio.vfoBHz, 144_400_000)
        XCTAssertEqual(Set(e.tx), [144_400_000], "the transmission stays where it was")
        e.key(false)
        ended(e)
        XCTAssertNotNil(e.backend.snapshot.repeater.note)
    }

    func testXITCountsToo() {
        XCTAssertEqual(plan(.setRepeater(shiftHz: -600_000), { var e = two(144_605_000, xit: -6_000); e.radio.splitEnabled = false; e.radio.rptActive = false; return e }()), [])
        XCTAssertEqual(plan(.setRepeater(shiftHz: -600_000), { var e = two(144_595_000, xit: 6_000); e.radio.splitEnabled = false; e.radio.rptActive = false; return e }()), [],
                       "switching XIT off would leave the input outside")
        XCTAssertFalse(Repeater.snapshot(two(144_605_000, xit: -6_000)).allows(shiftHz: -600_000), "so the button says so")

        // Following the dial.
        let dial = Engine(two(144_610_000, xit: -6_000))
        dial.backend.send(.tune(.main, deltaHz: -5_000))
        ended(dial)
        XCTAssertTrue(dial.radio.xitEnabled, "XIT is fine where the radio transmits now")

        // XIT itself moving it out: the shift ends first.
        for commands in [[RadioCommand.nudgeXIT(-6_000)], [.setXIT(false), .nudgeXIT(-6_000), .setXIT(true)]] {
            let e = Engine(two(144_605_000, xit: 0))
            commands.forEach(e.backend.send)
            ended(e)
            XCTAssertEqual(e.radio.xitHz, -6_000)
            XCTAssertNotNil(e.backend.snapshot.repeater.note)
        }
        // And never under power.
        let keyed = Engine(two(144_605_000, xit: 0))
        keyed.key(true)
        keyed.backend.send(.nudgeXIT(-6_000))
        XCTAssertEqual(keyed.radio.xitHz, 0)
        XCTAssertTrue(keyed.radio.rptActive)
        check(keyed)
    }

    /// Below the band's end by less than XIT: ending the shift alone would transmit outside it.
    func testXITGoesOffWhereTheDialCantHaveIt() {
        var s = state(144_001_000, vfoB: 144_601_000, on: true)
        s.transverters = two().transverters
        (s.radio.xitEnabled, s.radio.xitHz) = (true, -2_000)
        for end in [{ $0.backend.send(.setRepeater(shiftHz: 0)) }, { $0.facade.state.filter.mode = "USB"; $0.facade.fire(.dsp) }] as [@MainActor (Engine) -> Void] {
            let e = Engine(s)
            end(e)
            ended(e)
            XCTAssertFalse(e.radio.xitEnabled)
        }
        s.radio.vfoBHz = 147_999_000
        s.radio.xitHz = 2_000
        s.radio.rx1Hz = 147_999_500
        let e = Engine(s)
        ended(e)
        XCTAssertEqual(e.backend.snapshot.repeater.note, Self.xitOff)
    }
    private static let xitOff = "Shift and XIT off: XIT would leave the band"

    /// Whatever ended the shift, XIT is never switched off without a word.
    func testSaysSoWheneverXITGoesOff() {
        var s = state(144_001_000, vfoB: 144_601_000, on: true)
        s.transverters = two().transverters + [Transverter(slot: 4, name: "70 cm", lowHz: 420_000_000, highHz: 450_000_000)]
        (s.radio.xitEnabled, s.radio.xitHz) = (true, -2_000)
        (s.radio.subEnabled, s.radio.focusedRx) = (true, 2)
        for end in [{ $0.backend.send(.setRepeater(shiftHz: 0)) }, { $0.facade.state.filter.mode = "USB"; $0.facade.fire(.dsp) },
                    { $0.backend.send(.tuneTransverter(4)) }] as [@MainActor (Engine) -> Void] {
            let e = Engine(s)
            end(e)
            XCTAssertFalse(e.radio.xitEnabled)
            XCTAssertEqual(e.backend.snapshot.repeater.note, Self.xitOff)
            e.facade.fire(.stats)
            XCTAssertEqual(e.backend.snapshot.repeater.note, Self.xitOff, "until the operator does something about it")
            e.backend.send(.setXIT(true))
            XCTAssertNil(e.backend.snapshot.repeater.note, "XIT is on again")
        }
        // In another mode it goes with the band too, or with FM.
        for change in [{ $0.radio.rx1Hz = 29_600_000 }, { $0.filter.mode = "FM" }] as [(inout EngineState) -> Void] {
            let e = Engine(s)
            e.facade.state.filter.mode = "USB"
            e.facade.fire(.dsp)
            XCTAssertNotNil(e.backend.snapshot.repeater.note)
            change(&e.facade.state)
            e.facade.fire(.radio)
            XCTAssertNil(e.backend.snapshot.repeater.note)
        }
        // Switching XIT off by hand, or a shift that ends with XIT left on, needs no such words.
        let own = Engine(two(xit: 1_000))
        own.backend.send(.setXIT(false))
        XCTAssertNil(own.backend.snapshot.repeater.note)
        let plain = Engine(two(xit: 1_000))
        plain.backend.send(.setRepeater(shiftHz: 0))
        XCTAssertTrue(plain.radio.xitEnabled)
        XCTAssertNil(plain.backend.snapshot.repeater.note)
        // The engine refuses all of it while the band replays.
        var replay = s
        replay.radio.live = LiveReceiver(carrierHz: 0, mode: "FM", mainMode: "FM", mainFilterHz: 0)
        XCTAssertNil(Repeater.guarded(Repeater.end(replay), replay).note)
    }

    /// RX2 shares VFO B while the split is on, so its band would move a transmission under way.
    func testRX2DoesNotChangeBandsUnderPower() {
        var s = two()
        (s.radio.subEnabled, s.radio.focusedRx) = (true, 2)
        s.transmit.moxActive = true
        for call in [EngineCall.tuneTransverter(4, rx2: true), .recallBand(name: "10m", defaultHz: 28_400_000, rx2: true)] {
            let guarded = Repeater.guarded([call], s)
            XCTAssertEqual(guarded.calls, [])
            XCTAssertNil(guarded.note)
        }
    }

    /// The lock holds the frequency heard. Ending a shift leaves that alone, and is never held up by the lock.
    func testTheLockHoldsAShiftButNotItsEnd() {
        let e = Engine(two())
        e.backend.send(.setVFOLock(true))
        e.backend.send(.setRepeater(shiftHz: 600_000))
        e.backend.send(.tune(.sub, deltaHz: 10_000))
        XCTAssertEqual(e.radio.vfoBHz, 144_400_000)
        e.backend.send(.setRepeater(shiftHz: 0))
        ended(e)
        XCTAssertEqual(e.radio.rx1Hz, 145_000_000)
    }

    /// A band or transverter button while RX2 is in focus writes VFO B, which is the input.
    func testRX2ChangingBandsDoesNotTakeTheInputWithIt() {
        var s = two()
        (s.radio.subEnabled, s.radio.focusedRx) = (true, 2)
        s.transverters.append(Transverter(slot: 4, name: "70 cm", lowHz: 420_000_000, highHz: 450_000_000))
        for command in [RadioCommand.tuneTransverter(4), .selectBand("10")] {
            let e = Engine(s)
            e.backend.send(command)
            ended(e)
            XCTAssertEqual(e.radio.rx2Hz, 432_100_000, "RX2 still goes")
            XCTAssertEqual(e.backend.snapshot.repeater.note, "Shift ended: RX2 changed bands")
        }
    }

    func testVFOBCantBeTunedOutOfTheBand() {
        let e = Engine(two())
        e.backend.send(.tune(.sub, deltaHz: 10_000))
        XCTAssertEqual(e.radio.vfoBHz, 144_410_000)
        e.backend.send(.tune(.main, deltaHz: 10_000))
        XCTAssertEqual(e.radio.vfoBHz, 144_420_000, "a new shift is kept")
        e.backend.send(.tune(.sub, deltaHz: -500_000))
        ended(e)
    }

    /// A shift that something else set, such as a memory or another program, is held to the same edges.
    func testAShiftFromElsewhereIsCheckedToo() {
        let e = Engine(two())
        e.facade.state.radio.vfoBHz = 143_900_000
        e.facade.fire(.radio)
        ended(e)
        let keyed = Engine(two())
        keyed.key(true)
        keyed.facade.state.radio.vfoBHz = 143_900_000
        keyed.facade.fire(.radio)
        XCTAssertTrue(keyed.radio.splitEnabled)
        keyed.key(false)
        ended(keyed)
    }

    /// The engine drops the shift itself when the dial changes bands, in this order (HL2Stream::setRx1FreqHz).
    func testABandChangeIsTheEngines() {
        let e = Engine(two())
        e.facade.state.radio.rx1Hz = 29_600_000
        e.run(.setSplitEnabled(false))
        XCTAssertEqual(e.radio.vfoBHz, 29_600_000)
        XCTAssertEqual(Set(e.tx), [29_600_000])
        XCTAssertNil(e.backend.snapshot.repeater.note)
    }

    func testTheSplitButtonEndsItWithVFOBOnTheDial() {
        let e = Engine(two())
        e.backend.send(.setSplit(false))
        ended(e)
        // One of the operator's own, started from the repeater's, is left where they put it.
        let own = Engine(two())
        own.backend.send(.startSplit(txHz: 145_005_000))
        own.backend.send(.setSplit(false))
        XCTAssertEqual(own.radio.vfoBHz, 145_005_000)
    }

    /// Recalling a saved layout sets the mode, and never the frequency or a split.
    func testAnotherModeFromALayoutEndsIt() {
        let e = Engine(two())
        e.facade.state.filter.mode = "USB"
        e.facade.fire(.dsp)
        ended(e)
        XCTAssertFalse(e.backend.snapshot.repeater.on)
    }

    func testLyraMacEditionIsLeftAlone() {
        let e = Engine(two())
        e.backend.tracksRepeater = false
        e.tx = []
        e.backend.send(.tune(.main, deltaHz: -500_000))
        XCTAssertTrue(e.radio.rptActive)
        XCTAssertEqual(e.radio.vfoBHz, 144_400_000)
        e.backend.send(.nudgeXIT(-6_000))
        XCTAssertEqual(e.radio.xitHz, -6_000)
    }

    func testSaysWhenItWouldTransmitInNoBand() {
        XCTAssertFalse(Repeater.snapshot(two()).txOutside)
        XCTAssertTrue(Repeater.snapshot(two(144_605_000, xit: -6_000)).txOutside)
        // A split of the operator's own, in any mode: another band is fine, none is not.
        var e = state(14_200_000, vfoB: 29_520_000, on: true, mode: "USB")
        e.radio.rptActive = false
        XCTAssertFalse(Repeater.snapshot(e).txOutside)
        e.radio.vfoBHz = 29_800_000
        XCTAssertTrue(Repeater.snapshot(e).txOutside)
        e.radio.vfoBHz = 27_185_000
        XCTAssertTrue(Repeater.snapshot(e).txOutside, "11 m is only for listening")
        XCTAssertTrue(Repeater.snapshot(e).warnsOutside(split: true))
        // Simplex off the bands is listening, which needs no warning.
        e.radio.splitEnabled = false
        e.radio.rx1Hz = 10_000_000
        XCTAssertFalse(Repeater.snapshot(e).warnsOutside(split: false))
    }

    /// Near an edge XIT alone can do it, in any mode and with no split.
    func testWarnsWhenXITAloneLeavesTheBand() {
        func warns(_ dial: UInt32, xit: Int, on: Bool = true, mode: String = "USB", marker: Int = 0) -> Bool {
            var e = state(dial, mode: mode)
            e.transverters = two().transverters
            (e.radio.xitEnabled, e.radio.xitHz, e.radio.markerOffsetHz) = (on, xit, marker)
            return Repeater.snapshot(e).warnsOutside(split: false)
        }
        for mode in ["USB", "CWU", "FM"] {
            XCTAssertTrue(warns(29_699_000, xit: 2_000, mode: mode))
            XCTAssertTrue(warns(144_001_000, xit: -2_000, mode: mode), "a transverter's edge too")
            XCTAssertFalse(warns(29_699_000, xit: 1_000, mode: mode), "the edge itself is in the band")
            XCTAssertFalse(warns(29_699_000, xit: 2_000, on: false, mode: mode))
        }
        XCTAssertTrue(warns(28_000_100, xit: -800, mode: "CWU", marker: 600), "from the frequency shown, which in CW is not the dial")
        // Outside already on the frequency shown: that is there to be seen.
        XCTAssertFalse(warns(29_701_000, xit: 2_000))
        XCTAssertFalse(warns(28_000_100, xit: -100, mode: "CWL", marker: -600))
        // With a split the frequency shown is not where it transmits, so it is said wherever the operator listens.
        var split = state(10_000_000, vfoB: 29_800_000, on: true, mode: "USB")
        split.radio.rptActive = false
        XCTAssertTrue(Repeater.snapshot(split).warnsOutside(split: true))
    }
}
