import XCTest
@testable import Observatory

/// The controls wired after Milestone 5a: front end, RX low cut, propagation, profiles and rack,
/// captured-profile NR, transmit levels, the wire-inert keying presses and the VFO digit wheel.
final class ControlsWiringTests: XCTestCase {
    private func plan(_ c: RadioCommand, _ e: EngineState = .idle) -> [EngineCall] {
        LiveCommandPlanner.calls(for: c, state: e, vfoLocked: false)
    }

    // MARK: TX filter

    func testTxLowCutClampsAndBandwidthWritesPrefs() {
        XCTAssertEqual(plan(.setTxFilterLow(150)), [.setTxFilterLowPref(150)])
        XCTAssertEqual(plan(.setTxFilterLow(-5)), [.setTxFilterLowPref(0)])
        XCTAssertEqual(plan(.setTxFilterLow(900)), [.setTxFilterLowPref(500)])
        XCTAssertEqual(plan(.setTxBandwidth(2400)), [.setTxBandwidthPref(2400)])
        XCTAssertEqual(plan(.setTxBandwidth(0)), [])
    }

    func testTxBandwidthMenuMapsLabelsToHz() {
        XCTAssertEqual(BandModeColumnContent.txBandwidthOptions(current: "2.7 k"), ["2.1 k", "2.4 k", "2.7 k", "3 k"])
        XCTAssertEqual(BandModeColumnContent.txBandwidthOptions(current: "2.9 k").first, "2.9 k")
        XCTAssertEqual(BandModeColumnContent.txBandwidthHz(forLabel: "2.4 k"), 2400)
        XCTAssertEqual(BandModeColumnContent.txBandwidthHz(forLabel: "3 k"), 3000)
        XCTAssertNil(BandModeColumnContent.txBandwidthHz(forLabel: "2.9 k"))
    }

    func testMockAppliesTheTxFilter() {
        var s = MockRadioBackend.applying(.setTxFilterLow(200), to: .sample)
        XCTAssertEqual(s.filter.txLowHz, 200)
        s = MockRadioBackend.applying(.setTxBandwidth(2400), to: s)
        XCTAssertEqual(s.filter.txBandwidthLabel, "2.4 k")
        XCTAssertEqual(s.filter.txBandwidthHz, 2400)
    }

    // MARK: Keyer strip

    func testKeyerPanelsAreBenchTools() {
        for name in LiveCommandPlanner.keyerPanels {
            XCTAssertTrue(LiveCommandPlanner.benchTools.contains(name))
            XCTAssertTrue(ConsoleAvailability.isDisabled(TopBarView.toolStatus(name, base: .available, txLive: false)))
            XCTAssertEqual(TopBarView.toolStatus(name, base: .available, txLive: true), .available)
        }
    }

    func testKeyerPanelOpensOnlyWhileTxIsLive() {
        var e = EngineState.idle
        e.controls.toolNames = ["Voice Keyer", "CW"]
        XCTAssertEqual(plan(.toggleTool("Voice Keyer"), e), [])
        e.controls.txLive = true
        XCTAssertEqual(plan(.toggleTool("Voice Keyer"), e), [.toggleToolPanel("Voice Keyer")])
        XCTAssertEqual(plan(.toggleTool("CW"), e), [.toggleToolPanel("CW")])
    }

    // MARK: Front end

    func testLNAClampsToTheRadioFamily() {
        XCTAssertEqual(plan(.setLNA(20)), [.setFrontEndDb(20)])
        XCTAssertEqual(plan(.setLNA(60)), [.setFrontEndDb(48)])
        XCTAssertEqual(plan(.setLNA(-30)), [.setFrontEndDb(-12)])
        var p2 = EngineState.idle
        p2.link.p2Running = true
        XCTAssertEqual(plan(.setLNA(40), p2), [.setFrontEndDb(31)])
        XCTAssertEqual(plan(.setLNA(-5), p2), [.setFrontEndDb(0)])
    }

