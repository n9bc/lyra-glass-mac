import Foundation

/// One entry of the engine's amateur band table (`lyra::amateurBands()`).
struct EngineBand: Equatable, Sendable {
    var name: String
    var lowHz: UInt32
    var highHz: UInt32
    var defaultHz: UInt32
}

/// One GEN general-coverage slot (`GenSlots`): the frequency and mode its chip recalls.
struct EngineGenSlot: Equatable, Sendable {
    /// 1, 2 or 3.
    var slot: Int
    var hz: Int64
    var mode: String
    /// The operator's label, or "".
    var label: String = ""
}

/// One HF time station (`TimeStations::stations`), in the TIME cycle's order.
struct EngineTimeStation: Equatable, Sendable {
    /// "WWV", "CHU"...
    var id: String
    /// "WWV (Fort Collins, CO)".
    var name: String
    /// "AM", or "USB" for CHU.
    var mode: String
    var freqsKhz: [Int]
}

/// Plain values mirroring the radio engine, read in one pass on the main thread. Field meanings,
/// units and sentinels are in `.superpowers/sdd/m3-engine-api-map.md` A1-A10. Unreported
/// readings are NaN (or -1 for `swr`, or the -140 dBm S-meter floor); the mapper turns them into
/// nil. The engine keeps its last readings after the link goes down, so the mapper also drops
/// every reading unless the connection is streaming. Fields may be NaN wherever the engine can
/// return NaN; the mapper never converts a NaN to an integer.
struct EngineState: Equatable, Sendable {
    struct Radio: Equatable, Sendable {
        var rx1Hz: UInt32 = 0
        var markerOffsetHz = 0
        var rx2Hz: UInt32 = 0
        var markerOffsetHzRx2 = 0
        var vfoBHz: UInt32 = 0
        var subEnabled = false
        var splitEnabled = false
        var focusedRx = 1
        var ritEnabled = false
        var ritHz = 0
        var xitEnabled = false
        var xitHz = 0
        var ctuneEnabled = false
        var ctuneCenterHz: UInt32 = 0
        var splitShiftHz = 0
        /// Set while an old stretch of the band plays: the rest here is its receiver, and this is where the radio still is.
        var live: LiveReceiver?
        var replaying: Bool { live != nil }
        var cwPitchHz = 600
        /// The split is a repeater's offset (`HL2Stream::rptActive`).
        var rptActive = false

        /// How far the carrier sits from the dial in `mode`, which the radio may not be in yet
        /// (the engine's `cwMarkerOffsetForMode`).
        func markerOffset(in mode: RadioMode) -> Int {
            switch mode {
            case .cwu: cwPitchHz
            case .cwl: -cwPitchHz
            default: 0
            }
        }

        /// The carrier VFO B transmits on. Like RX1, the engine keeps it as a dial the CW pitch is added to.
        var vfoBCarrierHz: Int64 { Int64(vfoBHz) + Int64(markerOffsetHz) }
    }

    struct Filter: Equatable, Sendable {
        var mode = "USB"
        var modeRx2 = "USB"
        var rxBandwidth = 2700
        var rx2Bandwidth = 2700
        var stepHz = 1000
        var stepHzRx2 = 1000
        var filterLowHz = 100
        var txFilterLowHz = 100
        var txBandwidthHz = 2700
        var bwLocked = false
    }

    struct DSP: Equatable, Sendable {
        /// Lowercase: "off", "fast", "med", "slow". Shared by both receivers.
        var agcMode = "off"
        var agcThreshDb = 0.0
        /// NaN whenever WDSP is not running (`WdspEngine::agcMaxGainDb`).
        var agcMaxGainDb = Double.nan
        var nbEnabled = false
        /// 0...1
        var nbStrength = 0.0
        var binEnabled = false
        var nrEnabled = false
        /// 1...4
        var nrMode = 1
        var nnrEnabled = false
        var nnrAvailable = false
        var anfEnabled = false
        var lmsEnabled = false
        var squelchEnabled = false
        var apfEnabled = false
        var notchEnabled = false
        /// The manual notch list, offsets from the display centre.
        var notches: [NotchInfo] = []
        var notchCount: Int { notches.count }
        /// The levels below are NaN until the engine reports them.
        var lmsStrength = Double.nan
        var squelchThreshold = Double.nan
        var apfGainDb = Double.nan
        var binDepth = Double.nan
        var nnrMaskFloorDb = Double.nan
        var autoAgcMarginDb = Double.nan
        /// 0 Standard, 1 Premium.
        var nnrModel = 0
        var autoAgcThresh = false
        /// 0...1, NaN until the engine reports it.
        var anfStrength = Double.nan
        var snbEnabled = false
        /// EMNR's AEPF post-filter and noise-power estimator (0 OSMS, 1 MCRA).
        var aepfEnabled = false
        var npeMethod = 0
    }

