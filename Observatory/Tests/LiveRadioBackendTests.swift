import Observation
import XCTest
@testable import Observatory

/// Stands in for the engine. `perform` mimics the executor contract: a batch stops at a
/// `requireJumpAllowed` while `blockJumps` is set, and nothing after the guard is applied.
@MainActor
final class FakeEngineFacade: EngineFacade {
    var state = EngineState.idle
    var blockJumps = false
    private(set) var performed: [[EngineCall]] = []
    private(set) var applied: [EngineCall] = []
    private(set) var onChange: (@MainActor (EngineChange) -> Void)?
    /// Runs inside `perform`, before it returns, as the engine's synchronous signals do.
    var onPerform: ((FakeEngineFacade, [EngineCall]) -> Void)?

    var overlays = EngineOverlays()
    private(set) var overlayReads: [(centreHz: Int64, spanHz: Int64)] = []
    private(set) var activatedSpots: [String] = []

    /// `includingDisplay` of every state read, in order.
    private(set) var stateReads: [Bool] = []
    func readState(includingDisplay: Bool) -> EngineState {
        stateReads.append(includingDisplay)
        var s = state
        if !includingDisplay { (s.display, s.transverters, s.meterCard) = (EngineState.Display(), [], nil) }
        return s
    }
    private(set) var meterCardReads = 0
    func readMeterCard(after last: MeterCardReading) -> MeterCardReading? {
        meterCardReads += 1
        return state.meterCard
    }
    func readOverlays(centreHz: Int64, spanHz: Int64) -> EngineOverlays {
        overlayReads.append((centreHz, spanHz))
        return overlays
    }
    /// The NCDXF station by frequency, and how many times the backend asked.
    var stations: [Int64: String] = [:]
    private(set) var stationReads = 0
    func ncdxfStation(hz: Int64) -> String {
        stationReads += 1
        return stations[hz] ?? ""
    }
    func observe(_ onChange: @escaping @MainActor (EngineChange) -> Void) { self.onChange = onChange }
    func quitApplication() {}
    private(set) var ctuneCentres: [UInt32] = []
    private(set) var zoomPreferences: [Double] = []
    func setCtuneCenter(_ hz: UInt32) { ctuneCentres.append(hz) }
    func setZoomPreference(_ zoom: Double) { zoomPreferences.append(zoom) }
    // The batch is recorded in `applied`; the display preferences need no further state here.
    func setScrollStepPreference(_ hz: Int) {}
    func setRound100Preference(_ on: Bool) {}
    func setPeakPreference(enabled: Bool, secs: Double) {}
    func setSmoothingPreference(_ value: Int) {}
    func setBandPlanSegmentsPreference(_ on: Bool) {}
    func setShowSpotsPreference(_ on: Bool) {}
    func setSpotDisplayMaxPreference(_ n: Int) {}
    func setStepPreference(_ receiver: ReceiverID, hz: Int) {}

    func perform(_ calls: [EngineCall]) {
        performed.append(calls)
        onPerform?(self, calls)
        for call in calls {
            if case .requireJumpAllowed = call, blockJumps { return }
            switch call {
            case .setCtuneCenterHz(let hz): setCtuneCenter(hz)
            case .setZoomPref(let zoom): setZoomPreference(zoom)
            case .setScrollStepPref(let hz): setScrollStepPreference(hz)
            case .setRound100Pref(let on): setRound100Preference(on)
            case .setPeakPref(let enabled, let secs): setPeakPreference(enabled: enabled, secs: secs)
            case .setSmoothingPref(let value): setSmoothingPreference(value)
            case .setBandPlanSegmentsPref(let on): setBandPlanSegmentsPreference(on)
            case .setShowSpotsPref(let on): setShowSpotsPreference(on)
            case .setSpotDisplayMaxPref(let n): setSpotDisplayMaxPreference(n)
            case .setStepPref(let id, let hz): setStepPreference(id, hz: hz)
            case .activateSpot(let call): activatedSpots.append(call)
            default: break
            }
            applied.append(call)
        }
    }

