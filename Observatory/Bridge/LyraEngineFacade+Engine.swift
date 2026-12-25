#if LYRA_BRIDGE
// Compiled only in the CMake build, where the bridging header exposes LyraEngineFacade.
// The Console category (src/bridge/LyraEngineFacadeConsole.mm) reads the engine live and
// carries out each call; this file only translates between it and the Swift types.
import Foundation

extension LyraEngineFacade: EngineFacade {
    func readMeterCard(after last: MeterCardReading) -> MeterCardReading? {
        MeterCardReading.tick(after: last, performAction("meterCard.levels", argument: nil)) { performAction("meterCard.reading", argument: nil) }
    }

    func readState(includingDisplay: Bool) -> EngineState {
        var e = EngineState()

        let r = consoleRadio()
        e.radio = EngineState.Radio(
            rx1Hz: r.rx1Hz, markerOffsetHz: r.markerOffsetHz, rx2Hz: r.rx2Hz,
            markerOffsetHzRx2: r.markerOffsetHzRx2, vfoBHz: r.vfoBHz,
            subEnabled: r.subEnabled, splitEnabled: r.splitEnabled, focusedRx: r.focusedRx,
            ritEnabled: r.ritEnabled, ritHz: r.ritHz, xitEnabled: r.xitEnabled, xitHz: r.xitHz,
            ctuneEnabled: r.ctuneEnabled, ctuneCenterHz: r.ctuneCenterHz,
            splitShiftHz: r.splitShiftHz, live: r.replaying ? LiveReceiver(
                carrierHz: r.liveCarrierHz, mode: r.liveMode, mainMode: r.liveMainMode, mainFilterHz: r.liveMainFilterHz,
                mainCarrierHz: r.liveMainCarrierHz) : nil,
            cwPitchHz: r.cwPitchHz, rptActive: r.rptActive)
        // Not on a meter tick: `readMeterCard` has the levels then, and only where there is a card.
        if includingDisplay {
            e.transverters = performAction("xvtr.bands", argument: nil)?.listValue.compactMap(Transverter.init) ?? []
            e.meterCard = MeterCardReading(performAction("meterCard.reading", argument: nil))
        }

        let f = consoleFilter()
        e.filter = EngineState.Filter(
            mode: f.mode, modeRx2: f.modeRx2, rxBandwidth: f.rxBandwidth,
            rx2Bandwidth: f.rx2Bandwidth, stepHz: f.stepHz, stepHzRx2: f.stepHzRx2,
            filterLowHz: f.filterLowHz, txFilterLowHz: f.txFilterLowHz,
            txBandwidthHz: f.txBandwidthHz, bwLocked: f.bwLocked)

        let d = consoleDsp()
        // Passed through as reported: agcMaxGainDb is NaN whenever the engine is not running,
        // and the mapper turns NaN into "not reported" itself.
        e.dsp = EngineState.DSP(
            agcMode: d.agcMode, agcThreshDb: d.agcThreshDb, agcMaxGainDb: d.agcMaxGainDb,
            nbEnabled: d.nbEnabled, nbStrength: d.nbStrength,
            binEnabled: d.binEnabled,
            nrEnabled: d.nrEnabled, nrMode: d.nrMode, nnrEnabled: d.nnrEnabled,
            nnrAvailable: d.nnrAvailable, anfEnabled: d.anfEnabled, lmsEnabled: d.lmsEnabled,
            squelchEnabled: d.squelchEnabled, apfEnabled: d.apfEnabled,
            notchEnabled: d.notchEnabled,
            notches: notches().map { NotchInfo(offsetHz: $0.offsetHz, widthHz: $0.widthHz, active: $0.active) },
            lmsStrength: d.lmsStrength, squelchThreshold: d.squelchThreshold, apfGainDb: d.apfGainDb,
            binDepth: d.binDepth, nnrMaskFloorDb: d.nnrMaskFloorDb, autoAgcMarginDb: d.autoAgcMarginDb,
            nnrModel: d.nnrModel, autoAgcThresh: d.autoAgcThresh,
            anfStrength: d.anfStrength, snbEnabled: d.snbEnabled,
            aepfEnabled: d.aepfEnabled, npeMethod: d.npeMethod)

        let fe = consoleFrontEnd()
        e.frontEnd = EngineState.FrontEnd(
            lnaDb: fe.lnaDb, autoLna: fe.autoLna, adcOverload: fe.adcOverload,
            adcOverloadTier: fe.adcOverloadTier, rxPort: fe.rxPort)

        let a = consoleAudio()
        e.audio = EngineState.Audio(
            afGainDb: a.afGainDb, volume: a.volume, muted: a.muted, volumeRx2: a.volumeRx2,
            mutedRx2: a.mutedRx2, balance: a.balance, monEnabled: a.monEnabled,
            monVolume: a.monVolume, outputDevice: a.outputDevice, outputDevices: a.outputDevices,
            outputDeviceIndex: a.outputDeviceIndex)

        let m = consoleMeters()
        e.meters = EngineState.Meters(
            sMeterDbm: m.sMeterDbm, sMeterDbmRx2: m.sMeterDbmRx2, snrDb: m.snrDb,
            sampleRateHz: m.sampleRateHz)
        if includingDisplay { e.display = Self.display(from: consoleDisplay()) }

        // The 11 m / CB chip follows the amateur bands while Prefs.cbBandEnabled is on.
        e.bands = (amateurBands() + consoleCbBands()).compactMap(Self.band(from:))
        e.broadcastBands = consoleBroadcastBands().compactMap(Self.band(from:))
        e.genSlots = consoleGenSlots().map {
            EngineGenSlot(slot: $0.slot, hz: Self.hz($0.hz), mode: $0.mode, label: $0.label)
        }
        e.genActiveSlot = consoleGenActiveSlot()
        e.timeStations = consoleTimeStations().map {
            EngineTimeStation(id: $0.stationId, name: $0.name, mode: $0.mode,
                              freqsKhz: $0.freqsKhz.map(\.intValue))
        }

        let t = consoleTelemetry()
        e.telemetry = EngineState.Telemetry(tempC: t.tempC, supplyV: t.supplyV,
                                            paCurrentA: t.paCurrentA)

        let x = consoleTransmit()
        e.transmit = EngineState.Transmit(
            moxActive: x.moxActive, txDisplayActive: x.txDisplayActive, txInhibit: x.txInhibit,
            driveRaw: x.driveRaw, tuneDrivePct: x.tuneDrivePct, micGainDb: x.micGainDb,
            vox: x.vox, wfIdArmed: x.wfIdArmed, attOnTx: x.attOnTx, swrProtect: x.swrProtect, psArmed: x.psArmed,
            psFeedback: x.psFeedback, fwdPowerW: x.fwdPowerW, ratedPowerW: x.ratedPowerW, swr: x.swr, alcDb: x.alcDb,
            micLevelDb: x.micLevelDb)
        let w = consoleTxBandWarning()
        e.transmit.bandWarning = w.out ? TxBandWarning(title: w.title, detail: w.detail) : nil
        let em = consoleTxEmission()
        e.transmit.emissionLowOffsetHz = em.lowOffsetHz
        e.transmit.emissionHighOffsetHz = em.highOffsetHz

        let s = consoleSession()
        e.session = EngineState.Session(profileName: s.profileName,
                                        profileModified: s.profileModified,
                                        statusMessage: s.statusMessage)

        let l = consoleLink()
        e.link = EngineState.Link(
            running: l.running, p2Running: l.p2Running, isP2Rig: l.isP2Rig,
            datagramsPerSec: l.datagramsPerSec, targetIp: l.targetIp, savedIp: l.savedIp,
            rigLabel: l.rigLabel, firmware: l.firmware,
            autoConnectOnLaunch: l.autoConnectOnLaunch)

        let p = consolePropagation()
        e.propagation = EngineState.Propagation(
            valid: p.valid, daylight: p.daylight, sfi: p.sfi, aIndex: p.aIndex, kIndex: p.kIndex,
            bands: p.bands, ratings: p.ratings.map(\.intValue), updated: p.updated, error: p.error)

        let c = consoleControls()
        e.controls = EngineState.Controls(
            profileNames: c.profileNames, voiceNames: c.voiceNames, speechOn: c.speechOn, txEqOn: c.txEqOn,
            combinatorOn: c.combinatorOn, plateOn: c.plateOn, rxEqOn: c.rxEqOn,
            rxEqAvailable: c.rxEqAvailable, noiseCapturing: c.noiseCapturing,
            noiseCaptureProgress: c.noiseCaptureProgress, noiseProfileValid: c.noiseProfileValid,
            noiseApplyEnabled: c.noiseApplyEnabled, noiseCaptureSeconds: c.noiseCaptureSeconds,
            noiseStrength: c.noiseStrength, noiseFloorDb: c.noiseFloorDb, noiseSmoothing: c.noiseSmoothing,
            noiseFftSize: c.noiseFftSize,
            noiseProfiles: NoiseProfileChoice.joined(names: c.noiseProfileNames, infos: c.noiseProfileInfos,
                                                         rateMatches: c.noiseProfileRateMatches.map(\.boolValue)),
            noiseActiveProfile: c.noiseActiveProfile,
            toolNames: NativePanels.mergeTools(c.toolNames),
            openToolNames: NativePanels.mergeOpen(qt: c.openToolNames, native: NativePanels.shared.openNames),
            appNames: c.appNames,
            recorderAvailable: c.recorderAvailable, recording: c.recording,
            recordingSeconds: c.recordingSeconds,
            zeroBeatOn: c.zeroBeatOn, zeroBeatActive: c.zeroBeatActive, zeroBeatValid: c.zeroBeatValid,
            zeroBeatOffsetHz: c.zeroBeatOffsetHz, txLive: c.txLive, paEnabled: c.paEnabled,
            swrTripReason: c.swrTripReason, keyRefusedText: c.keyRefusedText, keyRefusedByKey: c.keyRefusedByKey,
            refusedPresses: c.refusedPresses, cwStopText: c.cwStopText,
            spaceBarPtt: c.spaceBarPtt,
            mcpRunning: c.mcpRunning, mcpAllowTransmit: c.mcpAllowTransmit, mcpTxKeyed: c.mcpTxKeyed,
            mcpTxOnAir: c.mcpTxOnAir, mcpTxKind: c.mcpTxKind, mcpTxSecondsLeft: c.mcpTxSecondsLeft,
            mcpTxBlocked: c.mcpTxBlocked, mcpTxBlockReason: c.mcpTxBlockReason,
            mcpLastClient: c.mcpLastClient)
        return e
    }

