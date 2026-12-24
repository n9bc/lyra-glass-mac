import Foundation

/// The Qt panadapter's display processing over one spectrum frame: time-based EWMA
/// smoothing, then per-bin peak hold over the smoothed trace. Pure CPU; allocation-free after
/// `resize`. Bins are dB, in the engine's 4096-bin order.
struct SpectrumTraceProcessor {
    /// Smoothed dB trace, one value per bin.
    private(set) var trace: [Float] = []
    /// Peak-hold trace; nil while peak hold is off.
    var peaks: [Float]? { peakActive ? peakStore : nil }

    private var peakStore: [Float] = []
    /// Seconds each bin's peak has sat above the trace without being refreshed.
    private var peakAge: [Double] = []
    private var peakActive = false
    private var lastPeak: PeakHoldSetting = .off
    private var seeded = false

    nonisolated init() {}

    /// Smoothing time constant, in seconds, for Prefs smoothing 1...10 (map section 7):
    /// `tau_frames = 1.2 * (12 / 1.2)^((s - 1) / 9)` at the Qt panadapter's nominal 60 fps.
    nonisolated static func smoothingTau(_ smoothing: Int) -> Double {
        let s = Double(min(max(smoothing, 1), 10))
        return 1.2 * pow(10.0, (s - 1) / 9) / 60
    }

    nonisolated mutating func resize(bins: Int) {
        guard bins != trace.count else { return }
        trace = [Float](repeating: -200, count: bins)
        peakStore = [Float](repeating: -200, count: bins)
        peakAge = [Double](repeating: 0, count: bins)
        seeded = false
        peakActive = false
    }

    /// Forgets the smoothed trace and the peaks; the next frame seeds both.
    nonisolated mutating func reset() {
        seeded = false
        peakActive = false
        lastPeak = .off
    }

    /// Drops the held peaks only; the smoothed trace stays. The next frame re-seeds the peaks
    /// from the trace, as when peak hold is first switched on.
    nonisolated mutating func clearPeaks() {
        peakActive = false
    }

    /// `dt` is the time since the previous ingest, so smoothing and decay do not depend on frame rate.
    nonisolated mutating func ingest(_ frame: UnsafeBufferPointer<Float>, dt: Double, smoothing: Int,
                                     peak: PeakHoldSetting, decayDbps: Double) {
        let n = trace.count
        guard n > 0, frame.count >= n, let src = frame.baseAddress else { return }
        let dt = max(dt, 0)

        // Smoothing.
        if !seeded || smoothing <= 0 {
            for i in 0..<n { trace[i] = src[i] }
        } else {
            let alpha = Float(1 - exp(-dt / Self.smoothingTau(smoothing)))
            for i in 0..<n { trace[i] += alpha * (src[i] - trace[i]) }
        }

        // Peaks. A mode change (or the first frame) re-seeds from the trace.
        guard peak != .off else {
            peakActive = false
            lastPeak = .off
            seeded = true
            return
        }
        let reseed = !seeded || !peakActive || peak != lastPeak
        peakActive = true
        lastPeak = peak
        seeded = true

        if reseed {
            for i in 0..<n { peakStore[i] = trace[i]; peakAge[i] = 0 }
            return
        }
        switch peak {
        case .off:
            break
        case .live:
            for i in 0..<n { peakStore[i] = trace[i] }
        case .hold:
            for i in 0..<n where trace[i] > peakStore[i] { peakStore[i] = trace[i] }
        case .seconds(let hold):
            let decay = Float(max(decayDbps, 0))
            for i in 0..<n {
                if trace[i] >= peakStore[i] {
                    peakStore[i] = trace[i]
                    peakAge[i] = 0
                    continue
                }
                let age = peakAge[i] + dt
                peakAge[i] = age
                if age > hold {
                    // Only the time past the hold window decays.
                    let t = Float(min(dt, age - hold))
                    peakStore[i] = max(trace[i], peakStore[i] - decay * t)
                }
            }
        }
    }
}