    func fire(_ change: EngineChange) { onChange?(change) }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

@MainActor
final class LiveRadioBackendTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var facade = FakeEngineFacade()

    override func setUp() {
        clock = t0
        facade = FakeEngineFacade()
    }

    private func make() -> LiveRadioBackend {
        LiveRadioBackend(facade: facade, now: { [unowned self] in clock }, startTimer: false)
    }

    private func advance(_ s: TimeInterval) { clock = clock.addingTimeInterval(s) }

    func testInitialSnapshotFromState() {
        facade.state.radio.rx1Hz = 7_074_000
        facade.state.link.rigLabel = "Hermes-Lite 2"
        let backend = make()
        XCTAssertEqual(backend.snapshot.main.frequencyHz, 7_074_000)
        XCTAssertEqual(backend.snapshot.connection.radioName, "Hermes-Lite 2")
        XCTAssertEqual(backend.snapshot.connection.phase, .disconnected)
    }

    func testSendPerformsPlannedCalls() {
        facade.state.radio.rx1Hz = 7_000_000
        let backend = make()
        backend.send(.tune(.main, deltaHz: 1000))
        XCTAssertEqual(facade.performed, [[.setRx1Hz(7_001_000)]])
    }

    func testRefusedCommandPerformsNothing() {
        let backend = make()
        backend.send(.focus(.sub))   // Sub is off
        XCTAssertTrue(facade.performed.isEmpty)
    }

    func testVfoLockIsLocal() {
        facade.state.radio.rx1Hz = 7_000_000
        let backend = make()
        backend.send(.setVFOLock(true))
        XCTAssertTrue(backend.snapshot.session.vfoLocked)
        XCTAssertTrue(facade.performed.isEmpty)
        backend.send(.tune(.main, deltaHz: 1000))
        XCTAssertTrue(facade.performed.isEmpty)
        backend.send(.setVFOLock(false))
        XCTAssertFalse(backend.snapshot.session.vfoLocked)
    }

    func testSpotClickReachesTheEngineOnlyWhenUnlocked() {
        let backend = make()
        backend.send(.activateSpot(call: "K1ABC"))
        XCTAssertEqual(facade.activatedSpots, ["K1ABC"])
        backend.send(.setVFOLock(true))
        backend.send(.activateSpot(call: "W2XYZ"))
        XCTAssertEqual(facade.activatedSpots, ["K1ABC"])
    }

    func testEngineChangeUpdatesSnapshot() {
        let backend = make()
        facade.state.radio.rx1Hz = 14_200_000
        facade.fire(.radio)
        XCTAssertEqual(backend.snapshot.main.frequencyHz, 14_200_000)
    }

    func testUnchangedStateDoesNotReassign() {
        let backend = make()
        let fired = Flag()
        withObservationTracking { _ = backend.snapshot } onChange: { fired.set() }
        facade.fire(.radio)
        XCTAssertFalse(fired.value)
        facade.state.radio.rx1Hz = 1
        facade.fire(.radio)
        XCTAssertTrue(fired.value)
    }

    func testIdenticalStateWithinOneSecondDoesNotReassign() {
        clock = Date(timeIntervalSince1970: 1_000_000.1)
        let backend = make()
        let fired = Flag()
        withObservationTracking { _ = backend.snapshot } onChange: { fired.set() }
        advance(0.5)
        facade.fire(.radio)
        backend.tick()
        XCTAssertFalse(fired.value)
    }

    func testTickAcrossSecondReassignsOnlyTheClock() {
        clock = Date(timeIntervalSince1970: 1_000_000.1)
        let backend = make()
        let before = backend.snapshot
        let fired = Flag()
        withObservationTracking { _ = backend.snapshot } onChange: { fired.set() }
        advance(0.5)
        backend.tick()
        XCTAssertFalse(fired.value)
        advance(0.5)
        backend.tick()
        XCTAssertTrue(fired.value)
        var expected = before
        expected.telemetry.utc = Date(timeIntervalSince1970: 1_000_001)
        XCTAssertEqual(backend.snapshot, expected)
    }

