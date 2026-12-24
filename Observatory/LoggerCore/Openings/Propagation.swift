import Foundation

/// A soft, honest note on one path for the DX Coach: gray-line timing, worked out exactly from the
/// sun, and a coarse open / marginal / closed score from a great-circle MUF and LUF model driven by
/// the solar flux and K index. It never invents a fact: without positions or indices it says so.
enum Propagation {
    enum BandState: String, Sendable { case open, marginal, closed, unknown }

    struct GrayLine: Equatable, Sendable {
        /// An end of the path is in the gray line (sun between 6° below and the horizon) now.
        var active: Bool
        /// True for the operator's end, false for the DX's.
        var atMyEnd: Bool
        /// Minutes to the next sunrise or sunset there; 0 when already active.
        var minutesToEvent: Int
        /// "Gray line now (DX)", "DX sunset ~22m".
        var label: String
    }

    struct Assessment: Equatable, Sendable {
        var state: BandState
        /// 0–99, or nil when there is not enough to compute it.
        var reliability: Int?
        var mufMHz: Double?
        var grayLine: GrayLine?
        var summary: String
    }

    // MARK: The sun

    /// Where the sun is overhead.
    static func subsolarPoint(_ date: Date) -> Maidenhead.Point {
        let jd = date.timeIntervalSince1970 / 86400 + 2440587.5
        let n = jd - 2451545.0, t = n / 36525
        let gmst = (280.46061837 + 360.98564736629 * n + 0.000387933 * t * t - t * t * t / 38710000).truncatingRemainder(dividingBy: 360)
        let l = (280.460 + 0.9856474 * n).truncatingRemainder(dividingBy: 360)
        let g = (357.528 + 0.9856003 * n).truncatingRemainder(dividingBy: 360) * rad
        let lambda = (l + 1.915 * sin(g) + 0.020 * sin(2 * g)) * rad
        let epsilon = (23.439 - 0.0000004 * n) * rad
        let declination = asin(sin(epsilon) * sin(lambda)) / rad
        let alpha = atan2(cos(epsilon) * sin(lambda), cos(lambda)) / rad
        var lon = alpha - gmst
        while lon > 180 { lon -= 360 }
        while lon < -180 { lon += 360 }
        return .init(latitude: declination, longitude: lon)
    }

    /// The sun's height above the horizon in degrees; negative at night.
    static func solarElevation(latitude: Double, longitude: Double, at date: Date) -> Double {
        let sun = subsolarPoint(date)
        let s = sin(latitude * rad) * sin(sun.latitude * rad) + cos(latitude * rad) * cos(sun.latitude * rad) * cos((longitude - sun.longitude) * rad)
        return asin(s) / rad
    }

    /// Sunrise and sunset on the UTC day of `date`; nil in polar day or night.
    static func sunTimes(latitude: Double, longitude: Double, on date: Date) -> (sunrise: Date, sunset: Date)? {
        let zenith = 90.833
        let day = Double(UtcTime.calendar.ordinality(of: .day, in: .year, for: date) ?? 1)
        let lngHour = longitude / 15
        func event(_ hour: Double, rising: Bool) -> Double? {
            let t = day + (hour - lngHour) / 24
            let m = 0.9856 * t - 3.289
            var l = (m + 1.916 * sin(m * rad) + 0.020 * sin(2 * m * rad) + 282.634).truncatingRemainder(dividingBy: 360)
            if l < 0 { l += 360 }
            var ra = (atan(0.91764 * tan(l * rad)) / rad).truncatingRemainder(dividingBy: 360)
            if ra < 0 { ra += 360 }
            ra = (ra + (floor(l / 90) * 90 - floor(ra / 90) * 90)) / 15
            let sinDec = 0.39782 * sin(l * rad), cosDec = cos(asin(sinDec))
            let cosH = (cos(zenith * rad) - sinDec * sin(latitude * rad)) / (cosDec * cos(latitude * rad))
            guard (-1...1).contains(cosH) else { return nil }
            let h = (rising ? 360 - acos(cosH) / rad : acos(cosH) / rad) / 15
            var utc = (h + ra - 0.06571 * t - 6.622 - lngHour).truncatingRemainder(dividingBy: 24)
            if utc < 0 { utc += 24 }
            return utc
        }
        guard let rise = event(6, rising: true), let set = event(18, rising: false) else { return nil }
        let midnight = UtcTime.startOfDay(date)
        func at(_ h: Double) -> Date { midnight.addingTimeInterval(floor(h) * 3600 + floor(h.truncatingRemainder(dividingBy: 1) * 60) * 60) }
        return (at(rise), at(set))
    }

