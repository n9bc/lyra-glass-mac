import Foundation

/// Turns a console `RadioCommand` into the ordered engine calls that carry it out. Pure: it reads
/// the engine state it is given and decides nothing else. The A/B copy, swap, split and band rules
/// are ported from `TuningPanel.qml` (`assignTx`, `abBlocked`, `bFromHz`, `copyAtoB`, `copyBtoA`,
/// `swapAB`) and `BandPanel.qml` (`goBand`). An empty list means refused or nothing to do.
enum LiveCommandPlanner {
    /// The smoothing averaging turns on with when the engine has not reported one.
    nonisolated static let defaultSmoothing = 5

    /// `lastSmoothing` is the last non-zero smoothing the engine reported, which turning
    /// averaging back on restores (5 when there has been none).
    nonisolated static func calls(for command: RadioCommand, state e: EngineState,
                                  vfoLocked: Bool, lastSmoothing: Int? = nil) -> [EngineCall] {
        let r = e.radio
        switch command {
        case .connect: return [.connect]
        case .disconnect: return [.disconnect]
        case .setVFOLock: return []   // console-only; the backend keeps the flag

        case .focus(let id):
            switch id {
            case .main: return [.setFocusedRx(1)]
            case .sub: return r.subEnabled ? [.setFocusedRx(2)] : []
            }
        case .setSubEnabled(let on): return [.setSubEnabled(on)]

        case .tune(let id, let delta):
            if vfoLocked { return [] }
            switch id {
            case .main: return [.setRx1Hz(moved(r.rx1Hz, by: delta))]
            case .sub:
                if r.splitEnabled { return [.setVfoBHz(moved(r.vfoBHz, by: delta))] }
                if r.subEnabled { return [.setRx2Hz(moved(r.rx2Hz, by: delta))] }
                return []
            }

        case .setSplit(let on):
            if on {
                var plan: [EngineCall] = []
                if r.vfoBHz == 0 {
                    plan.append(.setVfoBHz(clamp(Int64(r.rx1Hz) + Int64(r.splitShiftHz))))
                }
                return plan + [.setSplitEnabled(true)]
            }
            // QML assignTx(false) always refocuses RX1; only needed when focus would be stranded
            // on a receiver that no longer exists.
            return [.setSplitEnabled(false)]
                + (r.focusedRx == 2 && !r.subEnabled ? [.setFocusedRx(1)] : [])

        // The transmit frequency goes first, so split never points at an old VFO B.
        case .startSplit(let hz):
            // An ordinary split from here on, if it was a repeater's.
            return vfoLocked ? [] : (r.rptActive ? [.setRptActive(false)] : [])
                + [.setVfoBHz(clamp(hz &- Int64(r.markerOffsetHz))), .setSplitEnabled(true)]
        case .setRepeater(let shift):
            // As with Split, VFO lock stops a new transmit frequency but not going back to the dial.
            if shift == 0 {
                if Repeater.keyed(e) { return [] }
                return r.rptActive ? Repeater.end(e) : calls(for: .setSplit(false), state: e, vfoLocked: vfoLocked)
            }
            return vfoLocked ? [] : refusedInReplay(r) ?? Repeater.calls(shiftHz: shift, e)

        case .copyAToB: return vfoLocked ? [] : copyAToB(e)
        case .copyBToA: return vfoLocked ? [] : copyBToA(e)
        case .swapAB: return vfoLocked ? [] : swapAB(e)

        case .setRIT(let on): return [.setRitEnabled(on)]
        case .setXIT(let on): return [.setXitEnabled(on)]
        case .nudgeRIT(let hz): return hz == 0 ? [] : [.nudgeRitOffsetHz(Self.clampOffset(hz))]
        case .nudgeXIT(let hz): return hz == 0 ? [] : [.nudgeXitOffsetHz(Self.clampOffset(hz))]
        case .clearRIT: return [.setRitOffsetHz(0)]
        case .clearXIT: return [.setXitOffsetHz(0)]
        case .setCTUN(let on): return [.setCtuneEnabled(on)]

        case .setMode(let id, let mode):
            return [id == .main ? .setMode(mode.rawValue) : .setModeRx2(mode.rawValue)]
        case .setFilter(let id, let hz):
            return [id == .main ? .setRxBandwidth(hz) : .setRx2Bandwidth(hz)]
        case .setBandwidthLock(let on): return [.setBwLocked(on)]

        case .selectBand(let label): return vfoLocked ? [] : selectBand(label, e)
        case .tuneTransverter(let slot):
            guard !vfoLocked, e.transverters.contains(where: { $0.slot == slot }) else { return [] }
            // A band change, so as `selectBand`: never under power, and into the receiver shown focused.
            if e.transmit.txDisplayActive { return [.stopTxForBlockedJump] }
            let sub = LiveSnapshotMapper.focusedReceiver(r) == .sub
            return (r.focusedRx == 2 && !sub ? [.setFocusedRx(1)] : []) + [.tuneTransverter(slot, rx2: sub)]
        // GEN and TIME tune RX1 (the engine refuses a jump the TX band lockout blocks).
        case .recallGenSlot(let slot):
            return vfoLocked || !(1...3).contains(slot) ? [] : [.recallGenSlot(slot)]
        case .resetGenSlot(let slot):
            // Resetting the active slot re-tunes to its default, so the lock holds it.
            guard (1...3).contains(slot), !(vfoLocked && e.genActiveSlot == slot) else { return [] }
            return [.resetGenSlot(slot)]
        case .cycleTimeStation: return vfoLocked || e.timeStations.isEmpty ? [] : [.cycleTimeStation]
        case .tuneTimeStation(let station, let frequency):
            guard !vfoLocked, e.timeStations.indices.contains(station),
                  e.timeStations[station].freqsKhz.indices.contains(frequency) else { return [] }
            return [.tuneTimeStation(station: station, frequency: frequency)]
        case .resetTimeCycle: return [.resetTimeCycle]

        case .setAGC(let mode): return [.setAgcMode(mode.rawValue.lowercased())]
        case .setDSP(let function, let on):
            if function == .nnr && !e.dsp.nnrAvailable { return [] }
            return [.setDsp(function, on)]

        case .tuneCarrier(let id, let hz):
            return vfoLocked ? [] : tuneCarrier(id, hz, r)
        case .wheelTune(let id, let ticks):
            if vfoLocked { return [] }
            guard let carrier = currentCarrier(id, r) else { return [] }
            let d = e.display
            let step = SpectrumGestureModel.effectiveStep(stepHz: d.scrollStepHz, round100: d.round100)
            let next = nextWheelHz(carrier, stepHz: step, ticks: ticks, sticky: d.stickyWheel)
            return tuneCarrier(id, next, r)
        case .ctunPan(let delta):
            return [.setCtuneCenterHz(clamp(Int64(r.ctuneCenterHz) &- delta))]
        case .grabVfo(let delta):
            return vfoLocked ? [] : [.setRx1Hz(moved(r.rx1Hz, by: delta))]
        case .spectrumFocusToggle(let hz):
            if vfoLocked { return [] }
            if panTuneRx(r) == .sub { return [.setFocusedRx(1)] }
            var plan: [EngineCall] = [.setVfoBHz(clamp(hz &- Int64(r.markerOffsetHz)))]
            if r.subEnabled { plan.append(.setRx2Hz(clamp(hz &- Int64(r.markerOffsetHzRx2)))) }
            return plan + [.setFocusedRx(2)]
        case .setZoom(let zoom):
            return [.setZoomPref(min(max(zoom.isNaN ? 1 : zoom, 1), 16))]
        case .dragPassbandEdge(let edge, let offsetHz):
            return passbandEdge(edge, offsetHz: offsetHz, e)
        case .setDbRange(let floor, let ceiling):
            guard floor.isFinite, ceiling.isFinite else { return [] }
            let r = SpectrumGestureModel.clampedDbRange(floor: floor, ceiling: ceiling)
            return [.setDbMinPref(r.floor), .setDbMaxPref(r.ceiling)]
        case .setDbAuto(let on): return [.setDbAutoPref(on)]

        case .setWheelStep(let hz): return [.setScrollStepPref(hz)]
        case .setExactTuning(let on): return [.setRound100Pref(on)]
        case .setPeakHold(let setting):
            switch setting {
            case .off: return [.setPeakPref(enabled: false, secs: 0)]
            case .hold: return [.setPeakPref(enabled: true, secs: -1)]
            case .live: return [.setPeakPref(enabled: true, secs: -2)]
            case .seconds(let s): return [.setPeakPref(enabled: true, secs: s)]
            }
        case .setSmoothing(let amount): return [.setSmoothingPref(min(max(amount, 0), 10))]
        case .setAveraging(let on):
            return [.setSmoothingPref(on ? (lastSmoothing.flatMap { $0 > 0 ? $0 : nil } ?? defaultSmoothing) : 0)]
        case .setBandPlanVisible(let on): return [.setBandPlanSegmentsPref(on)]
        case .setSpotsVisible(let on): return [.setShowSpotsPref(on)]
        case .setSpotMaxLabels(let n): return [.setSpotDisplayMaxPref(max(0, n))]
        case .setTuningStep(let id, let hz): return [.setStepPref(id, hz)]

        case .activateSpot(let call): return vfoLocked ? [] : [.activateSpot(call)]
        case .tuneLandmark(let hz, let mode):
            return vfoLocked ? [] : jump(r, toCarrier: hz, mode: RadioMode(rawValue: mode))
        case .tuneChannel(let qsy):
            return vfoLocked ? [] : jump(r, toCarrier: qsy, mode: .usb)

        case .setAFGain(let db): return [.setAfGainDb(clampAudio(db, 0, 40))]
        case .setVolume(let id, let v):
            let level = clampAudio(v, 0, 1)
            return [id == .main ? .setVolume(level) : .setVolumeRx2(level)]
        case .setMute(let id, let on): return [id == .main ? .setMuted(on) : .setMutedRx2(on)]
        case .setBalance(let v): return [.setBalance(snappedBalance(v))]
        case .setMonitor(let on): return [.setMonEnabled(on)]
        case .setMonitorLevel(let v): return [.setMonVolume(clampAudio(v, 0, 1))]
        case .setOutputDevice(let index): return index >= 0 ? [.setAudioOutputDevice(index)] : []

        case .setDSPLevel(let level, let v): return dspLevel(level, v)
        case .setNRMode(let mode): return [.setNrMode(min(max(mode, 1), 4))]
        case .setNNRModel(let model): return [.setNnrModel(min(max(model, 0), 1))]
        case .setAEPF(let on): return [.setAepfEnabled(on)]
        case .setNPEMethod(let method): return [.setNpeMethod(min(max(method, 0), 1))]
        // Only the threshold: the engine releases Auto AGC-T itself (map section 2).
        case .setAGCThreshold(let db): return finite(db).map { [.setAgcThreshDb(min(max($0, -160), 2))] } ?? []
        case .setAutoAGC(let on): return [.setAutoAgcThresh(on)]
        case .setAutoAGCMargin(let db): return finite(db).map { [.setAutoAgcMarginDb(min(max($0, -30), 30))] } ?? []

        // Notch edits are not tuning, so the VFO lock does not stop them. An index outside the
        // engine's current list is stale (they shift on every removal, H16) and is dropped.
        case .addNotch(let offset):
            return finite(offset).map { [.addNotch(offsetHz: $0, widthHz: NotchModel.defaultWidthHz)] } ?? []
        case .moveNotch(let index, let offset):
            guard e.dsp.notches.indices.contains(index), let v = finite(offset) else { return [] }
            return [.moveNotch(index: index, offsetHz: v)]
        case .setNotchWidth(let index, let width):
            guard e.dsp.notches.indices.contains(index), let v = finite(width) else { return [] }
            return [.setNotchWidth(index: index, widthHz: NotchModel.clampedWidth(v))]
        case .removeNotch(let index):
            return e.dsp.notches.indices.contains(index) ? [.removeNotch(index: index)] : []

        case .setLNA(let db):
            // HL2 LNA -12...48 dB, P2 step attenuator 0...31 dB (`ActiveFrontEndModel`).
            let range = e.link.p2Running ? 0...31 : -12...48
            return [.setFrontEndDb(min(max(db, range.lowerBound), range.upperBound))]
        case .setAutoLNA(let on): return [.setFrontEndAuto(on)]
        case .selectInput(let label):
            switch label {
            case "RF1": return [.setRxPort(0)]
            case "Alt": return [.setRxPort(2)]
            default: return []
            }
        case .setFilterLow(let hz): return [.setFilterLowPref(min(max(hz, 0), 500))]

        case .refreshPropagation: return [.refreshPropagation]

        case .loadProfile(let name):
            return e.controls.profileNames.contains(name) ? [.loadProfile(name)] : []
        case .saveProfile: return e.session.profileName.isEmpty ? [] : [.saveProfile]
        case .setRackStage(let name, let on):
            return rackStages.contains(name) ? [.setRackStage(name, on)] : []

        case .toggleNoiseCapture: return [.toggleNoiseCapture]
        case .setNoiseCaptureSeconds(let s):
            return noiseCaptureLengths.contains(s) ? [.setNoiseCaptureSeconds(s)] : []
        case .setNoiseApply(let on): return [.setNoiseApply(on)]
        // Only a different, offered size: a repeat would still be a no-op in the engine, but a
        // new size wipes the capture and the loaded profile, so nothing else gets through.
        case .setNoiseFFTSize(let size):
            return noiseFftSizes.contains(size) && size != e.controls.noiseFftSize ? [.setNoiseFftSize(size)] : []
        case .saveNoiseProfile(let name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && e.controls.noiseProfileValid ? [.saveNoiseProfile(trimmed)] : []
        case .loadNoiseProfile(let name):
            let loadable = e.controls.noiseProfiles.contains { $0.name == name && $0.rateMatches }
            return loadable ? [.loadNoiseProfile(name)] : []

        case .setDrive(let pct): return [.setTxDrivePct(min(max(pct, 0), 100))]
        case .setTunePower(let pct): return [.setTuneDrivePct(min(max(pct, 0), 100))]
        case .setMicGain(let db): return finite(db).map { [.setMicGainDb(min(max($0, -40), 10))] } ?? []

        case .transmitPress(let press): return [.txPress(press.rawValue)]
        case .setConsoleTxLive(let on): return [.setConsoleTxLive(on)]
        case .setWaterfallIdArmed(let on): return [.setWfIdArmed(on)]
        // A stop is never refused (it only unkeys); a re-arm has nothing to do unless stopped.
        case .mcpStopTransmit: return [.mcpStopTransmit]
        case .mcpRearmTransmit: return e.controls.mcpTxBlocked ? [.mcpRearmTransmit] : []
        case .setTxProtection(let p, let on): return [.setTxProtection(p.rawValue, on)]
        case .setTxFilterLow(let hz): return [.setTxFilterLowPref(min(max(hz, 0), 500))]
        case .setTxBandwidth(let hz): return hz > 0 ? [.setTxBandwidthPref(hz)] : []

        case .toggleTool(let name):
            let listed = e.controls.toolNames.contains(name) || rackStages.contains(name)
            let allowed = !benchTools.contains(name) || e.controls.txLive
            return listed && allowed ? [.toggleToolPanel(name)] : []
        case .launchApp(let name): return e.controls.appNames.contains(name) ? [.launchApp(name)] : []
        case .toggleRecording: return e.controls.recorderAvailable ? [.toggleRecording] : []
        case .setZeroBeat(let on): return [.setZeroBeat(on)]
        case .setHoverListen(let on): return [.setHoverListen(on)]
        case .startHoverListen(let id, let hz, let run):
            return heardCarrier(id, r).map { [.startHoverListen(rx2: id == .sub, offsetHz: Double(hz - $0), run: run)] } ?? []
        case .moveHoverListen(let id, let hz):
            return heardCarrier(id, r).map { [.moveHoverListen(offsetHz: Double(hz - $0))] } ?? []
        case .stopHoverListen(let run): return [.stopHoverListen(run: run)]
        }
    }

    /// Transmit-side tool panels: they open only while console TX is on.
    nonisolated static let benchTools: Set<String> = ["PureSignal", "Amp", "Voice Keyer", "CW"]
    /// The keying panels the transmit deck's keyer strip opens.
    nonisolated static let keyerPanels = ["Voice Keyer", "CW"]

    /// The rack stages the top bar toggles, by the names it shows.
    nonisolated static let rackStages = ["Speech", "EQ", "Combinator", "Plating", "RX EQ"]
    /// The capture lengths the engine offers (`WdspEngine::setNoiseCaptureSeconds`).
    nonisolated static let noiseCaptureLengths: [Double] = [3, 5, 10]
    /// The NR-C FFT sizes the engine offers (`WdspEngine::setNoiseFftSize`).
    nonisolated static let noiseFftSizes = [2048, 4096, 8192]
    /// NR-C tuning ranges (`WdspEngine::setNoiseStrength` / `setNoiseFloorDb` / `setNoiseSmoothing`).
    nonisolated static let noiseStrengthRange = 1.0...5.0
    nonisolated static let noiseFloorRange = -30.0 ... -3.0
    nonisolated static let noiseSmoothingRange = 0.0...0.95
    /// `v` held inside `range`.
    nonisolated static func clamp(_ v: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(v, range.lowerBound), range.upperBound)
    }