    func testConnectWithoutSavedAddressStillPerformsAndTimesOutWithoutSuffix() {
        facade.state.link.savedIp = "  "
        let backend = make()
        backend.send(.connect)
        XCTAssertEqual(facade.performed, [[.connect]])
        advance(8)
        backend.tick()
        XCTAssertEqual(backend.snapshot.connection.phase, .error("No radio answered"))
    }

    /// The display read copies the palette and builds names: skip it when only meters moved
    /// (final review, CPU-a), and keep the display already held.
    func testMeterOnlyChangeSkipsTheDisplayRead() {
        facade.state.display.spanHz = 96_000
        facade.state.display.smoothing = 7
        let backend = make()
        XCTAssertEqual(facade.stateReads.last, true)
        facade.state.meters.sMeterDbm = -90
        facade.fire(.meters)
        XCTAssertEqual(facade.stateReads.last, false)
        XCTAssertEqual(backend.snapshot.display.spanHighHz - backend.snapshot.display.spanLowHz, 96_000)
        XCTAssertEqual(backend.snapshot.display.smoothing, 7)
        facade.fire([.meters, .dsp])
        XCTAssertEqual(facade.stateReads.last, true)
    }

    /// The transverters come with the display read, and the meter card is asked for on a tick only where there is one:
    /// never in Lyra Mac Edition.
    func testAMeterTickKeepsTheTransvertersAndReadsTheCardOnlyWhereThereIsOne() {
        facade.state.link.running = true
        facade.state.link.datagramsPerSec = 100
        facade.state.transverters = [Transverter(slot: 3, name: "2 m", lowHz: 144_000_000, highHz: 148_000_000)]
        let backend = make()
        facade.fire(.stats)
        advance(1)
        facade.fire(.meters)
        XCTAssertEqual(backend.snapshot.band.transverters.map(\.slot), [3])
        XCTAssertEqual(facade.meterCardReads, 0)

        var card = MeterCardReading()
        card.level = 0.2
        facade.state.meterCard = card
        facade.fire(.session)
        XCTAssertEqual(facade.meterCardReads, 0, "it came with the whole state")
        facade.state.meterCard?.level = 0.6
        advance(1)
        facade.fire(.meters)
        XCTAssertEqual(facade.meterCardReads, 1)
        XCTAssertEqual(backend.snapshot.meterCard?.level, 0.6)

        // The once-a-second read while an agent transmits is a light one too.
        facade.state.controls.mcpTxKeyed = true
        facade.fire(.session)
        advance(1)
        backend.tick()
        XCTAssertEqual(backend.snapshot.band.transverters.map(\.slot), [3])
        XCTAssertEqual(backend.snapshot.meterCard?.level, 0.6)
    }

    func testMeterUpdatesAreCoalesced() {
        facade.state.link.running = true
        facade.state.link.datagramsPerSec = 380
        let backend = make()
        facade.state.meters.sMeterDbm = -90
        facade.fire(.meters)
        XCTAssertEqual(backend.snapshot.main.signalDbm, -90)

        advance(0.03)
        facade.state.meters.sMeterDbm = -80
        facade.fire(.meters)
        XCTAssertEqual(backend.snapshot.main.signalDbm, -90)

        advance(0.07)
        backend.tick()
        XCTAssertEqual(backend.snapshot.main.signalDbm, -80)

        // A non-meter change applies at once, whatever the meters did.
        advance(0.01)
        facade.state.radio.rx1Hz = 3_700_000
        facade.fire(.radio)
        XCTAssertEqual(backend.snapshot.main.frequencyHz, 3_700_000)
    }

    func testConnectDrivesTracker() {
        facade.state.link.savedIp = "169.254.19.221"
        let backend = make()
        backend.send(.connect)
        XCTAssertEqual(facade.performed, [[.connect]])
        XCTAssertEqual(backend.snapshot.connection.phase, .connecting)

        advance(0.5)
        facade.state.link.running = true
        facade.state.link.datagramsPerSec = 380
        facade.fire(.stats)
        XCTAssertEqual(backend.snapshot.connection.phase, .streaming)
    }