    /// The next sunrise or sunset at a place, within two days.
    static func nextSunEvent(latitude: Double, longitude: Double, after now: Date) -> (sunrise: Bool, minutes: Int)? {
        for d in 0...1 {
            guard let t = sunTimes(latitude: latitude, longitude: longitude, on: now.addingTimeInterval(Double(d) * 86400)) else { continue }
            let next = [(true, t.sunrise), (false, t.sunset)].filter { $0.1 > now }.min { $0.1 < $1.1 }
            if let next { return (next.0, Int((next.1.timeIntervalSince(now) / 60).rounded())) }
        }
        return nil
    }

    // MARK: The path model

    static func midpoint(_ a: Maidenhead.Point, _ b: Maidenhead.Point) -> Maidenhead.Point {
        let (lat1, lon1, lat2) = (a.latitude * rad, a.longitude * rad, b.latitude * rad)
        let dLon = (b.longitude - a.longitude) * rad
        let bx = cos(lat2) * cos(dLon), by = cos(lat2) * sin(dLon)
        let lat = atan2(sin(lat1) + sin(lat2), sqrt((cos(lat1) + bx) * (cos(lat1) + bx) + by * by))
        return .init(latitude: lat / rad, longitude: (lon1 + atan2(by, cos(lat1) + bx)) / rad)
    }

    static func ssn(sfi: Double) -> Double { max(0, ((sfi - 67) / 0.97).rounded()) }

    /// MUF ÷ foF2 for one hop of this length.
    static func hopMFactor(_ hopKm: Double) -> Double { 1 + 2.5 * sin(min(90, hopKm / 3500 * 90) * rad) }

    static func foF2(ssn: Double, latitude: Double, zenith: Double) -> Double {
        let dayNight = zenith < 90 ? pow(cos(zenith * rad), 0.3) : 0.2 + 0.1 * cos((min(zenith, 120) - 90) * rad)
        return (4 + ssn * 0.035) * dayNight * (1 + 0.3 * cos(latitude * 2 * rad))
    }

    static func foF2(ssn: Double, at p: Maidenhead.Point, _ date: Date) -> Double {
        foF2(ssn: ssn, latitude: p.latitude, zenith: 90 - solarElevation(latitude: p.latitude, longitude: p.longitude, at: date))
    }

    /// The point a fraction `f` of the way along the great circle.
    static func intermediate(_ a: Maidenhead.Point, _ b: Maidenhead.Point, _ f: Double) -> Maidenhead.Point {
        let (p1, l1, p2, l2) = (a.latitude * rad, a.longitude * rad, b.latitude * rad, b.longitude * rad)
        let delta = Maidenhead.distanceKm(from: a, to: b) / 6371
        guard delta > 1e-9 else { return a }
        let x1 = sin((1 - f) * delta) / sin(delta), x2 = sin(f * delta) / sin(delta)
        let x = x1 * cos(p1) * cos(l1) + x2 * cos(p2) * cos(l2)
        let y = x1 * cos(p1) * sin(l1) + x2 * cos(p2) * sin(l2)
        let z = x1 * sin(p1) + x2 * sin(p2)
        return .init(latitude: atan2(z, sqrt(x * x + y * y)) / rad, longitude: atan2(y, x) / rad)
    }

    /// The midpoint for paths up to 4,000 km, else the points 2,000 km in from each end.
    static func controlPoints(_ a: Maidenhead.Point, _ b: Maidenhead.Point) -> [Maidenhead.Point] {
        let d = Maidenhead.distanceKm(from: a, to: b)
        return d <= 4000 ? [midpoint(a, b)] : [intermediate(a, b, 2000 / d), intermediate(a, b, 1 - 2000 / d)]
    }

    /// The whole path's MUF: the weakest control point limits it.
    static func pathMuf(ssn: Double, _ a: Maidenhead.Point, _ b: Maidenhead.Point, _ date: Date) -> Double {
        let d = Maidenhead.distanceKm(from: a, to: b)
        let hops = max(1, (d / 3500).rounded(.up))
        let weakest = controlPoints(a, b).map { foF2(ssn: ssn, at: $0, date) }.min() ?? 0
        return max(2, weakest * hopMFactor(d / hops))
    }

    static let nightLufMHz = 1.0

