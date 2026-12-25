import Foundation
import Observation

/// Serves sample data and applies commands to it, standing in for the engine's
/// confirmation. Every capability is `.mocked`, so the console labels it as such.
@Observable @MainActor
final class MockRadioBackend: RadioBackend {
    @ObservationIgnored let capabilities: BackendCapabilities = .allMocked
    private(set) var snapshot: RadioSnapshot

    init(snapshot: RadioSnapshot = .sample) {
        self.snapshot = snapshot
        lastSmoothing = snapshot.display.smoothing > 0 ? snapshot.display.smoothing : nil
    }

    /// The last non-zero smoothing, which turning averaging back on restores.
    @ObservationIgnored private var lastSmoothing: Int?

    func send(_ command: RadioCommand) {
        if snapshot.display.smoothing > 0 { lastSmoothing = snapshot.display.smoothing }
        snapshot = Self.applying(command, to: snapshot, lastSmoothing: lastSmoothing)
    }

    /// The mock's stand-in for engine behaviour: what the snapshot becomes after `command`.
    nonisolated static func applying(_ command: RadioCommand, to s: RadioSnapshot,
                                     lastSmoothing: Int? = nil) -> RadioSnapshot {
        var s = s
        switch command {
        case .focus(let id):
            guard id == .main || s.sub.enabled else { return s }
            s.session.focused = id
        case .setSubEnabled(let on):
            s.sub.enabled = on
            if !on && s.session.focused == .sub { s.session.focused = .main }
        case .tune(let id, let delta):
            guard !s.session.vfoLocked, s.receiver(id).enabled else { return s }
            retune(&s, id, to: s.receiver(id).frequencyHz + delta)
            announceTuning(&s, id)
        case .connect:
            s.connection.phase = .streaming
        case .disconnect:
            s.connection.phase = .disconnected
        case .startSplit(let hz):
            guard !s.session.vfoLocked else { return s }
            retune(&s, .sub, to: hz)
            s.main.splitTx = true; s.sub.splitTx = true
            s.main.isTxVFO = false; s.sub.isTxVFO = true
        case .setRepeater(let shift):
            guard !s.session.vfoLocked, s.repeater.offered else { return s }
            let hz = s.main.frequencyHz
            (s.repeater.on, s.repeater.shiftHz, s.repeater.txHz) = (shift != 0, shift, hz + Int64(shift))
            if shift != 0 { retune(&s, .sub, to: hz + Int64(shift)) }
            s.main.splitTx = shift != 0; s.sub.splitTx = shift != 0
            s.main.isTxVFO = shift == 0; s.sub.isTxVFO = shift != 0
        case .tuneTransverter(let slot):
            guard !s.session.vfoLocked, let t = s.band.transverters.first(where: { $0.slot == slot }) else { return s }
            s.band.activeTransverter = slot
            retune(&s, s.session.focused, to: (t.lowHz + t.highHz) / 2)
        case .setSplit(let on):
            s.main.splitTx = on; s.sub.splitTx = on
            s.main.isTxVFO = !on; s.sub.isTxVFO = on
        case .copyAToB:
            guard !s.session.vfoLocked else { return s }
            retune(&s, .sub, to: s.main.frequencyHz)
        case .copyBToA:
            guard !s.session.vfoLocked else { return s }
            retune(&s, .main, to: s.sub.frequencyHz)
        case .swapAB:
            guard !s.session.vfoLocked else { return s }
            let (a, b) = (s.main.frequencyHz, s.sub.frequencyHz)
            retune(&s, .main, to: b)
            retune(&s, .sub, to: a)
        case .setRIT(let on): s.main.ritEnabled = on
        case .setXIT(let on): s.main.xitEnabled = on
        case .nudgeRIT(let hz): s.main.ritOffsetHz = LiveCommandPlanner.clampOffset(s.main.ritOffsetHz + hz)
        case .nudgeXIT(let hz): s.main.xitOffsetHz = LiveCommandPlanner.clampOffset(s.main.xitOffsetHz + hz)
        case .clearRIT: s.main.ritOffsetHz = 0
        case .clearXIT: s.main.xitOffsetHz = 0
        case .setCTUN(let on): s.session.ctunEnabled = on
        case .setVFOLock(let on): s.session.vfoLocked = on
        case .setMode(let id, let mode):
            if id == .main { s.main.mode = mode } else { s.sub.mode = mode }
            let hz = s.main.frequencyHz
            s.repeater = s.main.mode == .fm ? RepeaterSnapshot(band: s.main.bandName, txHz: hz, dialHz: hz, edges: hz - 1_000_000...hz + 1_000_000) : RepeaterSnapshot()
        case .setFilter(let id, let hz):
            if id == .main { s.main.filterHz = hz } else { s.sub.filterHz = hz }
        case .setBandwidthLock(let on): s.filter.bwLocked = on
        case .selectBand(let label):
            if let hz = broadcastDefaults[label] {
                guard !s.session.vfoLocked else { return s }
                let id = s.session.focused
                s.band.selectedBroadcastBand = label
                if id == .main { s.band.activeGenSlot = 0 }
                retune(&s, id, to: hz)
                announceTuning(&s, id)
                return s
            }
            guard !s.session.vfoLocked, let hz = bandDefaults[label] else { return s }
            let id = s.session.focused
            s.band.selectedBand = label
            if id == .main { s.band.activeGenSlot = 0 }
            retune(&s, id, to: hz)
            let name = Int(label) != nil ? label + "M" : label
            if id == .main { s.main.bandName = name } else { s.sub.bandName = name }
            announceTuning(&s, id)
        case .recallGenSlot(let slot):
            guard !s.session.vfoLocked, let g = s.band.genSlots.first(where: { $0.slot == slot }) else { return s }
            s.band.activeGenSlot = slot
            if let mode = RadioMode(rawValue: g.mode) { s.main.mode = mode }
            retune(&s, .main, to: g.hz)
            announceTuning(&s, .main)
        case .resetGenSlot:
            break
        case .cycleTimeStation:
            guard !s.session.vfoLocked, let first = s.band.timeStations.first,
                  let hz = first.frequenciesHz.first else { return s }
            s.band.activeGenSlot = 0
            s.band.tunedTimeStation = first.id
            retune(&s, .main, to: hz)
            announceTuning(&s, .main)
        case .tuneTimeStation(let station, let frequency):
            guard !s.session.vfoLocked, s.band.timeStations.indices.contains(station),
                  s.band.timeStations[station].frequenciesHz.indices.contains(frequency) else { return s }
            let st = s.band.timeStations[station]
            s.band.activeGenSlot = 0
            s.band.tunedTimeStation = st.id
            if let mode = RadioMode(rawValue: st.mode) { s.main.mode = mode }
            retune(&s, .main, to: st.frequenciesHz[frequency])
            announceTuning(&s, .main)
        case .resetTimeCycle:
            break
        case .setAGC(let mode):
            s.main.agc = mode; s.sub.agc = mode
        case .setDSP(let function, let on):
            if let i = s.dsp.toggles.firstIndex(where: { $0.id == function.rawValue }) {
                s.dsp.toggles[i].isOn = on
            }
            if function == .bin { s.audio.binaural = on }
            // The quick toggles call the notch "NOTCH"; every other id matches the function.
            let quickID = function == .nf ? "NOTCH" : function.rawValue
            for i in s.main.quickToggles.indices where s.main.quickToggles[i].id == quickID {
                s.main.quickToggles[i].isOn = on
            }
            for i in s.sub.quickToggles.indices where s.sub.quickToggles[i].id == quickID {
                s.sub.quickToggles[i].isOn = on
            }
            if function == .sq { s.dsp.squelchOn = on }
        case .tuneCarrier(let id, let hz):
            guard !s.session.vfoLocked, s.receiver(id).enabled else { return s }
            retune(&s, id, to: hz)
            announceTuning(&s, id)
        case .wheelTune(let id, let ticks):
            guard !s.session.vfoLocked, s.receiver(id).enabled else { return s }
            let next = SpectrumGestureModel.nextWheelHz(
                s.receiver(id).frequencyHz, stepHz: SpectrumGestureModel.effectiveStep(stepHz: s.display.wheelStepHz,
                                                           round100: s.display.exactTuning),
                ticks: ticks, sticky: s.display.stickyWheel)
            retune(&s, id, to: next)
            announceTuning(&s, id)
        case .ctunPan(let delta):
            // The locked display centre slides; the dial stays put.
            s.display.spanLowHz -= delta; s.display.spanHighHz -= delta
        case .grabVfo(let delta):
            guard !s.session.vfoLocked else { return s }
            retune(&s, .main, to: s.main.frequencyHz + delta)
            announceTuning(&s, .main)
        case .spectrumFocusToggle(let hz):
            guard !s.session.vfoLocked else { return s }
            if s.session.focused == .sub {
                s.session.focused = .main
            } else {
                retune(&s, .sub, to: hz)
                s.session.focused = .sub
            }
        case .setZoom(let zoom):
            let z = min(max(zoom.isNaN ? 1 : zoom, 1), 16)
            let centre = (s.display.spanLowHz + s.display.spanHighHz) / 2
            let half = Int64((Double(s.display.spanHighHz - s.display.spanLowHz) * s.display.zoom / z / 2).rounded())
            s.display.spanLowHz = centre - half; s.display.spanHighHz = centre + half
            s.display.zoom = z
        case .dragPassbandEdge(let edge, let offset):
            guard offset.isFinite else { return s }
            // The sample has no filter low cutoff, so only the outer edge (the bandwidth) moves.
            let m = s.main.mode
            let lower = m == .lsb || m == .digl
            if lower || m == .usb || m == .digu, lower ? edge == .high : edge == .low { return s }
            s.main.filterHz = SpectrumGestureModel.bandwidthForEdge(offset, mode: m.rawValue)
        case .setDbRange(let floor, let ceiling):
            guard floor.isFinite, ceiling.isFinite else { return s }
            let r = SpectrumGestureModel.clampedDbRange(floor: floor, ceiling: ceiling)
            s.display.dbRange.floor = r.floor; s.display.dbRange.ceiling = r.ceiling
        case .setDbAuto(let on): s.display.dbRange.auto = on
        case .setWheelStep(let hz): s.display.wheelStepHz = hz
        case .setExactTuning(let on): s.display.exactTuning = on
        case .setPeakHold(let setting): s.display.peakHold = setting
        case .setSmoothing(let amount): s.display.smoothing = min(max(amount, 0), 10)
        case .setAveraging(let on):
            s.display.smoothing = on
                ? (s.display.smoothing > 0 ? s.display.smoothing : lastSmoothing ?? LiveCommandPlanner.defaultSmoothing)
                : 0
        case .setBandPlanVisible(let on): s.display.bandPlanVisible = on
        case .setSpotsVisible(let on): s.display.spotsVisible = on
        case .setSpotMaxLabels(let n): s.display.spotMaxLabels = max(0, n)
        case .setTuningStep(let id, let hz):
            if id == .main { s.main.stepHz = hz } else { s.sub.stepHz = hz }
        case .activateSpot(let call):
            guard !s.session.vfoLocked, let spot = s.display.spots.first(where: { $0.call == call }) else { return s }
            if let m = spot.mode.flatMap(RadioMode.init(rawValue:)) { s.main.mode = m }
            retune(&s, .main, to: spot.frequencyHz)
            announceTuning(&s, .main)
        case .tuneLandmark(let hz, let mode):
            guard !s.session.vfoLocked else { return s }
            if let m = RadioMode(rawValue: mode) { s.main.mode = m }
            retune(&s, .main, to: hz)
            announceTuning(&s, .main)
        case .tuneChannel(let qsy):
            guard !s.session.vfoLocked else { return s }
            s.main.mode = .usb
            retune(&s, .main, to: qsy)
            announceTuning(&s, .main)
        case .setAFGain(let db): s.audio.afGainDb = db.isNaN ? 0 : min(max(db, 0), 40)
        case .setVolume(let id, let v):
            let level = v.isNaN ? 0 : min(max(v, 0), 1)
            if id == .main { s.audio.volume = level } else { s.audio.volume2 = level }
        case .setMute(let id, let on):
            if id == .main { s.audio.muted = on } else { s.audio.muted2 = on }
        case .setBalance(let v):
            let b = v.isNaN ? 0 : min(max(v, -1), 1)
            s.audio.balance = abs(b) < 0.06 ? 0 : b
        case .setMonitor(let on): s.audio.monitorTx = on
        case .setMonitorLevel(let v): s.audio.monLevel = v.isNaN ? 0 : min(max(v, 0), 1)
        case .setDSPLevel(let level, let v):
            guard v.isFinite else { return s }
            switch level {
            case .nb: s.dsp.nbLevel = min(max(v, 0), 1)
            case .lms: s.dsp.lmsLevel = min(max(v, 0), 1)
            case .anf: s.dsp.anfLevel = min(max(v, 0), 1)
            case .squelch: s.dsp.squelchLevel = min(max(v, 0), 1)
            case .binDepth: s.dsp.binDepth = min(max(v, 0), 1)
            case .apfGainDb: s.dsp.apfGainDb = min(max(v, 0), 24)
            case .nnrMaskFloorDb: s.dsp.nnrMaskFloorDb = min(max(v.rounded(), -50), -10)
            case .noiseStrength:
                s.dsp.noiseStrength = LiveCommandPlanner.clamp(v, LiveCommandPlanner.noiseStrengthRange)
            case .noiseFloorDb:
                s.dsp.noiseFloorDb = LiveCommandPlanner.clamp(v.rounded(), LiveCommandPlanner.noiseFloorRange)
            case .noiseSmoothing:
                s.dsp.noiseSmoothing = LiveCommandPlanner.clamp(v, LiveCommandPlanner.noiseSmoothingRange)
            }
        case .addNotch(let offset):
            guard offset.isFinite else { return s }
            s.dsp.notches.append(NotchInfo(offsetHz: offset, widthHz: NotchModel.defaultWidthHz, active: true))
            setNotchFilterOn(&s)    // the engine turns NF on with the first notch
        case .moveNotch(let index, let offset):
            guard s.dsp.notches.indices.contains(index), offset.isFinite else { return s }
            s.dsp.notches[index].offsetHz = offset
        case .setNotchWidth(let index, let width):
            guard s.dsp.notches.indices.contains(index), width.isFinite else { return s }
            s.dsp.notches[index].widthHz = NotchModel.clampedWidth(width)
        case .removeNotch(let index):
            guard s.dsp.notches.indices.contains(index) else { return s }
            s.dsp.notches.remove(at: index)
            relabelNotchToggles(&s)
        case .setNRMode(let mode): s.dsp.nrMode = min(max(mode, 1), 4)
        case .setNNRModel(let model): s.dsp.nnrModel = min(max(model, 0), 1)
        case .setAEPF(let on): s.dsp.aepf = on
        case .setNPEMethod(let method): s.dsp.npeMethod = min(max(method, 0), 1)
        case .setAGCThreshold(let db):
            guard db.isFinite else { return s }
            s.dsp.agcThresholdDbfs = min(max(db, -160), 2)
            s.dsp.autoAgc = false     // the engine releases Auto on a manual threshold
        case .setAutoAGC(let on): s.dsp.autoAgc = on
        case .setAutoAGCMargin(let db):
            guard db.isFinite else { return s }
            s.dsp.autoAgcMarginDb = min(max(db, -30), 30)
        case .setOutputDevice(let index):
            guard s.audio.outputDevices.indices.contains(index) else { return s }
            s.audio.outputDeviceIndex = index
            s.audio.outputDevice = s.audio.outputDevices[index]
        case .setLNA(let db):
            let r = s.frontEnd.lnaRange
            s.frontEnd.lnaDb = min(max(db, r.lowerBound), r.upperBound)
        case .setAutoLNA(let on): s.frontEnd.autoLna = on
        case .selectInput(let name):
            guard s.frontEnd.inputs.contains(name) else { return s }
            s.frontEnd.selectedInput = name
            s.main.antenna = name; s.sub.antenna = name
        case .setFilterLow(let hz): s.filter.rxLowHz = min(max(hz, 0), 500)
        case .refreshPropagation: break
        case .loadProfile(let name):
            guard s.session.profiles.isEmpty || s.session.profiles.contains(name) else { return s }
            s.session.profileName = name
            s.session.profileModified = false
        case .saveProfile: s.session.profileModified = false
        case .setRackStage(let name, let on):
            guard LiveCommandPlanner.rackStages.contains(name) else { return s }
            s.session.txDSPOn[name] = on
        case .toggleNoiseCapture: s.dsp.noiseCapturing.toggle()
        case .setNoiseCaptureSeconds(let secs):
            guard LiveCommandPlanner.noiseCaptureLengths.contains(secs) else { return s }
            s.dsp.noiseCaptureSeconds = secs
        case .setNoiseApply(let on): s.dsp.noiseApply = on
        case .setNoiseFFTSize(let size):
            // The engine drops the capture, the loaded profile and apply on a new size.
            guard LiveCommandPlanner.noiseFftSizes.contains(size), size != s.dsp.noiseFftSize else { return s }
            s.dsp.noiseFftSize = size
            s.dsp.noiseProfileValid = false
            s.dsp.noiseCapturing = false
            s.dsp.noiseApply = false
            s.dsp.noiseActiveProfile = ""
        case .saveNoiseProfile(let name):
            guard s.dsp.noiseProfileValid, !name.isEmpty else { return s }
            s.dsp.noiseProfiles.removeAll { $0.name == name }
            s.dsp.noiseProfiles.append(NoiseProfileChoice(name: name, info: "192k · 4096"))
            s.dsp.noiseActiveProfile = name
            s.dsp.noiseProfileValid = false
        case .loadNoiseProfile(let name):
            guard s.dsp.noiseProfiles.contains(where: { $0.name == name && $0.rateMatches }) else { return s }
            s.dsp.noiseActiveProfile = name
        case .setDrive(let pct): s.transmit.drivePct = min(max(pct, 0), 100)
        case .setTunePower(let pct): s.transmit.tunePct = min(max(pct, 0), 100)
        case .setMicGain(let db):
            guard db.isFinite else { return s }
            s.transmit.micGainDb = min(max(db, -40), 10)
        case .transmitPress(let press):
            // The mock never keys: a press is only reported.
            s.session.statusMessage = "TX inert: \(press.rawValue) logged, not sent"
        case .setConsoleTxLive(let on): s.transmit.txLive = on; s.session.txLive = on
        case .setWaterfallIdArmed(let on): s.transmit.wfIdArmed = on
        case .mcpStopTransmit:
            // As the guard does: end MCP's key-down and refuse MCP keying until Re-arm.
            s.mcp.txKeyed = false; s.mcp.txOnAir = false; s.mcp.txKind = ""; s.mcp.txSecondsLeft = 0
            s.mcp.txBlocked = true; s.mcp.txBlockReason = "the operator pressed Stop"
        case .mcpRearmTransmit:
            guard s.mcp.txBlocked else { return s }
            s.mcp.txBlocked = false; s.mcp.txBlockReason = ""
        case .setTxFilterLow(let hz): s.filter.txLowHz = min(max(hz, 0), 500)
        case .setTxBandwidth(let hz): if hz > 0 { (s.filter.txBandwidthLabel, s.filter.txBandwidthHz) = (FilterPresets.label(hz), hz) }
        case .setTxProtection(let p, let on):
            switch p {
            case .attOnTx: s.transmit.attOnTx = on
            case .swrProtect: s.transmit.swrProtectArmed = on
            case .pa: s.transmit.paCapture = on
            case .pureSignal: s.transmit.psEnabled = on
            }
        case .toggleTool(let name):
            let listed = s.session.tools.contains(name) || LiveCommandPlanner.rackStages.contains(name)
            guard listed, !LiveCommandPlanner.benchTools.contains(name) || s.transmit.txLive else { return s }
            if let i = s.session.openTools.firstIndex(of: name) { s.session.openTools.remove(at: i) }
            else { s.session.openTools.append(name) }
        case .launchApp(let name):
            guard s.session.apps.contains(name) else { return s }
            s.session.statusMessage = "Launched \(name)"
        case .toggleRecording:
            s.session.recordingElapsed = s.session.recordingElapsed == nil ? 0 : nil
        case .setZeroBeat(let on): s.session.zeroBeat.on = on
        case .setHoverListen, .startHoverListen, .moveHoverListen, .stopHoverListen: break   // no audio here
        }
        refreshOverlays(&s)
        return s
    }

