import Foundation
import Observation

/// The console's backend over the live engine. Reads engine state through `EngineFacade`, maps
/// it to a `RadioSnapshot`, and turns commands into engine calls. The engine owns the state:
/// nothing is applied optimistically, the snapshot only changes when the engine reports a change
/// (except the console-only VFO lock and the connection phase, which are this backend's own).
@Observable @MainActor
final class LiveRadioBackend: RadioBackend {
    /// Meter changes arrive faster than the console needs; they are applied at most this often.
    nonisolated static let meterInterval: TimeInterval = 0.1
    /// An NCDXF beacon slot (18 stations share a 3 minute UTC cycle).
    nonisolated static let beaconSlotSeconds: TimeInterval = 10

    private(set) var snapshot: RadioSnapshot
    private(set) var capabilities: BackendCapabilities

    @ObservationIgnored private let facade: any EngineFacade
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var state: EngineState
    @ObservationIgnored private var tracker = ConnectionTracker()
    @ObservationIgnored private var vfoLocked = false
    /// The last non-zero smoothing the engine reported, restored when averaging comes back on.
    @ObservationIgnored private var lastSmoothing: Int?
    @ObservationIgnored private var capabilityKey: CapabilityKey
    /// The cached band plan, landmarks and spots, and the window and flags they were read for.
    @ObservationIgnored private var overlays = EngineOverlays()
    @ObservationIgnored private var overlayKey: OverlayKey?
    /// The 10 s NCDXF slot `overlays.beaconStations` was read for.
    @ObservationIgnored private var beaconSlot = Int.min
    @ObservationIgnored private var lastApply: Date
    @ObservationIgnored private var meterPending = false
    @ObservationIgnored private nonisolated(unsafe) var timer: Timer?
    /// The Main spectrum's manual dB range per band, and where it is kept (nil: not kept).
    @ObservationIgnored private var bandDb: BandDbMemory
    @ObservationIgnored private let bandDbDefaults: UserDefaults?
    /// Called when the engine's spots changed (the logbook marks them).
    @ObservationIgnored var onSpotsChanged: (@MainActor () -> Void)?
    /// Called with every new reading of the MCP server and its transmit guard, as it is applied, so that
    /// even the shortest key-down is seen (Lyra Glass's warning). Nil in Lyra Mac Edition.
    @ObservationIgnored var onMcpChanged: (@MainActor (McpSnapshot) -> Void)?
    /// Keeps a repeater's input the same distance from the dial. Lyra Glass turns it on; Lyra Mac Edition has no repeater controls.
    @ObservationIgnored var tracksRepeater = false
    @ObservationIgnored private var repeater = RepeaterTracker()
    /// How long a refused press is told of when nothing but a lock is in the way.
    static let refusalSeconds: TimeInterval = 6
    @ObservationIgnored private var refusedAt: Date?

    /// What the overlays depend on: the main window and the display flags.
    private struct OverlayKey: Equatable {
        var centreHz: Int64
        var spanHz: Int64
        var segments: Bool, landmarks: Bool, beacons: Bool, spots: Bool
        var edges: Bool, classEdges: Bool, cbChannels: Bool
    }

    private struct CapabilityKey: Equatable {
        var nnrAvailable: Bool
        var isP2: Bool
    }

