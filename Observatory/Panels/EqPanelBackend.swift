import Foundation

// What the native equaliser panels read and change. The live engine (`LyraEngineFacade`, see
// `Bridge/LyraEngineFacade+Panels.swift`) and the in-memory `MockEqBackend` conform. Every edit
// lands on the engine's own EqModel, so the Qt dock (while it still exists), the profile and the
// saved state all see the same change.

/// The two equalisers: the mic rack (TX) and the receive audio after the receiver's DSP (RX).
/// Raw values match the facade's `LyraEqSide`.
enum EqSide: Int, Sendable {
    case tx = 0, rx = 1

    var title: String { self == .rx ? "RX EQ" : "TX EQ" }
    /// The name the engine reports this panel's changes under.
    var panelKey: String { self == .rx ? "rxeq" : "txeq" }

    /// Modes in which the engine runs audio past this equaliser. RX bypasses it in the digital
    /// data modes only; the TX rack is also moot in CW.
    nonisolated func bypassedInMode(_ mode: String) -> Bool {
        let m = mode.uppercased()
        switch self {
        case .rx: return m == "DIGU" || m == "DIGL"
        case .tx: return ["DIGU", "DIGL", "CWU", "CWL"].contains(m)
        }
    }
}

/// A band's filter, in the engine's `ParamEq::Type` order.
enum EqFilterType: Int, CaseIterable, Identifiable, Sendable {
    case peak, lowShelf, highShelf, lowPass, highPass, bandPass, notch

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .peak: "Peak"
        case .lowShelf: "Low Shelf"
        case .highShelf: "High Shelf"
        case .lowPass: "Low Pass"
        case .highPass: "High Pass"
        case .bandPass: "Band Pass"
        case .notch: "Notch"
        }
    }

    /// Short name for the band tiles.
    var shortTitle: String {
        switch self {
        case .peak: "Peak"
        case .lowShelf: "Lo-Shelf"
        case .highShelf: "Hi-Shelf"
        case .lowPass: "Lo-Pass"
        case .highPass: "Hi-Pass"
        case .bandPass: "Bandpass"
        case .notch: "Notch"
        }
    }

    /// Peak and the shelves boost or cut; a notch's gain is its depth. The pass filters have
    /// no gain, only a slope or width (Q).
    var usesGain: Bool {
        switch self {
        case .peak, .lowShelf, .highShelf, .notch: true
        case .lowPass, .highPass, .bandPass: false
        }
    }
}

enum EqAnalyzerMode: Int, CaseIterable, Sendable {
    case off = 0, spectrum = 1, rta = 2

    var title: String {
        switch self {
        case .off: "Off"
        case .spectrum: "Spectrum"
        case .rta: "RTA"
        }
    }
}

/// How the Accumulate peak-hold line falls back. Raw values are the engine's.
enum EqPeakDecay: Int, CaseIterable, Sendable {
    case fast = 0, medium = 1, slow = 2, hold = 3, live = 4

    var title: String {
        switch self {
        case .live: "Live"
        case .fast: "Fast"
        case .medium: "Medium"
        case .slow: "Slow"
        case .hold: "Hold (no decay)"
        }
    }

    /// Menu order, as the Qt panel listed them.
    nonisolated static let menuOrder: [EqPeakDecay] = [.live, .fast, .medium, .slow, .hold]
}

/// Engine limits (src/eqmodel.cpp). The engine clamps too; the panel clamps first so what it
/// shows while dragging is what the engine will hold.
enum EqLimits {
    nonisolated static let freqHz: ClosedRange<Double> = 20...20_000
    nonisolated static let gainDb: ClosedRange<Double> = -15...15
    nonisolated static let q: ClosedRange<Double> = 0.2...10
    nonisolated static let makeupDb: ClosedRange<Double> = -24...24
}

struct EqBand: Equatable, Sendable {
    var enabled = true
    var type = EqFilterType.peak
    var freqHz = 1000.0
    var gainDb = 0.0
    var q = 1.0
}

struct EqState: Equatable, Sendable {
    var bypass = false
    var makeupDb = 0.0
    var selectedBand = 0
    var bands: [EqBand] = []
    var analyzer = EqAnalyzerMode.spectrum
    var accumulate = false
    var beforeAfter = false
    var peakDecay = EqPeakDecay.medium
    var nyquistHz = 24_000.0
    /// The passband the graph's range follows (RX or TX bandwidth for the current mode).
    var bandwidthHz = 2_800
    var mode = "USB"
}