    // MARK: - DSP levels

    private nonisolated static func finite(_ v: Double) -> Double? { v.isFinite ? v : nil }

    /// Clamps to the engine's range (map section 2). A NaN or infinity is never written.
    private nonisolated static func dspLevel(_ level: DSPLevel, _ raw: Double) -> [EngineCall] {
        guard let v = finite(raw) else { return [] }
        func unit() -> Double { min(max(v, 0), 1) }
        switch level {
        case .nb: return [.setNbStrength(unit())]
        case .lms: return [.setLmsStrength(unit())]
        case .anf: return [.setAnfStrength(unit())]
        case .squelch: return [.setSquelchThreshold(unit())]
        case .binDepth: return [.setBinDepth(unit())]
        case .apfGainDb: return [.setApfGainDb(min(max(v, 0), 24))]
        case .nnrMaskFloorDb: return [.setNnrMaskFloorDb(min(max(v.rounded(), -50), -10))]
        case .noiseStrength: return [.setNoiseStrength(clamp(v, noiseStrengthRange))]
        case .noiseFloorDb: return [.setNoiseFloorDb(clamp(v.rounded(), noiseFloorRange))]
        case .noiseSmoothing: return [.setNoiseSmoothing(clamp(v, noiseSmoothingRange))]
        }
    }