    struct FrontEnd: Equatable, Sendable {
        var lnaDb = 0
        var autoLna = false
        var adcOverload = false
        /// 0 quiet, 1 seen recently, 2 sustained (the auto-attenuator acts on it).
        var adcOverloadTier = 0
        /// 0 = RF1, 2 = Alt.
        var rxPort = 0
    }

    struct Audio: Equatable, Sendable {
        var afGainDb = 0.0
        var volume = 0.0
        var muted = false
        var volumeRx2 = 0.0
        var mutedRx2 = false
        var balance = 0.0
        var monEnabled = false
        var monVolume = 0.0
        var outputDevice = ""
        /// Index 0 is the HL2 jack, then the PC outputs. The engine enumerates them once.
        var outputDevices: [String] = []
        var outputDeviceIndex = 0
    }

    struct Meters: Equatable, Sendable {
        var sMeterDbm = -140.0
        var sMeterDbmRx2 = -140.0
        var snrDb = Double.nan
        var sampleRateHz = 0
    }

    /// Display and Prefs-backed spectrum settings. Defaults are the Prefs defaults (map §2, §7);
    /// the facade reads them live (`consoleDisplay`).
    struct Display: Equatable, Sendable {
        /// Main span in Hz; 0 while no analyzer is running.
        var spanHz = 0
        /// The IQ rate, which is the Sub receiver's span.
        var iqRateHz = 0
        var zoom = 1.0
        var txOwnsAnalyzer = false
        /// Passband edges, signed offsets from the DDC centre (map §6.4).
        var passbandLowHz = 0.0
        var passbandHighHz = 0.0
        var passbandLowHzRx2 = 0.0
        var passbandHighHzRx2 = 0.0
        var rx2SpectrumAvailable = false
        var dbMin = -130.0
        var dbMax = -20.0
        var dbAuto = false
        var waterfallDbMin = -120.0
        var waterfallDbMax = -20.0
        var waterfallDbAuto = false
        var waterfallSpeed = 20
        var waterfallPalette = 0
        /// 768 bytes of RGB, or empty for the custom ramp.
        var waterfallLut: [UInt8] = []
        var waterfallBaseRGB: UInt32 = 0x30B0FF
        var peakEnabled = false
        /// 0 off, -1 hold, -2 live, above 0 seconds.
        var peakHoldSecs = 0.0
        var peakDecayDbps = 10.0
        var smoothing = 0
        /// Prefs.gridLevel (0-100) and Prefs.targetFps.
        var gridLevel = 35
        var targetFps = 60
        /// Prefs.noiseFloorEnabled / noiseFloorColor (0xRRGGBB) and Prefs.cursorReadout.
        var noiseFloorEnabled = true
        var noiseFloorRGB: UInt32 = 0x78C88C
        var cursorReadout = true
        /// WdspEngine.hoverHeard: the run that sounds, 0 for none.
        var hoverRun: UInt32 = 0
        /// Label the strongest passband peaks with their audio frequency and dB
        /// (Prefs.peakShowAudioHz / peakShowDb), in peakRGB (Prefs.peakColor, 0xRRGGBB).
        var peakShowAudioHz = false
        var peakShowDb = false
        var peakRGB: UInt32 = 0xFFBE5A
        var scrollStepHz = 1000
        var round100 = false
        var stickyWheel = true
        var bandPlanSegments = true
        var bandPlanLandmarks = true
        var bandPlanBeacons = false
        /// The band-edge lines and the US licence-class phone edges (Prefs.bandPlanEdges,
        /// bandPlanClassEdges).
        var bandPlanEdges = true
        var bandPlanClassEdges = false
        /// Prefs.cbBandEnabled: the 11 m / CB band chip and the channel markers.
        var cbBandEnabled = false
        var showSpots = true
    }

    struct Telemetry: Equatable, Sendable {
        var tempC = Double.nan
        var supplyV = Double.nan
        var paCurrentA = Double.nan
    }

    struct Transmit: Equatable, Sendable {
        var moxActive = false
        var txDisplayActive = false
        var txInhibit = false
        /// 0...255
        var driveRaw = 0
        var tuneDrivePct = 0
        var micGainDb = 0.0
        var vox = false
        /// `Prefs::wfIdEnabled`: the Waterfall ID is armed.
        var wfIdArmed = false
        var attOnTx = false
        var swrProtect = false
        var psArmed = false
        var psFeedback = 0
        var fwdPowerW = Double.nan
        /// `MeterModel::pwrRatedMaxW`, kept per radio.
        var ratedPowerW = 5.0
        /// -1 when there is no reading.
        var swr = -1.0
        var alcDb = Double.nan
        var micLevelDb = Double.nan
        /// The out-of-band advisory for the transmission on the air; nil when not
        /// transmitting, when it is in band, or when Prefs.bandPlanTxWarn is off.
        var bandWarning: TxBandWarning? = nil
        /// The transmit signal's occupied bandwidth as offsets from its carrier, for the mode
        /// and TX filter (bandplan.h `txEmission`): 100...2900 for USB, -2900...-100 for LSB.
        var emissionLowOffsetHz = 0.0
        var emissionHighOffsetHz = 0.0
    }

