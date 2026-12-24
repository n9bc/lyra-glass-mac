import CoreGraphics
import Foundation

// The equaliser graph's geometry and analyzer processing, kept free of views so it can be tested.
// Ported from the Qt panel (src/qml/EqPanel.qml), which the operator tuned: the same ranges,
// grid, peak-hold timings and auto-range envelope.

/// Log frequency across, ±15 dB of gain down. The top frequency follows the passband in use, so
/// the graph shows the audio that actually reaches the speaker (RX) or the air (TX).
struct EqGraphScale: Equatable, Sendable {
    nonisolated static let fMin = 30.0
    nonisolated static let gainSpanDb = 15.0
    /// Gain grid lines, every 3 dB; 0 / ±6 / ±12 are the major ones.
    nonisolated static let gainGrid: [Int] = Array(stride(from: -12, through: 12, by: 3))
    nonisolated static let frequencyGrid: [Double] = [50, 100, 200, 500, 1000, 2000, 5000, 10000]
    /// A node's centre never sits closer than this to the top or bottom edge, so a deep cut
    /// stays grabbable.
    nonisolated static let nodeInset: CGFloat = 11

    let fMax: Double
    /// The audio top of the passband (the dashed marker), or 0 when unknown.
    let edgeHz: Double

    /// Double-sideband modes put the audio in both sidebands, so their audio top is half the
    /// occupied bandwidth. The range keeps 4 kHz at least (the low end never vanishes) and
    /// 12 kHz at most (wide eSSB), with 15% headroom past the edge.
    nonisolated init(bandwidthHz: Int, mode: String) {
        var edge = Double(max(bandwidthHz, 0))
        if ["AM", "SAM", "DSB", "FM"].contains(mode.uppercased()) { edge /= 2 }
        edgeHz = edge
        fMax = edge > 0 ? min(12_000, max(4_000, edge * 1.15)) : 12_000
    }

    nonisolated func x(forFreq f: Double, width: CGFloat) -> CGFloat {
        guard f > 0 else { return 0 }
        return width * CGFloat(log(f / Self.fMin) / log(fMax / Self.fMin))
    }

    nonisolated func freq(forX x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return Self.fMin }
        let t = Double(min(max(x / width, 0), 1))
        return Self.fMin * pow(fMax / Self.fMin, t)
    }

    nonisolated func y(forGain g: Double, height: CGFloat) -> CGFloat {
        height * CGFloat((Self.gainSpanDb - g) / (2 * Self.gainSpanDb))
    }

    nonisolated func gain(forY y: CGFloat, height: CGFloat) -> Double {
        guard height > 0 else { return 0 }
        return Self.gainSpanDb - Double(y / height) * 2 * Self.gainSpanDb
    }

    nonisolated func clampNodeY(_ y: CGFloat, height: CGFloat) -> CGFloat {
        min(max(y, Self.nodeInset), max(Self.nodeInset, height - Self.nodeInset))
    }

    /// The frequency grid lines inside the range.
    nonisolated var visibleGrid: [Double] {
        Self.frequencyGrid.filter { $0 >= Self.fMin && $0 <= fMax }
    }

    /// `count` frequencies spread evenly on the log axis, for sampling the response curve.
    nonisolated func sampleFrequencies(count: Int) -> [Double] {
        guard count > 1 else { return [Self.fMin] }
        return (0..<count).map { i in
            Self.fMin * pow(fMax / Self.fMin, Double(i) / Double(count - 1))
        }
    }

    /// "50", "500", "1.00k", "12.0k".
    nonisolated static func format(_ f: Double) -> String {
        if f >= 1000 { return String(format: f < 10_000 ? "%.2fk" : "%.1fk", f / 1000) }
        return String(Int(f.rounded()))
    }

    /// The bin frequency of index `i` in a frame of `count` bins from DC to `nyquist`.
    nonisolated static func binFreq(_ i: Int, count: Int, nyquist: Double) -> Double {
        count > 1 ? Double(i) / Double(count - 1) * nyquist : 0
    }

    /// The bin index range covering `lo...hi` (never DC).
    nonisolated static func binRange(lo: Double, hi: Double, count: Int, nyquist: Double) -> ClosedRange<Int>? {
        guard count > 2, nyquist > 0 else { return nil }
        let i0 = max(1, Int((lo / nyquist * Double(count - 1)).rounded(.down)))
        let i1 = min(count - 1, Int((hi / nyquist * Double(count - 1)).rounded(.up)))
        return i0 <= i1 ? i0...i1 : nil
    }

    /// The loudest bin of `bins` between `lo` and `hi`, or -200 when none.
    nonisolated static func bandMax(_ bins: [Float], lo: Double, hi: Double, nyquist: Double) -> Float {
        guard let r = binRange(lo: lo, hi: hi, count: bins.count, nyquist: nyquist) else { return -200 }
        return bins[r].max() ?? -200
    }

    /// The RTA's 28 bars, even on the log axis across the range.
    nonisolated func rtaBands(count: Int = 28) -> [(lo: Double, hi: Double)] {
        let r = pow(fMax / Self.fMin, 1 / Double(count))
        return (0..<count).map { b in (Self.fMin * pow(r, Double(b)), Self.fMin * pow(r, Double(b + 1))) }
    }
}

