import Foundation

/// Which groups of engine state changed, so the backend re-reads only what it needs.
struct EngineChange: OptionSet, Sendable {
    let rawValue: Int
    static let radio = EngineChange(rawValue: 1 << 0)
    static let dsp = EngineChange(rawValue: 1 << 1)
    static let audio = EngineChange(rawValue: 1 << 2)
    static let meters = EngineChange(rawValue: 1 << 3)
    static let stats = EngineChange(rawValue: 1 << 4)
    static let session = EngineChange(rawValue: 1 << 5)
    /// Spots or the band-plan preferences changed.
    static let overlays = EngineChange(rawValue: 1 << 6)
    /// The solar/propagation feed changed.
    static let propagation = EngineChange(rawValue: 1 << 7)
}

/// One engine call. The command planner turns a `RadioCommand` into a list of these and the
/// facade executes them in order on the main thread.
enum EngineCall: Equatable, Sendable {
    case connect, disconnect
    /// The facade evaluates `HL2Stream::txBlocksJumpFrom`; when it returns true the rest of the
    /// batch is skipped.
    case requireJumpAllowed(fromHz: UInt32, toHz: UInt32)
    case stopTxForBlockedJump
    case setRx1Hz(UInt32), setRx2Hz(UInt32), setVfoBHz(UInt32)
    case setSubEnabled(Bool), setFocusedRx(Int), setSplitEnabled(Bool), setRptActive(Bool)
    case setRitEnabled(Bool), setXitEnabled(Bool), setCtuneEnabled(Bool)
    /// `HL2Stream::setRitOffsetHz` / `setXitOffsetHz` from the live offset plus this delta (the
    /// engine clamps to ±9999 Hz). Relative, so fast wheel ticks never read a stale snapshot.
    case nudgeRitOffsetHz(Int), nudgeXitOffsetHz(Int)
    /// `HL2Stream::setRitOffsetHz` / `setXitOffsetHz`, absolute.
    case setRitOffsetHz(Int), setXitOffsetHz(Int)
    case setMode(String), setModeRx2(String), setRxBandwidth(Int), setRx2Bandwidth(Int)
    case setBwLocked(Bool)
    case recallBand(name: String, defaultHz: UInt32, rx2: Bool)
    /// `GenSlots::recall` / `resetSlot` (slot 1...3).
    case recallGenSlot(Int), resetGenSlot(Int)
    /// `XvtrSlots::tune` / `tuneSub`.
    case tuneTransverter(Int, rx2: Bool)
    /// `TimeStations::cycleNext`, `tuneEntry(station, frequency)` and `resetCycle`.
    case cycleTimeStation
    case tuneTimeStation(station: Int, frequency: Int)
    case resetTimeCycle
    case setAgcMode(String)
    case setDsp(DSPFunction, Bool)
    case setCtuneCenterHz(UInt32)
    case setZoomPref(Double)
    /// `Prefs::setFilterLow` (0...500) and `Prefs::setRxBandwidth` (50...20000) for the current mode.
    case setFilterLowPref(Int), setRxBandwidthPref(Int)
    /// `Prefs::setDbMin` / `setDbMax` / `setDbAuto`; Prefs writes the live RX or TX pair.
    case setDbMinPref(Double), setDbMaxPref(Double), setDbAutoPref(Bool)
    case setScrollStepPref(Int)
    case setRound100Pref(Bool)
    /// `secs`: 0 off, -1 hold, -2 live, above 0 seconds (the engine's `peakHoldSecs`).
    case setPeakPref(enabled: Bool, secs: Double)
    case setSmoothingPref(Int)
    case setBandPlanSegmentsPref(Bool)
    case setShowSpotsPref(Bool)
    /// `SpotStore::setDisplayMax`: the most spot labels shown at once, 0 for no limit.
    case setSpotDisplayMaxPref(Int)
    case setStepPref(ReceiverID, Int)
    /// `SpotStore::activate`: tunes to the spot. The engine guards transmit itself.
    case activateSpot(String)
    case setAfGainDb(Double)
    case setVolume(Double), setVolumeRx2(Double)
    case setMuted(Bool), setMutedRx2(Bool)
    case setBalance(Double)
    case setMonEnabled(Bool), setMonVolume(Double)
    case setAudioOutputDevice(Int)
    case setNbStrength(Double), setLmsStrength(Double), setSquelchThreshold(Double)
    /// `WdspEngine::setAnfStrength`, 0...1.
    case setAnfStrength(Double)
    case setApfGainDb(Double), setBinDepth(Double), setNnrMaskFloorDb(Double)
    case setNrMode(Int), setNnrModel(Int)
    /// `WdspEngine::setAepfEnabled` / `setNpeMethod` (0 OSMS, 1 MCRA).
    case setAepfEnabled(Bool), setNpeMethod(Int)
    case setAgcThreshDb(Double), setAutoAgcThresh(Bool), setAutoAgcMarginDb(Double)
    case addNotch(offsetHz: Double, widthHz: Double)
    case moveNotch(index: Int, offsetHz: Double)
    case setNotchWidth(index: Int, widthHz: Double)
    case removeNotch(index: Int)
    /// The P2 step attenuator on a running P2 session, else `HL2Stream::setLnaGainDb`.
    case setFrontEndDb(Int)
    /// P2 auto step, else `HL2Stream::setAutoLna`.
    case setFrontEndAuto(Bool)
    /// `HL2Stream::setHl2RxPort`: 0 RF1, 2 Alt RX.
    case setRxPort(Int)
    case refreshPropagation
    /// `ProfileManager::loadByUser` / `saveActive`.
    case loadProfile(String), saveProfile
    case setRackStage(String, Bool)
    case toggleNoiseCapture, setNoiseCaptureSeconds(Double), setNoiseApply(Bool)
    /// `WdspEngine::setNoiseStrength` (1...5), `setNoiseFloorDb` (-30...-3), `setNoiseSmoothing`
    /// (0...0.95) and `setNoiseFftSize` (2048, 4096, 8192).
    case setNoiseStrength(Double), setNoiseFloorDb(Double), setNoiseSmoothing(Double), setNoiseFftSize(Int)
    /// `WdspEngine::saveNoiseProfile` / `loadNoiseProfile`.
    case saveNoiseProfile(String), loadNoiseProfile(String)
    /// 0...100 %, written as round(pct*255/100) to `HL2Stream::setTxDriveLevel`.
    case setTxDrivePct(Int)
    /// `Prefs::setTuneDrivePct`.
    case setTuneDrivePct(Int)
    case setMicGainDb(Double)
    /// A keying press through TxController ("MOX", "TUN", "2-Tone", "VOX").
    case txPress(String)
    case setConsoleTxLive(Bool)
    /// `Prefs::setWfIdEnabled`.
    case setWfIdArmed(Bool)
    /// The MCP badge's Stop and Re-arm: `TxGuard::operatorStop` ends MCP's key-down (or releases
    /// whatever is keyed) and blocks MCP transmit until `TxGuard::rearm`. Neither keys.
    case mcpStopTransmit, mcpRearmTransmit
    case setTxProtection(String, Bool)
    /// `Prefs::setTxFilterLow` (0...500) and `Prefs::setTxBandwidth` (current mode family).
    case setTxFilterLowPref(Int), setTxBandwidthPref(Int)
    /// Shows (floating) or hides a host tool dock by its console label.
    case toggleToolPanel(String)
    /// `AppShortcuts::launch` by display name.
    case launchApp(String)
    /// `RecorderEngine::toggle`.
    case toggleRecording
    /// `Prefs::setZeroBeatMarkers` plus `WdspEngine::setZeroBeatEnabled`.
    case setZeroBeat(Bool)
    /// `WdspEngine`'s hover to listen; offsets are from the receiver's carrier.
    case setHoverListen(Bool)
    case startHoverListen(rx2: Bool, offsetHz: Double, run: UInt32), moveHoverListen(offsetHz: Double)
    case stopHoverListen(run: UInt32)
}