    func observe(_ onChange: @escaping @MainActor (EngineChange) -> Void) {
        // The facade invokes this block on the main thread (Qt signals).
        setConsoleChangeCallback { change in
            MainActor.assumeIsolated { onChange(EngineChange(rawValue: change.rawValue)) }
        }
    }

    /// Runs the batch in order and stops at the first jump guard that reports blocked.
    func perform(_ calls: [EngineCall]) {
        for call in calls {
            switch call {
            case .connect: connectRadio()
            case .disconnect: disconnectRadio()
            case .requireJumpAllowed(let from, let to):
                if !requireJumpAllowed(fromHz: from, toHz: to) { return }
            case .stopTxForBlockedJump: stopTxForBlockedJump()
            case .setRx1Hz(let hz): setRx1FreqHz(hz)
            case .setRx2Hz(let hz): setRx2FreqHz(hz)
            case .setVfoBHz(let hz): setVfoBHz(hz)
            case .setSubEnabled(let on): setSubEnabled(on)
            case .setFocusedRx(let rx): setFocusedRx(rx)
            case .setSplitEnabled(let on): setSplitEnabled(on)
            case .setRptActive(let on): setRptActive(on)
            case .setRitEnabled(let on): setRitEnabled(on)
            case .setXitEnabled(let on): setXitEnabled(on)
            case .nudgeRitOffsetHz(let hz): nudgeRitOffsetHz(hz)
            case .nudgeXitOffsetHz(let hz): nudgeXitOffsetHz(hz)
            case .setRitOffsetHz(let hz): setRitOffsetHz(hz)
            case .setXitOffsetHz(let hz): setXitOffsetHz(hz)
            case .setCtuneEnabled(let on): setCtuneEnabled(on)
            case .setMode(let mode): setReceiverMode(mode)
            case .setModeRx2(let mode): setReceiverModeRx2(mode)
            case .setRxBandwidth(let hz): setRxBandwidth(hz)
            case .setRx2Bandwidth(let hz): setRx2Bandwidth(hz)
            case .setBwLocked(let on): setBwLocked(on)
            case .recallBand(let name, let defaultHz, let rx2):
                recallBand(name, defaultHz: defaultHz, rx2: rx2)
            case .recallGenSlot(let slot): recallGenSlot(slot)
            case .resetGenSlot(let slot): resetGenSlot(slot)
            case .tuneTransverter(let slot, let rx2): performAction("xvtr.tune", argument: .map(["index": .int(slot), "sub": .bool(rx2)]))
            case .cycleTimeStation: cycleTimeStation()
            case .tuneTimeStation(let station, let frequency): tuneTimeStation(station, frequency: frequency)
            case .resetTimeCycle: resetTimeCycle()
            case .setAgcMode(let mode): setAgcMode(mode)
            case .setDsp(let function, let on): setDspFunction(function.rawValue, enabled: on)
            case .setCtuneCenterHz(let hz): setCtuneCenter(hz)
            case .setZoomPref(let zoom): setZoomPreference(zoom)
            case .setFilterLowPref(let hz): writeFilterLowPref(hz)
            case .setRxBandwidthPref(let hz): writeRxBandwidthPref(hz)
            case .setDbMinPref(let db): writeDbMinPref(db)
            case .setDbMaxPref(let db): writeDbMaxPref(db)
            case .setDbAutoPref(let on): writeDbAutoPref(on)
            case .setScrollStepPref(let hz): setScrollStepPreference(hz)
            case .setRound100Pref(let on): setRound100Preference(on)
            case .setPeakPref(let enabled, let secs): setPeakPreference(enabled: enabled, secs: secs)
            case .setSmoothingPref(let value): setSmoothingPreference(value)
            case .setBandPlanSegmentsPref(let on): setBandPlanSegmentsPreference(on)
            case .setShowSpotsPref(let on): setShowSpotsPreference(on)
            case .setSpotDisplayMaxPref(let n): setSpotDisplayMaxPreference(n)
            case .setStepPref(let id, let hz): setStepPreference(id, hz: hz)
            case .activateSpot(let call): activateSpot(call)
            case .setAfGainDb(let db): setAfGainDb(db)
            case .setVolume(let v): setVolume(v)
            case .setVolumeRx2(let v): setVolumeRx2(v)
            case .setMuted(let on): setMuted(on)
            case .setMutedRx2(let on): setMutedRx2(on)
            case .setBalance(let v): setBalance(v)
            case .setMonEnabled(let on): setMonEnabled(on)
            case .setMonVolume(let v): setMonVolume(v)
            case .setAudioOutputDevice(let index): setAudioOutputDevice(index)
            case .setNbStrength(let v): setNbStrength(v)
            case .setLmsStrength(let v): setLmsStrength(v)
            case .setAnfStrength(let v): setAnfStrength(v)
            case .setSquelchThreshold(let v): setSquelchThreshold(v)
            case .setApfGainDb(let v): setApfGainDb(v)
            case .setBinDepth(let v): setBinDepth(v)
            case .setNnrMaskFloorDb(let v): setNnrMaskFloorDb(v)
            case .setNrMode(let v): setNrMode(v)
            case .setAepfEnabled(let on): setAepfEnabled(on)
            case .setNpeMethod(let v): setNpeMethod(v)
            case .setNnrModel(let v): setNnrModel(v)
            case .setAgcThreshDb(let v): setAgcThreshDb(v)
            case .setAutoAgcThresh(let on): setAutoAgcThresh(on)
            case .setAutoAgcMarginDb(let v): setAutoAgcMarginDb(v)
            case .addNotch(let offset, let width): addNotch(offset, width: width)
            case .moveNotch(let index, let offset): moveNotch(index, offset: offset)
            case .setNotchWidth(let index, let width): setNotchWidth(index, width: width)
            case .removeNotch(let index): removeNotch(index)
            case .setFrontEndDb(let db): setFrontEndValueDb(db)
            case .setFrontEndAuto(let on): setFrontEndAuto(on)
            case .setRxPort(let port): setRxInputPort(port)
            case .refreshPropagation: refreshPropagation()
            case .loadProfile(let name): loadProfileNamed(name)
            case .saveProfile: saveActiveProfile()
            case .setRackStage(let name, let on): setRackStage(name, enabled: on)
            case .toggleNoiseCapture: toggleNoiseCapture()
            case .setNoiseCaptureSeconds(let s): setNoiseCaptureSeconds(s)
            case .setNoiseApply(let on): setNoiseApply(on)
            case .setNoiseStrength(let v): setNoiseStrength(v)
            case .setNoiseFloorDb(let v): setNoiseFloorDb(v)
            case .setNoiseSmoothing(let v): setNoiseSmoothing(v)
            case .setNoiseFftSize(let n): setNoiseFftSize(n)
            case .saveNoiseProfile(let name): _ = saveNoiseProfileNamed(name)
            case .loadNoiseProfile(let name): _ = loadNoiseProfileNamed(name)
            case .setTxDrivePct(let pct): setTxDrivePct(pct)
            case .setTuneDrivePct(let pct): setTuneDrivePercent(pct)
            case .setMicGainDb(let db): setTxMicGainDb(db)
            case .txPress(let press): txPress(press)
            case .setConsoleTxLive(let on): setConsoleTxLive(on)
            case .setWfIdArmed(let on): setWfIdArmed(on)
            case .mcpStopTransmit: mcpStopTransmit()
            case .mcpRearmTransmit: mcpRearmTransmit()
            case .setTxProtection(let name, let on): setTxProtection(name, enabled: on)
            case .setTxFilterLowPref(let hz): writeTxFilterLowPref(hz)
            case .setTxBandwidthPref(let hz): writeTxBandwidthPref(hz)
            // A panel with a native window opens that; the rest still open their Qt dock.
            case .toggleToolPanel(let name):
                if !NativePanels.shared.toggle(name) { toggleToolPanel(name) }
            case .launchApp(let name): launchAppNamed(name)
            case .toggleRecording: toggleRecording()
            case .setZeroBeat(let on): setZeroBeatOn(on)
            case .setHoverListen(let on): setHoverListenOn(on)
            case .startHoverListen(let rx2, let hz, let run): startHoverListenRx2(rx2, offsetHz: hz, run: run)
            case .moveHoverListen(let hz): moveHoverListen(toOffsetHz: hz)
            case .stopHoverListen(let run): stopHoverListenRun(run)
            }
        }
    }