/// The analyzer's own vertical scale: 100 dB down from `topDb` (dBFS).
struct EqSpectrumScale: Equatable, Sendable {
    var topDb: Double = 0
    nonisolated static let spanDb = 100.0

    nonisolated func y(forDb db: Double, height: CGFloat) -> CGFloat {
        let t = (topDb - db) / Self.spanDb
        return min(max(height * CGFloat(t), 0), height)
    }

    /// The pink-noise reference (-3 dB per octave), 45 dB under the top at 1 kHz; only its slope
    /// matters, as a tilt guide.
    nonisolated func pinkNoiseDb(at f: Double) -> Double {
        topDb - 45 - 3 * log2(f / 1000)
    }
}

/// Accumulate: a per-bin peak line that hangs, then falls back. One frame per call (~25 Hz).
struct EqPeakHold: Equatable, Sendable {
    private(set) var levels: [Float] = []
    private var hang: [Int] = []

    /// Hang frames and the fall per frame after it, in dB. Live tracks the signal.
    nonisolated static func timing(_ d: EqPeakDecay) -> (hangFrames: Int, fallDb: Float) {
        switch d {
        case .live: (0, .infinity)
        case .fast: (8, 1.5)
        case .medium: (20, 0.6)
        case .slow: (50, 0.25)
        case .hold: (.max, 0)
        }
    }

    nonisolated mutating func feed(_ frame: [Float], decay: EqPeakDecay) {
        let (hangFrames, fall) = Self.timing(decay)
        if levels.count != frame.count {
            levels = Array(repeating: -200, count: frame.count)
            hang = Array(repeating: 0, count: frame.count)
        }
        for i in frame.indices {
            let d = frame[i]
            if d >= levels[i] {
                levels[i] = d
                hang[i] = hangFrames
            } else if hang[i] > 0 {
                hang[i] -= 1
            } else {
                levels[i] = max(d, levels[i] - fall)
            }
        }
    }

    nonisolated mutating func reset() {
        levels = []
        hang = []
    }
}

/// The RX analyzer's scale follows the receive level (the audio is AGC'd then AF-gained, so it can
/// sit above 0 dBFS): a peak envelope with an instant attack and a 3 dB/s release; the top is
/// 16 dB over it rounded up to 10 dB, never under -40 dBFS.
struct EqAutoRange: Equatable, Sendable {
    nonisolated static let headroomDb = 16.0
    nonisolated static let releaseDbPerSecond = 3.0
    nonisolated static let lowestTopDb = -40.0

    private(set) var envelopeDb = -200.0
    private var last: Date?

    /// Takes the loudest drawn level of this frame; returns the scale top.
    nonisolated mutating func update(loudestDb: Double, at t: Date) -> Double {
        let dt = last.map { min(1, max(0, t.timeIntervalSince($0))) } ?? 0
        last = t
        if loudestDb.isFinite {
            envelopeDb = max(loudestDb, envelopeDb - Self.releaseDbPerSecond * dt)
        }
        return Self.top(envelopeDb: envelopeDb)
    }

    nonisolated static func top(envelopeDb: Double) -> Double {
        max(lowestTopDb, ((envelopeDb + headroomDb) / 10).rounded(.up) * 10)
    }
}
