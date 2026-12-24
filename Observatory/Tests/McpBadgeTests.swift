import XCTest
@testable import Observatory

/// Every state of the top bar's MCP badge, which state wins when several hold, and what its
/// buttons send.
final class McpBadgeModelTests: XCTestCase {
    private func badge(_ m: McpSnapshot, txLive: Bool = false) -> McpBadgeModel {
        McpBadgeModel(m, txLive: txLive)
    }

    func testHiddenWhileTheServerIsOff() {
        for txLive in [false, true] {
            let b = badge(McpSnapshot(), txLive: txLive)
            XCTAssertEqual(b.phase, .hidden)
            XCTAssertFalse(b.isShown)
            XCTAssertNil(b.action)
        }
        // Allowed and stopped, with console TX on, is still no badge while nothing listens.
        let off = McpSnapshot(running: false, allowTransmit: true, txBlocked: true, txBlockReason: "x")
        XCTAssertEqual(badge(off, txLive: true).phase, .hidden)
    }

    func testQuietWhileRunningWithoutTransmit() {
        for txLive in [false, true] {
            let b = badge(McpSnapshot(running: true), txLive: txLive)
            XCTAssertEqual(b.phase, .quiet)
            XCTAssertTrue(b.isShown)
            XCTAssertEqual(b.label, "MCP")
            XCTAssertEqual(b.style, .dim)
            XCTAssertNil(b.action)
            XCTAssertTrue(b.help.contains("cannot transmit"), b.help)
        }
    }

    /// Allowed, but the console's TX switch is off: MCP clients cannot key yet, so no amber.
    func testQuietWhileTransmitIsAllowedButConsoleTxIsOff() {
        let b = badge(McpSnapshot(running: true, allowTransmit: true), txLive: false)
        XCTAssertEqual(b.phase, .quiet)
        XCTAssertEqual(b.label, "MCP")
        XCTAssertEqual(b.style, .dim)
        XCTAssertNil(b.action)
        XCTAssertTrue(b.help.contains("only while console TX is on"), b.help)
    }

    func testArmedWhileTransmitIsAllowedAndConsoleTxIsOn() {
        let b = badge(McpSnapshot(running: true, allowTransmit: true), txLive: true)
        XCTAssertEqual(b.phase, .armed)
        XCTAssertEqual(b.label, "MCP TX ARMED")
        XCTAssertEqual(b.style, .warn)
        XCTAssertNil(b.action)
    }