    func testAutoAndInput() {
        XCTAssertEqual(plan(.setAutoLNA(false)), [.setFrontEndAuto(false)])
        XCTAssertEqual(plan(.selectInput("RF1")), [.setRxPort(0)])
        XCTAssertEqual(plan(.selectInput("Alt")), [.setRxPort(2)])
        XCTAssertEqual(plan(.selectInput("Ext")), [])
    }

    func testQuickTogglesAutoSendsAutoLNAAndLNAHasNoCommand() {
        XCTAssertEqual(VFOPanelView.quickToggleCommand(QuickToggle(id: "AUTO", label: "AUTO", isOn: true)),
                       .setAutoLNA(false))
        XCTAssertNil(VFOPanelView.quickToggleCommand(QuickToggle(id: "LNA", label: "LNA +20", isOn: true)))
        XCTAssertNil(VFOPanelView.quickToggleControl("LNA"))
        XCTAssertEqual(VFOPanelView.quickToggleControl("AUTO"), .frontEnd)
    }

    func testNextInputWraps() {
        XCTAssertEqual(VFOPanelView.nextInput(after: "RF1", in: ["RF1", "Alt"]), "Alt")
        XCTAssertEqual(VFOPanelView.nextInput(after: "Alt", in: ["RF1", "Alt"]), "RF1")
        XCTAssertNil(VFOPanelView.nextInput(after: "RF1", in: ["RF1"]))
    }

    // MARK: Filter low cut

    func testFilterLowClampsAndParses() {
        XCTAssertEqual(plan(.setFilterLow(150)), [.setFilterLowPref(150)])
        XCTAssertEqual(plan(.setFilterLow(900)), [.setFilterLowPref(500)])
        XCTAssertEqual(plan(.setFilterLow(-3)), [.setFilterLowPref(0)])
        XCTAssertEqual(BandModeColumnContent.parseHz("150"), 150)
        XCTAssertEqual(BandModeColumnContent.parseHz("150 Hz"), 150)
        XCTAssertEqual(BandModeColumnContent.parseHz(" 99.6hz "), 100)
        XCTAssertNil(BandModeColumnContent.parseHz("abc"))
        XCTAssertNil(BandModeColumnContent.parseHz(nil))
    }

    // MARK: Propagation

    func testPropagationMapsRatingsAndHidesNumbersBeforeTheFirstFetch() {
        var p = EngineState.Propagation()
        p.bands = ["160", "80", "20", "6"]
        p.ratings = [0, 1, 2, 3]
        p.sfi = 143; p.aIndex = 7; p.kIndex = 2
        p.updated = "26 Nov 2026 0400 GMT"
        p.daylight = false

        let before = LiveSnapshotMapper.propagation(p)
        XCTAssertEqual(before.sfi, -1)
        XCTAssertEqual(before.bands.map(\.quality), [.unknown, .unknown, .unknown, .unknown])
        XCTAssertEqual(before.updated, "")

        p.valid = true
        let after = LiveSnapshotMapper.propagation(p)
        XCTAssertEqual([after.sfi, after.aIndex, after.kIndex], [143, 7, 2])
        XCTAssertEqual(after.bands.map(\.band), ["160", "80", "20", "6"])
        XCTAssertEqual(after.bands.map(\.quality), [.unknown, .good, .fair, .poor])
        XCTAssertEqual(after.daylight, false)
        XCTAssertEqual(after.updated, "26 Nov 2026 0400 GMT")
    }