    func testConnectTimesOutOnTick() {
        facade.state.link.savedIp = "169.254.19.221"
        let backend = make()
        backend.send(.connect)
        advance(8)
        backend.tick()
        XCTAssertEqual(backend.snapshot.connection.phase,
                       .error("No radio answered at 169.254.19.221"))
    }

    /// Retrying after a timeout: the facade closes the dead socket inside `perform`, and that
    /// drop must land on the old attempt, not on the new connect request.
    func testRetryAfterTimeoutStaysConnectingThroughTheSynchronousClose() {
        facade.state.link.savedIp = "169.254.19.221"
        let backend = make()
        backend.send(.connect)
        facade.state.link.running = true   // socket open, no datagrams
        facade.fire(.stats)
        advance(8)
        backend.tick()
        XCTAssertEqual(backend.snapshot.connection.phase,
                       .error("No radio answered at 169.254.19.221"))

        facade.onPerform = { fake, calls in
            guard calls.contains(.connect) else { return }
            fake.state.link.running = false
            fake.fire(.stats)
        }
        backend.send(.connect)
        XCTAssertEqual(backend.snapshot.connection.phase, .connecting)
        advance(3)
        backend.tick()
        XCTAssertEqual(backend.snapshot.connection.phase, .connecting)

        // The new request keeps its own timeout.
        advance(5)
        backend.tick()
        XCTAssertEqual(backend.snapshot.connection.phase,
                       .error("No radio answered at 169.254.19.221"))
    }

    func testRetryAfterTimeoutStreamsWhenDataArrives() {
        facade.state.link.savedIp = "169.254.19.221"
        let backend = make()
        backend.send(.connect)
        facade.state.link.running = true
        facade.fire(.stats)
        advance(8)
        backend.tick()

        facade.onPerform = { fake, calls in
            guard calls.contains(.connect) else { return }
            fake.state.link.running = false
            fake.fire(.stats)
        }
        backend.send(.connect)
        advance(2)
        facade.state.link.running = true
        facade.fire(.stats)
        XCTAssertEqual(backend.snapshot.connection.phase, .socketOpen)
        advance(0.5)
        facade.state.link.datagramsPerSec = 380
        facade.fire(.stats)
        XCTAssertEqual(backend.snapshot.connection.phase, .streaming)
    }

    func testDisconnectRequestsTrackerFirst() {
        facade.state.link.savedIp = "10.0.0.2"
        facade.state.link.running = true
        facade.state.link.datagramsPerSec = 380
        let backend = make()
        XCTAssertEqual(backend.snapshot.connection.phase, .streaming)
        backend.send(.disconnect)
        XCTAssertEqual(facade.performed, [[.disconnect]])
        facade.state.link.running = false
        facade.fire(.stats)
        XCTAssertEqual(backend.snapshot.connection.phase, .disconnected)
    }

    func testConnectOnLaunch() {
        facade.state.link.autoConnectOnLaunch = true
        facade.state.link.savedIp = "10.0.0.2"
        make().connectOnLaunchIfEnabled()
        XCTAssertEqual(facade.performed, [[.connect]])

        facade = FakeEngineFacade()
        facade.state.link.autoConnectOnLaunch = false
        facade.state.link.savedIp = "10.0.0.2"
        make().connectOnLaunchIfEnabled()
        XCTAssertTrue(facade.performed.isEmpty)

        facade = FakeEngineFacade()
        facade.state.link.autoConnectOnLaunch = true
        make().connectOnLaunchIfEnabled()
        XCTAssertTrue(facade.performed.isEmpty)
    }

