import Foundation

// MARK: - Enums

enum RadioMode: String, CaseIterable, Sendable {
    case lsb = "LSB", usb = "USB", cwl = "CWL", cwu = "CWU", dsb = "DSB"
    case am = "AM", sam = "SAM", fm = "FM", digl = "DIGL", digu = "DIGU"
}

enum AGCMode: String, CaseIterable, Sendable {
    case off = "Off", fast = "Fast", med = "Med", slow = "Slow"
}

extension RadioMode {
    /// The mode after this one in `allCases` order, wrapping at the end.
    nonisolated var next: RadioMode {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }
}

extension AGCMode {
    /// Off, Fast, Med, Slow, then back to Off.
    nonisolated var next: AGCMode {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }
}

enum ConnectionPhase: Equatable, Sendable {
    case disconnected, discovering, connecting, socketOpen, streaming, stalled
    case error(String)

    /// The command the power control sends: connect while offline or failed, otherwise disconnect.
    nonisolated var powerCommand: RadioCommand {
        switch self {
        case .disconnected, .error: .connect
        default: .disconnect
        }
    }
}

enum TransmitState: Equatable, Sendable {
    case idle, requested, onAir, releasing
    case blocked(String)
}

enum ReceiverID: Equatable, Sendable { case main, sub }

/// The band-plan segment kinds the engine labels (CW, DIG, CW/DIG, SSB, FM, a 60 m channel, or
/// the unlabelled mixed segments).
enum BandPlanKind: Equatable, Sendable { case cw, digital, cwDigital, phone, fm, mixed, broadcast, channel }

enum SpotKind: Equatable, Sendable { case dx, watering, beacon, own }

enum PropagationQuality: String, Equatable, Sendable {
    case good = "Good", fair = "Fair", poor = "Poor"
    /// Not predicted (160 m, 6 m) or no feed yet.
    case unknown = "\u{2014}"
}

// MARK: - Sub-structs

struct QuickToggle: Identifiable, Equatable, Sendable {
    let id: String
    var label: String
    var isOn: Bool
}

struct ConnectionSnapshot: Equatable, Sendable {
    var phase: ConnectionPhase
    var radioName: String
    var address: String
    var sampleRateHz: Int
    var protocolVersion: Int
}

struct ReceiverSnapshot: Equatable, Sendable {
    var id: ReceiverID
    var enabled: Bool
    var frequencyHz: Int64
    var mode: RadioMode
    var filterHz: Int
    var stepHz: Int
    var bandName: String
    var antenna: String
    /// nil when the radio has not reported a reading (not streaming, or the meter's floor).
    var signalDbm: Double?
    var snrDb: Double?
    var agc: AGCMode
    var ritEnabled: Bool
    var ritOffsetHz: Int
    var xitEnabled: Bool
    var xitOffsetHz: Int
    var splitTx: Bool
    var isTxVFO: Bool
    var quickToggles: [QuickToggle]
}

struct FrontEndSnapshot: Equatable, Sendable {
    var lnaDb: Int
    var lnaRange: ClosedRange<Int>
    var autoLna: Bool
    /// nil when the radio has not reported (not streaming).
    var overload: Bool?
    var inputs: [String]
    var selectedInput: String
    /// The three-rung overload ladder; nil when the radio has not reported (not streaming).
    var overloadTier: OverloadTier? = .quiet
}

/// The front end's ADC overload ladder (`HL2Stream` / `P2RxBridge::adcOverloadTier`).
enum OverloadTier: Int, Equatable, Sendable, CaseIterable {
    /// Nothing seen.
    case quiet = 0
    /// Clipped recently, now decaying.
    case recent = 1
    /// Sustained clipping: the auto-attenuator acts on it.
    case sustained = 2

    /// The engine's integer, held inside the ladder.
    nonisolated init(engine: Int) { self = OverloadTier(rawValue: min(max(engine, 0), 2)) ?? .quiet }
}

struct AudioSnapshot: Equatable, Sendable {
    var afGainDb: Double
    var volume: Double
    var muted: Bool
    var volume2: Double
    var muted2: Bool
    var balance: Double
    var outputDevice: String
    var binaural: Bool
    /// Transmit monitor on; heard only while keyed.
    var monitorTx: Bool
    var monLevel: Double = 0.5
    /// Index 0 is the HL2 jack, then the PC outputs.
    var outputDevices: [String] = []
    var outputDeviceIndex: Int = 0
}

/// One manual notch as the engine reports it.
struct NotchInfo: Equatable, Sendable {
    /// From the display centre (not the dial: H17).
    var offsetHz: Double
    var widthHz: Double
    var active: Bool
}

