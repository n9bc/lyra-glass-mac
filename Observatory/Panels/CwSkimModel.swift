import Foundation
import Observation

// CW Skim (CONTEXT.md: CW Skim): what the engine's skimmer publishes, and the panel's model.
// The live engine (`LyraEngineFacade`, see `Bridge/LyraEngineFacade+Panels.swift`) and
// `MockCwSkimBackend` conform.  The engine rate-limits its updates to about ten a second.

/// One signal CW Skim is following (Skim row).
struct CwSkimRow: Equatable, Identifiable, Sendable {
    var id: Int
    var freqHz: Double
    var snrDb: Double
    var wpm: Int
    var text: String
    var firstSeenMs: Int64
    var lastHeardMs: Int64
}

/// A Skim spot: a callsign CW Skim decoded here.
struct CwSkimSpot: Equatable, Identifiable, Sendable {
    var call: String
    var freqHz: Double
    var snrDb: Double
    var wpm: Int
    var lastHeardMs: Int64
    var id: String { call }
}

/// One column of the Live tab's waterfall: the skim span's spectrum since the column before,
/// with a strong station's keying sidebands taken off (`src/dsp/skim/SkimWaterfall.h`).
struct CwSkimColumn: Equatable, Sendable {
    /// Goes up by one per column, on through restarts of the engine's skimmer.
    var serial: Int64
    var lowHz: Double
    var binHz: Double
    /// dB over the noise floor, lowest frequency first.
    var db: [Float]
}

struct CwSkimState: Equatable, Sendable {
    var enabled = false
    /// The engine's status word: "off", "loading", "model not found", "outside CW segment",
    /// "paused for TX" or "skimming".
    var status = "off"
    /// By frequency.
    var rows: [CwSkimRow] = []
    var spots: [CwSkimSpot] = []
    /// RX1's carrier, which the Live tab centres on.
    var vfoHz: Double = 0
    /// The skim span; both 0 outside the CW segment.
    var spanLowHz: Double = 0
    var spanHighHz: Double = 0
    /// The Skim colour setting, "#rrggbb".
    var skimColor = "#00e5ff"
    /// The Spectrum card's waterfall speed setting, in its rows (one screen pixel each) a second.
    var spectrumRowsPerSecond = 20
}

/// The Live tab's waterfall speed.
enum CwSkimWaterfallSpeed: String, CaseIterable, Identifiable, Sendable {
    case spectrum, slow, medium, fast, fastest

    nonisolated static let defaultsKey = "cwSkim.waterfallSpeed"
    /// What the engine can make.
    nonisolated static let limits = 1.0...60.0

    var id: String { rawValue }
    var label: String {
        switch self {
        case .spectrum: "Same as Spectrum"
        case .slow: "Slow"
        case .medium: "Medium"
        case .fast: "Fast"
        case .fastest: "Fastest"
        }
    }

    /// Columns are a point wide and the Spectrum's rows a screen pixel high, so to move as far
    /// across the screen a second it takes `rowsPerSecond` / `pixelsPerPoint` columns.
    func columnsPerSecond(spectrumRowsPerSecond rows: Int, pixelsPerPoint: Double) -> Double {
        switch self {
        case .spectrum:
            min(max(Double(rows) / max(pixelsPerPoint, 0.1), Self.limits.lowerBound), Self.limits.upperBound)
        case .slow: 2
        case .medium: 5
        case .fast: 10
        case .fastest: 40
        }
    }
}

@MainActor
protocol CwSkimBackend: AnyObject {
    /// Nil when the engine has no CW Skim.
    func cwSkimState() -> CwSkimState?
    func setCwSkimEnabled(_ on: Bool)
    /// The Live tab's waterfall speed, 0 while none is on screen: then the engine makes none and
    /// reports none.
    func setCwSkimColumnsPerSecond(_ perSecond: Double)
    /// The newest waterfall column's serial.
    var cwSkimColumnSerial: Int64 { get }
    /// The waterfall columns after `serial`, oldest first, of the last 120.
    func cwSkimColumns(after serial: Int64) -> [CwSkimColumn]
    /// Tunes RX1 to a Skim row's frequency, in CWU unless already in CW.
    func tuneCwSkim(hz: Double)
    /// A Skim spot click: the spot bus tunes it as a panadapter click does.
    func activateCwSkimSpot(call: String)
}

/// The Spots tab's columns.
enum CwSkimSpotColumn: Sendable {
    case call, frequency, wpm, snr, lastHeard
}

struct CwSkimSpotSort: Equatable, Sendable {
    var column: CwSkimSpotColumn
    var ascending: Bool
}