    func testBlockedBatchStopsAtGuard() {
        facade.state.radio.splitEnabled = true
        facade.state.radio.rx1Hz = 14_200_000
        facade.state.radio.vfoBHz = 7_100_000
        facade.blockJumps = true
        let backend = make()
        backend.send(.copyAToB)
        // The backend hands the whole batch, guard first, over in one perform; it never
        // splits it or evaluates the guard itself.
        XCTAssertEqual(facade.performed.count, 1)
        XCTAssertEqual(facade.performed[0], [
            .requireJumpAllowed(fromHz: 7_100_000, toHz: 14_200_000),
            .setRptActive(false), .setVfoBHz(14_200_000),
        ])
        // The executor contract: nothing after the guard ran.
        XCTAssertTrue(facade.applied.isEmpty)
    }

    func testCapabilitiesChangeOnlyWhenInputsChange() {
        let backend = make()
        XCTAssertEqual(backend.capabilities.control(.dsp(.nnr)),
                       .unavailable("NNR model files are not installed"))
        let fired = Flag()
        withObservationTracking { _ = backend.capabilities } onChange: { fired.set() }
        facade.fire(.dsp)
        XCTAssertFalse(fired.value)
        facade.state.dsp.nnrAvailable = true
        facade.fire(.dsp)
        XCTAssertTrue(fired.value)
        XCTAssertEqual(backend.capabilities.control(.dsp(.nnr)), .available)
    }

    func testLiveCapabilities() {
        let hl2 = BackendCapabilities.live(nnrAvailable: false, isP2: false)
        XCTAssertEqual(hl2.status(.spectrum), .available)
        XCTAssertEqual(hl2.status(.waterfall), .available)
        XCTAssertEqual(hl2.status(.spots), .available)
        XCTAssertEqual(hl2.status(.audioTerrain), .available)
        XCTAssertEqual(hl2.status(.recorder), .available)
        XCTAssertEqual(hl2.status(.meters), .available)
        XCTAssertEqual(hl2.control(.band), .available)
        XCTAssertEqual(hl2.control(.dsp(.nr)), .available)
        XCTAssertEqual(hl2.control(.dsp(.snb)), .available)
        XCTAssertEqual(hl2.control(.dsp(.nnr)), .unavailable("NNR model files are not installed"))
        XCTAssertEqual(hl2.control(.attenuator),
                       .unavailable("Hermes-Lite 2 has no attenuator; use LNA"))
        XCTAssertEqual(hl2.control(.zeroBeat), .available)
        XCTAssertEqual(hl2.control(.transmit), .available)
        XCTAssertEqual(hl2.control(.txBandwidth), .available)
        XCTAssertEqual(hl2.control(.bandTabs), .available)

        let p2 = BackendCapabilities.live(nnrAvailable: true, isP2: true)
        XCTAssertEqual(p2.control(.dsp(.nnr)), .available)
        XCTAssertEqual(p2.control(.attenuator), .unavailable("The step attenuator is the front end's ATT value"))
        XCTAssertEqual(p2.control(.frontEnd), .available)
    }

    /// Final review, Important 1: readings show only while the radio streams, and clear when the
    /// stream stalls or the radio disconnects, though the engine still holds the last values.
    func testReadingsClearOnStallAndDisconnect() {
        facade.state.link.savedIp = "169.254.19.221"
        facade.state.meters.sMeterDbm = -90
        facade.state.telemetry.tempC = 31
        facade.state.telemetry.paCurrentA = 0.4
        let backend = make()
        XCTAssertNil(backend.snapshot.main.signalDbm)
        XCTAssertNil(backend.snapshot.telemetry.temperatureC)
        XCTAssertNil(backend.snapshot.telemetry.paCurrentA)

        backend.send(.connect)
        facade.state.link.running = true
        facade.state.link.datagramsPerSec = 380
        facade.fire(.stats)
        XCTAssertEqual(backend.snapshot.connection.phase, .streaming)
        XCTAssertEqual(backend.snapshot.main.signalDbm, -90)
        XCTAssertEqual(backend.snapshot.telemetry.temperatureC, 31)
        XCTAssertEqual(backend.snapshot.telemetry.paCurrentA, 0.4)

        facade.state.link.datagramsPerSec = 0
        facade.fire(.stats)
        advance(2)
        backend.tick()
        XCTAssertEqual(backend.snapshot.connection.phase, .stalled)
        XCTAssertNil(backend.snapshot.main.signalDbm)
        XCTAssertNil(backend.snapshot.telemetry.temperatureC)
        XCTAssertNil(backend.snapshot.telemetry.paCurrentA)

        facade.state.link.datagramsPerSec = 380
        facade.fire(.stats)
        XCTAssertEqual(backend.snapshot.telemetry.temperatureC, 31)
        backend.send(.disconnect)
        facade.state.link.running = false
        facade.state.link.datagramsPerSec = 0
        facade.fire(.stats)
        XCTAssertEqual(backend.snapshot.connection.phase, .disconnected)
        XCTAssertNil(backend.snapshot.main.signalDbm)
        XCTAssertNil(backend.snapshot.telemetry.temperatureC)
        XCTAssertNil(backend.snapshot.telemetry.paCurrentA)
    }