    /// Keeps the sample's VFO lines and passbands on the receivers' frequencies, modes and filters.
    private nonisolated static func refreshOverlays(_ s: inout RadioSnapshot) {
        func passband(_ r: ReceiverSnapshot) -> ClosedRange<Int64> {
            let f = r.frequencyHz, bw = Int64(r.filterHz)
            switch r.mode {
            case .lsb, .cwl, .digl: return (f - bw)...f
            case .am, .sam, .dsb, .fm: return (f - bw / 2)...(f + bw / 2)
            case .usb, .cwu, .digu: return f...(f + bw)
            }
        }
        s.display.mainCarrierHz = s.main.frequencyHz
        s.display.mainPassband = passband(s.main)
        s.display.subCarrierHz = s.sub.frequencyHz
        s.display.subPassband = passband(s.sub)
    }

    /// Where each band's button tunes the mock.
    private nonisolated static let bandDefaults: [String: Int64] = [
        "160": 1_840_000, "80": 3_700_000, "60": 5_357_000, "40": 7_150_000, "30": 10_120_000,
        "20": 14_200_000, "17": 18_120_000, "15": 21_200_000, "12": 24_940_000, "10": 28_500_000,
        "6": 50_150_000, "WWV": 10_000_000,
    ]

    /// The broadcast bands' default frequencies (`lyra::broadcastBands()`), by chip label.
    private nonisolated static let broadcastDefaults: [String: Int64] = [
        "120m": 2_400_000, "90m": 3_300_000, "75m": 3_950_000, "60m": 4_900_000,
        "49m": 5_975_000, "41m": 7_255_000, "31m": 9_580_000, "25m": 11_870_000,
        "22m": 13_700_000, "19m": 15_400_000, "16m": 17_690_000, "13m": 21_600_000,
    ]