enum CwSkimMath {
    /// Ties fall back to frequency, so the order never jumps between refreshes.
    static func sorted(_ spots: [CwSkimSpot], by sort: CwSkimSpotSort) -> [CwSkimSpot] {
        spots.sorted { a, b in
            func cmp<T: Comparable>(_ x: T, _ y: T) -> Bool? { x == y ? nil : (sort.ascending ? x < y : x > y) }
            let first: Bool? = switch sort.column {
            case .call: cmp(a.call, b.call)
            case .frequency: cmp(a.freqHz, b.freqHz)
            case .wpm: cmp(a.wpm, b.wpm)
            case .snr: cmp(a.snrDb, b.snrDb)
            case .lastHeard: cmp(a.lastHeardMs, b.lastHeardMs)
            }
            return first ?? (a.freqHz < b.freqHz)
        }
    }

    /// kHz with two decimals, as the cluster shows spots.
    static func freqText(_ hz: Double) -> String { String(format: "%.2f", hz / 1000) }
    static func snrText(_ db: Double) -> String { "\(Int(db.rounded())) dB" }
    static func wpmText(_ wpm: Int) -> String { wpm > 0 ? "\(wpm)" : "—" }
    static func ageText(nowMs: Int64, lastHeardMs: Int64) -> String {
        let s = max(0, (nowMs - lastHeardMs) / 1000)
        return s < 60 ? "\(s) s" : "\(s / 60) min"
    }

    static func statusText(_ status: String) -> String {
        switch status {
        case "off": "Off"
        case "loading": "Loading Deep CW…"
        case "model not found": "Deep CW model not found"
        case "outside CW segment": "Outside the CW segment"
        case "paused for TX": "Paused while transmitting"
        case "skimming": "Skimming"
        default: status
        }
    }
}

@MainActor @Observable
final class CwSkimModel {
    private let backend: any CwSkimBackend
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var state = CwSkimState()
    private(set) var available = true

    init(backend: any CwSkimBackend, defaults: UserDefaults = .standard) {
        self.backend = backend
        self.defaults = defaults
        waterfallSpeed = defaults.string(forKey: CwSkimWaterfallSpeed.defaultsKey)
            .flatMap(CwSkimWaterfallSpeed.init) ?? .slow
        reload()
    }

    var statusText: String { CwSkimMath.statusText(state.status) }

    /// Newest heard first until the operator picks a column.
    private(set) var spotSort = CwSkimSpotSort(column: .lastHeard, ascending: false)
    var sortedSpots: [CwSkimSpot] { CwSkimMath.sorted(state.spots, by: spotSort) }

    /// A column header click: the same column flips; a new one starts A to Z for the call and
    /// frequency, highest first for the rest.
    func sortSpots(by column: CwSkimSpotColumn) {
        if spotSort.column == column {
            spotSort.ascending.toggle()
        } else {
            spotSort = CwSkimSpotSort(column: column, ascending: column == .call || column == .frequency)
        }
    }

    func reload() {
        guard var s = backend.cwSkimState() else {
            available = false
            sentColumnsPerSecond = nil
            return
        }
        available = true
        s.rows.sort { $0.freqHz < $1.freqHz }
        if !s.enabled, !waterfall.isEmpty { waterfall = [] }
        if s != state { state = s }
        setColumnsPerSecond()
    }

    // MARK: Live tab

    /// The waterfall's width: a minute at Slow, three seconds at Fastest.
    static let waterfallColumns = 120
    /// The Live tab's waterfall, oldest first.  Empty until one is on screen.
    private(set) var waterfall: [CwSkimColumn] = []
    /// Remembered between launches.
    private(set) var waterfallSpeed: CwSkimWaterfallSpeed
    @ObservationIgnored private var lastSerial: Int64 = 0
    @ObservationIgnored private var panelOpen = true
    /// Those on screen. Weak, so that one that goes without a word does not count for ever.
    @ObservationIgnored private let waterfallViews = NSHashTable<AnyObject>.weakObjects()
    private var waterfallIsUp: Bool { panelOpen && waterfallViews.anyObject != nil }
    @ObservationIgnored private var pixelsPerPoint = 2.0
    /// What the engine was last told; nil when it is not there to be told.
    @ObservationIgnored private var sentColumnsPerSecond: Double?

    func setWaterfallSpeed(_ speed: CwSkimWaterfallSpeed) {
        guard speed != waterfallSpeed else { return }
        waterfallSpeed = speed
        defaults.set(speed.rawValue, forKey: CwSkimWaterfallSpeed.defaultsKey)
        setColumnsPerSecond()
    }

    /// The panel's window or card opened or closed: a closed window keeps its views.
    func panelShown(_ open: Bool) {
        panelOpen = open
        if open { reload() }
        setColumnsPerSecond()
    }