    /// Final review, Minor 2: the connect sweep can open an address other than the saved one;
    /// the no-answer text names the address the engine actually opened.
    func testNoAnswerNamesTheAddressTheEngineOpened() {
        facade.state.link.savedIp = "169.254.19.221"
        let backend = make()
        backend.send(.connect)
        advance(2)
        facade.state.link.running = true
        facade.state.link.targetIp = "192.168.1.40"
        facade.fire(.stats)
        advance(6)
        backend.tick()
        XCTAssertEqual(backend.snapshot.connection.phase, .error("No radio answered at 192.168.1.40"))
    }

    func testAveragingOnRestoresTheLastNonZeroSmoothing() {
        facade.state.display.smoothing = 7
        let backend = make()
        facade.fire(.radio)
        backend.send(.setAveraging(false))
        facade.state.display.smoothing = 0
        facade.fire(.radio)
        backend.send(.setAveraging(true))
        XCTAssertEqual(facade.applied.suffix(2), [.setSmoothingPref(0), .setSmoothingPref(7)])
    }

    func testWheelStepComesFromTheDisplayPreferenceNotTheVfoStep() {
        facade.state.display.scrollStepHz = 500
        facade.state.display.round100 = true
        facade.state.filter.stepHz = 10
        let backend = make()
        XCTAssertEqual(backend.snapshot.display.wheelStepHz, 500)
        XCTAssertTrue(backend.snapshot.display.exactTuning)
    }

    // MARK: - Overlays

    func testOverlaysRequeriedOnlyOnKeyChange() {
        facade.state.radio.rx1Hz = 7_100_000
        facade.state.display.spanHz = 200_000
        facade.state.link.running = true
        facade.state.link.datagramsPerSec = 380
        let backend = make()
        XCTAssertEqual(facade.overlayReads.count, 1)
        XCTAssertEqual(facade.overlayReads[0].centreHz, 7_100_000)
        XCTAssertEqual(facade.overlayReads[0].spanHz, 200_000)

        // Meter and unrelated radio changes do not re-read.
        facade.state.meters.sMeterDbm = -80
        facade.fire(.meters)
        advance(1)
        facade.state.audio.volume = 0.3
        facade.fire(.audio)
        XCTAssertEqual(facade.overlayReads.count, 1)

        // A new centre does.
        facade.state.radio.rx1Hz = 7_110_000
        facade.fire(.radio)
        XCTAssertEqual(facade.overlayReads.count, 2)
        // A new span does.
        facade.state.display.spanHz = 100_000
        facade.fire(.dsp)
        XCTAssertEqual(facade.overlayReads.count, 3)
        // A flag does.
        facade.state.display.bandPlanBeacons = true
        facade.fire(.dsp)
        XCTAssertEqual(facade.overlayReads.count, 4)
        // `.overlays` forces a read at the same key, and the result is shown.
        facade.overlays = EngineOverlays(spots: [EngineSpot(call: "K1ABC", hz: 7_110_500, mine: false, mode: "USB")])
        facade.fire(.overlays)
        XCTAssertEqual(facade.overlayReads.count, 5)
        XCTAssertEqual(backend.snapshot.display.spots.map(\.call), ["K1ABC"])
    }