    static func luf(ssn: Double, distanceKm: Double, zenith: Double, kIndex: Double) -> Double {
        let hops = max(1, (distanceKm / 3500).rounded(.up))
        // D-layer absorption rises with the sun and is gone after dark, so top band can open.
        let sun = zenith < 90 ? sqrt(cos(zenith * rad)) : 0
        let value = (nightLufMHz + (ssn * 0.02 + 2.5) * sun) * (1 + 0.2 * (hops - 1)) + kIndex * 0.4
        return max(nightLufMHz, min(value, 15))
    }

    /// The day-to-day spread of the real MUF around the forecast median (1σ).
    static let mufSpread = 0.13

    static func reliability(freqMHz f: Double, muf: Double, luf: Double, kIndex k: Double, hops: Double) -> Int {
        guard f > 0, muf > 0 else { return 0 }
        // The MUF is a median, not a cliff; absorption falls off as 1/f² above the LUF.
        let reachesUp = normalCdf((muf - f) / (mufSpread * muf))
        let clears = f <= luf ? 0 : 1 - pow(luf / f, 2)
        var r = 99 * reachesUp * clears
        if k >= 4 { r *= max(0.1, 1 - (k - 3) * 0.2) } else if k >= 2 { r *= 1 - (k - 1) * 0.05 }
        r *= pow(0.92, max(0, hops - 1))
        return Int(max(0, min(99, r)).rounded())
    }

    static func normalCdf(_ z: Double) -> Double {
        let x = abs(z) / 2.0.squareRoot(), t = 1 / (1 + 0.3275911 * x)
        let erf = 1 - ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-x * x)
        return z >= 0 ? 0.5 * (1 + erf) : 0.5 * (1 - erf)
    }

    static func state(_ reliability: Int) -> BandState { reliability >= 50 ? .open : reliability >= 20 ? .marginal : .closed }

    /// How soon an approaching gray line is worth flagging.
    static let grayLineLookahead = 45

    static func assess(freqMHz: Double, me: Maidenhead.Point?, dx: Maidenhead.Point?, sfi: Double?, kIndex: Double?, now: Date) -> Assessment {
        let ends = [(true, me), (false, dx)].compactMap { e in e.1.map { (atMine: e.0, p: $0) } }
        func who(_ mine: Bool) -> String { mine ? "you" : "DX" }
        var gray: GrayLine? = ends.first { (-6...0).contains(solarElevation(latitude: $0.p.latitude, longitude: $0.p.longitude, at: now)) }
            .map { GrayLine(active: true, atMyEnd: $0.atMine, minutesToEvent: 0, label: "Gray line now (\(who($0.atMine)))") }
        if gray == nil {
            for e in ends {
                guard let next = nextSunEvent(latitude: e.p.latitude, longitude: e.p.longitude, after: now), next.minutes <= grayLineLookahead,
                      next.minutes < (gray?.minutesToEvent ?? .max) else { continue }
                gray = GrayLine(active: false, atMyEnd: e.atMine, minutesToEvent: next.minutes,
                                label: "\(e.atMine ? "You" : "DX") \(next.sunrise ? "sunrise" : "sunset") ~\(next.minutes)m")
            }
        }
        var a = Assessment(state: .unknown, reliability: nil, mufMHz: nil, grayLine: gray, summary: "")
        if let me, let dx, let sfi, let kIndex {
            let d = Maidenhead.distanceKm(from: me, to: dx), mid = midpoint(me, dx)
            let zenith = 90 - solarElevation(latitude: mid.latitude, longitude: mid.longitude, at: now)
            let s = ssn(sfi: sfi), hops = max(1, (d / 3500).rounded(.up))
            let muf = pathMuf(ssn: s, me, dx, now)
            let r = reliability(freqMHz: freqMHz, muf: muf, luf: luf(ssn: s, distanceKm: d, zenith: zenith, kIndex: kIndex), kIndex: kIndex, hops: hops)
            (a.state, a.reliability, a.mufMHz) = (state(r), r, muf)
        }
        var parts: [String] = []
        if let r = a.reliability, let muf = a.mufMHz {
            parts.append("Path \(a.state.rawValue) (\(r)% reliability; MUF ~\(Int(muf.rounded())) MHz from solar-flux model)")
        }
        if let gray { parts.append(gray.label) }
        a.summary = parts.isEmpty ? "No propagation data" : parts.joined(separator: " · ")
        return a
    }

    private static let rad = Double.pi / 180
}