    func testOnAirShowsKindCountdownAndStop() {
        let b = badge(McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: true,
                                  txKind: "TUNE", txSecondsLeft: 12), txLive: true)
        XCTAssertEqual(b.phase, .keyed)
        XCTAssertEqual(b.label, "MCP ON AIR TUNE 12s")
        XCTAssertEqual(b.style, .hot)
        XCTAssertEqual(b.action, .stop)
        XCTAssertTrue(b.help.contains("on the air (TUNE), 12 s left"), b.help)
    }

    /// Asked for but not yet on the air: the same red badge and Stop, with its own help.
    func testPendingKeyDownReadsAsOnAirWithItsOwnHelp() {
        let b = badge(McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: false,
                                  txKind: "MOX", txSecondsLeft: 30), txLive: true)
        XCTAssertEqual(b.phase, .keyed)
        XCTAssertEqual(b.label, "MCP ON AIR MOX 30s")
        XCTAssertEqual(b.style, .hot)
        XCTAssertEqual(b.action, .stop)
        XCTAssertTrue(b.help.contains("has not keyed yet"), b.help)
    }

    func testEveryKindReadsInTheLabel() {
        for kind in ["MOX", "TUNE", "2-Tone", "CW"] {
            let m = McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: true,
                                txKind: kind, txSecondsLeft: 5)
            XCTAssertEqual(badge(m, txLive: true).label, "MCP ON AIR \(kind) 5s")
        }
        // A key-down the guard gave no kind still counts down.
        XCTAssertEqual(badge(McpSnapshot(running: true, txKeyed: true, txSecondsLeft: 3)).label,
                       "MCP ON AIR 3s")
    }

    /// Stop has to stay in reach while MCP holds a key-down, whatever else the snapshot says.
    func testKeyedWinsOverEveryOtherState() {
        let keyed = [
            McpSnapshot(running: false, txKeyed: true, txKind: "CW", txSecondsLeft: 4),
            McpSnapshot(running: true, allowTransmit: false, txKeyed: true, txKind: "CW", txSecondsLeft: 4),
            McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txKind: "CW", txSecondsLeft: 4,
                        txBlocked: true, txBlockReason: "x"),
        ]
        for m in keyed {
            for txLive in [false, true] {
                let b = badge(m, txLive: txLive)
                XCTAssertEqual(b.phase, .keyed, "\(m)")
                XCTAssertEqual(b.label, "MCP ON AIR CW 4s", "\(m)")
                XCTAssertEqual(b.action, .stop, "\(m)")
            }
        }
    }

    func testStoppedShowsTheReasonAndRearm() {
        for txLive in [false, true] {
            let b = badge(McpSnapshot(running: true, allowTransmit: true, txBlocked: true,
                                      txBlockReason: "the operator pressed MOX"), txLive: txLive)
            XCTAssertEqual(b.phase, .stopped)
            XCTAssertEqual(b.label, "MCP TX STOPPED")
            XCTAssertEqual(b.style, .plain)
            XCTAssertEqual(b.action, .rearm)
            XCTAssertTrue(b.help.contains("stopped: the operator pressed MOX."), b.help)
        }
    }

    func testStoppedWinsOverArmed() {
        let b = badge(McpSnapshot(running: true, allowTransmit: true, txBlocked: true), txLive: true)
        XCTAssertEqual(b.phase, .stopped)
        XCTAssertEqual(b.action, .rearm)
        XCTAssertTrue(b.help.contains("stopped: by the operator."), b.help)
    }

    /// With transmit not allowed a stop is moot (allowing transmit again clears it): the badge
    /// stays quiet, as the Settings page reads Off.
    func testStopWithoutTransmitAllowedStaysQuiet() {
        let m = McpSnapshot(running: true, allowTransmit: false, txBlocked: true,
                            txBlockReason: "the operator pressed Stop")
        for txLive in [false, true] {
            let b = badge(m, txLive: txLive)
            XCTAssertEqual(b.phase, .quiet)
            XCTAssertEqual(b.label, "MCP")
            XCTAssertNil(b.action)
        }
    }

    func testHelpNamesTheLastClient() {
        let named = [
            McpSnapshot(running: true, lastClient: "claude-code"),
            McpSnapshot(running: true, allowTransmit: true, lastClient: "claude-code"),
            McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: true, txKind: "MOX",
                        txSecondsLeft: 9, lastClient: "claude-code"),
            McpSnapshot(running: true, allowTransmit: true, txBlocked: true, lastClient: "claude-code"),
        ]
        for m in named {
            let help = badge(m, txLive: true).help
            XCTAssertTrue(help.hasSuffix(" Last client: claude-code."), help)
        }
        XCTAssertFalse(badge(McpSnapshot(running: true)).help.contains("Last client"))
    }

    func testButtonsSendStopAndRearm() {
        XCTAssertEqual(McpBadgeModel.Action.stop.command, .mcpStopTransmit)
        XCTAssertEqual(McpBadgeModel.Action.rearm.command, .mcpRearmTransmit)
        XCTAssertEqual(McpBadgeModel.Action.stop.title, "Stop")
        XCTAssertEqual(McpBadgeModel.Action.rearm.title, "Re-arm")
        XCTAssertEqual(McpBadgeModel.Action.stop.style, .hot)
        XCTAssertEqual(McpBadgeModel.Action.rearm.style, .warn)
    }

    func testSampleDataHasNoBadge() {
        let s = RadioSnapshot.sample
        XCTAssertFalse(McpBadgeModel(s.mcp, txLive: s.session.txLive).isShown)
    }
}