    func testBeaconStationFollowsTheTenSecondSlot() {
        facade.state.radio.rx1Hz = 14_100_000
        facade.state.display.spanHz = 200_000
        facade.state.display.bandPlanBeacons = true
        facade.overlays = EngineOverlays(landmarks: [
            EngineLandmark(hz: 14_100_000, label: "NCDXF", mode: "CWU", beacon: true)])
        facade.stations = [14_100_000: "W6WX \u{2014} Mt Umunhum, CA"]
        let backend = make()
        XCTAssertEqual(backend.snapshot.display.spots.map(\.label), ["NCDXF W6WX"])
        XCTAssertEqual(facade.stationReads, 1)

        // The same slot: shown again without asking the engine.
        facade.stations = [14_100_000: "KH6RS \u{2014} Maui, HI"]
        advance(4)
        backend.tick()
        XCTAssertEqual(facade.stationReads, 1)
        XCTAssertEqual(backend.snapshot.display.spots.map(\.label), ["NCDXF W6WX"])

        // The next slot asks again.
        advance(6)
        backend.tick()
        XCTAssertEqual(facade.stationReads, 2)
        XCTAssertEqual(backend.snapshot.display.spots.map(\.label), ["NCDXF KH6RS"])
    }

    func testOverlaysNotReadWhileEveryFlagIsOff() {
        facade.state.display.spanHz = 200_000
        facade.state.display.bandPlanSegments = false
        facade.state.display.bandPlanLandmarks = false
        facade.state.display.bandPlanBeacons = false
        facade.state.display.showSpots = false
        facade.state.display.bandPlanEdges = false
        facade.state.display.bandPlanClassEdges = false
        _ = make()
        XCTAssertTrue(facade.overlayReads.isEmpty)
    }

    // MARK: - Band edges and the transmit warning

    func testBandEdgesAloneStillReadTheOverlays() {
        facade.state.radio.rx1Hz = 14_340_000
        facade.state.display.spanHz = 40_000
        facade.state.display.bandPlanSegments = false
        facade.state.display.bandPlanLandmarks = false
        facade.state.display.showSpots = false
        facade.state.display.bandPlanEdges = true
        facade.overlays = EngineOverlays(bandEdges: [EngineBandEdge(hz: 14_350_000, label: "20m")],
                                         classEdges: [EngineBandEdge(hz: 14_225_000, label: "GEN")])
        let backend = make()
        XCTAssertEqual(facade.overlayReads.count, 1)
        XCTAssertEqual(backend.snapshot.display.bandEdges, [BandEdgeMarker(hz: 14_350_000, label: "20m")])
        // Class edges are opt-in.
        XCTAssertEqual(backend.snapshot.display.classEdges, [])
        facade.state.display.bandPlanClassEdges = true
        facade.fire(.overlays)
        XCTAssertEqual(backend.snapshot.display.classEdges, [BandEdgeMarker(hz: 14_225_000, label: "GEN")])
        // Turning the edges off clears them without waiting for a re-read.
        facade.state.display.bandPlanEdges = false
        facade.fire(.dsp)
        XCTAssertEqual(backend.snapshot.display.bandEdges, [])
    }

    func testTransmitWarningFollowsTheEngineLive() {
        facade.state.radio.rx1Hz = 14_348_000
        let backend = make()
        XCTAssertNil(backend.snapshot.display.txBandWarning)
        // Keyed past the edge: the engine reports the advisory and the banner shows.
        let warning = TxBandWarning(title: "TX BANDWIDTH OVER THE EDGE",
                                    detail: "your USB signal reaches 14.351 MHz — past the 20m edge")
        facade.state.transmit.txDisplayActive = true
        facade.state.transmit.bandWarning = warning
        facade.fire(.radio)
        XCTAssertEqual(backend.snapshot.display.txBandWarning, warning)
        // Meter ticks keep it (the display is reused, the transmit read is fresh).
        facade.fire(.meters)
        advance(1)
        backend.tick()
        XCTAssertEqual(backend.snapshot.display.txBandWarning, warning)
        // Back in band, then unkeyed: it clears.
        facade.state.transmit.bandWarning = nil
        facade.fire(.radio)
        XCTAssertNil(backend.snapshot.display.txBandWarning)
        facade.state.transmit.txDisplayActive = false
        facade.fire(.radio)
        XCTAssertNil(backend.snapshot.display.txBandWarning)
        // The Sub stack never shows Main's warning or edges.
        facade.state.transmit.txDisplayActive = true
        facade.state.transmit.bandWarning = warning
        facade.fire(.radio)
        let sub = backend.snapshot.display.view(for: .sub)
        XCTAssertNil(sub.txBandWarning)
        XCTAssertEqual(sub.bandEdges, [])
    }
}