    func setCtuneCenter(_ hz: UInt32) { setCtuneCenterHz(hz) }
    func trace(_ line: String) { logConsoleTrace(line) }
    /// `Prefs::setZoom`; the engine follows it through the binding `attachEngineHost:` makes.
    func setZoomPreference(_ zoom: Double) { writeZoomPref(zoom) }
    func setScrollStepPreference(_ hz: Int) { writeScrollStepPref(hz) }
    func setRound100Preference(_ on: Bool) { writeRound100Pref(on) }
    func setPeakPreference(enabled: Bool, secs: Double) {
        writePeakPrefEnabled(enabled, holdSecs: secs)
    }
    func setSmoothingPreference(_ value: Int) { writeSmoothingPref(value) }
    func setBandPlanSegmentsPreference(_ on: Bool) { writeBandPlanSegmentsPref(on) }
    func setShowSpotsPreference(_ on: Bool) { writeShowSpotsPref(on) }
    func setSpotDisplayMaxPreference(_ n: Int) { writeSpotDisplayMax(n) }
    /// `Prefs::setVfoStepHz(mode, hz)` / `setVfoStepHzRx2(modeRx2, hz)`, the keys `consoleFilter`
    /// reads.
    func setStepPreference(_ receiver: ReceiverID, hz: Int) {
        writeStepPref(hz, rx2: receiver == .sub)
    }
    func activateSpot(_ call: String) { activateSpotCall(call) }