    // MARK: - Audio

    /// Clamps to the engine's range; NaN becomes the low end.
    /// QML passband-edge drag: `off` is dial-relative, so the CTUN dial offset comes off. The inner
    /// edge of an SSB or digital mode sets the low cutoff (0...500), any other edge the bandwidth.
    private nonisolated static func passbandEdge(_ edge: PassbandEdge, offsetHz: Double,
                                                 _ e: EngineState) -> [EngineCall] {
        guard offsetHz.isFinite else { return [] }
        let r = e.radio
        let dialOff = r.ctuneEnabled ? Double(Int64(r.rx1Hz) - Int64(r.ctuneCenterHz)) : 0
        let off = offsetHz - dialOff
        let mode = e.filter.mode
        let lsb = mode == "LSB" || mode == "DIGL"
        if lsb || mode == "USB" || mode == "DIGU" {
            let inner = lsb ? edge == .high : edge == .low
            if inner { return [.setFilterLowPref(Int(min(max(abs(off).rounded(), 0), 500)))] }
        }
        let pitch = r.markerOffsetHz == 0 ? 600 : abs(r.markerOffsetHz)
        return [.setRxBandwidthPref(SpectrumGestureModel.bandwidthForEdge(off, mode: mode, cwPitchHz: pitch))]
    }

