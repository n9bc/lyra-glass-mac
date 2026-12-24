import Foundation

/// The spectrum's rolling noise floor, for the dashed NF line: a port of the Qt panadapter's
/// estimate (`Panadapter`, "rolling noise-floor estimate"). It is the 20th percentile of the
/// displayed spectrum, EWMA-smoothed so the line follows the band without jittering.
///
/// Qt smoothed with 0.10 per panadapter frame. The console feeds at `AutoRange.feedInterval`
/// (5 Hz) to keep the percentile off every display tick, so the weight is larger to settle in
/// about the same second.
struct NoiseFloorTracker {
    nonisolated static let percentile = 0.20
    /// EWMA weight per feed.
    nonisolated static let alpha = 0.35

    /// The smoothed floor in dB; nil until the first feed.
    private(set) var floorDb: Double?
    private var scratch: [Float] = []

    nonisolated init() {}

    nonisolated mutating func reset() { floorDb = nil }

    nonisolated mutating func feed(_ spec: UnsafeBufferPointer<Float>) {
        let n = spec.count
        guard let base = spec.baseAddress, n >= 4 else { return }
        if scratch.count != n { scratch = [Float](repeating: 0, count: n) }
        scratch.withUnsafeMutableBufferPointer { s in
            for i in 0..<n { s[i] = base[i].isFinite ? base[i] : -200 }
        }
        let k = min(max(Int(Double(n) * Self.percentile), 1), n - 1)
        let nf = Double(scratch.withUnsafeMutableBufferPointer { AutoRange.select($0, k: k) })
        if let f = floorDb {
            floorDb = f + Self.alpha * (nf - f)
        } else {
            floorDb = nf
        }
    }

    /// Where the line sits, in points from the top of a pane `height` tall showing
    /// `floor...ceiling` dB; nil when the floor is outside that range (Qt hid the line then).
    nonisolated static func lineY(floorDb: Double, dbFloor: Double, dbCeiling: Double,
                                  height: CGFloat) -> CGFloat? {
        guard height > 0, dbCeiling > dbFloor else { return nil }
        let norm = (floorDb - dbFloor) / (dbCeiling - dbFloor)
        guard norm >= 0, norm <= 1 else { return nil }
        return min(max((1 - CGFloat(norm)) * height, 0), height - 1)
    }

    /// The label beside the line, as Qt wrote it: "NF -98 dBFS".
    nonisolated static func label(floorDb: Double) -> String {
        let db = Int(floorDb.rounded())
        return "NF \(db >= 0 ? "+" : "")\(db) dBFS"
    }
}
