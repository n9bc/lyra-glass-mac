import Accelerate
import Foundation

/// One audio-terrain row: Hann-windowed FFT of the newest samples, magnitude in dB (dBFS for a
/// full-scale sine), resampled from `minHz`...`maxHz` onto `points` values. Each point is
/// interpolated between its two nearest bins; when points are further apart than a bin (a wide
/// filter's axis), it also takes the peak of every bin in its span, so a narrow tone between two
/// points is never lost in the window's sidelobe nulls.
/// Pure and allocation-free apart from the returned row. Run it off the main thread.
struct TerrainSTFT {
    nonisolated static let floorDb: Float = -200

    let sampleRate: Double
    let fftSize: Int
    let minHz: Double
    let maxHz: Double
    let points: Int

    private let log2n: vDSP_Length
    private let owner: SetupOwner
    private let window: [Float]
    private let windowSum: Float
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var mags: [Float]
    private let binPositions: [(lo: Int, frac: Float)]
    /// Per point, the bins its span covers when points are more than a bin apart; nil otherwise.
    private let spanBins: [ClosedRange<Int>?]

    init(sampleRate: Double = 48_000, fftSize: Int = 4096, minHz: Double = 0, maxHz: Double = 3_000,
         points: Int = 201) {
        precondition(fftSize > 0 && fftSize & (fftSize - 1) == 0, "fftSize must be a power of two")
        self.sampleRate = sampleRate
        self.fftSize = fftSize
        self.minHz = minHz
        self.maxHz = maxHz
        self.points = points
        log2n = vDSP_Length(fftSize.trailingZeroBitCount)
        owner = SetupOwner(vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                             count: fftSize, isHalfWindow: false)
        windowSum = vDSP.sum(window)
        windowed = [Float](repeating: 0, count: fftSize)
        real = [Float](repeating: 0, count: fftSize / 2)
        imag = [Float](repeating: 0, count: fftSize / 2)
        mags = [Float](repeating: 0, count: fftSize / 2 + 1)
        let binHz = sampleRate / Double(fftSize)
        let lastBin = fftSize / 2 - 1
        let spacing = points > 1 ? (maxHz - minHz) / Double(points - 1) : 0
        let pointHz = (0..<points).map { minHz + spacing * Double($0) }
        binPositions = pointHz.map { hz in
            let pos = min(max(hz / binHz, 0), Double(lastBin))
            let lo = Int(pos)
            return (lo, Float(pos - Double(lo)))
        }
        spanBins = pointHz.map { hz in
            guard spacing > binHz else { return nil }
            let a = max(Int(((hz - spacing / 2) / binHz).rounded(.up)), 0)
            let b = min(Int(((hz + spacing / 2) / binHz).rounded(.down)), lastBin)
            return a <= b ? a...b : nil
        }
    }

    private final class SetupOwner {
        let setup: FFTSetup
        init(_ s: FFTSetup) { setup = s }
        deinit { vDSP_destroy_fftsetup(setup) }
    }
    /// `samples` is the newest `fftSize` samples (oldest first). Shorter input is zero-padded at
    /// the front; longer input uses its last `fftSize` samples.
    mutating func row(from samples: UnsafeBufferPointer<Float>) -> [Float] {
        let n = fftSize
        let have = min(samples.count, n)
        windowed.withUnsafeMutableBufferPointer { w in
            let pad = n - have
            if pad > 0 { for i in 0..<pad { w[i] = 0 } }
            if have > 0, let base = samples.baseAddress {
                (w.baseAddress! + pad).update(from: base + (samples.count - have), count: have)
            }
        }
        // In place through one pointer: aliasing the array as input and `&` output would copy it.
        windowed.withUnsafeMutableBufferPointer { w in
            window.withUnsafeBufferPointer { win in
                vDSP_vmul(w.baseAddress!, 1, win.baseAddress!, 1, w.baseAddress!, 1, vDSP_Length(n))
            }
        }

        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(owner.setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                // Bin 0 packs DC (real) and Nyquist (imag); only bins 1..<n/2 are used here.
                ip[0] = 0
                mags.withUnsafeMutableBufferPointer { mp in
                    vDSP_zvabs(&split, 1, mp.baseAddress!, 1, vDSP_Length(n / 2))
                }
            }
        }
        // zrip output is 2x the DFT; a full-scale sine of amplitude A gives |X| = A * sum(w) / 2.
        var scale = 1 / windowSum
        var eps: Float = 1e-10
        var one: Float = 1
        mags.withUnsafeMutableBufferPointer { mp in
            let m = mp.baseAddress!
            vDSP_vsmul(m, 1, &scale, m, 1, vDSP_Length(n / 2))
            vDSP_vsadd(m, 1, &eps, m, 1, vDSP_Length(n / 2))
            vDSP_vdbcon(m, 1, &one, m, 1, vDSP_Length(n / 2), 1)
        }

        var out = [Float](repeating: Self.floorDb, count: points)
        for p in 0..<points {
            let (lo, f) = binPositions[p]
            let hi = min(lo + 1, n / 2 - 1)
            var v = mags[lo] + (mags[hi] - mags[lo]) * f
            // dB is monotonic in power, so the peak in dB is the peak bin.
            if let span = spanBins[p] { for k in span { v = max(v, mags[k]) } }
            out[p] = max(Self.floorDb, v)
        }
        return out
    }
}

/// The last 4 s of terrain rows, newest first. One row per 4/30 s.
///
/// Each row is kept as it was made, with the axis it was made for, and `grid` shows every row
/// moved once from its own axis onto the current `axis` (`TerrainAxis.remap`). So a filter
/// change stretches the terrain instead of emptying it, a run of small changes (a passband-edge
/// drag) never compounds the interpolation, and widening the filter again brings back what was
/// measured.
struct TerrainHistory {
    nonisolated static let rows = AudioTerrainView.rows
    /// The rows on `axis`, newest first.
    private(set) var grid: [[Float]] = []
    /// The axis `grid` is drawn on.
    private(set) var axis: TerrainAxis = .fallback
    /// The rows as made, newest first, each with its own axis.
    private var made: [(row: [Float], axis: TerrainAxis)] = []

    /// Adds the newest row; `madeFor` is the axis it was made for (nil: the current `axis`).
    mutating func push(_ row: [Float], madeFor rowAxis: TerrainAxis? = nil) {
        let rowAxis = rowAxis ?? axis
        made.insert((row, rowAxis), at: 0)
        grid.insert(axis.remap(row, from: rowAxis), at: 0)
        if made.count > Self.rows {
            made.removeLast(made.count - Self.rows)
            grid.removeLast(grid.count - Self.rows)
        }
    }

    /// Draws every row on `newAxis`, each moved from the axis it was made for.
    mutating func setAxis(_ newAxis: TerrainAxis) {
        guard newAxis != axis else { return }
        axis = newAxis
        grid = made.map { newAxis.remap($0.row, from: $0.axis) }
    }

    mutating func reset() {
        made.removeAll(keepingCapacity: true)
        grid.removeAll(keepingCapacity: true)
    }
}