    private nonisolated static func clampAudio(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        v.isNaN ? lo : min(max(v, lo), hi)
    }

    /// The QML balance policy (`AudioPanel.qml`): within 0.06 of centre snaps to centre.
    private nonisolated static func snappedBalance(_ v: Double) -> Double {
        let b = clampAudio(v, -1, 1)
        return abs(b) < 0.06 ? 0 : b
    }

    // MARK: - Spectrum gestures

    /// The carrier a display click or wheel acts on, converted to the dial the engine tunes
    /// (QML `tuneCarrier` / `applyWheelCarrier`): Main subtracts the CW marker offset and RIT,
    /// Sub tunes VFO B under split, else RX2 minus its marker offset. Empty when Sub has nothing to tune.
    private nonisolated static func tuneCarrier(_ id: ReceiverID, _ carrier: Int64,
                                                _ r: EngineState.Radio) -> [EngineCall] {
        switch id {
        case .main:
            let rit = r.ritEnabled ? Int64(r.ritHz) : 0
            return [.setRx1Hz(clamp(carrier &- Int64(r.markerOffsetHz) &- rit))]
        case .sub:
            if r.splitEnabled { return [.setVfoBHz(clamp(carrier &- Int64(r.markerOffsetHz)))] }
            if r.subEnabled { return [.setRx2Hz(clamp(carrier &- Int64(r.markerOffsetHzRx2)))] }
            return []
        }
    }