struct DSPSnapshot: Equatable, Sendable {
    var toggles: [QuickToggle]
    var nrMode: Int
    var anfLevel: Double?
    /// The engine's levels as it reports them; nil when it has not (NaN). Shared by both receivers.
    /// `anfLevel`, `nbLevel`, `lmsLevel`, `squelchLevel` and `binDepth` are 0...1.
    var nbLevel: Double?
    var agcThresholdDbfs: Double?
    var agcGainDb: Int?
    /// The engine's manual notches, offsets from the display centre; they act on RX1 only.
    var notches: [NotchInfo]
    var notchCount: Int { notches.count }
    var squelchOn: Bool
    var lmsLevel: Double? = 0.5
    var squelchLevel: Double? = 0.2
    /// 0...24 dB
    var apfGainDb: Double? = 12
    var binDepth: Double? = 0.7
    /// -50...-10 dB
    var nnrMaskFloorDb: Double? = -40
    /// 0 Standard, 1 Premium.
    var nnrModel: Int = 0
    var autoAgc: Bool = false
    var autoAgcMarginDb: Double? = 0
    /// Captured-profile NR: a capture running (with its 0...1 progress), a profile ready to
    /// apply, the apply toggle, and the capture length in seconds.
    var noiseCapturing: Bool = false
    var noiseCaptureProgress: Double = 0
    var noiseProfileValid: Bool = false
    var noiseApply: Bool = false
    var noiseCaptureSeconds: Double = 5
    /// NR-C tuning as the engine reports it (nil = not reported): strength 1...5 (over-
    /// subtraction), floor -30...-3 dB, smoothing 0...0.95, and the FFT size.
    var noiseStrength: Double? = 1
    var noiseFloorDb: Double? = -24
    var noiseSmoothing: Double? = 0.6
    var noiseFftSize: Int? = 4096
    /// EMNR tuning: the AEPF anti-musical-noise post-filter and the NPE method (0 OSMS, 1 MCRA).
    var aepf: Bool = true
    var npeMethod: Int = 0
    /// The saved noise profiles and the one loaded ("" = none).
    var noiseProfiles: [NoiseProfileChoice] = []
    var noiseActiveProfile: String = ""
}

/// One saved NR-C noise profile as the console lists it. `rateMatches` is false when it was
/// captured at another IQ rate than the radio runs now; the engine refuses to load such a one.
struct NoiseProfileChoice: Equatable, Sendable, Identifiable {
    var name: String
    /// "192k · 4096 · 2026-05-25": capture rate, FFT size and date.
    var info: String = ""
    var rateMatches: Bool = true
    var id: String { name }

    /// Joins the facade's parallel name, tag and rate arrays. A short array (it never should be)
    /// leaves the missing tags blank and the profile loadable: the engine still refuses a profile
    /// whose rate differs.
    nonisolated static func joined(names: [String], infos: [String], rateMatches: [Bool]) -> [NoiseProfileChoice] {
        names.enumerated().map { i, name in
            NoiseProfileChoice(name: name, info: i < infos.count ? infos[i] : "",
                               rateMatches: i < rateMatches.count ? rateMatches[i] : true)
        }
    }
}

/// A GEN chip: the slot, and what it recalls.
struct GenSlotChip: Equatable, Sendable {
    var slot: Int
    var hz: Int64
    var mode: String
    var label: String = ""

    var title: String { "GEN\(slot)" }
}

/// A time station chip on the Time tab; its frequencies are a menu.
struct TimeStationChip: Equatable, Sendable {
    var id: String
    var name: String
    var mode: String
    var frequenciesHz: [Int64]
}

struct BandSnapshot: Equatable, Sendable {
    var tabs: [String]
    var selectedTab: String
    /// Ham tab: amateur bands, then CB while it is enabled.
    var bands: [String]
    var selectedBand: String
    /// BC tab: the broadcast meter bands ("120m" ... "13m") and the one holding the focused receiver.
    var broadcastBands: [String] = []
    var selectedBroadcastBand = ""
    /// Gen tab: GEN1...GEN3, and the slot that owns RX1 (0 for none).
    var genSlots: [GenSlotChip] = []
    var activeGenSlot = 0
    /// Time tab: the stations in the TIME cycle's order, and the one RX1 sits on (by `id`, "" for none).
    var timeStations: [TimeStationChip] = []
    var tunedTimeStation = ""
    /// The transverters set up in Settings and switched on, and the slot the focused receiver is in (nil for none).
    var transverters: [Transverter] = []
    var activeTransverter: Int?
}