/// The live backend remembers the Main spectrum's manual dB range per band.
@MainActor
final class LiveBandDbRangeTests: XCTestCase {
    private let suite = "LiveBandDbRangeTests-\(UUID().uuidString)"
    private var defaults: UserDefaults!
    private var facade = FakeEngineFacade()

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        facade = FakeEngineFacade()
        facade.state.bands = [EngineBand(name: "40m", lowHz: 7_000_000, highHz: 7_300_000, defaultHz: 7_074_000),
                              EngineBand(name: "10m", lowHz: 28_000_000, highHz: 29_700_000, defaultHz: 28_074_000)]
        facade.state.radio.rx1Hz = 7_074_000
        facade.state.display.dbMin = -110
        facade.state.display.dbMax = -20
        // The engine's prefs take the range at once and report it.
        facade.onPerform = { f, calls in
            for c in calls {
                if case .setDbMinPref(let v) = c { f.state.display.dbMin = v }
                if case .setDbMaxPref(let v) = c { f.state.display.dbMax = v }
            }
        }
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func make() -> LiveRadioBackend {
        LiveRadioBackend(facade: facade, startTimer: false, bandDbDefaults: defaults)
    }

    private func dbCalls() -> [[EngineCall]] {
        facade.performed.filter { $0.contains { if case .setDbMinPref = $0 { true } else { false } } }
    }

    func testEachBandGetsBackItsOwnRange() {
        let backend = make()
        // On 10 m the operator drops the scale for the quieter band.
        facade.state.radio.rx1Hz = 28_074_000
        facade.fire(.radio)
        backend.send(.setDbRange(floor: -140, ceiling: -60))
        facade.fire(.radio)
        // Back to 40 m: its range returns; then 10 m's.
        facade.state.radio.rx1Hz = 7_074_000
        facade.fire(.radio)
        XCTAssertEqual(facade.state.display.dbMin, -110)
        XCTAssertEqual(facade.state.display.dbMax, -20)
        facade.state.radio.rx1Hz = 28_074_000
        facade.fire(.radio)
        XCTAssertEqual(facade.state.display.dbMin, -140)
        XCTAssertEqual(facade.state.display.dbMax, -60)
        XCTAssertEqual(BandDbMemory.load(from: defaults)["10"]?.floor, -140)
        _ = backend
    }

    func testABandReplayNeitherRestoresNorSavesARange() {
        BandDbMemory.save(["10": .init(floor: -140, ceiling: -60)], to: defaults)
        let backend = make()
        facade.fire(.radio)
        let saved = BandDbMemory.load(from: defaults)
        let before = dbCalls().count
        facade.state.radio.rx1Hz = 28_074_000
        facade.state.radio.live = LiveReceiver(carrierHz: 7_074_000, mode: "USB")
        facade.fire(.radio)
        backend.send(.setDbRange(floor: -120, ceiling: -30))
        facade.fire(.radio)
        XCTAssertEqual(BandDbMemory.load(from: defaults), saved)
        XCTAssertEqual(dbCalls().count, before + 1, "only the operator's own change")
    }

    func testRangesSurviveARelaunch() {
        BandDbMemory.save(["40": .init(floor: -100, ceiling: -10)], to: defaults)
        _ = make()
        XCTAssertEqual(dbCalls(), [[.setDbMinPref(-100), .setDbMaxPref(-10)]])
    }
}