    /// The tuned receiver's carrier (QML `currentCarrierHz`), nil when Sub has nothing to tune.
    private nonisolated static func currentCarrier(_ id: ReceiverID, _ r: EngineState.Radio) -> Int64? {
        switch id {
        case .main:
            return Int64(r.rx1Hz) + Int64(r.markerOffsetHz) + (r.ritEnabled ? Int64(r.ritHz) : 0)
        case .sub:
            if r.splitEnabled { return r.vfoBCarrierHz }
            if r.subEnabled { return Int64(r.rx2Hz) + Int64(r.markerOffsetHzRx2) }
            return nil
        }
    }

    /// The carrier a receiver hears now. Under split `currentCarrier(.sub)` is the transmit one.
    private nonisolated static func heardCarrier(_ id: ReceiverID, _ r: EngineState.Radio) -> Int64? {
        if id == .main { return currentCarrier(.main, r) }
        return r.subEnabled ? Int64(r.rx2Hz) + Int64(r.markerOffsetHzRx2) : nil
    }

    private nonisolated static func panTuneRx(_ r: EngineState.Radio) -> ReceiverID {
        SpectrumGestureModel.tuneReceiver(subEnabled: r.subEnabled, splitEnabled: r.splitEnabled,
                                          focusedRx: r.focusedRx)
    }