    init(facade: any EngineFacade, now: @escaping @MainActor () -> Date = { Date() },
         startTimer: Bool = true, bandDbDefaults: UserDefaults? = nil) {
        self.facade = facade
        self.now = now
        self.bandDbDefaults = bandDbDefaults
        bandDb = BandDbMemory(ranges: bandDbDefaults.map(BandDbMemory.load(from:)) ?? [:])
        let initial = facade.readState()
        let t = now()
        state = initial
        lastSmoothing = initial.display.smoothing > 0 ? initial.display.smoothing : nil
        tracker.update(running: initial.link.running, p2Running: initial.link.p2Running,
                       datagramsPerSec: initial.link.datagramsPerSec, now: t)
        capabilityKey = CapabilityKey(nnrAvailable: initial.dsp.nnrAvailable,
                                      isP2: initial.link.isP2Rig)
        capabilities = .live(nnrAvailable: initial.dsp.nnrAvailable, isP2: initial.link.isP2Rig)
        lastApply = .distantPast
        snapshot = Self.render(initial, phase: tracker.phase, vfoLocked: false, now: t)
        refreshOverlays(force: false)
        refreshBeaconStations(at: t)
        snapshot = Self.render(initial, phase: tracker.phase, vfoLocked: false, now: t, overlays: overlays)

        facade.observe { [weak self] change in self?.engineChanged(change) }
        if startTimer {
            let timer = Timer(timeInterval: Self.meterInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            // .common keeps it firing during menu tracking and window resizing.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        followBandDbRange()
    }

    deinit { timer?.invalidate() }

    func send(_ command: RadioCommand) {
        switch command {
        case .setVFOLock(let on):
            vfoLocked = on
            refresh()
            return
        case .disconnect:
            // First, so the drop the disconnect causes is not reported as an error.
            tracker.requestDisconnect()
        default:
            break
        }
        // One batch, one perform: the executor stops at a blocked jump guard itself.
        var calls = LiveCommandPlanner.calls(for: command, state: state, vfoLocked: vfoLocked,
                                                lastSmoothing: lastSmoothing)
        var note: String?
        if tracksRepeater { (calls, note) = Repeater.guarded(calls, state) }
        // A pointer on the move sends many of these a second.
        if case .moveHoverListen = command {} else {
            facade.trace(calls.isEmpty ? "dropped \(command)" : "\(command) -> \(calls)")
        }
        if !calls.isEmpty { facade.perform(calls) }
        // Picking a shift, or Simplex, answers whatever was said about the last one.
        var answers = false
        if case .setRepeater = command { answers = true }
        if note != nil || answers, note != repeater.note { repeater.say(note, state); refresh() }
        if command == .connect {
            // After the perform: connecting may first close a dead earlier attempt, and the
            // engine reports that drop synchronously. It belongs to the old session; the new
            // request starts clean after it.
            tracker.requestConnect(ip: state.link.savedIp, at: now())
        }
        if command == .connect || command == .disconnect { refresh() }
    }

    /// Advances time-based state: connection stall and timeout, deferred meters, the clock, and
    /// the MCP badge's countdown.
    func tick() {
        let t = now()
        let before = tracker.phase
        let clockMoved = Self.wholeSecond(t) != snapshot.telemetry.utc
        if clockMoved && state.controls.mcpTxKeyed {
            // The MCP guard signals only when a key-down starts or ends, so its seconds left are
            // re-read once a second while MCP is keyed (keeping the display, which cannot move).
            state = readKeepingDisplay()
            updateCapabilities()
        }
        feedTracker(at: t)
        let meterDue = meterPending && t.timeIntervalSince(lastApply) >= Self.meterInterval
        if meterDue || tracker.phase != before || clockMoved { refresh(at: t) }
    }

    func connectOnLaunchIfEnabled() {
        state = facade.readState()
        guard state.link.autoConnectOnLaunch, !state.link.savedIp.isEmpty else { return }
        send(.connect)
    }

    // MARK: - Spots for the logbook

    /// Every spot the engine keeps, whatever the display shows.
    func allSpots() -> [EngineSpot] { facade.readAllSpots() }

    func setSpotLogStatus(call: String, hz: Int64, _ status: SpotLogStatus) {
        facade.setSpotLogStatus(call: call, hz: hz, status)
    }

    /// RBN's spots on the display in place of the engine's own; nil for the engine's.
    func showRbn(_ spots: [EngineSpot]?) { facade.showRbn(spots) }

    // MARK: - Engine changes

    /// The state without what a meter tick cannot have changed. The meter card is the exception: its levels are read
    /// again where there is one, which is only in Lyra Glass.
    private func readKeepingDisplay() -> EngineState {
        var fresh = facade.readState(includingDisplay: false)
        (fresh.display, fresh.transverters) = (state.display, state.transverters)
        fresh.meterCard = state.meterCard.flatMap(facade.readMeterCard(after:))
        return fresh
    }

    private func engineChanged(_ change: EngineChange) {
        let t = now()
        let metersOnly = change.subtracting(.meters).isEmpty, before = state.controls
        // Meter ticks (up to 25 Hz) cannot move the display; keep the one already held.
        state = metersOnly ? readKeepingDisplay() : facade.readState(includingDisplay: true)
        let c = state.controls
        if c.keyRefusedText.isEmpty { refusedAt = nil }
        else if before.keyRefusedText.isEmpty || c.refusedPresses != before.refusedPresses { refusedAt = t }
        if tracksRepeater, !metersOnly {
            // The engine reports what this moves before it returns, and that report updates `state`.
            let calls = repeater.observe(state), note = repeater.note
            if !calls.isEmpty { facade.trace("repeater -> \(calls)"); facade.perform(calls) }
            // Ending a shift can pass through an ordinary split, which would clear what was said about it.
            if let note { repeater.say(note, state) }
        }
        if state.display.smoothing > 0 { lastSmoothing = state.display.smoothing }
        feedTracker(at: t)
        updateCapabilities()
        // Meter ticks never re-read; any other change re-reads only when the key moved or the
        // engine said the overlays changed.
        if !metersOnly { refreshOverlays(force: change.contains(.overlays)) }
        if change.contains(.overlays) { onSpotsChanged?() }
        if metersOnly {
            // Meters only: at most one apply per interval; `tick` applies the deferred one.
            if t.timeIntervalSince(lastApply) < Self.meterInterval {
                meterPending = true
                return
            }
        }
        refresh(at: t)
        if !metersOnly { followBandDbRange() }
    }

    /// Records the Main spectrum's manual dB range for the band it is on, and puts a band's
    /// recorded range back on arrival (`BandDbMemory`).
    private func followBandDbRange() {
        // A replay may be of another band, and saves nothing.
        if state.radio.replaying { return }
        let d = state.display
        let before = bandDb.ranges
        let restore = bandDb.observe(
            band: snapshot.main.bandName, range: BandDbMemory.Range(floor: d.dbMin, ceiling: d.dbMax),
            auto: d.dbAuto, transmitting: state.transmit.moxActive || state.transmit.txDisplayActive,
            now: now())
        if bandDb.ranges != before, let defaults = bandDbDefaults { BandDbMemory.save(bandDb.ranges, to: defaults) }
        if let r = restore { send(.setDbRange(floor: r.floor, ceiling: r.ceiling)) }
    }

    private func feedTracker(at t: Date) {
        tracker.update(running: state.link.running, p2Running: state.link.p2Running,
                       datagramsPerSec: state.link.datagramsPerSec, targetIp: state.link.targetIp,
                       now: t)
    }

    private func updateCapabilities() {
        let key = CapabilityKey(nnrAvailable: state.dsp.nnrAvailable, isP2: state.link.isP2Rig)
        guard key != capabilityKey else { return }
        capabilityKey = key
        capabilities = .live(nnrAvailable: key.nnrAvailable, isP2: key.isP2)
    }

    /// Re-reads the overlays when the key (window and flags) changed, or when `force`d.
    private func refreshOverlays(force: Bool) {
        let d = state.display, r = state.radio
        let key = OverlayKey(
            centreHz: SpectrumGeometry.mainCentreHz(
                rx1Hz: Int64(r.rx1Hz), ritEnabled: r.ritEnabled, ritHz: Int64(r.ritHz),
                ctuneEnabled: r.ctuneEnabled, ctuneCentreHz: Int64(r.ctuneCenterHz)),
            spanHz: Int64(d.spanHz), segments: d.bandPlanSegments, landmarks: d.bandPlanLandmarks,
            beacons: d.bandPlanBeacons, spots: d.showSpots, edges: d.bandPlanEdges,
            classEdges: d.bandPlanClassEdges, cbChannels: d.cbBandEnabled)
        guard force || key != overlayKey else { return }
        overlayKey = key
        beaconSlot = Int.min
        let anyShown = key.segments || key.landmarks || key.beacons || key.spots || key.edges
            || key.classEdges || key.cbChannels
        overlays = anyShown && key.spanHz > 0
            ? facade.readOverlays(centreHz: key.centreHz, spanHz: key.spanHz) : EngineOverlays()
    }

    /// The NCDXF station on each beacon in view; it changes every 10 s, so ask the engine once
    /// per slot and again after the overlays are re-read.
    private func refreshBeaconStations(at t: Date) {
        let slot = Int((t.timeIntervalSince1970 / Self.beaconSlotSeconds).rounded(.down))
        guard slot != beaconSlot else { return }
        beaconSlot = slot
        overlays.beaconStations = Dictionary(
            overlays.landmarks.filter(\.beacon).map { ($0.hz, facade.ncdxfStation(hz: $0.hz)) },
            uniquingKeysWith: { first, _ in first })
    }

    private func refresh() { refresh(at: now()) }

    /// Rebuilds the snapshot and assigns it only when it differs, so unchanged state does not
    /// invalidate the views.
    private func refresh(at t: Date) {
        meterPending = false
        lastApply = t
        refreshBeaconStations(at: t)
        var next = Self.render(state, phase: tracker.phase, vfoLocked: vfoLocked, now: t, overlays: overlays)
        next.repeater.note = repeater.note
        next.transmit.refusedLately = refusedAt.map { t.timeIntervalSince($0) < Self.refusalSeconds } ?? false
        let mcpMoved = next.mcp != snapshot.mcp
        if next != snapshot { snapshot = next }
        if mcpMoved { onMcpChanged?(next.mcp) }
    }

    private static func render(_ e: EngineState, phase: ConnectionPhase, vfoLocked: Bool,
                               now: Date, overlays: EngineOverlays = EngineOverlays()) -> RadioSnapshot {
        // The clock shows whole seconds; truncating keeps an identical engine state equal
        // between refreshes inside one second, so the snapshot is not reassigned for nothing.
        LiveSnapshotMapper.snapshot(from: e, phase: phase, vfoLocked: vfoLocked,
                                    now: wholeSecond(now), timeZone: .current, overlays: overlays)
    }

    private static func wholeSecond(_ d: Date) -> Date {
        Date(timeIntervalSince1970: d.timeIntervalSince1970.rounded(.down))
    }
}

extension BackendCapabilities {
    /// What the live backend serves truthfully today. The spectrum, waterfall and spots are the
    /// engine's; the audio terrain is the console's own tap on the received audio. Controls without an engine
    /// path say why they are off.
    nonisolated static func live(nnrAvailable: Bool, isP2: Bool) -> BackendCapabilities {
        let statuses: [BackendFeature: CapabilityStatus] = [
            .connection: .available, .tuning: .available, .receiverDSP: .available,
            .frontEnd: .available, .audio: .available, .transmit: .available,
            .meters: .available, .telemetry: .available, .bands: .available,
            .spectrum: .available, .waterfall: .available, .spots: .available,
            .audioTerrain: .available, .propagation: .available, .keyer: .available,
            .recorder: .available,
        ]
        var controls: [ConsoleControl: CapabilityStatus] = [:]
        let live: [ConsoleControl] = [
            .connect, .focus, .subReceiver, .copyAB, .swapAB, .split, .ctun, .vfoLock, .rit, .xit,
            .mode, .filterPreset, .bwLock, .bandTabs, .band, .agcMode, .audio,
            .displaySettings, .tuningStep, .spectrumTuning, .notches,
            .frontEnd, .filterEdges, .vfoBandwidth, .profile, .txDSP, .rxEqualizer, .noiseCapture,
            .txLevels, .txKeying, .propagation, .tools, .zeroBeat,
        ]
        for c in live { controls[c] = .available }
        for f in DSPFunction.allCases { controls[.dsp(f)] = .available }
        if !nnrAvailable { controls[.dsp(.nnr)] = .unavailable("NNR model files are not installed") }

        controls[.txBandwidth] = .available
        controls[.agcLevels] = .available
        controls[.dspLevels] = .available
        // A Protocol 2 radio's step attenuator is the front-end value itself (the LNA row).
        controls[.attenuator] = .unavailable(isP2 ? "The step attenuator is the front end's ATT value"
                                                  : "Hermes-Lite 2 has no attenuator; use LNA")
        // Protection and PureSignal toggles are settings; they write their engine setters.
        controls[.transmit] = .available
        return BackendCapabilities(statuses: statuses, controls: controls,
                                   fallback: .unavailable("Not available"))
    }
}
