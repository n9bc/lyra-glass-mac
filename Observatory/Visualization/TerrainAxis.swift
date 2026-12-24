import Foundation

/// The audio-frequency range the terrain draws, left to right. It follows the Main receiver's
/// audio band (an SSB, CW or AM filter's width, or FM's demodulated band) rather than a fixed
/// 0-3 kHz, so the surface is the passband.
struct TerrainAxis: Equatable, Sendable {
    let lowHz: Double
    let highHz: Double

    /// The fixed 0-3 kHz axis: the sample grid's, and the one used while the filter is unknown.
    nonisolated static let fallback = TerrainAxis(lowHz: 0, highHz: 3_000)
    /// Nyquist at the 48 kHz audio rate: the STFT has nothing above it.
    nonisolated static let maxHz: Double = 24_000

    /// Stopband shown on each side of the filter, as a share of its width.
    nonisolated static let marginFraction = 0.1
    /// The narrowest axis, about 25 FFT bins at 48 kHz / 4096, so a very narrow CW filter is not
    /// drawn from a handful of interpolated bins.
    nonisolated static let minWidthHz: Double = 300

    /// The FM demodulator's own audio band. WDSP 2.11 band-passes FM audio from 0.8 x `f_low` to
    /// 1.1 x `f_high` (fmd.c), and `create_fmd` sets 300 and 3000 Hz (RXA.c); Lyra never calls
    /// `SetRXAFMAFFilter`, so FM audio is 240-3300 Hz whatever the IF filter's width.
    nonisolated static let fmAudio = forFilter(lowOffsetHz: 240, highOffsetHz: 3_300)

    /// The axis for the Main receiver: FM's demodulated band (`fmAudio`) in FM, where the filter
    /// edges are the IF deviation width rather than audio; otherwise the receive filter's
    /// (`forFilter`), or `fallback` while its edges are unknown.
    nonisolated static func forReceiver(mode: RadioMode, filterHz: ClosedRange<Double>?) -> TerrainAxis {
        if mode == .fm { return fmAudio }
        guard let filterHz else { return fallback }
        return forFilter(lowOffsetHz: filterHz.lowerBound, highOffsetHz: filterHz.upperBound)
    }

    /// The axis for the operator's own voice on the air: 0 Hz to the transmit filter's width.
    nonisolated static func forVoice(txBandwidthHz: Int) -> TerrainAxis {
        txBandwidthHz > 0 ? forFilter(lowOffsetHz: 0, highOffsetHz: Double(txBandwidthHz)) : fallback
    }

    /// The axis for the engine's receive filter edges, which are signed audio offsets from the
    /// carrier (`WdspEngine::computePassband`): USB/DIGU `flo...bw`, LSB/DIGL `-bw...-flo`,
    /// CWU/CWL `±pitch ± bw/2`, and AM/DSB/SAM `-bw/2...bw/2`, straddling zero. (FM's edges are
    /// the same shape but are not its audio band: `forReceiver`.)
    ///
    /// The audible band is the edges' magnitudes (from 0 when they straddle the carrier), held to
    /// 0...`maxHz`, with `marginFraction` of its width either side (never below 0 Hz). An axis
    /// narrower than `minWidthHz` is widened to it, centred on the filter. Non-finite edges give
    /// `fallback`.
    nonisolated static func forFilter(lowOffsetHz: Double, highOffsetHz: Double) -> TerrainAxis {
        guard lowOffsetHz.isFinite, highOffsetHz.isFinite else { return fallback }
        let lo = min(lowOffsetHz, highOffsetHz), hi = max(lowOffsetHz, highOffsetHz)
        let bandLow = lo < 0 && hi > 0 ? 0 : min(abs(lo), abs(hi), maxHz)
        let bandHigh = min(max(abs(lo), abs(hi)), maxHz)
        let margin = (bandHigh - bandLow) * marginFraction
        var low = max(bandLow - margin, 0)
        var high = min(bandHigh + margin, maxHz)
        if high - low < minWidthHz {
            let centre = (bandLow + bandHigh) / 2
            low = min(max(centre - minWidthHz / 2, 0), maxHz - minWidthHz)
            high = low + minWidthHz
        }
        return TerrainAxis(lowHz: low, highHz: high)
    }