    /// A waterfall came on screen or left it, said as often as it likes. Each is known by its view,
    /// as a card moving to its own window can show the new one before the old one goes.
    func waterfallShown(_ shown: Bool, in view: AnyObject) {
        if shown { waterfallViews.add(view) } else { waterfallViews.remove(view) }
        setColumnsPerSecond()
    }

    /// Screen pixels to a point of the waterfall as it is drawn, a scaled card's scale included.
    func setWaterfallScale(pixelsPerPoint p: Double) {
        guard p > 0, p != pixelsPerPoint else { return }
        pixelsPerPoint = p
        setColumnsPerSecond()
    }

    private func setColumnsPerSecond() {
        let shown = waterfallIsUp
        // What passes unseen is not made, and would leave a hole: the next one starts empty.
        if !shown, !waterfall.isEmpty { waterfall = [] }
        guard available else { return }
        let speed = shown ? waterfallSpeed.columnsPerSecond(spectrumRowsPerSecond: state.spectrumRowsPerSecond,
                                                            pixelsPerPoint: pixelsPerPoint) : 0
        guard speed != sentColumnsPerSecond else { return }
        // The engine still has the last ones made for a waterfall that went.
        if shown, (sentColumnsPerSecond ?? 0) == 0 { lastSerial = max(lastSerial, backend.cwSkimColumnSerial) }
        sentColumnsPerSecond = speed
        backend.setCwSkimColumnsPerSecond(speed)
    }

    /// The engine has new columns: reads those after the last one read, so none is lost or drawn
    /// twice however late this comes.
    func columnsArrived() {
        guard waterfallIsUp else { return setColumnsPerSecond() }     // none is, so no more of them
        guard state.enabled else { return }
        let new = backend.cwSkimColumns(after: lastSerial)
        guard let last = new.last else { return }
        lastSerial = last.serial
        waterfall = Array((waterfall + new).suffix(Self.waterfallColumns))
    }

    private(set) var liveWidthHz = CwSkimLive.defaultWidthHz
    /// The operator's drag away from the VFO.
    private(set) var liveOffsetHz = 0.0

    /// Nil while CW Skim is off, outside the CW segment, or before the engine reports a VFO.
    var liveSlice: CwSkimSlice? {
        guard state.enabled, state.vfoHz > 0, state.spanHighHz > state.spanLowHz else { return nil }
        return CwSkimLive.slice(vfoHz: state.vfoHz, offsetHz: liveOffsetHz, widthHz: liveWidthHz,
                                spanLowHz: state.spanLowHz, spanHighHz: state.spanHighHz)
    }

    func zoomLive(by factor: Double) { liveWidthHz = CwSkimLive.zoomed(widthHz: liveWidthHz, by: factor) }

    /// Kept to where the slice can actually go, so a drag past the span's edge does not leave
    /// slack to drag back through.
    func setLiveOffset(_ hz: Double) {
        liveOffsetHz = hz
        if let s = liveSlice { liveOffsetHz = s.centreHz - state.vfoHz }
    }

    /// Spotted calls, for drawing them in the Skim colour in the rows' text.
    var spottedCalls: Set<String> { Set(state.spots.map(\.call)) }

    func setEnabled(_ on: Bool) {
        backend.setCwSkimEnabled(on)
        reload()
    }

    func tune(_ row: CwSkimRow) { backend.tuneCwSkim(hz: row.freqHz) }

    func tune(_ spot: CwSkimSpot) { backend.activateCwSkimSpot(call: spot.call) }
}

/// An in-memory CW Skim for sample data and tests.
@MainActor
final class MockCwSkimBackend: CwSkimBackend {
    var state: CwSkimState?
    private(set) var enabledCalls: [Bool] = []
    private(set) var tunedHz: [Double] = []
    private(set) var activated: [String] = []
    /// The columns the engine has kept.
    var columns: [CwSkimColumn] = []
    private(set) var columnReads = 0
    private(set) var columnsPerSecondCalls: [Double] = []

    init(_ state: CwSkimState? = CwSkimState()) { self.state = state }

    func cwSkimState() -> CwSkimState? { state }
    func setCwSkimEnabled(_ on: Bool) {
        enabledCalls.append(on)
        state?.enabled = on
        state?.status = on ? "skimming" : "off"
    }
    func setCwSkimColumnsPerSecond(_ perSecond: Double) { columnsPerSecondCalls.append(perSecond) }
    var cwSkimColumnSerial: Int64 { columns.last?.serial ?? 0 }
    func cwSkimColumns(after serial: Int64) -> [CwSkimColumn] {
        columnReads += 1
        return columns.filter { $0.serial > serial }
    }
    func tuneCwSkim(hz: Double) { tunedHz.append(hz) }
    func activateCwSkimSpot(call: String) { activated.append(call) }
}