    func testPropagationReachesTheSnapshotAndRefreshPlans() {
        var e = EngineState.idle
        e.propagation.valid = true
        e.propagation.sfi = 120
        e.propagation.bands = ["40"]
        e.propagation.ratings = [1]
        let s = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                            now: Date(timeIntervalSince1970: 0), timeZone: .gmt)
        XCTAssertEqual(s.propagation.sfi, 120)
        XCTAssertEqual(s.propagation.bands, [BandCondition(band: "40", quality: .good)])
        XCTAssertEqual(plan(.refreshPropagation), [.refreshPropagation])
    }

    // MARK: Profiles and rack

    func testVoicesReachTheSnapshotApartFromTheOtherProfiles() {
        var e = EngineState.idle
        e.controls.profileNames = ["4K EQ", "Broadcast", "DX"]
        e.controls.voiceNames = ["Broadcast", "DX"]
        let s = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false, now: Date(timeIntervalSince1970: 0), timeZone: .gmt).session
        XCTAssertEqual(s.voices, ["Broadcast", "DX"])
        XCTAssertEqual(s.profiles, ["4K EQ", "Broadcast", "DX"])
    }

    func testProfilesLoadOnlyKnownNamesAndSaveNeedsAnActiveProfile() {
        var e = EngineState.idle
        e.controls.profileNames = ["Ragchew", "DX"]
        XCTAssertEqual(plan(.loadProfile("DX"), e), [.loadProfile("DX")])
        XCTAssertEqual(plan(.loadProfile("Contest"), e), [])
        XCTAssertEqual(plan(.saveProfile, e), [])
        e.session.profileName = "DX"
        XCTAssertEqual(plan(.saveProfile, e), [.saveProfile])
    }

    func testRackStagesAndTheirSnapshot() {
        for name in ["Speech", "EQ", "Combinator", "Plating", "RX EQ"] {
            XCTAssertEqual(plan(.setRackStage(name, true)), [.setRackStage(name, true)])
        }
        XCTAssertEqual(plan(.setRackStage("Reverb", true)), [])
        var c = EngineState.Controls()
        c.txEqOn = true; c.rxEqOn = true
        XCTAssertEqual(LiveSnapshotMapper.rackOn(c),
                       ["Speech": false, "EQ": true, "Combinator": false, "Plating": false, "RX EQ": true])
    }

    // MARK: Captured-profile NR

    func testNoiseCapture() {
        XCTAssertEqual(plan(.toggleNoiseCapture), [.toggleNoiseCapture])
        XCTAssertEqual(plan(.setNoiseCaptureSeconds(10)), [.setNoiseCaptureSeconds(10)])
        XCTAssertEqual(plan(.setNoiseCaptureSeconds(20)), [])
        XCTAssertEqual(plan(.setNoiseApply(true)), [.setNoiseApply(true)])
        var d = RadioSnapshot.sample.dsp
        XCTAssertEqual(ReceiverColumnContent.captureTitle(d), "Capture noise")
        d.noiseCapturing = true
        d.noiseCaptureProgress = 0.42
        XCTAssertEqual(ReceiverColumnContent.captureTitle(d), "Cancel 42%")
        XCTAssertEqual(ReceiverColumnContent.secondsText(5), "5 s")
    }

    // MARK: Vol rides the TX monitor while keyed

    func testVolumeRidesMonitorOnlyWhileKeyedWithMonitorOn() {
        XCTAssertTrue(ReceiverColumnContent.volumeRidesMonitor(.onAir, monitorTx: true))
        XCTAssertFalse(ReceiverColumnContent.volumeRidesMonitor(.onAir, monitorTx: false),
                       "MON off: nothing to monitor, Vol stays the RX volume")
        for state: TransmitState in [.idle, .requested, .releasing, .blocked("TX inhibited")] {
            XCTAssertFalse(ReceiverColumnContent.volumeRidesMonitor(state, monitorTx: true), "\(state)")
        }
    }

    func testNoiseProfileSaveNeedsACaptureAndAName() {
        var e = EngineState.idle
        XCTAssertEqual(plan(.saveNoiseProfile("40m night"), e), [], "nothing captured yet")
        e.controls.noiseProfileValid = true
        XCTAssertEqual(plan(.saveNoiseProfile("  40m night \n"), e), [.saveNoiseProfile("40m night")])
        XCTAssertEqual(plan(.saveNoiseProfile("   "), e), [])
    }

    func testNoiseProfileLoadOnlyAtTheRadiosRate() {
        var e = EngineState.idle
        e.controls.noiseProfiles = [NoiseProfileChoice(name: "40m", info: "192k · 4096 · 2026-11-20"),
                                    NoiseProfileChoice(name: "20m", info: "96k · 4096 · 2026-11-21",
                                                       rateMatches: false)]
        XCTAssertEqual(plan(.loadNoiseProfile("40m"), e), [.loadNoiseProfile("40m")])
        XCTAssertEqual(plan(.loadNoiseProfile("20m"), e), [], "captured at another rate")
        XCTAssertEqual(plan(.loadNoiseProfile("15m"), e), [], "no such profile")
    }

    func testNoiseProfilesReachTheSnapshot() {
        let joined = NoiseProfileChoice.joined(names: ["40m", "20m", "15m"], infos: ["192k", "96k"],
                                                    rateMatches: [true, false])
        XCTAssertEqual(joined, [NoiseProfileChoice(name: "40m", info: "192k", rateMatches: true),
                                NoiseProfileChoice(name: "20m", info: "96k", rateMatches: false),
                                NoiseProfileChoice(name: "15m", info: "", rateMatches: true)])
        var e = EngineState.idle
        e.controls.noiseProfiles = joined
        e.controls.noiseActiveProfile = "40m"
        let d = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                            now: Date(timeIntervalSince1970: 0), timeZone: .gmt).dsp
        XCTAssertEqual(d.noiseProfiles, joined)
        XCTAssertEqual(d.noiseActiveProfile, "40m")
    }

    func testNoiseProfileChipText() {
        var d = RadioSnapshot.sample.dsp
        XCTAssertEqual(ReceiverColumnContent.profileTitle(d), "Profile")
        d.noiseActiveProfile = "40m night"
        XCTAssertEqual(ReceiverColumnContent.profileTitle(d), "40m night")
        XCTAssertEqual(ReceiverColumnContent.profileRowTitle(NoiseProfileChoice(name: "40m", info: "192k · 4096")),
                       "40m  \u{00B7}  192k · 4096")
        XCTAssertEqual(ReceiverColumnContent.profileRowTitle(NoiseProfileChoice(name: "20m", rateMatches: false)),
                       "20m  (other sample rate)")

        XCTAssertEqual(ReceiverColumnContent.saveStatus(d, .available),
                       .unavailable("Capture noise first, then save it by name"))
        d.noiseProfileValid = true
        XCTAssertEqual(ReceiverColumnContent.saveStatus(d, .available), .available)
        XCTAssertEqual(ReceiverColumnContent.saveStatus(d, .unavailable("offline")), .unavailable("offline"))

        d.noiseProfiles = [NoiseProfileChoice(name: "40m night")]
        XCTAssertEqual(ReceiverColumnContent.replacePrompt("40m night", d), "Replace the profile \u{201C}40m night\u{201D}?")
        XCTAssertNil(ReceiverColumnContent.replacePrompt("20m", d))
    }

    func testMockSavesAndLoadsNoiseProfiles() {
        var s = RadioSnapshot.sample
        s = MockRadioBackend.applying(.saveNoiseProfile("40m"), to: s)
        XCTAssertTrue(s.dsp.noiseProfiles.isEmpty, "nothing captured")
        s.dsp.noiseProfileValid = true
        s = MockRadioBackend.applying(.saveNoiseProfile("40m"), to: s)
        XCTAssertEqual(s.dsp.noiseProfiles.map(\.name), ["40m"])
        XCTAssertEqual(s.dsp.noiseActiveProfile, "40m")
        XCTAssertFalse(s.dsp.noiseProfileValid, "saving uses up the capture, as the engine does")
        s.dsp.noiseActiveProfile = ""
        s = MockRadioBackend.applying(.loadNoiseProfile("40m"), to: s)
        XCTAssertEqual(s.dsp.noiseActiveProfile, "40m")
    }

    // MARK: Transmit

    func testTransmitLevelsClamp() {
        XCTAssertEqual(plan(.setDrive(130)), [.setTxDrivePct(100)])
        XCTAssertEqual(plan(.setTunePower(-1)), [.setTuneDrivePct(0)])
        XCTAssertEqual(plan(.setMicGain(25)), [.setMicGainDb(10)])
        XCTAssertEqual(plan(.setMicGain(.nan)), [])
    }

    /// Every keying press goes to the engine's TxController by its label; the controller, not the
    /// console, decides whether it keys (console TX switch) and always lets a release through.
    func testKeyingPressesGoThroughTheTxController() {
        for press in TransmitPress.allCases {
            XCTAssertEqual(plan(.transmitPress(press)), [.txPress(press.rawValue)])
        }
        XCTAssertEqual(TransmitPress.allCases.map(\.rawValue), ["MOX", "TUN", "2-Tone", "VOX", "PTT down", "PTT up"])
        XCTAssertEqual(plan(.setConsoleTxLive(true)), [.setConsoleTxLive(true)])
        XCTAssertEqual(plan(.setTxProtection(.swrProtect, false)), [.setTxProtection("SWR prot", false)])
        XCTAssertEqual(TxProtection.allCases.map(\.rawValue), ["ATT on TX", "SWR prot", "PA", "PS"])
    }

    /// The WF ID chip arms or disarms the Waterfall ID (Prefs.wfIdEnabled). The engine's
    /// WaterfallIdController keys the burst, through the same key-down gate as every source.
    func testWaterfallIdChipArmsTheEngine() {
        XCTAssertEqual(plan(.setWaterfallIdArmed(true)), [.setWfIdArmed(true)])
        XCTAssertEqual(plan(.setWaterfallIdArmed(false)), [.setWfIdArmed(false)])
        let armed = MockRadioBackend.applying(.setWaterfallIdArmed(true), to: .sample)
        XCTAssertTrue(armed.transmit.wfIdArmed)
        XCTAssertFalse(MockRadioBackend.applying(.setWaterfallIdArmed(false), to: armed).transmit.wfIdArmed)
    }

    func testTxSwitchHelp() {
        XCTAssertEqual(TxLiveSwitch.help(live: false), TransmitDeckView.inertHelp)
        XCTAssertTrue(TxLiveSwitch.help(live: true).hasPrefix("Console TX is on"))
    }

    func testMoxHelpSaysInert() {
        XCTAssertEqual(MOXButton.help(.available, inert: true), TransmitDeckView.inertHelp)
        XCTAssertEqual(MOXButton.help(.available), MOXButton.normalHelp)
    }

    func testMockLogsKeyingWithoutKeying() {
        let s = MockRadioBackend.applying(.transmitPress(.mox), to: .sample)
        XCTAssertEqual(s.transmit.state, RadioSnapshot.sample.transmit.state)
        XCTAssertEqual(s.session.statusMessage, "TX inert: MOX logged, not sent")
    }

    // MARK: VFO digit wheel

    func testDigitPlaces() {
        let places = VFOPanelView.digitPlaces("7.128.500")
        XCTAssertEqual(places.map { $0.char }, Array("7.128.500"))
        XCTAssertEqual(places.map { $0.placeHz },
                       [1_000_000, nil, 100_000, 10_000, 1_000, nil, 100, 10, 1])
        XCTAssertEqual(VFOPanelView.digitPlaces("14.074.000").first?.placeHz, 10_000_000)
    }
}