/// One change to an equaliser.
enum EqEdit: Equatable, Sendable {
    case bypass(Bool)
    case makeup(Double)
    case select(Int)
    case enabled(Int, Bool)
    case type(Int, EqFilterType)
    case freq(Int, Double)
    case gain(Int, Double)
    case q(Int, Double)
    case resetBand(Int)
    case resetAll
    case analyzer(EqAnalyzerMode)
    case accumulate(Bool)
    case beforeAfter(Bool)
    case peakDecay(EqPeakDecay)
}

@MainActor
protocol EqBackend: AnyObject {
    /// Nil when that equaliser does not exist.
    func eqState(_ side: EqSide) -> EqState?
    /// The summed response in dB at each frequency, as the engine applies it.
    func eqResponse(_ side: EqSide, at hz: [Double]) -> [Double]
    /// The latest analyzer frame (dBFS per bin, DC to Nyquist); empty when there is none.
    func eqSpectrum(_ side: EqSide, beforeEq: Bool) -> [Float]
    func applyEq(_ edit: EqEdit, side: EqSide)
}

// MARK: - Mock

/// In-memory equalisers for previews and tests. Its response is a rough shape, not the engine's
/// biquad math. Edits report through `onChange`, as the engine does.
@MainActor
final class MockEqBackend: EqBackend {
    var states: [EqSide: EqState]
    var spectrum: [Float] = []
    var onChange: (@MainActor (String) -> Void)?
    private(set) var edits: [(edit: EqEdit, side: EqSide)] = []

    init() {
        let state = EqState(bands: Self.defaultBands)
        states = [.rx: state, .tx: state]
    }

    /// The engine's default layout (src/dsp/ParamEq.cpp seeds a spread of flat peaks).
    nonisolated static let defaultBands: [EqBand] =
        [32.0, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].map { EqBand(freqHz: $0) }

    func eqState(_ side: EqSide) -> EqState? { states[side] }

    func eqResponse(_ side: EqSide, at hz: [Double]) -> [Double] {
        guard let s = states[side], !s.bypass else { return hz.map { _ in 0 } }
        return hz.map { f in
            s.makeupDb + s.bands.filter(\.enabled).reduce(0) { sum, b in
                let octaves = log2(f / b.freqHz)
                let width = 1 / max(b.q, 0.2)
                switch b.type {
                case .peak, .notch: return sum + b.gainDb * exp(-pow(octaves / width, 2))
                case .lowShelf: return sum + b.gainDb / (1 + exp(octaves * 4))
                case .highShelf: return sum + b.gainDb / (1 + exp(-octaves * 4))
                case .lowPass: return sum + min(0, -12 * octaves)
                case .highPass: return sum + min(0, 12 * octaves)
                case .bandPass: return sum - 6 * abs(octaves) / width
                }
            }
        }
    }

    func eqSpectrum(_ side: EqSide, beforeEq: Bool) -> [Float] { spectrum }

    func applyEq(_ edit: EqEdit, side: EqSide) {
        edits.append((edit, side))
        guard var s = states[side] else { return }
        let valid = { (i: Int) in s.bands.indices.contains(i) }
        switch edit {
        case .bypass(let on): s.bypass = on
        case .makeup(let db): s.makeupDb = EqLimits.makeupDb.clamp(db)
        case .select(let i): if valid(i) { s.selectedBand = i }
        case .enabled(let i, let on): if valid(i) { s.bands[i].enabled = on }
        case .type(let i, let t): if valid(i) { s.bands[i].type = t }
        case .freq(let i, let hz): if valid(i) { s.bands[i].freqHz = EqLimits.freqHz.clamp(hz) }
        case .gain(let i, let db): if valid(i) { s.bands[i].gainDb = EqLimits.gainDb.clamp(db) }
        case .q(let i, let q): if valid(i) { s.bands[i].q = EqLimits.q.clamp(q) }
        case .resetBand(let i): if valid(i) { s.bands[i] = Self.defaultBands[i] }
        case .resetAll: s.bands = Self.defaultBands
        case .analyzer(let m): s.analyzer = m
        case .accumulate(let on): s.accumulate = on
        case .beforeAfter(let on): s.beforeAfter = on
        case .peakDecay(let d): s.peakDecay = d
        }
        states[side] = s
        onChange?(side.panelKey)
    }
}

extension ClosedRange where Bound == Double {
    nonisolated func clamp(_ v: Double) -> Double { Swift.min(Swift.max(v, lowerBound), upperBound) }
}