    private nonisolated static func nextWheelHz(_ hz: Int64, stepHz: Int, ticks: Int, sticky: Bool) -> Int64 {
        SpectrumGestureModel.nextWheelHz(hz, stepHz: stepHz, ticks: ticks, sticky: sticky)
    }

    // MARK: - A/B rules

    /// VFO B's dial frequency (QML `bFromHz`): RX2 under Sub without split, else VFO B. The jump
    /// guards compare dial frequencies; the CW marker offset is display-only.
    private nonisolated static func bDial(_ r: EngineState.Radio) -> UInt32 {
        r.subEnabled && !r.splitEnabled ? r.rx2Hz : r.vfoBHz
    }

    /// B only counts as live (and so can be blocked) in split or with Sub on.
    private nonisolated static func bIsLive(_ r: EngineState.Radio) -> Bool {
        r.splitEnabled || r.subEnabled
    }

    /// While the band replays the engine refuses to move VFO B, and tells the operator. Asking for just that
    /// keeps the rest of the copy, RX2's mode and filter, from going ahead without it.
    private nonisolated static func refusedInReplay(_ r: EngineState.Radio) -> [EngineCall]? {
        r.replaying ? [.setVfoBHz(r.rx1Hz)] : nil
    }

    private nonisolated static func copyAToB(_ e: EngineState) -> [EngineCall] {
        let r = e.radio
        if let refused = refusedInReplay(r) { return refused }
        var plan: [EngineCall] = []
        if bIsLive(r) { plan.append(.requireJumpAllowed(fromHz: bDial(r), toHz: r.rx1Hz)) }
        if r.splitEnabled { plan.append(.setRptActive(false)) }
        plan.append(r.subEnabled && !r.splitEnabled ? .setRx2Hz(r.rx1Hz) : .setVfoBHz(r.rx1Hz))
        if r.subEnabled {
            plan += [.setModeRx2(e.filter.mode), .setRx2Bandwidth(e.filter.rxBandwidth)]
        }
        return plan
    }