struct FilterSnapshot: Equatable, Sendable {
    var rxLowHz: Int
    var txLowHz: Int
    var bwLocked: Bool
    var txBandwidthLabel: String
    var txBandwidthHz = 2700
}

struct BandPlanSegment: Equatable, Sendable {
    var lowHz: Int64
    var highHz: Int64
    var label: String
    var kind: BandPlanKind
    /// A channel's QSY frequency (its unclipped low edge); nil for every other segment.
    var channelQsyHz: Int64? = nil
    /// The operator's own colour for this kind (0xRRGGBB, Settings → Hardware in the Qt app);
    /// nil while it is the default, which `SpectrumOverlays.color(for:)` draws from the palette.
    var colorRGB: UInt32? = nil
}

/// A CB channel tick on the spectrum ("Ch19"); a click tunes to it in `mode`.
struct CbChannelMarker: Equatable, Sendable {
    var hz: Int64
    var label: String
    /// "Highway / truckers", "Emergency", "SSB"... or "".
    var note: String
    var mode: String
}

/// A vertical marker on the spectrum: a band edge (label "40m") or a US licence-class phone
/// edge (label "EXTRA", "ADV", "GEN"...).
struct BandEdgeMarker: Equatable, Sendable {
    var hz: Int64
    var label: String
}

/// The transmit out-of-band advisory, as the engine words it (bandplan.h `TxWarning`).
/// Advisory only: nothing inhibits transmit.
struct TxBandWarning: Equatable, Sendable {
    /// "TRANSMITTING OUT OF BAND", "TX BANDWIDTH OVER THE EDGE", "OFF CHANNEL"...
    var title: String
    /// Where the signal is and which edge it crosses.
    var detail: String
}

/// Where split transmits: VFO B's carrier and the transmit signal's width around it, or the
/// edge it lies beyond when it is outside the Main span.
struct SplitTxMarker: Equatable, Sendable {
    var carrierHz: Int64
    var passband: ClosedRange<Int64>
    var offSpan: OffSpanCue?
}

/// What the peak labels show (the Qt panadapter's peak flags): each line is on its own.
struct PeakLabelSettings: Equatable, Sendable {
    var showAudioHz = false
    var showDb = false
    /// Prefs.peakColor, 0xRRGGBB.
    var rgb: UInt32 = 0xFFBE5A

    /// Labels need something to say.
    var any: Bool { showAudioHz || showDb }
}

struct Spot: Identifiable, Equatable, Sendable {
    /// A landmark and its sibling share a label, so the frequency is part of the identity.
    var id: String { "\(call)@\(frequencyHz)" }
    var call: String
    var frequencyHz: Int64
    var kind: SpotKind
    /// What the label shows: the call, or a landmark's name.
    var label: String
    /// The operating mode a click tunes to, when the engine reports one ("DIGU", "USB").
    var mode: String?
    /// A second line for the tooltip: the NCDXF station on the air now ("W6WX — Mt Umunhum, CA").
    var detail: String?
    /// When the spot last arrived (ms since the epoch; 0 for landmarks): the oldest give way first.
    var addedMs: Int64
    /// The station's DXCC country, ISO-2 ("DE"), or nil when unknown.
    var country: String?
    /// This station is worked (the logbook or SDRLogger+ says so): drawn dimmed, still
    /// clickable, first to give way.
    var worked = false
    /// The logbook says working it would be a new DXCC or a new band: drawn in that colour.
    var need: SpotNeed?

    init(call: String, frequencyHz: Int64, kind: SpotKind, label: String? = nil, mode: String? = nil,
         detail: String? = nil, addedMs: Int64 = 0, country: String? = nil, worked: Bool = false, need: SpotNeed? = nil) {
        self.call = call; self.frequencyHz = frequencyHz; self.kind = kind
        self.label = label ?? call; self.mode = mode; self.detail = detail; self.addedMs = addedMs
        self.country = country; self.worked = worked; self.need = need
    }

    /// The flag left of the call: cluster and skim spots only, never the operator's own spot or
    /// a landmark, and none for an unknown country.
    var flag: String? { kind == .dx ? country.flatMap(SpotFlag.emoji(iso:)) : nil }
}

enum PeakHoldSetting: Equatable, Sendable { case off, hold, live, seconds(Double) }

enum WaterfallColors: Equatable, Sendable {
    /// 768 bytes of RGB, 256 entries.
    case lut([UInt8])
    case custom(baseRGB: UInt32)
}

struct DbRange: Equatable, Sendable {
    var floor: Double
    var ceiling: Double
    var auto: Bool
}