    struct Session: Equatable, Sendable {
        var profileName = ""
        var profileModified = false
        var statusMessage = ""
    }

    struct Link: Equatable, Sendable {
        var running = false
        var p2Running = false
        /// The active rig speaks protocol 2; known while disconnected.
        var isP2Rig = false
        var datagramsPerSec = 0.0
        var targetIp = ""
        var savedIp = ""
        var rigLabel = ""
        var firmware: String?
        var autoConnectOnLaunch = false
    }

    /// The HamQSL feed (`SolarService`). -1 is a number the feed did not give; ratings are
    /// 0 unknown, 1 good, 2 fair, 3 poor, one per band.
    struct Propagation: Equatable, Sendable {
        var valid = false
        var daylight = true
        var sfi = -1
        var aIndex = -1
        var kIndex = -1
        var bands: [String] = []
        var ratings: [Int] = []
        var updated = ""
        var error = ""
    }

    /// Profiles, rack stages (on = not bypassed) and the captured-profile NR.
    struct Controls: Equatable, Sendable {
        var profileNames: [String] = []
        /// The profiles that change only the transmit audio.
        var voiceNames: [String] = []
        var speechOn = false
        var txEqOn = false
        var combinatorOn = false
        var plateOn = false
        var rxEqOn = false
        var rxEqAvailable = false
        var noiseCapturing = false
        var noiseCaptureProgress = 0.0
        var noiseProfileValid = false
        var noiseApplyEnabled = false
        var noiseCaptureSeconds = 5.0
        /// NR-C tuning: strength 1...5, floor -30...-3 dB, smoothing 0...0.95, NaN until the
        /// engine reports them; the FFT size (2048, 4096 or 8192), 0 until reported.
        var noiseStrength = Double.nan
        var noiseFloorDb = Double.nan
        var noiseSmoothing = Double.nan
        var noiseFftSize = 0
        var noiseProfiles: [NoiseProfileChoice] = []
        var noiseActiveProfile = ""
        var toolNames: [String] = []
        var openToolNames: [String] = []
        var appNames: [String] = []
        var recorderAvailable = false
        var recording = false
        var recordingSeconds = 0.0
        var zeroBeatOn = false
        var zeroBeatActive = false
        var zeroBeatValid = false
        var zeroBeatOffsetHz = 0.0
        var txLive = false
        var paEnabled = false
        /// Empty while SWR protect is not tripped, else the engine's reason ("SWR 3.4:1").
        var swrTripReason = ""
        /// Why the last press or text to key was refused, for the operator; empty once keying is allowed.
        var keyRefusedText = ""
        /// That is about a key or foot switch that is still down, not one of the locks (TX off, TX Inhibit).
        var keyRefusedByKey = false
        /// One more with each press that was refused with `keyRefusedText` there already.
        var refusedPresses = 0
        /// Why CW is stopped, for the operator; empty while it may key, and while MOX transmits.
        var cwStopText = ""
        /// Prefs.spaceBarPttEnabled (default on in the engine).
        var spaceBarPtt = false
        /// The MCP server (`McpServer`) and its transmit guard (`TxGuard`), for the top bar's
        /// badge: listening, the operator's "Allow MCP clients to transmit", a key-down held
        /// (asked for or on the air) and its kind ("MOX", "TUNE", "2-Tone", "CW"; "" while not
        /// keyed) and seconds left (0 while not keyed), MCP transmit stopped until re-armed and
        /// why, and the name the last MCP client gave.
        var mcpRunning = false
        var mcpAllowTransmit = false
        var mcpTxKeyed = false
        var mcpTxOnAir = false
        var mcpTxKind = ""
        var mcpTxSecondsLeft = 0.0
        var mcpTxBlocked = false
        var mcpTxBlockReason = ""
        var mcpLastClient = ""
    }

    var radio = Radio()
    var filter = Filter()
    var dsp = DSP()
    var frontEnd = FrontEnd()
    var audio = Audio()
    var meters = Meters()
    var display = Display()
    var bands: [EngineBand] = []
    /// The shortwave broadcast meter bands (`lyra::broadcastBands()`), named by their band-memory
    /// key ("bc_49m"). Kept apart from `bands`: 41 m broadcast overlaps 40 m amateur.
    var broadcastBands: [EngineBand] = []
    /// GEN1...GEN3, and the slot that owns RX1 (0 for none).
    var genSlots: [EngineGenSlot] = []
    var genActiveSlot = 0
    var timeStations: [EngineTimeStation] = []
    /// Set up and switched on in Lyra Glass's Settings; none in Lyra Mac Edition.
    var transverters: [Transverter] = []
    /// Nil until a face is picked for Lyra Glass's S-Meter card.
    var meterCard: MeterCardReading?
    var telemetry = Telemetry()
    var transmit = Transmit()
    var session = Session()
    var link = Link()
    var propagation = Propagation()
    var controls = Controls()

    /// A quiet, disconnected engine, for tests.
    static let idle = EngineState()
}
