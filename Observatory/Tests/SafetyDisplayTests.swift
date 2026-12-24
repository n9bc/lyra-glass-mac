import XCTest
@testable import Observatory

/// The warning shown while an AI agent has the radio transmitting: when it shows, how long it is
/// held, what it says and what its button sends.
final class AgentTxWarningTests: XCTestCase {
    private let keyed = McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: true, txKind: "CW", txSecondsLeft: 12)
    private let idle = McpSnapshot(running: true, allowTransmit: true)
    private let stopped = McpSnapshot(running: true, allowTransmit: true, txBlocked: true, txBlockReason: "the operator pressed Stop")

    func testNothingShowsUntilAnAgentKeys() {
        var w = AgentTxWarning()
        for m in [McpSnapshot(), McpSnapshot(running: true), idle] {
            w.update(m, at: 0)
            XCTAssertEqual(w.phase, .hidden)
            XCTAssertNil(w.action)
        }
    }

    func testShowsAtTheFirstReadingOfAKeyDown() {
        var w = AgentTxWarning()
        w.update(idle, at: 10)
        w.update(keyed, at: 10)
        XCTAssertEqual(w.phase, .keyed)
        XCTAssertEqual(w.title, "AI agent on the air")
        XCTAssertEqual(w.detail, "CW, 12 s left")
        XCTAssertEqual(w.action, .stop)
    }

    /// Asked for but not on the air yet: the warning, and Stop, are there before the carrier.
    func testShowsWhileTheKeyDownIsOnlyAskedFor() {
        var w = AgentTxWarning()
        w.update(McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txKind: "TUNE", txSecondsLeft: 5), at: 0)
        XCTAssertEqual(w.phase, .keyed)
        XCTAssertEqual(w.title, "AI agent keying the radio")
        XCTAssertEqual(w.action, .stop)
    }

    /// Whatever else is missing or contradicts it, a reported key-down shows, with Stop.
    func testMissingReadingsNeverHideAKeyDown() {
        let odd = [
            McpSnapshot(txKeyed: true),
            McpSnapshot(running: false, allowTransmit: false, txKeyed: true, txOnAir: true),
            McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: true, txBlocked: true, txBlockReason: "x"),
        ]
        for m in odd {
            var w = AgentTxWarning()
            w.update(m, at: 0)
            XCTAssertEqual(w.phase, .keyed)
            XCTAssertEqual(w.action, .stop)
            XCTAssertFalse(w.title.isEmpty)
            XCTAssertEqual(w.detail, "Transmitting", "no kind or countdown is made up")
        }
    }

    /// The guard makes an agent wait 1 s between key-downs, so words sent one after another don't flicker.
    func testStaysThroughAGapBetweenKeyDowns() {
        XCTAssertGreaterThan(AgentTxWarning.hold, 1.5)
        var w = AgentTxWarning()
        w.update(keyed, at: 0)
        w.update(idle, at: 0.1)
        XCTAssertEqual(w.phase, .ended)
        XCTAssertEqual(w.title, "AI agent off the air", "never says on the air when it is not")
        XCTAssertEqual(w.action, .stop, "still there to keep it from keying again")
        w.update(idle, at: 1.3)
        XCTAssertEqual(w.phase, .ended)
        w.update(keyed, at: 1.4)
        XCTAssertEqual(w.phase, .keyed)
        w.update(idle, at: 9)
        w.update(idle, at: 9 + AgentTxWarning.hold - 0.01)
        XCTAssertEqual(w.phase, .ended, "held from the end of the last key-down")
        w.update(idle, at: 9 + AgentTxWarning.hold)
        XCTAssertEqual(w.phase, .hidden)
        w.update(idle, at: 12)
        XCTAssertEqual(w.phase, .hidden, "stays gone")
    }

    /// Down and up at the same moment, with no look in between: shown for the whole hold.
    func testTheShortestKeyDownShowsForTheWholeHold() {
        var w = AgentTxWarning()
        w.update(keyed, at: 5)
        w.update(idle, at: 5)
        XCTAssertEqual(w.phase, .ended)
        XCTAssertEqual(w.action, .stop)
        w.update(idle, at: 5 + AgentTxWarning.hold - 0.01)
        XCTAssertEqual(w.phase, .ended)
        w.update(idle, at: 5 + AgentTxWarning.hold)
        XCTAssertEqual(w.phase, .hidden)
    }

    /// The window is laid out again only when the warning differs, so looking again must not make it differ.
    func testLookingAgainChangesNothing() {
        for m in [keyed, idle, stopped] {
            var w = AgentTxWarning()
            w.update(keyed, at: 0)
            w.update(m, at: 1)
            w.update(m, at: 2.5)
            let before = w
            w.update(m, at: 2.9)
            XCTAssertEqual(w, before)
        }
    }

    /// The engine's stop unkeys whoever is transmitting, and the button says so.
    func testStopSaysItStopsWhoeverIsTransmitting() {
        var w = AgentTxWarning()
        for m in [keyed, idle] {
            w.update(m, at: 0)
            XCTAssertTrue(w.help.contains("off the air") && w.help.contains("whoever is transmitting"), w.help)
        }
    }

    func testStoppedShowsWhyAndRearms() {
        var w = AgentTxWarning()
        w.update(keyed, at: 0)
        w.update(stopped, at: 0.1)
        XCTAssertEqual(w.phase, .stopped)
        XCTAssertEqual(w.title, "AI agents can\u{2019}t transmit")
        XCTAssertEqual(w.detail, "The operator pressed Stop")
        XCTAssertEqual(w.action, .rearm)
        w.update(stopped, at: 600)
        XCTAssertEqual(w.phase, .stopped, "until re-armed or closed")
        w.update(idle, at: 601)
        XCTAssertEqual(w.phase, .hidden)
    }

    /// Re-arm takes Stop's place, so the second press of a hurried double-click must not undo the stop.
    func testRearmWaitsAMomentAfterAStop() {
        var w = AgentTxWarning()
        w.update(keyed, at: 0)
        XCTAssertTrue(w.canPress, "Stop is never held back")
        w.update(stopped, at: 5)
        XCTAssertFalse(w.canPress)
        w.update(stopped, at: 5 + AgentTxWarning.rearmWait)
        XCTAssertTrue(w.canPress)
    }

    func testOnlyTheStoppedNoticeCanBeClosed() {
        var w = AgentTxWarning()
        w.update(keyed, at: 0)
        w.close()
        XCTAssertEqual(w.phase, .keyed)
        w.update(idle, at: 0.1)
        w.close()
        XCTAssertEqual(w.phase, .ended)
        w.update(stopped, at: 0.2)
        w.close()
        XCTAssertEqual(w.phase, .hidden)
        w.update(stopped, at: 0.3)
        XCTAssertEqual(w.phase, .hidden, "closed for as long as this stop lasts")
        w.update(keyed, at: 9)
        XCTAssertEqual(w.phase, .keyed, "a new key-down always shows")
        w.update(stopped, at: 10)
        XCTAssertEqual(w.phase, .stopped, "and so does the stop after it")
    }

    /// Turning agent transmit off in Settings clears the matter: there is nothing to re-arm.
    func testNoNoticeWhenAgentsMayNotTransmitAnyway() {
        var w = AgentTxWarning()
        w.update(McpSnapshot(running: true, allowTransmit: false, txBlocked: true, txBlockReason: "x"), at: 0)
        XCTAssertEqual(w.phase, .hidden)
    }

    /// Without a reason from the engine it still says what holds.
    func testStoppedWithoutAReason() {
        var w = AgentTxWarning()
        w.update(McpSnapshot(running: true, allowTransmit: true, txBlocked: true), at: 0)
        XCTAssertEqual(w.detail, "Stopped by the operator")
    }
}