/// The Sub receiver drawn on the Main spectrum, used while the engine has no RX2 spectrum.
struct SubOverlay: Equatable, Sendable {
    var carrierHz: Int64
    var passband: ClosedRange<Int64>
    /// Set when the carrier lies outside the Main span.
    var offSpan: OffSpanCue?
}

struct DisplaySnapshot: Equatable, Sendable {
    var spanLowHz: Int64
    var spanHighHz: Int64
    /// The Sub receiver's own span; the engine tracks one per receiver.
    var subSpanLowHz: Int64
    var subSpanHighHz: Int64
    var zoom: Double
    var wheelStepHz: Int
    var peakHold: PeakHoldSetting
    var bandPlanVisible: Bool
    var bandPlan: [BandPlanSegment]
    var spots: [Spot]
    /// The VFO line, from the engine's DDC centre, marker offset and CTUN dial offset.
    var mainCarrierHz: Int64
    var mainPassband: ClosedRange<Int64>
    /// The Sub carrier and passband on the Sub span (the Sub stack's own VFO line).
    var subCarrierHz: Int64
    var subPassband: ClosedRange<Int64>
    /// Sub drawn on the Main spectrum; nil when there is a Sub spectrum or no analyzer.
    var subOverlay: SubOverlay?
    var subSpectrumAvailable: Bool
    var dbRange: DbRange
    var waterfallRange: DbRange
    var waterfallRowsPerSecond: Int
    var waterfallColors: WaterfallColors
    var peakDecayDbps: Double
    var smoothing: Int
    var exactTuning: Bool
    var stickyWheel: Bool
    var spotsVisible: Bool
    /// The span is the TX analyzer's.
    var txAxis: Bool
    /// The Main receive filter's edges as signed audio offsets from the carrier (the engine's
    /// `passbandLowHz...passbandHighHz`: negative for LSB/CWL, straddling 0 for AM/DSB/FM). Set
    /// whether or not an analyzer runs; nil when the engine reports no finite edges.
    var mainFilterHz: ClosedRange<Double>? = nil
    /// Spectrum grid brightness, 0 (none) to 100 (Prefs.gridLevel).
    var gridLevel = 35
    /// Frames per second the spectrum and waterfall aim for (Prefs.targetFps).
    var targetFps = 60
    /// The dashed noise-floor line and its NF label on the spectrum (Prefs.noiseFloorEnabled),
    /// drawn in `noiseFloorRGB` (0xRRGGBB, Prefs.noiseFloorColor).
    var noiseFloorVisible = true
    var noiseFloorRGB: UInt32 = 0x78C88C
    /// The frequency label that follows the pointer over the spectrum and waterfall
    /// (Prefs.cursorReadout).
    var cursorReadout = true
    /// Which run of hover to listen sounds, as the engine reports it; 0 for none.
    var hoverRun: UInt32 = 0
    /// The most spot labels shown at once, landmarks not counted (SpotStore displayMax; 0 = no limit).
    var spotMaxLabels = SpectrumOverlayControls.defaultMaxLabels
    /// Band-edge lines (Prefs.bandPlanEdges), in view.
    var bandEdges: [BandEdgeMarker] = []
    /// US licence-class phone edges (Prefs.bandPlanClassEdges), in view.
    var classEdges: [BandEdgeMarker] = []
    /// CB channel ticks (Prefs.cbBandEnabled), in view.
    var cbChannels: [CbChannelMarker] = []
    /// The transmit out-of-band banner; nil unless transmitting outside the band plan.
    var txBandWarning: TxBandWarning? = nil
    /// Split on: where it transmits (VFO B), drawn lime while armed and red while keyed.
    var splitTx: SplitTxMarker? = nil
    /// RIT on: the dial, where the VFO reads, beside the listening line.
    var ritDialHz: Int64? = nil
    /// XIT on in simplex: where it transmits (the dial plus XIT).
    var xitTxHz: Int64? = nil
    /// The transmit signal is on the air (the engine's TX display), so the TX markers turn red.
    var txKeyed = false
    /// Peak labels over the passband, while peak hold runs (Main only, as in Qt).
    var peakLabels = PeakLabelSettings()
    /// The zero-beat point a peak's audio frequency is measured from: where the receiver's
    /// audio is 0 Hz (the DDS, moved by RIT, at the CTUN dial).
    var mainZeroBeatHz: Int64 = 0

    var averaging: Bool { smoothing > 0 }

    /// A Sub stack exists only while Sub is on and the engine has a Sub spectrum to fill it;
    /// without one, Sub is drawn on the Main spectrum.
    func showsSubStack(subEnabled: Bool) -> Bool { subEnabled && subSpectrumAvailable }