/// Tools, Apps, the recorder and zero beat (wired after the first controls pass).
final class TopBarExtrasWiringTests: XCTestCase {
    private func plan(_ c: RadioCommand, _ e: EngineState = .idle) -> [EngineCall] {
        LiveCommandPlanner.calls(for: c, state: e, vfoLocked: false)
    }

    private var engine: EngineState {
        var e = EngineState.idle
        e.controls.toolNames = ["Tuner", "QSO", "PureSignal", "Amp"]
        e.controls.appNames = ["FLDigi"]
        e.controls.recorderAvailable = true
        return e
    }

    func testToolsOpenOnlyListedReceiveSidePanels() {
        XCTAssertEqual(plan(.toggleTool("Tuner"), engine), [.toggleToolPanel("Tuner")])
        XCTAssertEqual(plan(.toggleTool("Diversity"), engine), [])
        // The rack chips open their panels through the same path.
        XCTAssertEqual(plan(.toggleTool("Speech"), engine), [.toggleToolPanel("Speech")])
        XCTAssertEqual(plan(.toggleTool("RX EQ"), engine), [.toggleToolPanel("RX EQ")])
        // PureSignal and Amp are transmit-side: they open only while console TX is on.
        XCTAssertEqual(plan(.toggleTool("PureSignal"), engine), [])
        XCTAssertEqual(plan(.toggleTool("Amp"), engine), [])
        var live = engine
        live.controls.txLive = true
        XCTAssertEqual(plan(.toggleTool("PureSignal"), live), [.toggleToolPanel("PureSignal")])
        XCTAssertEqual(TopBarView.toolStatus("PureSignal", base: .available, txLive: false),
                       .unavailable("PureSignal opens while console TX is on (TX switch under MOX)"))
        XCTAssertEqual(TopBarView.toolStatus("PureSignal", base: .available, txLive: true), .available)
        XCTAssertEqual(TopBarView.toolStatus("Tuner", base: .available, txLive: false), .available)
        XCTAssertEqual(TopBarView.toolStatus("Amp", base: .mocked, txLive: false), .mocked)
    }