/// The facade's MCP reading as the badge receives it.
final class McpSnapshotMappingTests: XCTestCase {
    private func map(_ e: EngineState) -> McpSnapshot {
        LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                    now: Date(timeIntervalSince1970: 1_795_425_449),
                                    timeZone: TimeZone(identifier: "UTC")!).mcp
    }

    func testIdleEngineHasNoBadge() {
        XCTAssertEqual(map(.idle), McpSnapshot())
    }

    func testFieldsCarryThrough() {
        var e = EngineState.idle
        e.controls.mcpRunning = true
        e.controls.mcpAllowTransmit = true
        e.controls.mcpTxKeyed = true
        e.controls.mcpTxOnAir = true
        e.controls.mcpTxKind = "2-Tone"
        e.controls.mcpTxSecondsLeft = 7
        e.controls.mcpLastClient = "claude-code"
        XCTAssertEqual(map(e), McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: true,
                                          txKind: "2-Tone", txSecondsLeft: 7, lastClient: "claude-code"))
    }

    /// Rounded up, so the badge reads 1 s until the key-down ends; capped at an hour.
    func testCountdownIsWholeSecondsRoundedUp() {
        var e = EngineState.idle
        e.controls.mcpTxKeyed = true
        let cases: [(Double, Int)] = [(29.95, 30), (29.0, 29), (28.4, 29), (0.2, 1), (0, 0), (-1, 0),
                                      (5_000, 3_600)]
        for (left, shown) in cases {
            e.controls.mcpTxSecondsLeft = left
            XCTAssertEqual(map(e).txSecondsLeft, shown, "\(left)")
        }
        for bad in [Double.nan, Double.infinity, -Double.infinity] {
            e.controls.mcpTxSecondsLeft = bad
            XCTAssertEqual(map(e).txSecondsLeft, 0, "\(bad)")
        }
    }

    func testNotKeyedShowsNoKindOrCountdown() {
        var e = EngineState.idle
        e.controls.mcpRunning = true
        e.controls.mcpTxOnAir = true
        e.controls.mcpTxKind = "MOX"
        e.controls.mcpTxSecondsLeft = 12
        let m = map(e)
        XCTAssertFalse(m.txKeyed)
        XCTAssertFalse(m.txOnAir)
        XCTAssertEqual(m.txKind, "")
        XCTAssertEqual(m.txSecondsLeft, 0)
    }

    func testBlockReasonOnlyWhileStopped() {
        var e = EngineState.idle
        e.controls.mcpTxBlockReason = "the operator pressed Stop"
        XCTAssertFalse(map(e).txBlocked)
        XCTAssertEqual(map(e).txBlockReason, "")
        e.controls.mcpTxBlocked = true
        XCTAssertTrue(map(e).txBlocked)
        XCTAssertEqual(map(e).txBlockReason, "the operator pressed Stop")
    }
}

/// Stop and Re-arm through the planner and the mock backend.
final class McpBadgeCommandTests: XCTestCase {
    private func plan(_ c: RadioCommand, _ e: EngineState = .idle, locked: Bool = false) -> [EngineCall] {
        LiveCommandPlanner.calls(for: c, state: e, vfoLocked: locked)
    }

    func testStopIsNeverRefused() {
        XCTAssertEqual(plan(.mcpStopTransmit), [.mcpStopTransmit])
        var e = EngineState.idle
        e.controls.mcpTxKeyed = true
        XCTAssertEqual(plan(.mcpStopTransmit, e), [.mcpStopTransmit])
        XCTAssertEqual(plan(.mcpStopTransmit, e, locked: true), [.mcpStopTransmit])
        e.controls.mcpTxKeyed = false
        e.controls.mcpTxBlocked = true
        XCTAssertEqual(plan(.mcpStopTransmit, e), [.mcpStopTransmit])
    }

    func testRearmOnlyWhileStopped() {
        XCTAssertEqual(plan(.mcpRearmTransmit), [])
        var e = EngineState.idle
        e.controls.mcpTxBlocked = true
        XCTAssertEqual(plan(.mcpRearmTransmit, e), [.mcpRearmTransmit])
    }

    /// Neither button plans a keying press or touches the console TX switch.
    func testNeitherButtonKeys() {
        var e = EngineState.idle
        e.controls.mcpTxKeyed = true
        e.controls.txLive = true
        let stop = plan(.mcpStopTransmit, e)
        e.controls.mcpTxKeyed = false
        e.controls.mcpTxBlocked = true
        let rearm = plan(.mcpRearmTransmit, e)
        for call in stop + rearm {
            if case .txPress = call { XCTFail("\(call) keys") }
            if case .setConsoleTxLive = call { XCTFail("\(call) flips console TX") }
        }
    }

    func testMockStopEndsTheKeyDownAndRearmClearsTheStop() {
        var s = RadioSnapshot.sample
        s.mcp = McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: true,
                            txKind: "TUNE", txSecondsLeft: 9)
        let stopped = MockRadioBackend.applying(.mcpStopTransmit, to: s)
        XCTAssertEqual(stopped.mcp, McpSnapshot(running: true, allowTransmit: true, txBlocked: true,
                                                txBlockReason: "the operator pressed Stop"))
        XCTAssertEqual(McpBadgeModel(stopped.mcp, txLive: true).phase, .stopped)
        let rearmed = MockRadioBackend.applying(.mcpRearmTransmit, to: stopped)
        XCTAssertEqual(rearmed.mcp, McpSnapshot(running: true, allowTransmit: true))
        XCTAssertEqual(McpBadgeModel(rearmed.mcp, txLive: true).phase, .armed)
    }

    func testMockRearmWithoutAStopChangesNothing() {
        XCTAssertEqual(MockRadioBackend.applying(.mcpRearmTransmit, to: .sample), .sample)
    }
}