    /// The display as seen by one receiver. Sub gets its own span, and the band plan, band
    /// edges, spots, the transmit warning and the split, RIT and XIT markers (which are for the
    /// Main receiver's band) are dropped, and so are the peak labels (Qt drew them on RX1 only).
    func view(for id: ReceiverID) -> DisplaySnapshot {
        guard id == .sub else { return self }
        var v = self
        v.spanLowHz = subSpanLowHz
        v.spanHighHz = subSpanHighHz
        v.mainCarrierHz = subCarrierHz
        v.mainPassband = subPassband
        v.subOverlay = nil
        v.bandPlan = []
        v.spots = []
        v.bandEdges = []
        v.classEdges = []
        v.cbChannels = []
        v.txBandWarning = nil
        v.splitTx = nil
        v.ritDialHz = nil
        v.xitTxHz = nil
        v.peakLabels.showAudioHz = false
        v.peakLabels.showDb = false
        return v
    }
}

struct BandCondition: Equatable, Sendable {
    var band: String
    var quality: PropagationQuality
}

struct PropagationSnapshot: Equatable, Sendable {
    /// Negative: the feed has not given the number.
    var sfi: Int
    var aIndex: Int
    var kIndex: Int
    var bands: [BandCondition]
    /// The feed's own "updated" text, empty when unknown.
    var updated: String = ""
    /// Day or night at the operator's location; nil when the panel shows sample data.
    var daylight: Bool? = nil
    /// The last fetch's error, empty when it succeeded.
    var error: String = ""
}

struct TransmitSnapshot: Equatable, Sendable {
    var state: TransmitState
    var drivePct: Int
    var tunePct: Int
    var micGainDb: Double
    var monitorLevel: Double
    var voxEnabled: Bool
    /// The Waterfall ID is armed (WF ID chip). Off at every launch.
    var wfIdArmed = false
    var attOnTx: Bool
    var swrProtectArmed: Bool
    /// The onboard PA enable (shown as "PA").
    var paCapture: Bool
    var psEnabled: Bool
    var psFeedback: Int?
    /// The console's TX enable switch (off at launch): MOX, TUN, 2-Tone and VOX key only while on.
    var txLive = false
    /// SWR protect cut TX: the engine's reason ("SWR 3.4:1"), nil while not tripped. Clears on
    /// the next key-down.
    var swrTrip: String? = nil
    /// Why the last press or text to key was refused and what to do about it, in the engine's words. Nil once
    /// keying is allowed.
    var keyRefusedText: String? = nil
    /// That is about a key or foot switch that is still down, not one of the locks (TX off, TX Inhibit).
    var keyRefusedByKey = false
    /// The last refused press was only seconds ago.
    var refusedLately = false
    /// Why CW is stopped and what to do about it, in the engine's words. Nil while it may key, and while MOX transmits.
    var cwStopText: String? = nil
    /// The Space bar toggles MOX (Prefs.spaceBarPttEnabled). It still keys only while `txLive`.
    var spaceBarPtt = false
    var fwdPowerW: Double?
    /// The radio's rated power, the PWR bar's full scale (Settings, Meters: PWR rated max).
    var ratedPowerW = 5.0
    var swr: Double?
    var alcDb: Double?
    var micLevelDb: Double?
}

extension TransmitSnapshot {
    /// Why the radio won't transmit, or stopped: the refusal first, then why CW is stopped, a trip, and TX inhibit.
    var problem: String? {
        if let why = keyRefusedText ?? cwStopText { return withTrip(why) }
        if let swrTrip { return swrTrip }
        if case .blocked(let why) = state { return why }
        return nil
    }

    /// `problem` as it stays on screen: a lock is told only for a few seconds after a press, since it is no news to
    /// someone who only listens. A key that is held, a trip and a CW stop stay for as long as they last.
    var shownProblem: String? {
        let refusal = keyRefusedByKey || refusedLately ? keyRefusedText : nil
        return (refusal ?? cwStopText).map(withTrip) ?? swrTrip
    }

    /// TX Inhibit, for as long as it is on.
    var inhibited: String? { if case .blocked(let why) = state { why } else { nil } }

    /// `why`, after the protection trip it would otherwise hide: that lasts until the next key-down, and a refusal
    /// for as long as what is in the way does.
    func withTrip(_ why: String) -> String {
        guard let swrTrip, !why.contains(swrTrip.replacing("PWR ", with: "")) else { return why }
        return "\(swrTrip). \(why)"
    }
}

