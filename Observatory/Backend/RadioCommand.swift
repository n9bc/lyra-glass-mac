import Foundation

/// A request the console makes of the radio. The backend confirms it by publishing a new
/// snapshot; views never assume the change happened.
enum RadioCommand: Equatable, Sendable {
    case focus(ReceiverID)
    case setSubEnabled(Bool)
    case tune(ReceiverID, deltaHz: Int64)
    case connect
    case disconnect
    case setSplit(Bool)
    /// Split on, transmitting on this carrier.
    case startSplit(txHz: Int64)
    /// FM only: transmit this far from the dial, on a repeater's input; 0 for the dial itself.
    case setRepeater(shiftHz: Int)
    /// A transverter's band, by its slot in `BandSnapshot.transverters`.
    case tuneTransverter(Int)
    case copyAToB
    case copyBToA
    case swapAB
    case setRIT(Bool)
    case setXIT(Bool)
    /// Moves the RIT / XIT offset by this many Hz (the scroll wheel over its readout).
    case nudgeRIT(Int), nudgeXIT(Int)
    /// Sets the RIT / XIT offset back to 0 Hz.
    case clearRIT, clearXIT
    case setCTUN(Bool)
    case setVFOLock(Bool)
    case setMode(ReceiverID, RadioMode)
    case setFilter(ReceiverID, hz: Int)
    case setBandwidthLock(Bool)
    /// The band by the label the console shows: "40" (Ham), "CB", or "49m" (BC).
    case selectBand(String)
    /// Gen tab: recall GEN slot 1...3 onto RX1, or set it back to its default.
    case recallGenSlot(Int), resetGenSlot(Int)
    /// Time tab: tune the next time station in the cycle (the Qt TIME button).
    case cycleTimeStation
    /// Time tab: one station's frequency, by index into `BandSnapshot.timeStations` and its list.
    case tuneTimeStation(station: Int, frequency: Int)
    /// Time tab: the next cycle lands on the first entry again.
    case resetTimeCycle
    case setAGC(AGCMode)
    case setDSP(DSPFunction, Bool)

    // Spectrum and waterfall gestures (map §4). Frequencies are carriers on the display axis, not
    // dial frequencies; the planner converts with the engine's marker offset and RIT.
    case tuneCarrier(ReceiverID, hz: Int64)
    /// Signed wheel notches (positive tunes up) through the sticky-snap rule.
    case wheelTune(ReceiverID, ticks: Int)
    /// CTUN: slide the locked display centre; positive `deltaHz` drags the spectrum right, which lowers the centre.
    case ctunPan(deltaHz: Int64)
    /// CTUN: move the VFO 1:1 with the cursor.
    case grabVfo(deltaHz: Int64)
    /// Middle or option click: focus Main when Sub is focused, else put VFO B (and Sub) here and focus Sub.
    case spectrumFocusToggle(hz: Int64)
    case setZoom(Double)
    /// Dragging a passband edge to `offsetHz` from the display centre. The planner makes it
    /// dial-relative and writes the inner SSB/DIG edge to the filter's low cutoff, any other to
    /// the bandwidth.
    case dragPassbandEdge(PassbandEdge, offsetHz: Double)
    /// The panadapter's manual dB range (the engine writes the live RX or TX pair).
    case setDbRange(floor: Double, ceiling: Double)
    case setDbAuto(Bool)

    // Display toolbar settings. The engine owns them; the snapshot reports them back.
    /// The wheel step in Hz (Prefs `scrollStepHz`).
    case setWheelStep(Int)
    /// Exact tuning: clicks and wheel never go finer than 100 Hz (Prefs `round100`).
    case setExactTuning(Bool)
    case setPeakHold(PeakHoldSetting)
    /// Spectrum averaging on or off; on restores the last non-zero smoothing.
    case setAveraging(Bool)
    /// How much the trace is averaged, 0 (not at all) to 10.
    case setSmoothing(Int)
    case setBandPlanVisible(Bool)
    case setSpotsVisible(Bool)
    /// The most spot labels shown at once (landmarks not counted); 0 = no limit.
    case setSpotMaxLabels(Int)
    /// One receiver's tuning step in Hz (the STEP chip).
    case setTuningStep(ReceiverID, Int)

    // Band plan, landmarks and spots on the axis.
    case activateSpot(call: String)
    /// A watering-hole or beacon label, or a station in the logger: tune to the carrier `hz` in `mode`.
    case tuneLandmark(hz: Int64, mode: String)
    /// A 60 m channel: tune to its QSY frequency in USB.
    case tuneChannel(qsyHz: Int64)

    // Audio. AF gain is one value shared by both receivers; volume and mute are per receiver.
    case setAFGain(Double)
    case setVolume(ReceiverID, Double)
    case setMute(ReceiverID, Bool)
    case setBalance(Double)
    /// Transmit monitor on or off (heard only while keyed).
    case setMonitor(Bool)
    case setMonitorLevel(Double)
    /// An index into `AudioSnapshot.outputDevices` (0 is the HL2 jack).
    case setOutputDevice(Int)

    // DSP and AGC levels. Every one is shared by both receivers (map H13).
    case setDSPLevel(DSPLevel, Double)
    /// 1...4
    case setNRMode(Int)
    /// 0 Standard, 1 Premium.
    case setNNRModel(Int)
    /// EMNR's AEPF anti-musical-noise post-filter.
    case setAEPF(Bool)
    /// EMNR noise-power estimator: 0 OSMS, 1 MCRA.
    case setNPEMethod(Int)
    /// A manual AGC threshold in dBFS. The engine itself releases Auto AGC-T.
    case setAGCThreshold(Double)
    case setAutoAGC(Bool)
    case setAutoAGCMargin(Double)