    private nonisolated static func copyBToA(_ e: EngineState) -> [EngineCall] {
        let r = e.radio
        let b = bDial(r)
        var plan: [EngineCall] = [.requireJumpAllowed(fromHz: r.rx1Hz, toHz: b)]
        if r.splitEnabled { plan.append(.setRptActive(false)) }
        plan.append(.setRx1Hz(b))
        if r.subEnabled {
            plan += [.setMode(e.filter.modeRx2), .setRxBandwidth(e.filter.rx2Bandwidth)]
        }
        return plan
    }

    private nonisolated static func swapAB(_ e: EngineState) -> [EngineCall] {
        let r = e.radio
        if let refused = refusedInReplay(r) { return refused }
        let a = r.rx1Hz, b = bDial(r)
        var plan: [EngineCall] = [.requireJumpAllowed(fromHz: a, toHz: b)]
        if bIsLive(r) { plan.append(.requireJumpAllowed(fromHz: bDial(r), toHz: a)) }
        if r.splitEnabled { plan.append(.setRptActive(false)) }
        plan.append(r.subEnabled && !r.splitEnabled ? .setRx2Hz(a) : .setVfoBHz(a))
        plan.append(.setRx1Hz(b))
        if r.subEnabled {
            plan += [.setMode(e.filter.modeRx2), .setModeRx2(e.filter.mode),
                     .setRxBandwidth(e.filter.rx2Bandwidth), .setRx2Bandwidth(e.filter.rxBandwidth)]
        }
        return plan
    }

    // MARK: - Band memory

    private nonisolated static func selectBand(_ label: String, _ e: EngineState) -> [EngineCall] {
        // A band change retunes filters and PA band, never under power: un-key and stop.
        if e.transmit.txDisplayActive { return [.stopTxForBlockedJump] }
        // Ham and CB labels ("40", "CB") never collide with broadcast ones ("41m").
        guard let band = (e.bands + e.broadcastBands)
            .first(where: { LiveSnapshotMapper.bandLabel($0.name) == label })
        else { return [] }
        let r = e.radio
        if LiveSnapshotMapper.focusedReceiver(r) == .sub {
            return [.recallBand(name: band.name, defaultHz: band.defaultHz, rx2: true)]
        }
        // The console shows Main focused, so the click acts on Main. Engine focus left on VFO B
        // (split kept it when Sub went off) is brought back to RX1 so the layers agree and the
        // hardware wheel tunes what the console shows focused.
        let refocus: [EngineCall] = r.focusedRx == 2 ? [.setFocusedRx(1)] : []
        return refocus + [.recallBand(name: band.name, defaultHz: band.defaultHz, rx2: false)]
    }

    // MARK: - Arithmetic

    /// The engine's RIT / XIT range, ±9999 Hz (`HL2Stream::setRitOffsetHz`).
    nonisolated static let offsetLimitHz = 9_999

    nonisolated static func clampOffset(_ hz: Int) -> Int { min(max(hz, -offsetLimitHz), offsetLimitHz) }

    private nonisolated static func moved(_ hz: UInt32, by delta: Int64) -> UInt32 {
        clamp(Int64(hz) &+ delta)
    }

    /// A guarded Main jump to a listed frequency; a blocked guard skips the mode and the retune.
    /// An unknown mode is left alone rather than sent to the engine. A listed frequency is where the
    /// station is, so in CW the dial goes the pitch to one side of it, as a click on a spot does.
    private nonisolated static func jump(_ r: EngineState.Radio, toCarrier hz: Int64,
                                         mode: RadioMode?) -> [EngineCall] {
        let target = clamp(hz &- Int64(mode.map(r.markerOffset(in:)) ?? r.markerOffsetHz))
        var plan: [EngineCall] = [.requireJumpAllowed(fromHz: r.rx1Hz, toHz: target)]
        if let mode { plan.append(.setMode(mode.rawValue)) }
        plan.append(.setRx1Hz(target))
        return plan
    }

    private nonisolated static func clamp(_ v: Int64) -> UInt32 {
        UInt32(max(0, min(v, Int64(UInt32.max))))
    }
}