struct TelemetrySnapshot: Equatable, Sendable {
    var temperatureC: Double?
    var supplyV: Double?
    var paCurrentA: Double?
    var cpuPct: Int?
    var tciClients: Int?
    var utc: Date
    var timeZone: TimeZone
    var graphics: String?
}

/// The zero-beat indicator: its switch and the estimator's carrier offset.
struct ZeroBeatSnapshot: Equatable, Sendable {
    var on = false
    /// On, in a lockable mode (CW, AM, SAM, FM) and running.
    var active = false
    /// A carrier is locked.
    var valid = false
    var offsetHz = 0.0

    /// The needle's place on the track, 0...1, centred at 0.5 for ±`rangeHz`.
    func position(rangeHz: Double = 500) -> Double {
        guard valid, offsetHz.isFinite else { return 0.5 }
        return (min(max(offsetHz, -rangeHz), rangeHz) / rangeHz + 1) / 2
    }

    /// The Qt needle's bands: on beat within 8 Hz, close within 45 Hz.
    var closeness: Closeness {
        guard valid else { return .unlocked }
        let off = abs(offsetHz)
        return off <= 8 ? .onBeat : (off <= 45 ? .close : .far)
    }

    enum Closeness: Equatable, Sendable { case unlocked, onBeat, close, far }
}

/// Where the radio's focused receiver still is while an old stretch of the band plays.
struct LiveReceiver: Equatable, Sendable {
    var carrierHz: Int64
    var mode: String
    /// The main receiver's, whichever has the focus.
    var mainMode = ""
    var mainFilterHz = 0
    /// Nil when only the focused receiver is known.
    var mainCarrierHz: Int64?
}

struct SessionSnapshot: Equatable, Sendable {
    var profileName: String
    var profileModified: Bool
    var recordingElapsed: TimeInterval?
    var txDSPOn: [String: Bool]
    var tools: [String]
    /// The saved profile names, in the engine's order.
    var profiles: [String] = []
    /// The profiles that change only the transmit audio.
    var voices: [String] = []
    /// The tool panels open now (labels from `tools`).
    var openTools: [String] = []
    /// The Apps shortcuts' display names.
    var apps: [String] = []
    var zeroBeat = ZeroBeatSnapshot()
    /// Console TX on (the same switch as `TransmitSnapshot.txLive`), for the top bar's TX-side tools.
    var txLive = false
    /// Set while an old stretch of the band plays: the main receiver shown is the replay's, and this is the radio's.
    var live: LiveReceiver?
    var statusMessage: String
    var ctunEnabled: Bool
    var vfoLocked: Bool
    var focused: ReceiverID
}

/// The MCP server and its transmit guard, as the top bar's MCP badge shows them. The defaults
/// are a server that is off: no badge.
struct McpSnapshot: Equatable, Sendable {
    /// The server is listening for MCP clients.
    var running = false
    /// The operator allows MCP clients to transmit (Settings, MCP; off by default).
    var allowTransmit = false
    /// MCP holds a key-down, asked for or on the air (`txOnAir`).
    var txKeyed = false
    var txOnAir = false
    /// "MOX", "TUNE", "2-Tone" or "CW" while keyed, else "".
    var txKind = ""
    /// Whole seconds left of the key-down, rounded up; 0 while not keyed.
    var txSecondsLeft = 0
    /// MCP transmit is stopped until the operator re-arms it, and why ("the operator pressed
    /// MOX"); the reason is "" while not stopped.
    var txBlocked = false
    var txBlockReason = ""
    /// The name the last MCP client gave ("claude-code"), or "".
    var lastClient = ""
}

// MARK: - Root

struct RadioSnapshot: Equatable, Sendable {
    var connection: ConnectionSnapshot
    var main: ReceiverSnapshot
    var sub: ReceiverSnapshot
    var frontEnd: FrontEndSnapshot
    var audio: AudioSnapshot
    var dsp: DSPSnapshot
    var band: BandSnapshot
    var filter: FilterSnapshot
    var display: DisplaySnapshot
    var propagation: PropagationSnapshot
    var transmit: TransmitSnapshot
    var telemetry: TelemetrySnapshot
    var session: SessionSnapshot
    /// The MCP badge's state; off (no badge) unless the live engine reports a running server.
    var mcp = McpSnapshot()
    var repeater = RepeaterSnapshot()
    /// What the engine's meter shows, once a face is picked for the S-Meter card.
    var meterCard: MeterCardReading?

    func receiver(_ id: ReceiverID) -> ReceiverSnapshot { id == .main ? main : sub }
    var focusedReceiver: ReceiverSnapshot { receiver(session.focused) }
}

// MARK: - Sample data (approved mockup values)