    /// Sets one receiver's frequency (never below 0), moving its span to keep it in view.
    /// The notch toggles carry the notch count, as the live mapper labels them.
    private nonisolated static func relabelNotchToggles(_ s: inout RadioSnapshot) {
        let n = s.dsp.notchCount
        for i in s.dsp.toggles.indices where s.dsp.toggles[i].id == "NF" {
            s.dsp.toggles[i].label = n > 0 ? "NF \(n)" : "NF"
        }
        for i in s.main.quickToggles.indices where s.main.quickToggles[i].id == "NOTCH" {
            s.main.quickToggles[i].label = n > 0 ? "NOTCH \(n)" : "NOTCH"
        }
    }

    /// Adding a notch forces the notch filter on, as the engine does.
    private nonisolated static func setNotchFilterOn(_ s: inout RadioSnapshot) {
        for i in s.dsp.toggles.indices where s.dsp.toggles[i].id == "NF" { s.dsp.toggles[i].isOn = true }
        for i in s.main.quickToggles.indices where s.main.quickToggles[i].id == "NOTCH" {
            s.main.quickToggles[i].isOn = true
        }
        relabelNotchToggles(&s)
    }

    private nonisolated static func retune(_ s: inout RadioSnapshot, _ id: ReceiverID, to hz: Int64) {
        let f = max(0, hz)
        var low = id == .main ? s.display.spanLowHz : s.display.subSpanLowHz
        var high = id == .main ? s.display.spanHighHz : s.display.subSpanHighHz
        if f < low || f > high {
            let width = high - low
            low = max(0, f - width / 2)
            high = low + width
        }
        if id == .main {
            s.main.frequencyHz = f
            s.display.spanLowHz = low; s.display.spanHighHz = high
        } else {
            s.sub.frequencyHz = f
            s.display.subSpanLowHz = low; s.display.subSpanHighHz = high
        }
    }

    private nonisolated static func announceTuning(_ s: inout RadioSnapshot, _ id: ReceiverID) {
        let r = s.receiver(id)
        s.session.statusMessage = "Tuned to \(ConsoleFormat.frequency(r.frequencyHz)) \(r.mode.rawValue)"
    }
}
