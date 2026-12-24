import CoreGraphics
import Foundation

// The numbers behind the LP-100A panel's four display styles: scales, bar fills, colours along a
// bar, the cross-needle geometry and the SWR words. Kept apart from the views so they can be tested.

/// The panel's four looks. The setup and the link are the same in each.
enum LP100ADisplayStyle: String, CaseIterable, Sendable {
    /// An analog cross-needle meter with drum readouts and range buttons.
    case crossNeedle
    /// Two linear scales, forward power and SWR, with a held maximum.
    case barMeter
    /// The big segmented arc with tiles, history and peak / average.
    case dashboard
    /// The fields the meter itself reports, each on a segmented bar.
    case meterFields

    var title: String {
        switch self {
        case .crossNeedle: "Cross-needle"
        case .barMeter: "Bar meter"
        case .dashboard: "Dashboard"
        case .meterFields: "LP-100A"
        }
    }
}

struct LP100APowerSample: Equatable, Sendable {
    var time: Date
    var watts: Double
}

enum LP100AMeterMath {
    /// The auto scale's steps, and the fixed scales the panel offers (0 = auto).
    static let niceScales: [Double] = [5, 10, 25, 50, 100, 250, 500, 1000, 1500, 2500]
    static let scaleChoices = [0, 10, 25, 100, 250, 500, 1000, 2500]

    /// The smallest step that holds `peak` with a little headroom.
    static func autoScale(peak: Double) -> Double {
        niceScales.first { $0 >= peak * 1.05 } ?? niceScales.last!
    }

    static func scaleTitle(_ w: Int) -> String {
        if w == 0 { return "Auto" }
        return w >= 1000 && w % 1000 == 0 ? "\(w / 1000) kW" : "\(w) W"
    }

    /// 0…1 along a linear power bar.
    static func fraction(_ w: Double, full: Double) -> Double {
        full > 0 && w.isFinite ? min(max(w / full, 0), 1) : 0
    }

    /// The SWR scale runs 1:1 to 10:1, logarithmic, so 1.5 and 2 sit well apart.
    static func swrFraction(_ swr: Double?) -> Double {
        guard let swr, swr.isFinite, swr > 1 else { return 0 }
        return min(log10(swr), 1)
    }

    /// The SWR marks on that scale, with how they are coloured.
    static let swrMarks: [Double] = [1, 1.5, 2, 3, 5, 10]

    /// The hue for a point 0…1 along a power bar: blue at the bottom through cyan, green and
    /// yellow to red at full scale.
    static func hue(_ t: Double) -> Double { 0.62 * (1 - min(max(t, 0), 1)) }

    /// SWR in words, for the dashboard tile.
    static func swrWord(_ swr: Double?) -> String {
        guard let swr, swr >= 1 else { return "No reading" }
        switch swr {
        case ..<1.25: return "Excellent"
        case ..<1.6: return "Good"
        case ..<2.05: return "Fair"
        case ..<3.05: return "Poor"
        default: return "High"
        }
    }

    /// Mean power over the readings taken while transmitting (≥ 0.5 W); nil if there were none.
    static func keyedAverage(_ watts: [Double]) -> Double? {
        let keyed = watts.filter { $0 >= LP100AModel.minimumSwrPowerW }
        return keyed.isEmpty ? nil : keyed.reduce(0, +) / Double(keyed.count)
    }

    /// The radio frequency for the dashboard: "14.200 MHz".
    static func frequencyText(_ hz: Double?) -> String {
        guard let hz, hz > 0 else { return "—" }
        return String(format: "%.3f MHz", hz / 1e6)
    }
}

/// The cross-needle meter in a unit space: width `w`, height `h`, y downward. The forward needle
/// pivots below the right edge and swings from lower left to upper right; the reflected needle
/// pivots below the left edge. Needle travel goes with the square root of power, so equal-SWR
/// lines run straight from the pivots' side.
struct CrossNeedleGeometry {
    let w: Double
    let h: Double

    /// Reflected full scale is a fifth of forward's.
    static let reflectedRatio = 0.2

    var forwardPivot: CGPoint { CGPoint(x: w * 0.84, y: h * 1.30) }
    var reflectedPivot: CGPoint { CGPoint(x: w * 0.24, y: h * 1.30) }
    var forwardRadius: Double { h * 1.18 }
    var reflectedRadius: Double { h * 1.02 }

    /// Needle angles, degrees counter-clockwise from +x (y up), for travel 0…1.
    static func forwardAngle(_ t: Double) -> Double { 165 - 70 * t }
    static func reflectedAngle(_ t: Double) -> Double { 15 + 52 * t }

    /// Travel 0…1 (slightly past 1 when pinned) for a power on a full scale.
    static func travel(_ w: Double, full: Double) -> Double {
        guard full > 0, w > 0, w.isFinite else { return 0 }
        return min(sqrt(w / full), 1.04)
    }

    func point(from pivot: CGPoint, angle: Double, radius: Double) -> CGPoint {
        let a = angle * .pi / 180
        return CGPoint(x: pivot.x + radius * cos(a), y: pivot.y - radius * sin(a))
    }

    func forwardTip(_ t: Double) -> CGPoint {
        point(from: forwardPivot, angle: Self.forwardAngle(t), radius: forwardRadius)
    }

    func reflectedTip(_ t: Double) -> CGPoint {
        point(from: reflectedPivot, angle: Self.reflectedAngle(t), radius: reflectedRadius)
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// Where the two needles cross, nil if they are parallel.
    func crossing(forward tf: Double, reflected tr: Double) -> CGPoint? {
        let a = forwardPivot, b = forwardTip(tf), c = reflectedPivot, d = reflectedTip(tr)
        let r = CGPoint(x: b.x - a.x, y: b.y - a.y), s = CGPoint(x: d.x - c.x, y: d.y - c.y)
        let denom = r.x * s.y - r.y * s.x
        guard abs(denom) > 1e-9 else { return nil }
        let u = ((c.x - a.x) * s.y - (c.y - a.y) * s.x) / denom
        return CGPoint(x: a.x + u * r.x, y: a.y + u * r.y)
    }

    /// The equal-SWR line: needle crossings for forward travel 0.25…1 where the reflected needle
    /// stays on its scale.
    func swrLine(_ swr: Double, steps: Int = 24) -> [CGPoint] {
        let g = (swr - 1) / (swr + 1)
        // Reflected travel is linear in forward travel: tr = tf·Γ/√ratio.
        let k = g / sqrt(Self.reflectedRatio)
        return (0...steps).compactMap { i in
            let tf = 0.25 + 0.75 * Double(i) / Double(steps)
            let tr = tf * k
            guard tr <= 1, let p = crossing(forward: tf, reflected: tr) else { return nil }
            // Only where both needles reach: not on the extension of either.
            return Self.distance(p, forwardPivot) <= forwardRadius && Self.distance(p, reflectedPivot) <= reflectedRadius
                ? p : nil
        }
    }
}