    func testAppsAndRecorder() {
        XCTAssertEqual(plan(.launchApp("FLDigi"), engine), [.launchApp("FLDigi")])
        XCTAssertEqual(plan(.launchApp("rm"), engine), [])
        XCTAssertEqual(plan(.toggleRecording, engine), [.toggleRecording])
        XCTAssertEqual(plan(.toggleRecording), [])
    }

    /// The pointer's frequency goes to the engine as a distance from the carrier the receiver
    /// hears, RIT and the CW marker counted; the dial has no part in it.
    func testHoverToListenCountsFromTheCarrier() {
        XCTAssertEqual(plan(.setHoverListen(true)), [.setHoverListen(true)])
        XCTAssertEqual(plan(.stopHoverListen(run: 7)), [.stopHoverListen(run: 7)])
        var e = engine
        e.radio.rx1Hz = 7_030_000; e.radio.rx2Hz = 7_040_000; e.radio.markerOffsetHz = 600; e.radio.markerOffsetHzRx2 = -600
        XCTAssertEqual(plan(.startHoverListen(.main, hz: 7_032_600, run: 7), e), [.startHoverListen(rx2: false, offsetHz: 2000, run: 7)])
        XCTAssertEqual(plan(.moveHoverListen(.main, hz: 7_029_600), e), [.moveHoverListen(offsetHz: -1000)])
        e.radio.ritEnabled = true; e.radio.ritHz = 100
        XCTAssertEqual(plan(.startHoverListen(.main, hz: 7_032_600, run: 7), e), [.startHoverListen(rx2: false, offsetHz: 1900, run: 7)])
        XCTAssertEqual(plan(.startHoverListen(.sub, hz: 7_039_900, run: 7), e), [])
        e.radio.subEnabled = true
        XCTAssertEqual(plan(.startHoverListen(.sub, hz: 7_039_900, run: 7), e), [.startHoverListen(rx2: true, offsetHz: 500, run: 7)])
        // Under split the second receiver still hears its own dial, not the transmit one.
        e.radio.splitEnabled = true; e.radio.vfoBHz = 7_100_000
        XCTAssertEqual(plan(.startHoverListen(.sub, hz: 7_039_900, run: 7), e), [.startHoverListen(rx2: true, offsetHz: 500, run: 7)])
        // And back: whose it is that sounds.
        e.display.hoverRun = 7
        XCTAssertEqual(LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false, now: .now, timeZone: .gmt).display.hoverRun, 7)
    }

    func testZeroBeatPlansAndMapsTheNeedle() {
        XCTAssertEqual(plan(.setZeroBeat(true)), [.setZeroBeat(true)])
        var c = EngineState.Controls()
        c.zeroBeatOn = true; c.zeroBeatActive = true; c.zeroBeatValid = true; c.zeroBeatOffsetHz = 250
        let zb = LiveSnapshotMapper.zeroBeat(c)
        XCTAssertEqual(zb.position(), 0.75, accuracy: 1e-9)
        XCTAssertEqual(zb.closeness, .far)
        XCTAssertEqual(ZeroBeatSnapshot(valid: true, offsetHz: -900).position(), 0)
        XCTAssertEqual(ZeroBeatSnapshot(valid: true, offsetHz: 5).closeness, .onBeat)
        XCTAssertEqual(ZeroBeatSnapshot(valid: true, offsetHz: -30).closeness, .close)
        XCTAssertEqual(ZeroBeatSnapshot(valid: false, offsetHz: 30).position(), 0.5)
        XCTAssertEqual(ZeroBeatSnapshot(valid: false).closeness, .unlocked)
        c.zeroBeatOffsetHz = .nan
        XCTAssertEqual(LiveSnapshotMapper.zeroBeat(c).offsetHz, 0)
    }

    func testSessionSnapshotCarriesTheEngineLists() {
        var e = engine
        e.controls.openToolNames = ["QSO"]
        e.controls.recording = true
        e.controls.recordingSeconds = 42
        let s = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                            now: Date(timeIntervalSince1970: 0), timeZone: .gmt).session
        XCTAssertEqual(s.tools, ["Tuner", "QSO", "PureSignal", "Amp"])
        XCTAssertEqual(s.openTools, ["QSO"])
        XCTAssertEqual(s.apps, ["FLDigi"])
        XCTAssertEqual(s.recordingElapsed, 42)
        e.controls.recording = false
        XCTAssertNil(LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                                 now: Date(timeIntervalSince1970: 0), timeZone: .gmt)
            .session.recordingElapsed)
    }

    func testMockTogglesToolsAndRecording() {
        var s = MockRadioBackend.applying(.toggleTool("Tuner"), to: .sample)
        XCTAssertEqual(s.session.openTools, ["Tuner"])
        s = MockRadioBackend.applying(.toggleTool("Tuner"), to: s)
        XCTAssertEqual(s.session.openTools, [])
        XCTAssertEqual(MockRadioBackend.applying(.toggleTool("PureSignal"), to: .sample).session.openTools, [])
        var tx = MockRadioBackend.applying(.setConsoleTxLive(true), to: .sample)
        XCTAssertTrue(tx.transmit.txLive)
        tx = MockRadioBackend.applying(.toggleTool("PureSignal"), to: tx)
        XCTAssertEqual(tx.session.openTools, ["PureSignal"])
        XCTAssertFalse(MockRadioBackend.applying(.setTxProtection(.pa, false), to: tx).transmit.paCapture)
        var r = RadioSnapshot.sample
        r.session.recordingElapsed = nil
        XCTAssertEqual(MockRadioBackend.applying(.toggleRecording, to: r).session.recordingElapsed, 0)
    }

    func testSwrTripShowsAProtLampUntilItClears() {
        var e = engine
        e.controls.swrTripReason = "SWR 3.4:1"
        let tripped = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                                  now: Date(timeIntervalSince1970: 0), timeZone: .gmt).transmit
        XCTAssertEqual(tripped.swrTrip, "SWR 3.4:1")
        let lamp = TransmitProtectionState(tripped).swrChip
        XCTAssertEqual(lamp.title, "PROT")
        XCTAssertEqual(lamp.kind, .hot)
        XCTAssertTrue(lamp.help.contains("SWR 3.4:1"))

        e.controls.swrTripReason = ""
        var clear = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                                now: Date(timeIntervalSince1970: 0), timeZone: .gmt).transmit
        XCTAssertNil(clear.swrTrip)
        clear.swrProtectArmed = true
        XCTAssertEqual(TransmitProtectionState(clear).swrChip.title, "SWR prot")
        XCTAssertEqual(TransmitProtectionState(clear).swrChip.kind, .armed)
        clear.swrProtectArmed = false
        XCTAssertEqual(TransmitProtectionState(clear).swrChip.kind, .plain)
    }

    func testZeroBeatReadoutExplainsEachState() {
        XCTAssertEqual(VFOPanelView.zeroBeatReadout(ZeroBeatSnapshot(on: true, active: false)), "CW/AM/FM")
        XCTAssertEqual(VFOPanelView.zeroBeatReadout(ZeroBeatSnapshot(on: true, active: true, valid: false)), "no carrier")
        XCTAssertEqual(VFOPanelView.zeroBeatReadout(ZeroBeatSnapshot(on: true, active: true, valid: true, offsetHz: 12.4)),
                       "+12 Hz")
        XCTAssertEqual(VFOPanelView.zeroBeatReadout(ZeroBeatSnapshot(on: true, active: true, valid: true, offsetHz: -40)),
                       "-40 Hz")
    }

    func testAgcChipLabelKeepsOneWidth() {
        let widths = Set(AGCMode.allCases.map { VFOPanelView.agcLabel($0).count })
        XCTAssertEqual(widths.count, 1)
        XCTAssertEqual(VFOPanelView.agcLabel(.fast), "AGC FAST")
        XCTAssertEqual(VFOPanelView.agcLabel(.med), "AGC MED ")
    }
}