extension RadioSnapshot {
    private static func toggles(_ labels: [String], on: Set<String>) -> [QuickToggle] {
        labels.map { label in
            QuickToggle(id: String(label.split(separator: " ").first ?? ""), label: label,
                        isOn: on.contains(label))
        }
    }

    static let sample = RadioSnapshot(
        connection: ConnectionSnapshot(
            phase: .streaming, radioName: "Hermes-Lite 2 v74.2", address: "169.254.19.221",
            sampleRateHz: 192_000, protocolVersion: 1),
        main: ReceiverSnapshot(
            id: .main, enabled: true, frequencyHz: 7_128_500, mode: .lsb, filterHz: 2700,
            stepHz: 100, bandName: "40M", antenna: "RF1", signalDbm: -63.2, snrDb: 24, agc: .med,
            ritEnabled: true, ritOffsetHz: 120, xitEnabled: false, xitOffsetHz: 0,
            splitTx: false, isTxVFO: true,
            quickToggles: toggles(
                ["ATT", "LNA +20", "AUTO", "NB", "NR 2", "ANF", "NOTCH 2", "SQ", "APF", "BIN"],
                on: ["LNA +20", "AUTO", "NR 2", "ANF", "NOTCH 2"])),
        sub: ReceiverSnapshot(
            id: .sub, enabled: false, frequencyHz: 14_195_000, mode: .usb, filterHz: 2700,
            stepHz: 100, bandName: "20M", antenna: "RF1", signalDbm: -140, snrDb: nil, agc: .med,
            ritEnabled: false, ritOffsetHz: 0, xitEnabled: false, xitOffsetHz: 0,
            splitTx: false, isTxVFO: false,
            quickToggles: toggles(["ATT", "LNA +20", "NB", "NR", "ANF", "NOTCH", "SQ", "APF"], on: [])),
        frontEnd: FrontEndSnapshot(
            lnaDb: 20, lnaRange: -12...48, autoLna: true, overload: false,
            inputs: ["RF1", "Alt"], selectedInput: "RF1"),
        audio: AudioSnapshot(
            afGainDb: 12, volume: 0.62, muted: false, volume2: 0.50, muted2: false, balance: 0.0,
            outputDevice: "MacBook Pro Speakers", binaural: false, monitorTx: false,
            monLevel: 0.40, outputDevices: ["HL2 audio jack (AK4951)", "MacBook Pro Speakers"],
            outputDeviceIndex: 1),
        dsp: DSPSnapshot(
            toggles: toggles(
                ["NB", "BIN", "NR", "NNR", "ANF", "LMS", "SQ", "APF", "NF 2", "SNB"],
                on: ["NR", "ANF", "NF 2"]),
            nrMode: 2, anfLevel: 0.4, nbLevel: 0.3, agcThresholdDbfs: -92, agcGainDb: 88,
            notches: [NotchInfo(offsetHz: -1_500, widthHz: 200, active: true),
                     NotchInfo(offsetHz: 2_400, widthHz: 120, active: true)],
            squelchOn: false),
        band: BandSnapshot(
            tabs: ["Ham", "BC", "Gen", "Time"], selectedTab: "Ham",
            bands: ["160", "80", "60", "40", "30", "20", "17", "15", "12", "10", "6", "WWV"],
            selectedBand: "40",
            broadcastBands: ["120m", "90m", "75m", "60m", "49m", "41m", "31m", "25m", "22m", "19m", "16m", "13m"],
            genSlots: [GenSlotChip(slot: 1, hz: 10_000_000, mode: "AM"),
                       GenSlotChip(slot: 2, hz: 15_000_000, mode: "AM"),
                       GenSlotChip(slot: 3, hz: 1_000_000, mode: "AM")],
            timeStations: [
                TimeStationChip(id: "WWV", name: "WWV (Fort Collins, CO)", mode: "AM",
                                frequenciesHz: [2_500_000, 5_000_000, 10_000_000, 15_000_000, 20_000_000, 25_000_000]),
                TimeStationChip(id: "WWVH", name: "WWVH (Kekaha, HI)", mode: "AM",
                                frequenciesHz: [2_500_000, 5_000_000, 10_000_000, 15_000_000]),
                TimeStationChip(id: "CHU", name: "CHU (Ottawa, ON)", mode: "USB",
                                frequenciesHz: [3_330_000, 7_850_000, 14_670_000]),
            ]),
        filter: FilterSnapshot(
            rxLowHz: 100, txLowHz: 100, bwLocked: true,
            txBandwidthLabel: "2.7 kHz"),
        display: DisplaySnapshot(
            spanLowHz: 7_060_000, spanHighHz: 7_200_000,
            subSpanLowHz: 14_125_000, subSpanHighHz: 14_265_000, zoom: 2.0, wheelStepHz: 500,
            peakHold: .seconds(2), bandPlanVisible: true,
            bandPlan: [
                BandPlanSegment(lowHz: 7_060_000, highHz: 7_074_000, label: "CW/DIG", kind: .cwDigital),
                BandPlanSegment(lowHz: 7_074_000, highHz: 7_080_000, label: "DIG", kind: .digital),
                BandPlanSegment(lowHz: 7_080_000, highHz: 7_125_000, label: "SSB", kind: .phone),
                BandPlanSegment(lowHz: 7_125_000, highHz: 7_175_000, label: "SSB", kind: .phone),
                BandPlanSegment(lowHz: 7_175_000, highHz: 7_200_000, label: "SSB", kind: .phone),
            ],
            spots: [
                Spot(call: "LA7TN", frequencyHz: 7_085_500, kind: .dx, mode: "LSB"),
                Spot(call: "FT8", frequencyHz: 7_074_500, kind: .watering, mode: "DIGU"),
                Spot(call: "IQ2CF", frequencyHz: 7_100_300, kind: .dx, mode: "LSB"),
                Spot(call: "EA3BDE", frequencyHz: 7_137_200, kind: .own, mode: "LSB"),
                Spot(call: "MM7CEH", frequencyHz: 7_163_000, kind: .dx, mode: "LSB"),
                Spot(call: "G0AKH/P", frequencyHz: 7_176_000, kind: .dx, mode: "LSB"),
                Spot(call: "S52DC", frequencyHz: 7_188_000, kind: .dx, mode: "LSB"),
            ],
            // Main 7.1285 MHz LSB 2.7 kHz; Sub 14.195 MHz USB 2.7 kHz.
            mainCarrierHz: 7_128_500, mainPassband: 7_125_800...7_128_500,
            subCarrierHz: 14_195_000, subPassband: 14_195_000...14_197_700,
            subOverlay: nil, subSpectrumAvailable: true,
            dbRange: DbRange(floor: -130, ceiling: -20, auto: false),
            waterfallRange: DbRange(floor: -120, ceiling: -20, auto: false),
            waterfallRowsPerSecond: 20, waterfallColors: .custom(baseRGB: 0x30B0FF),
            peakDecayDbps: 10, smoothing: 3, exactTuning: false, stickyWheel: true,
            spotsVisible: true, txAxis: false),
        propagation: PropagationSnapshot(
            sfi: 142, aIndex: 8, kIndex: 2,
            bands: [
                BandCondition(band: "80", quality: .good), BandCondition(band: "40", quality: .good),
                BandCondition(band: "30", quality: .good), BandCondition(band: "160", quality: .good),
                BandCondition(band: "20", quality: .fair), BandCondition(band: "17", quality: .fair),
                BandCondition(band: "15", quality: .fair), BandCondition(band: "12", quality: .poor),
                BandCondition(band: "11", quality: .poor), BandCondition(band: "10", quality: .poor),
            ]),
        transmit: TransmitSnapshot(
            state: .idle, drivePct: 100, tunePct: 50, micGainDb: -5, monitorLevel: 0.40,
            voxEnabled: true, attOnTx: false, swrProtectArmed: true, paCapture: false,
            psEnabled: true, psFeedback: 154, fwdPowerW: 0, ratedPowerW: 100, swr: 1.00, alcDb: -30, micLevelDb: -40),
        telemetry: TelemetrySnapshot(
            temperatureC: 31.4, supplyV: nil, paCurrentA: 0.00, cpuPct: 6, tciClients: 2,
            // 2026-11-23 09:17:29 UTC
            utc: Date(timeIntervalSince1970: 1_795_425_449),
            timeZone: TimeZone(identifier: "Europe/Oslo")!, graphics: "Metal · 120 fps"),
        session: SessionSnapshot(
            profileName: "SSB working", profileModified: true, recordingElapsed: 761,
            txDSPOn: ["Speech": true, "EQ": true, "Combinator": false, "Plating": false, "RX EQ": false],
            tools: ["Tuner", "CW Decoder", "QSO", "PureSignal", "Amp", "QRV",
                    "Freq cal"],
            apps: ["FLDigi", "WSJT-X"],
            zeroBeat: ZeroBeatSnapshot(on: true, active: true, valid: true, offsetHz: -40),
            statusMessage: "Tuned to 7.128 500 LSB", ctunEnabled: true, vfoLocked: false,
            focused: .main))
}
