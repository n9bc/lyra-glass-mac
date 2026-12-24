import Foundation

/// The seam between the console and the radio engine. The live implementation wraps the C++
/// engine; tests use a fake. Every call is on the main thread.
/// One band-plan segment as the engine reports it, clipped to the visible window.
struct EngineSegment: Equatable, Sendable {
    var lowHz: Int64
    var highHz: Int64
    /// "CW", "DIG", "CW/DIG", "SSB", "FM", "CH1"..., or "" for a mixed segment.
    var label: String
    var channel: Bool
    /// A channel's QSY frequency (its unclipped low edge).
    var qsyHz: Int64?
    /// The engine's colour key: "CW", "DIG", "SSB", "FM", "MIX" or "BC"; "" when not reported.
    var kind: String = ""
    /// The operator's colour for this kind (0xRRGGBB) while it is not the default.
    var overrideRGB: UInt32? = nil
}

/// A band-plan landmark ("watering hole" or NCDXF beacon).
struct EngineLandmark: Equatable, Sendable {
    var hz: Int64
    var label: String
    var mode: String
    var beacon: Bool
}

/// One CB channel marker: "Ch19" on 27.185 MHz, with its nickname and click-tune mode.
struct EngineCbChannel: Equatable, Sendable {
    var hz: Int64
    var label: String
    var note: String
    var mode: String
}

/// A vertical marker on the frequency axis: a band edge ("40m") or a US licence-class phone
/// edge ("EXTRA", "GEN").
struct EngineBandEdge: Equatable, Sendable {
    var hz: Int64
    var label: String
}

struct EngineSpot: Equatable, Sendable {
    var call: String
    var hz: Int64
    var mine: Bool
    var mode: String
    /// `SpotStore`'s last-arrival time, ms since the epoch.
    var addedMs: Int64 = 0
    /// `SpotStore`'s DXCC country, ISO-2, "" when unknown.
    var country = ""
    /// This station is worked: a dupe, or worked on this band (the logbook, or SDRLogger+).
    var worked = false
    /// What working it would add to the log, as the logbook marked it.
    var need: SpotNeed? = nil
    /// The spotter's comment (read only for the whole list).
    var text = ""
    /// Who reported it ("W3LPL", "K1TTT-#"), "" when the source gives none (whole list only).
    var spotter = ""
    /// This station's CW Skim hears it now (whole list only).
    var skimHeard = false
}

/// The logbook's mark on a spot it has not worked (`SpotStore::setLogStatus` 1 and 2).
enum SpotNeed: Int, Equatable, Sendable { case newDxcc = 1, newBand = 2 }

/// What the logbook tells the engine about a spot (`SpotStore::setLogStatus`).
enum SpotLogStatus: Int, Sendable { case none, newDxcc, newBand, worked }

extension EngineFacade {
    func ncdxfStation(hz: Int64) -> String { "" }
    /// The whole state, display included.
    func readState() -> EngineState { readState(includingDisplay: true) }
}

/// What the engine draws on the frequency axis for one centre and span.
struct EngineOverlays: Equatable, Sendable {
    var segments: [EngineSegment] = []
    var landmarks: [EngineLandmark] = []
    var spots: [EngineSpot] = []
    /// `BandPlan::edges` and `classEdges`, whatever the display flags.
    var bandEdges: [EngineBandEdge] = []
    var classEdges: [EngineBandEdge] = []
    /// `BandPlan::cbChannels`: empty unless the CB band is enabled.
    var cbChannels: [EngineCbChannel] = []
    /// The NCDXF station on each beacon landmark's frequency, "<call> — <QTH>". The slot moves
    /// every 10 s, so the backend refreshes it; a beacon with no entry has no station to show.
    var beaconStations: [Int64: String] = [:]
    /// `SpotStore::displayMax` (0 = no limit). `spots` is not cut to it: the console applies it.
    var spotDisplayMax = SpectrumOverlayControls.defaultMaxLabels
}

@MainActor
protocol EngineFacade: AnyObject {
    /// The engine's state. With `includingDisplay` false the display read (which copies the
    /// waterfall palette) is skipped and `display` is left at its defaults: the caller keeps the
    /// display it already holds, for changes that cannot have moved it (meters only). The same goes for
    /// `transverters` and `meterCard`.
    func readState(includingDisplay: Bool) -> EngineState
    /// The meter card on a meter tick: the levels now, with the marks of `last`; nil once no face is picked.
    func readMeterCard(after last: MeterCardReading) -> MeterCardReading?
    /// Band-plan segments, landmarks and spots in the window `centreHz` +/- `spanHz` / 2. It is
    /// allocation-heavy, so callers re-read only when the window or a display flag changes.
    func readOverlays(centreHz: Int64, spanHz: Int64) -> EngineOverlays
    /// `BandPlan::ncdxfStation`: the beacon station on `hz` now, or "" off a beacon frequency.
    func ncdxfStation(hz: Int64) -> String
    /// Registers the one change handler.
    func observe(_ onChange: @escaping @MainActor (EngineChange) -> Void)
    func perform(_ calls: [EngineCall])
    /// Moves the locked CTUN display centre (`HL2Stream::setCtuneCenterHz`).
    func setCtuneCenter(_ hz: UInt32)
    /// Writes the zoom preference the engine's zoom binding follows (`Prefs::setZoom`).
    func setZoomPreference(_ zoom: Double)
    func setScrollStepPreference(_ hz: Int)
    func setRound100Preference(_ on: Bool)
    func setPeakPreference(enabled: Bool, secs: Double)
    func setSmoothingPreference(_ value: Int)
    func setBandPlanSegmentsPreference(_ on: Bool)
    func setShowSpotsPreference(_ on: Bool)
    func setSpotDisplayMaxPreference(_ n: Int)
    /// `SpotStore::allSpots`: every spot the bank keeps, newest first.
    func readAllSpots() -> [EngineSpot]
    /// `SpotStore::setLogStatus` for `call` on the band holding `hz`.
    func setSpotLogStatus(call: String, hz: Int64, _ status: SpotLogStatus)
    /// `SpotStore::showRbn`: the display draws these in place of the bank's spots; nil for the bank's.
    func showRbn(_ spots: [EngineSpot]?)
    func setStepPreference(_ receiver: ReceiverID, hz: Int)
    func quitApplication()
    /// One diagnostic line in the engine log ("[console] ...").
    func trace(_ line: String)
}

extension EngineFacade {
    func trace(_ line: String) {}
    func readAllSpots() -> [EngineSpot] { [] }
    func setSpotLogStatus(call: String, hz: Int64, _ status: SpotLogStatus) {}
    func showRbn(_ spots: [EngineSpot]?) {}
}
