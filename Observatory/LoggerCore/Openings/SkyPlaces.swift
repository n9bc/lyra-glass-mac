import Foundation

/// Where the moon and the amateur satellites are straight overhead, near enough for a world map.
enum SkyPlaces {
    private static let rad = Double.pi / 180
    private static let earthRadius = 6378.137, gravity = 398_600.4418, j2 = 1.08262668e-3

    /// Within about a degree.
    static func submoonPoint(_ date: Date) -> Maidenhead.Point {
        let t = days(date) / 36525
        func sine(_ a: Double, _ b: Double) -> Double { sin((a + b * t) * rad) }
        let lambda = 218.32 + 481267.881 * t + 6.29 * sine(135.0, 477198.87) - 1.27 * sine(259.3, -413335.36)
            + 0.66 * sine(235.7, 890534.22) + 0.21 * sine(269.9, 954397.74) - 0.19 * sine(357.5, 35999.05) - 0.11 * sine(186.5, 966404.03)
        let beta = 5.13 * sine(93.3, 483202.02) + 0.28 * sine(228.2, 960400.89) - 0.28 * sine(318.3, 6003.15) - 0.17 * sine(217.6, -407332.21)
        let (l, b, e) = (lambda * rad, beta * rad, 23.439 * rad)
        let x = cos(b) * cos(l), y = cos(e) * cos(b) * sin(l) - sin(e) * sin(b), z = sin(e) * cos(b) * sin(l) + cos(e) * sin(b)
        return .init(latitude: asin(z) / rad, longitude: WorldWindow.wrapped(atan2(y, x) / rad - siderealDegrees(date)))
    }

    /// Days since noon on 1 January 2000 UTC.
    private static func days(_ date: Date) -> Double { date.timeIntervalSince1970 / 86400 - 10957.5 }

    private static func siderealDegrees(_ date: Date) -> Double {
        (280.46061837 + 360.98564736629 * days(date)).truncatingRemainder(dividingBy: 360)
    }

    /// A satellite's orbit from a two-line element set.
    struct Orbit: Equatable, Sendable {
        var name: String
        var epoch: Date
        /// Degrees, and turns a day.
        var inclination: Double, node: Double, eccentricity: Double, perigee: Double, anomaly: Double, turns: Double
        /// Half the change in turns a day, each day, from air drag.
        var drag: Double

        /// Reads the sets in Celestrak's name-and-two-lines text. A set that does not add up is left out.
        static func parse(_ text: String) -> [Orbit] {
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            return lines.indices.compactMap { i in
                guard i >= 1, i + 1 < lines.count, lines[i].hasPrefix("1 "), lines[i + 1].hasPrefix("2 ") else { return nil }
                return Orbit(name: lines[i - 1].trimmed, lines[i], lines[i + 1])
            }
        }

        init?(name: String, _ one: String, _ two: String) {
            let a = Array(one), b = Array(two)
            guard a.count >= 69, b.count >= 69, Self.addsUp(a), Self.addsUp(b) else { return nil }
            func number(_ line: [Character], _ from: Int, _ to: Int) -> Double? { Double(String(line[(from - 1)..<to]).trimmed) }
            guard let year = number(a, 19, 20), let day = number(a, 21, 32), let inclination = number(b, 9, 16), let node = number(b, 18, 25),
                  let eccentricity = Double("0." + String(b[26..<33])), let perigee = number(b, 35, 42), let anomaly = number(b, 44, 51),
                  let turns = number(b, 53, 63), turns > 0.5, turns < 18 else { return nil }
            self.name = name
            epoch = UtcTime.make(Int(year) + (year < 57 ? 2000 : 1900), 1, 1) + (day - 1) * 86400
            (self.inclination, self.node, self.eccentricity, self.perigee, self.anomaly, self.turns) = (inclination, node, eccentricity, perigee, anomaly, turns)
            drag = number(a, 34, 43) ?? 0
        }

        /// The last digit of a line is the sum of its digits, a minus counting as one.
        private static func addsUp(_ line: [Character]) -> Bool {
            line.prefix(68).reduce(0) { $0 + ($1 == "-" ? 1 : $1.wholeNumberValue ?? 0) } % 10 == line[68].wholeNumberValue
        }

        /// The place below it. Counts the Earth's bulge but no finer pull: good to a fraction of a degree for some days.
        func place(at date: Date) -> Maidenhead.Point {
            let t = date.timeIntervalSince(epoch) / 86400, i = inclination * rad
            let axis = pow(gravity / pow(turns * 2 * .pi / 86400, 2), 1.0 / 3), p = axis * (1 - eccentricity * eccentricity)
            let k = 1.5 * j2 * pow(earthRadius / p, 2) * turns * 360
            let node = node - k * cos(i) * t, perigee = perigee + k * (2 - 2.5 * sin(i) * sin(i)) * t
            let mean = (anomaly + 360 * (turns * t + drag * t * t)).truncatingRemainder(dividingBy: 360) * rad
            var e = mean
            for _ in 0..<12 { e -= (e - eccentricity * sin(e) - mean) / (1 - eccentricity * cos(e)) }
            let trueAnomaly = atan2((1 - eccentricity * eccentricity).squareRoot() * sin(e), cos(e) - eccentricity)
            let u = perigee * rad + trueAnomaly
            let longitude = node + atan2(cos(i) * sin(u), cos(u)) / rad - SkyPlaces.siderealDegrees(date)
            return .init(latitude: asin(sin(i) * sin(u)) / rad, longitude: WorldWindow.wrapped(longitude.truncatingRemainder(dividingBy: 360)))
        }
    }
}
