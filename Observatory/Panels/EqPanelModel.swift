import Foundation
import Observation

/// One equaliser panel's state, read from the engine. Nothing is applied optimistically: an edit
/// goes to the engine, the engine reports the change, and `reload` reads it back.
@Observable @MainActor
final class EqPanelModel {
    /// Response samples across the graph (log-spaced), enough for a smooth curve.
    nonisolated static let responseSamples = 240

    let side: EqSide
    private(set) var state: EqState?
    /// The summed response in dB at `responseFrequencies`.
    private(set) var response: [Double] = []
    private(set) var responseFrequencies: [Double] = []
    /// The response at each band's own frequency: where a pass or notch band's node sits.
    private(set) var responseAtBands: [Double] = []
    private(set) var spectrumAfter: [Float] = []
    private(set) var spectrumBefore: [Float] = []
    private(set) var peakAfter = EqPeakHold()
    private(set) var peakBefore = EqPeakHold()
    private(set) var spectrumScale = EqSpectrumScale()

    @ObservationIgnored private let backend: any EqBackend
    @ObservationIgnored private var autoRange = EqAutoRange()
    @ObservationIgnored private let now: @MainActor () -> Date
    /// Analyzer frames are skipped while the panel is not on screen.
    @ObservationIgnored var isVisible = false

    init(side: EqSide, backend: any EqBackend, now: @escaping @MainActor () -> Date = { Date() }) {
        self.side = side
        self.backend = backend
        self.now = now
        reload()
    }

    var scale: EqGraphScale {
        EqGraphScale(bandwidthHz: state?.bandwidthHz ?? 0, mode: state?.mode ?? "")
    }

    /// The engine runs audio past this equaliser in the current mode.
    var bypassedByMode: Bool { state.map { side.bypassedInMode($0.mode) } ?? false }

    /// The RX scale follows the receive level; the TX mic scale stays at 0 dBFS.
    var autoRangesSpectrum: Bool { side == .rx }

    func reload() {
        let before = state
        state = backend.eqState(side)
        guard let state else {
            response = []
            responseAtBands = []
            return
        }
        let sc = scale
        let freqs = sc.sampleFrequencies(count: Self.responseSamples)
        responseFrequencies = freqs
        response = backend.eqResponse(side, at: freqs)
        responseAtBands = backend.eqResponse(side, at: state.bands.map(\.freqHz))
        // Turning Accumulate (or Before/After) off drops the held lines, as the Qt panel did.
        if !state.accumulate { peakAfter.reset() }
        if !state.accumulate || !state.beforeAfter { peakBefore.reset() }
        if state.analyzer == .off, before?.analyzer != .off {
            spectrumAfter = []
            spectrumBefore = []
        }
    }

    /// A new analyzer frame: read it, run the peak hold, move the auto-range.
    func spectrumFrame() {
        guard isVisible, let state, state.analyzer != .off else { return }
        spectrumAfter = backend.eqSpectrum(side, beforeEq: false)
        spectrumBefore = state.beforeAfter ? backend.eqSpectrum(side, beforeEq: true) : []
        if spectrumBefore.count != spectrumAfter.count { spectrumBefore = [] }
        if state.accumulate {
            peakAfter.feed(spectrumAfter, decay: state.peakDecay)
            if !spectrumBefore.isEmpty { peakBefore.feed(spectrumBefore, decay: state.peakDecay) }
        }
        if autoRangesSpectrum {
            spectrumScale.topDb = autoRange.update(loudestDb: loudestDrawn(state), at: now())
        }
    }

    /// The loudest level the graph draws, over the visible range: the trace, the before trace,
    /// and the held peaks (so a held peak never clips).
    private func loudestDrawn(_ state: EqState) -> Double {
        let sc = scale
        let arrays = [spectrumAfter, spectrumBefore, peakAfter.levels, peakBefore.levels]
        let m = arrays.map {
            EqGraphScale.bandMax($0, lo: EqGraphScale.fMin, hi: sc.fMax, nyquist: state.nyquistHz)
        }.max() ?? -200
        return m > -200 ? Double(m) : -.infinity
    }

    // MARK: - Edits

    func apply(_ edit: EqEdit) {
        backend.applyEq(edit, side: side)
    }

    /// The gain a band's node is drawn at: its own gain, or the curve under a gainless band.
    func nodeGain(_ i: Int) -> Double {
        guard let b = band(i) else { return 0 }
        if b.type.usesGain { return b.gainDb }
        return responseAtBands.indices.contains(i) ? responseAtBands[i] : 0
    }

    func band(_ i: Int) -> EqBand? {
        guard let state, state.bands.indices.contains(i) else { return nil }
        return state.bands[i]
    }

    /// Drags a band's node: the frequency always, the gain only for the types that have one.
    func drag(band i: Int, toFreq hz: Double, gain db: Double) {
        guard let b = band(i) else { return }
        apply(.freq(i, EqLimits.freqHz.clamp(hz)))
        if b.type.usesGain { apply(.gain(i, EqLimits.gainDb.clamp(db))) }
    }

    /// The scroll wheel widens or narrows the selected band: ×1.15 per notch up, ×0.87 down.
    func nudgeQ(band i: Int, notches: Int) {
        guard let b = band(i), notches != 0 else { return }
        let factor = pow(notches > 0 ? 1.15 : 0.87, Double(abs(notches)))
        apply(.q(i, EqLimits.q.clamp(b.q * factor)))
    }
}