/// The warning over the live backend, from the engine's reading to the engine's stop.
@MainActor
final class AgentTxWarningLiveTests: XCTestCase {
    private var facade: FakeEngineFacade!
    private var clock = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws { facade = FakeEngineFacade() }

    private func make() -> LiveRadioBackend { LiveRadioBackend(facade: facade, now: { self.clock }, startTimer: false) }

    private func phase(_ b: LiveRadioBackend) -> AgentTxWarning.Phase {
        var w = AgentTxWarning()
        w.update(b.snapshot.mcp, at: 0)
        return w.phase
    }

    /// No radio, no meters, nothing streaming: a key-down the engine reports still shows at once.
    func testAKeyDownShowsWithoutAConnectionOrReadings() {
        let backend = make()
        XCTAssertNotEqual(backend.snapshot.connection.phase, .streaming)
        XCTAssertEqual(phase(backend), .hidden)
        facade.state.controls.mcpTxKeyed = true
        facade.state.controls.mcpTxSecondsLeft = .nan
        facade.fire(.radio)
        XCTAssertEqual(phase(backend), .keyed)
    }

    /// A missed change signal is made good by the next meter reading, which reads everything.
    func testAMeterTickAloneAlsoShowsIt() {
        let backend = make()
        facade.state.controls.mcpTxKeyed = true
        clock.addTimeInterval(1)
        facade.fire(.meters)
        XCTAssertEqual(phase(backend), .keyed)
    }