    // Manual notches. They act on RX1 only (map H13) and are relative to the display centre (H17).
    /// Adds a notch `offsetHz` from the display centre, 200 Hz wide. The engine turns NF on.
    case addNotch(offsetHz: Double)
    /// Indices are those of `DSPSnapshot.notches`; they shift on every removal (H16).
    case moveNotch(index: Int, offsetHz: Double)
    /// Clamped to 10...20000 Hz.
    case setNotchWidth(index: Int, widthHz: Double)
    case removeNotch(index: Int)

    // Front end. On a running Protocol 2 session the value is the step attenuator, else the HL2 LNA.
    case setLNA(Int)
    case setAutoLNA(Bool)
    /// The receive input by the label the console shows ("RF1" or "Alt").
    case selectInput(String)
    /// The receive filter's low cut in Hz (Prefs, 0...500).
    case setFilterLow(Int)

    /// Re-read the solar feed (re-fetches only when the cache is stale).
    case refreshPropagation

    // Profiles and the TX/RX rack stages.
    case loadProfile(String)
    case saveProfile
    /// A rack stage by the name the top bar shows (Speech, EQ, Combinator, Plating, RX EQ).
    case setRackStage(String, Bool)

    // Captured-profile noise reduction (NR-C).
    /// Starts a capture with the chosen length, or cancels the one running.
    case toggleNoiseCapture
    /// 3, 5 or 10 seconds.
    case setNoiseCaptureSeconds(Double)
    case setNoiseApply(Bool)
    /// 2048, 4096 or 8192. A new size drops the capture, the loaded profile and apply.
    case setNoiseFFTSize(Int)
    /// Saves the current capture under a name, replacing a profile of the same name.
    case saveNoiseProfile(String)
    /// Loads a saved profile into the reducer (NR-C applies it while on).
    case loadNoiseProfile(String)

    // Transmit levels. Settings only: none of them keys the transmitter.
    case setDrive(Int)
    case setTunePower(Int)
    case setMicGain(Double)

    /// A press on a control that keys the transmitter. It goes through the engine's TxController,
    /// which keys only while console TX is on (`setConsoleTxLive`); a release always goes through.
    case transmitPress(TransmitPress)
    /// The console's TX switch. On at every launch; off, nothing transmits: not the console, a
    /// program on the Mac, the foot switch or a key in the radio's KEY jack.
    case setConsoleTxLive(Bool)
    /// The WF ID chip: arms the Waterfall ID (`Prefs::setWfIdEnabled`). Armed, the engine sends
    /// the callsign once at once and then every Settings › TX interval, USB or LSB in a ham band
    /// only, each burst through the same key-down gate as MOX. Not saved: off at every launch.
    case setWaterfallIdArmed(Bool)
    /// The MCP badge's Stop: ends an MCP client's key-down (or releases whatever is keyed) and
    /// stops MCP transmit until Re-arm. Never refused, and it only ever unkeys.
    case mcpStopTransmit
    /// The MCP badge's Re-arm: MCP clients may key again (each key-down is still checked).
    case mcpRearmTransmit
    /// A transmit protection toggle (settings; none keys).
    case setTxProtection(TxProtection, Bool)
    /// TX low cut (0...500 Hz) and TX bandwidth (Hz) for the current mode. Settings; none keys.
    case setTxFilterLow(Int)
    case setTxBandwidth(Int)

    // Top bar and VFO extras.
    /// Shows or hides a tool panel by the label the top bar shows (Tuner, QSO, …).
    case toggleTool(String)
    /// Launches an Apps shortcut by its display name.
    case launchApp(String)
    /// Starts or stops the session recorder (receive audio).
    case toggleRecording
    /// Turns the zero-beat indicator on or off.
    case setZeroBeat(Bool)

    // Hover to listen: a receiver's signal at `hz` (a carrier, as a click there) plays while the
    // receivers drop to a low level. The dial stays. A move does nothing once it has ended. Every
    // start has a run of its own; a stop names the one it means, and leaves any later one alone.
    case setHoverListen(Bool)
    case startHoverListen(ReceiverID, hz: Int64, run: UInt32), moveHoverListen(ReceiverID, hz: Int64)
    case stopHoverListen(run: UInt32)
}

/// The deck's protection toggles, by the label the engine takes.
enum TxProtection: String, Equatable, Sendable, CaseIterable {
    case attOnTx = "ATT on TX", swrProtect = "SWR prot", pa = "PA", pureSignal = "PS"
}

/// The deck's keying controls (Milestone 5b plan, "What today's Lyra Mac Edition does").
enum TransmitPress: String, Equatable, Sendable, CaseIterable {
    case mox = "MOX", tune = "TUN", twoTone = "2-Tone", vox = "VOX"
    /// Momentary PTT (the Space bar): down keys, up always unkeys.
    case pttDown = "PTT down", pttUp = "PTT up"
}

/// The continuous DSP levels, one command shape for all of them.
enum DSPLevel: Equatable, Sendable, CaseIterable {
    /// 0...1
    case nb, lms, squelch, anf
    /// 0...24 dB
    case apfGainDb
    /// 0...1
    case binDepth
    /// -50...-10 dB, whole numbers
    case nnrMaskFloorDb
    /// NR-C: strength 1...5, floor -30...-3 dB (whole numbers), smoothing 0...0.95.
    case noiseStrength, noiseFloorDb, noiseSmoothing
}