/// RIT / XIT offsets: the wheel over the readout nudges, right-click clears (Brent 2026-11-27).
final class RitXitOffsetTests: XCTestCase {
    private func plan(_ c: RadioCommand) -> [EngineCall] {
        LiveCommandPlanner.calls(for: c, state: .idle, vfoLocked: false)
    }

    func testNudgesAreRelativeAndClamped() {
        XCTAssertEqual(plan(.nudgeRIT(10)), [.nudgeRitOffsetHz(10)])
        XCTAssertEqual(plan(.nudgeXIT(-100)), [.nudgeXitOffsetHz(-100)])
        XCTAssertEqual(plan(.nudgeRIT(0)), [])
        XCTAssertEqual(plan(.nudgeRIT(50_000)), [.nudgeRitOffsetHz(9_999)])
    }

    func testClearSetsZero() {
        XCTAssertEqual(plan(.clearRIT), [.setRitOffsetHz(0)])
        XCTAssertEqual(plan(.clearXIT), [.setXitOffsetHz(0)])
    }

    func testWheelStepMatchesQt() {
        XCTAssertEqual(VFOPanelView.offsetStepHz(shift: false), 10)
        XCTAssertEqual(VFOPanelView.offsetStepHz(shift: true), 100)
    }

    func testMockMovesAndClearsTheMainOffset() {
        var s = MockRadioBackend.applying(.clearRIT, to: .sample)
        s = MockRadioBackend.applying(.nudgeRIT(30), to: s)
        XCTAssertEqual(s.main.ritOffsetHz, 30)
        s = MockRadioBackend.applying(.nudgeXIT(-20_000), to: s)
        XCTAssertEqual(s.main.xitOffsetHz, -9_999)
        XCTAssertEqual(MockRadioBackend.applying(.clearXIT, to: s).main.xitOffsetHz, 0)
    }
}