    var widthHz: Double { highHz - lowHz }

    /// Where `hz` sits across the axis: 0 at `lowHz`, 1 at `highHz` (not clamped).
    func fraction(ofHz hz: Double) -> Double { widthHz > 0 ? (hz - lowHz) / widthHz : 0 }

    /// The frequency of point `index` of `points` evenly spaced points from `lowHz` to `highHz`.
    func hz(point index: Int, of points: Int) -> Double {
        points > 1 ? lowHz + widthHz * Double(index) / Double(points - 1) : lowHz
    }

    /// A labelled frequency on the axis.
    struct Tick: Equatable, Sendable {
        let hz: Double
        let label: String
    }

    /// Round steps the ticks may use, smallest first.
    nonisolated static let tickSteps: [Double] = [10, 20, 25, 50, 100, 200, 250, 500, 1_000, 2_000, 2_500, 5_000]

    /// At most `maxCount` ticks at the smallest round step that fits, on multiples of that step
    /// inside the axis. Labels read "500", "1 k", "1.5 k"; the last one ends in " Hz". On the
    /// fallback axis this gives 0, 500, ... 3 k Hz.
    func ticks(maxCount: Int = 7) -> [Tick] {
        guard widthHz > 0, maxCount > 0 else { return [] }
        let step = Self.tickSteps.first { Self.multiples(of: $0, from: lowHz, to: highHz).count <= maxCount }
            ?? Self.tickSteps.last!
        let values = Self.multiples(of: step, from: lowHz, to: highHz)
        return values.enumerated().map { i, hz in
            Tick(hz: hz, label: Self.label(hz) + (i == values.count - 1 ? " Hz" : ""))
        }
    }

    /// The header's range, to 10 Hz: "0–3 kHz", "380–820 Hz", "100 Hz–2.9 kHz", "1.05–1.35 kHz".
    /// The unit is chosen from the rounded edges, so it always matches the digits shown.
    var rangeText: String {
        let dash = "\u{2013}"
        let lo = (lowHz / 10).rounded() * 10, hi = (highHz / 10).rounded() * 10
        if hi < 1_000 { return "\(Self.wholeHz(lo))\(dash)\(Self.wholeHz(hi)) Hz" }
        if lo == 0 || lo >= 1_000 {
            return "\(lo == 0 ? "0" : Self.kHz(lo))\(dash)\(Self.kHz(hi)) kHz"
        }
        return "\(Self.wholeHz(lo)) Hz\(dash)\(Self.kHz(hi)) kHz"
    }

    /// `row` (points evenly over `from`) resampled onto the same number of points over `self`.
    /// Points inside `from` are interpolated linearly; points outside it, where nothing was
    /// measured, take the row's lowest value, so they read as the row's own floor.
    func remap(_ row: [Float], from: TerrainAxis) -> [Float] {
        guard from != self, row.count > 1, from.widthHz > 0 else { return row }
        let floor = row.min() ?? TerrainSTFT.floorDb
        let last = row.count - 1
        return (0..<row.count).map { p in
            let pos = from.fraction(ofHz: hz(point: p, of: row.count)) * Double(last)
            guard pos >= 0, pos <= Double(last) else { return floor }
            let lo = min(Int(pos), last - 1)
            let f = Float(pos - Double(lo))
            return row[lo] + (row[lo + 1] - row[lo]) * f
        }
    }

    private nonisolated static func multiples(of step: Double, from lo: Double, to hi: Double) -> [Double] {
        var out: [Double] = []
        var hz = (lo / step).rounded(.up) * step
        while hz <= hi + 1e-9 {
            out.append(hz)
            hz += step
        }
        return out
    }

    private nonisolated static func label(_ hz: Double) -> String {
        hz < 1_000 ? wholeHz(hz) : String(format: "%g k", hz / 1_000)
    }

    private nonisolated static func wholeHz(_ hz: Double) -> String { String(Int(hz.rounded())) }

    /// kHz to 10 Hz, without trailing zeros.
    private nonisolated static func kHz(_ hz: Double) -> String {
        String(format: "%g", (hz / 10).rounded() / 100)
    }
}