    func ncdxfStation(hz: Int64) -> String { consoleNcdxfStation(hz: Double(hz)) }

    func readAllSpots() -> [EngineSpot] {
        consoleAllSpots().map {
            EngineSpot(call: $0.call, hz: Self.hz($0.hz), mine: false, mode: $0.mode, addedMs: Int64($0.addedMs),
                       country: $0.country, worked: $0.worked, need: SpotNeed(rawValue: $0.need), text: $0.text,
                       spotter: $0.spotter, skimHeard: $0.skimHeard)
        }
    }

    func setSpotLogStatus(call: String, hz: Int64, _ status: SpotLogStatus) {
        setSpotLogStatusCall(call, hz: Double(hz), status: status.rawValue)
    }

    func showRbn(_ spots: [EngineSpot]?) {
        showRbnSpots(spots?.map {
            let r = LyraSpotReading()
            (r.call, r.hz, r.text, r.spotter, r.addedMs) = ($0.call, Double($0.hz), $0.text, $0.spotter, Double($0.addedMs))
            return r
        })
    }

    /// `BandPlan::segments` / `landmarks` / `edges` / `classEdges` and `SpotStore::spotsInSpan`
    /// for the window.
    func readOverlays(centreHz: Int64, spanHz: Int64) -> EngineOverlays {
        let o = consoleOverlays(centreHz: Double(centreHz), spanHz: Double(spanHz))
        let edges = consoleBandEdges(centreHz: Double(centreHz), spanHz: Double(spanHz))
        let cb = consoleCbChannels(centreHz: Double(centreHz), spanHz: Double(spanHz))
        return EngineOverlays(
            segments: o.segments.map {
                EngineSegment(lowHz: Self.hz($0.lowHz), highHz: Self.hz($0.highHz), label: $0.label,
                              channel: $0.channel,
                              qsyHz: $0.qsyHz.isFinite ? Self.hz($0.qsyHz) : nil,
                              kind: $0.kind,
                              overrideRGB: $0.overrideRGB >= 0 ? UInt32(truncatingIfNeeded: $0.overrideRGB) : nil)
            },
            landmarks: o.landmarks.map {
                EngineLandmark(hz: Self.hz($0.hz), label: $0.label, mode: $0.mode, beacon: $0.beacon)
            },
            spots: o.spots.map {
                EngineSpot(call: $0.call, hz: Self.hz($0.hz), mine: $0.mine, mode: $0.mode,
                           addedMs: Int64($0.addedMs), country: $0.country, worked: $0.worked,
                           need: SpotNeed(rawValue: $0.need))
            },
            bandEdges: edges.edges.map { EngineBandEdge(hz: Self.hz($0.hz), label: $0.label) },
            classEdges: edges.classEdges.map { EngineBandEdge(hz: Self.hz($0.hz), label: $0.label) },
            cbChannels: cb.map {
                EngineCbChannel(hz: Self.hz($0.hz), label: $0.label, note: $0.note, mode: $0.mode)
            },
            spotDisplayMax: o.spotDisplayMax)
    }