    /// A key-down and key-up between two looks, at the same instant: each change is handed on as it happens,
    /// without a tick, so the warning still shows, and for the whole hold.
    func testAKeyDownBetweenTwoLooksStillShows() {
        let backend = make()
        var w = AgentTxWarning()
        var time: TimeInterval = 10
        var seen: [Bool] = []
        backend.onMcpChanged = { seen.append($0.txKeyed); w.update($0, at: time) }
        w.update(backend.snapshot.mcp, at: time)
        facade.state.controls.mcpTxKeyed = true
        facade.fire(.radio)
        facade.state.controls.mcpTxKeyed = false
        facade.fire(.radio)
        XCTAssertEqual(seen, [true, false])
        XCTAssertFalse(backend.snapshot.mcp.txKeyed, "the next look finds nothing keyed")
        time += AgentTxWarning.hold - 0.1
        w.update(backend.snapshot.mcp, at: time)
        XCTAssertEqual(w.phase, .ended)
        time += 0.2
        w.update(backend.snapshot.mcp, at: time)
        XCTAssertEqual(w.phase, .hidden)
    }

    /// Only the agent's own readings call it, not each meter reading.
    func testOtherChangesAreNotHandedOn() {
        let backend = make()
        var calls = 0
        backend.onMcpChanged = { _ in calls += 1 }
        facade.state.radio.rx1Hz = 7_030_000
        facade.fire(.radio)
        clock.addTimeInterval(1)
        facade.fire(.meters)
        XCTAssertEqual(calls, 0)
    }

    /// Stop with the dial locked, the TX switch off, nothing streaming and a band replay on: one
    /// engine call, which only unkeys, every time it is pressed.
    func testStopReachesTheEngineWhateverElseIsOff() {
        facade.state.controls.txLive = false
        facade.state.radio.live = LiveReceiver(carrierHz: 7_030_000, mode: "CWU")
        facade.state.controls.mcpTxKeyed = true
        facade.blockJumps = true
        let backend = make()
        backend.send(.setVFOLock(true))
        XCTAssertTrue(backend.snapshot.session.vfoLocked)
        var w = AgentTxWarning()
        w.update(backend.snapshot.mcp, at: 0)
        for _ in 0..<2 { if let c = w.action?.command { backend.send(c) } }
        XCTAssertEqual(facade.applied, [.mcpStopTransmit, .mcpStopTransmit])
    }
}

/// The overload light in Lyra Glass's title bar: the console's ladder, but nothing while all is well.
final class OverloadLightTests: XCTestCase {
    private func light(_ tier: OverloadTier?, auto: Bool = false, p2: Bool = false) -> OverloadLight? {
        var fe = RadioSnapshot.sample.frontEnd
        fe.overloadTier = tier
        fe.autoLna = auto
        return OverloadLight(fe, p2: p2)
    }