/// One labelled spectrum peak: where it sits across the span (0 left, 1 right), its level, and
/// the audio frequency it lands on in the receiver.
struct SpectrumPeak: Equatable, Sendable {
    var frac: Double
    var db: Float
    var audioHz: Double
}

/// The Qt panadapter's peak labels (`Panadapter::onFrame`, "Peak markers"), ported: the
/// strongest local maxima of the peak-hold trace inside the receive passband, well clear of the
/// noise, spaced so their labels read as a tidy strip.
extension SpectrumTraceProcessor {
    nonisolated static let maxPeakLabels = 8
    /// Minimum spacing between labelled peaks, in columns (one column per point).
    nonisolated static let peakSeparation = 40

    /// The peaks to label in `spec` (dB bins across the span), binned into `columns` columns,
    /// looking only at the `passband` columns. A peak must be a local maximum at least 6 dB over
    /// the passband's minimum and, with a measured `noiseFloorDb`, at least 8 dB over the floor.
    /// Strongest first, at most `maxPeakLabels`, each `peakSeparation` columns from the others.
    /// `audioHz` is left 0 for the caller. Empty when the pane or passband is too narrow.
    nonisolated static func findPeaks(_ spec: UnsafeBufferPointer<Float>, columns w: Int,
                                      passband: Range<Int>, noiseFloorDb: Double?) -> [SpectrumPeak] {
        let n = spec.count
        let pbLo = max(passband.lowerBound, 0), pbHi = min(passband.upperBound, w)
        guard let base = spec.baseAddress, n > 0, w >= 12, pbHi - pbLo > 10 else { return [] }
        var col = [Float](repeating: -300, count: w)
        for x in pbLo..<pbHi {
            let i0 = x * n / w
            let i1 = min(max((x + 1) * n / w, i0 + 1), n)
            var db: Float = -300
            for i in i0..<i1 where base[i].isFinite && base[i] > db { db = base[i] }
            col[x] = db
        }
        var mn = col[pbLo]
        for x in pbLo..<pbHi { mn = min(mn, col[x]) }
        var thr = mn + 6
        if let nf = noiseFloorDb, nf.isFinite { thr = max(thr, Float(nf) + 8) }
        let lo = max(pbLo + 1, 1), hi = min(pbHi - 1, w - 1)
        guard lo < hi else { return [] }
        var candidates: [(db: Float, x: Int)] = []
        for x in lo..<hi {
            let v = col[x]
            if v > col[x - 1], v >= col[x + 1], v >= thr { candidates.append((v, x)) }
        }
        candidates.sort { $0.db > $1.db }
        var chosen: [Int] = []
        var peaks: [SpectrumPeak] = []
        for c in candidates {
            guard chosen.allSatisfy({ abs(c.x - $0) >= peakSeparation }) else { continue }
            chosen.append(c.x)
            peaks.append(SpectrumPeak(frac: Double(c.x) / Double(w), db: c.db, audioHz: 0))
            if peaks.count >= maxPeakLabels { break }
        }
        return peaks
    }

    /// The audio frequency of a peak at `frac` across `lowHz...highHz`: its distance from the
    /// zero-beat point, so it reads the same in USB, LSB, CW and AM.
    nonisolated static func peakAudioHz(frac: Double, lowHz: Int64, highHz: Int64, zeroBeatHz: Int64) -> Double {
        guard highHz > lowHz else { return 0 }
        let hz = Double(lowHz) + frac * Double(highHz - lowHz)
        return abs(hz - Double(zeroBeatHz))
    }

    /// The label's frequency line, as Qt wrote it: below 1 kHz the nearest 10 Hz ("740 Hz"),
    /// from 1 kHz one decimal ("1.8 kHz").
    nonisolated static func peakHzText(_ hz: Double) -> String {
        if hz < 1000 { return "\(Int((hz / 10).rounded()) * 10) Hz" }
        return String(format: "%.1f kHz", hz / 1000)
    }

    /// The label's level line: whole dB with its sign ("-62", "+3").
    nonisolated static func peakDbText(_ db: Float) -> String {
        let v = Int(db.rounded())
        return db >= 0 ? "+\(v)" : "\(v)"
    }
}