    private nonisolated static func display(from d: LyraDisplayReading) -> EngineState.Display {
        EngineState.Display(
            spanHz: d.spanHz, iqRateHz: d.iqRateHz, zoom: d.zoom, txOwnsAnalyzer: d.txOwnsAnalyzer,
            passbandLowHz: d.passbandLowHz, passbandHighHz: d.passbandHighHz,
            passbandLowHzRx2: d.passbandLowHzRx2, passbandHighHzRx2: d.passbandHighHzRx2,
            rx2SpectrumAvailable: d.rx2SpectrumAvailable,
            dbMin: d.dbMin, dbMax: d.dbMax, dbAuto: d.dbAuto,
            waterfallDbMin: d.waterfallDbMin, waterfallDbMax: d.waterfallDbMax,
            waterfallDbAuto: d.waterfallDbAuto, waterfallSpeed: d.waterfallSpeed,
            waterfallPalette: d.waterfallPalette, waterfallLut: [UInt8](d.waterfallLut),
            waterfallBaseRGB: d.waterfallBaseRGB,
            peakEnabled: d.peakEnabled, peakHoldSecs: d.peakHoldSecs,
            peakDecayDbps: d.peakDecayDbps, smoothing: d.smoothing,
            gridLevel: d.gridLevel, targetFps: d.targetFps,
            noiseFloorEnabled: d.noiseFloorEnabled, noiseFloorRGB: d.noiseFloorRGB,
            cursorReadout: d.cursorReadout, hoverRun: d.hoverRun,
            peakShowAudioHz: d.peakShowAudioHz, peakShowDb: d.peakShowDb, peakRGB: d.peakRGB,
            scrollStepHz: d.scrollStepHz, round100: d.round100, stickyWheel: d.stickyWheel,
            bandPlanSegments: d.bandPlanSegments, bandPlanLandmarks: d.bandPlanLandmarks,
            bandPlanBeacons: d.bandPlanBeacons, bandPlanEdges: d.bandPlanEdges,
            bandPlanClassEdges: d.bandPlanClassEdges, cbBandEnabled: d.cbBandEnabled,
            showSpots: d.showSpots)
    }

    /// A frequency in whole Hz; 0 for NaN or infinity, which `Int64(_:)` would trap on.
    private nonisolated static func hz(_ v: Double) -> Int64 {
        v.isFinite ? Int64(v.rounded()) : 0
    }

    /// One `-amateurBands` entry, or nil if a key is missing.
    private nonisolated static func band(from d: [String: Any]) -> EngineBand? {
        guard let name = d["name"] as? String,
              let low = (d["low"] as? NSNumber)?.uint32Value,
              let high = (d["high"] as? NSNumber)?.uint32Value,
              let def = (d["defaultHz"] as? NSNumber)?.uint32Value else { return nil }
        return EngineBand(name: name, lowHz: low, highHz: high, defaultHz: def)
    }
}
#endif