    func testNothingWithoutAnOverload() {
        for auto in [false, true] {
            XCTAssertNil(light(.quiet, auto: auto))
            XCTAssertNil(light(nil, auto: auto), "not reported is not an overload")
        }
    }

    func testSameWordsAsTheConsole() {
        for tier in [OverloadTier.recent, .sustained] {
            let console = ReceiverColumnContent.overloadText(tier, autoOn: false, p2: false)
            let l = light(tier)
            XCTAssertEqual(l?.text, console.lamp)
            XCTAssertEqual(l?.label, console.detail)
            XCTAssertEqual(l?.tone, console.tone)
            XCTAssertEqual(l?.help, console.help)
        }
        XCTAssertEqual(light(.recent)?.text, "ADC clipped")
        XCTAssertEqual(light(.sustained)?.text, "ADC overload")
    }

    /// Auto is on by default, so an overload it can't take out has to show as one. A moment's clipping is Auto at work.
    /// (Mac Edition's own lamp keeps its A-ATT cue: OverloadLampTests.)
    func testAutoNeverHidesASustainedOverload() {
        XCTAssertNil(light(.recent, auto: true))
        for p2 in [false, true] {
            let l = light(.sustained, auto: true, p2: p2)
            XCTAssertEqual(l?.text, "ADC overload")
            XCTAssertEqual(l?.label, "Overload")
            XCTAssertEqual(l?.tone, .sustained)
            XCTAssertEqual(l?.help, "ADC overload: Auto is turning the gain down. If this stays on, reduce the signal from the antenna.")
        }
    }

    private func fe(_ tier: OverloadTier?, auto: Bool = true) -> FrontEndSnapshot {
        var fe = RadioSnapshot.sample.frontEnd
        (fe.overloadTier, fe.autoLna) = (tier, auto)
        return fe
    }

    /// Clipping that comes and goes with each 100 ms reading is one steady light.
    func testRedDoesNotFlash() {
        var h = OverloadHold()
        for i in 0..<40 {
            h.update(fe(i % 2 == 0 ? .sustained : i % 4 == 1 ? .recent : .quiet), p2: false, at: Double(i) * 0.1)
            XCTAssertEqual(h.light?.tone, .sustained, "\(i)")
        }
        // The last clipping was at 3.8 and its end at 3.9.
        XCTAssertEqual(h.until ?? 0, 3.9 + OverloadHold.time, accuracy: 0.001)
        h.update(fe(.quiet), p2: false, at: 5.3)
        XCTAssertNotNil(h.light)
        h.update(fe(.quiet), p2: false, at: 5.5)
        XCTAssertNil(h.light)
        XCTAssertNil(h.until)
    }

    /// With Auto off the light then drops to amber, and lasts as long as the reading does.
    func testHoldGivesWayToTheReading() {
        var h = OverloadHold()
        h.update(fe(.sustained, auto: false), p2: false, at: 0)
        XCTAssertNil(h.until, "nothing to wait for while it clips")
        h.update(fe(.recent, auto: false), p2: false, at: 10)
        XCTAssertEqual(h.light?.tone, .sustained)
        h.update(fe(.recent, auto: false), p2: false, at: 10 + OverloadHold.time)
        XCTAssertEqual(h.light?.tone, .recent)
        h.update(fe(.quiet, auto: false), p2: false, at: 12)
        XCTAssertNil(h.light, "amber is not held: the engine already does")
    }

    func testNothingIsHeldOnceTheRadioIsGone() {
        var h = OverloadHold()
        h.update(fe(.sustained), p2: false, at: 0)
        h.update(fe(nil), p2: false, at: 0.1)
        XCTAssertNil(h.light)
        XCTAssertNil(h.until)
    }

    func testTheTooltipAlwaysSaysWhatToDo() {
        for p2 in [false, true] {
            XCTAssertTrue(light(.sustained, p2: p2)!.help.contains("enable Auto"), "\(p2)")
            XCTAssertTrue(light(.sustained, auto: true, p2: p2)!.help.contains("antenna"), "\(p2)")
        }
    }
}
