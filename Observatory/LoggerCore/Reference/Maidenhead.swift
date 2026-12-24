import Foundation

/// Grid locators, and distance and heading between two places. Longitude is east positive.
enum Maidenhead {
    struct Point: Equatable, Sendable {
        var latitude: Double
        var longitude: Double
    }

    /// The centre of a 4-character square or 6-character subsquare. Longer locators ("EN61xl17")
    /// are read to 6 characters; nil when malformed.
    static func center(of grid: String) -> Point? {
        let g = Array(grid.trimmed.uppercased().utf8)
        guard g.count >= 4, g.count.isMultiple(of: 2), isSquare(g.prefix(4)) else { return nil }
        func at(_ i: Int, _ zero: Character) -> Double { Double(g[i]) - Double(zero.asciiValue!) }
        var p = Point(latitude: -90 + at(1, "A") * 10 + at(3, "0"), longitude: -180 + at(0, "A") * 20 + at(2, "0") * 2)
        guard g.count >= 6 else { return Point(latitude: p.latitude + 0.5, longitude: p.longitude + 1) }
        let letters = UInt8(ascii: "A")...UInt8(ascii: "X")
        guard letters.contains(g[4]), letters.contains(g[5]) else { return nil }
        p.latitude += (at(5, "A") + 0.5) / 24
        p.longitude += (at(4, "A") + 0.5) / 12
        return p
    }

    /// The 6-character locator, "FN31pr".
    static func grid(_ p: Point) -> String {
        // The pole and the date line belong to the last square, not to one past it.
        let lon = min(max((p.longitude + 180) * 12, 0), 4319.999), lat = min(max((p.latitude + 90) * 24, 0), 4319.999)
        let (x, y) = (Int(lon), Int(lat))
        func letter(_ n: Int, _ base: Character) -> String { String(UnicodeScalar(base.asciiValue! + UInt8(n))) }
        return letter(x / 240, "A") + letter(y / 240, "A") + "\(x / 24 % 10)\(y / 24 % 10)" + letter(x % 24, "a") + letter(y % 24, "a")
    }

    /// The first four characters in upper case, which is what grid awards count; nil when malformed.
    static func square(_ grid: String?) -> String? {
        let g = (grid ?? "").trimmed.uppercased().prefix(4)
        return isSquare(g.utf8.prefix(4)) ? String(g) : nil
    }

    /// The square of a contact's grid. JJ00 is where 0° north, 0° east falls: open sea off Africa, and what a
    /// program writes when it has no position. Only a ship can really be there.
    static func workedSquare(_ grid: String?, call: String) -> String? {
        guard let square = square(grid) else { return nil }
        return square == "JJ00" && !call.trimmed.uppercased().hasSuffix("/MM") ? nil : square
    }

    private static func isSquare(_ g: some Collection<UInt8>) -> Bool {
        g.count == 4 && g.prefix(2).allSatisfy { (UInt8(ascii: "A")...UInt8(ascii: "R")).contains($0) }
            && g.dropFirst(2).allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }

    /// Great-circle distance on a 6371 km sphere.
    static func distanceKm(from a: Point, to b: Point) -> Double {
        let r = Double.pi / 180
        let dLat = sin((b.latitude - a.latitude) * r / 2), dLon = sin((b.longitude - a.longitude) * r / 2)
        let h = dLat * dLat + cos(a.latitude * r) * cos(b.latitude * r) * dLon * dLon
        return 6371 * 2 * atan2(sqrt(h), sqrt(max(0, 1 - h)))
    }

    /// The short-path heading in degrees from true north, 0 up to 360.
    static func bearing(from a: Point, to b: Point) -> Double {
        let r = Double.pi / 180
        let (lat1, lat2, dLon) = (a.latitude * r, b.latitude * r, (b.longitude - a.longitude) * r)
        let angle = atan2(sin(dLon) * cos(lat2), cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon))
        return (angle / r + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Where a great circle that leaves `a` at `bearing` is after `km`.
    static func place(from a: Point, bearing: Double, km: Double) -> Point {
        let r = Double.pi / 180, d = km / 6371, lat = a.latitude * r, b = bearing * r
        let up = sin(lat) * cos(d) + cos(lat) * sin(d) * cos(b), lat2 = asin(min(1, max(-1, up)))
        let lon = a.longitude + atan2(sin(b) * sin(d) * cos(lat), cos(d) - sin(lat) * up) / r
        return Point(latitude: lat2 / r, longitude: WorldWindow.wrapped(lon))
    }
}

/// The grid squares the Fred Fish Memorial Award requires.
struct FfmaGrids: Sendable {
    /// Four characters each, upper case.
    let required: Set<String>
    /// Whether the list has the award's full 488; a shorter one must not pass for the real total.
    var isOfficial: Bool { required.count == 488 }

    /// Grids separated by commas or white space; "#" starts a comment line.
    init(text: String) {
        var required: Set<String> = []
        for line in text.split(whereSeparator: \.isNewline) where line.first(where: { !$0.isWhitespace }) != "#" {
            for word in line.split(whereSeparator: { $0 == "," || $0.isWhitespace }) where word.count == 4 {
                if let grid = Maidenhead.square(String(word)) { required.insert(grid) }
            }
        }
        self.required = required
    }
}