/// The live backend: the guard and the server signal state changes, the countdown is re-read once
/// a second while MCP is keyed (the guard has no per-second signal), and the buttons reach the
/// facade.
@MainActor
final class McpBadgeBackendTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_000_000.1)
    private var facade = FakeEngineFacade()

    override func setUp() {
        clock = Date(timeIntervalSince1970: 1_000_000.1)
        facade = FakeEngineFacade()
    }

    private func make() -> LiveRadioBackend {
        LiveRadioBackend(facade: facade, now: { [unowned self] in clock }, startTimer: false)
    }

    private func advance(_ s: TimeInterval) { clock = clock.addingTimeInterval(s) }

    private func phase(_ b: LiveRadioBackend) -> McpBadgeModel.Phase {
        McpBadgeModel(b.snapshot.mcp, txLive: b.snapshot.session.txLive).phase
    }

    func testServerAndGuardSignalsUpdateTheBadge() {
        let backend = make()
        XCTAssertEqual(phase(backend), .hidden)
        facade.state.controls.mcpRunning = true
        facade.fire(.session)   // McpServer::statusChanged
        XCTAssertEqual(phase(backend), .quiet)

        facade.state.controls.mcpTxKeyed = true
        facade.state.controls.mcpTxKind = "CW"
        facade.state.controls.mcpTxSecondsLeft = 10
        facade.fire(.radio)     // TxGuard::changed: a key-down started
        XCTAssertEqual(phase(backend), .keyed)
        XCTAssertEqual(McpBadgeModel(backend.snapshot.mcp, txLive: false).label, "MCP ON AIR CW 10s")

        facade.state.controls.mcpTxKeyed = false
        facade.state.controls.mcpTxKind = ""
        facade.state.controls.mcpTxSecondsLeft = 0
        facade.fire(.radio)     // ...and ended
        XCTAssertEqual(phase(backend), .quiet)
    }

    func testCountdownIsReReadEachSecondWhileKeyed() {
        facade.state.controls.mcpRunning = true
        facade.state.controls.mcpAllowTransmit = true
        facade.state.controls.mcpTxKeyed = true
        facade.state.controls.mcpTxOnAir = true
        facade.state.controls.mcpTxKind = "TUNE"
        facade.state.controls.mcpTxSecondsLeft = 29.9
        let backend = make()
        XCTAssertEqual(backend.snapshot.mcp.txSecondsLeft, 30)

        // The guard counts down without a signal.
        facade.state.controls.mcpTxSecondsLeft = 29.4
        advance(0.5)
        backend.tick()
        XCTAssertEqual(backend.snapshot.mcp.txSecondsLeft, 30, "nothing is re-read inside one second")

        facade.state.controls.mcpTxSecondsLeft = 28.9
        advance(0.5)
        backend.tick()
        XCTAssertEqual(backend.snapshot.mcp.txSecondsLeft, 29)
        XCTAssertEqual(McpBadgeModel(backend.snapshot.mcp, txLive: true).label, "MCP ON AIR TUNE 29s")
    }

    /// The per-second re-read skips the display read and keeps the display already held.
    func testCountdownReReadKeepsTheDisplay() {
        facade.state.display.spanHz = 96_000
        facade.state.display.smoothing = 7
        facade.state.controls.mcpTxKeyed = true
        facade.state.controls.mcpTxSecondsLeft = 5
        let backend = make()
        let reads = facade.stateReads.count
        advance(1)
        backend.tick()
        XCTAssertEqual(facade.stateReads.count, reads + 1)
        XCTAssertEqual(facade.stateReads.last, false)
        XCTAssertEqual(backend.snapshot.display.spanHighHz - backend.snapshot.display.spanLowHz, 96_000)
        XCTAssertEqual(backend.snapshot.display.smoothing, 7)
    }

    func testNoExtraReadWhileNotKeyed() {
        facade.state.controls.mcpRunning = true
        facade.state.controls.mcpAllowTransmit = true
        facade.state.controls.mcpTxBlocked = true
        let backend = make()
        let reads = facade.stateReads.count
        advance(1)
        backend.tick()
        advance(1)
        backend.tick()
        XCTAssertEqual(facade.stateReads.count, reads)
    }

    func testStopAndRearmReachTheFacade() {
        let backend = make()
        backend.send(.mcpStopTransmit)
        XCTAssertEqual(facade.performed, [[.mcpStopTransmit]])

        backend.send(.mcpRearmTransmit)   // not stopped: nothing to re-arm
        XCTAssertEqual(facade.performed, [[.mcpStopTransmit]])

        facade.state.controls.mcpTxBlocked = true
        facade.fire(.radio)               // TxGuard::changed
        backend.send(.mcpRearmTransmit)
        XCTAssertEqual(facade.performed, [[.mcpStopTransmit], [.mcpRearmTransmit]])
    }
}
