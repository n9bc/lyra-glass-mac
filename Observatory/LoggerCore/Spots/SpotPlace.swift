import Foundation

/// Where a spotted station is put on the map, and how far that can be trusted. Worked out from what is already here:
/// nothing is looked up online for it.
struct SpotPlace: Equatable, Sendable {
    /// Best first.
    enum Source: Equatable, Sendable {
        /// A grid in the spot's comment.
        case spot(grid: String)
        /// A callbook answer already fetched for something else.
        case callbook
        /// The grid of the last contact with that call.
        case log(grid: String)
        /// The country file gives the call a zone of its own within its country.
        case area
        case country
    }
    var point: Maidenhead.Point
    var source: Source

    /// Only the middle of a large area.
    var isRough: Bool { source == .area || source == .country }

    /// Half a square's diagonal at the equator, where it is largest.
    var text: String {
        func size(_ grid: String) -> String { grid.count >= 6 ? "within 6 km" : "within 125 km" }
        return switch source {
        case .spot(let grid): "Grid \(grid) in the spot, \(size(grid))"
        case .callbook: "Callbook position"
        case .log(let grid): "Grid \(grid) in your log, \(size(grid))"
        case .area: "Middle of the call area"
        case .country: "Middle of the country"
        }
    }

    static let help = "A station is placed by the grid in its spot, a callbook answer Lyra already has, or the grid in your log; without one, in the middle of its call area or country, which can be far off"

    /// `known` is what the callbook's memory or the log has for the call.
    static func of(_ call: String, comment: String, cty: CtyDatabase, known: SpotPlace? = nil) -> SpotPlace? {
        guard let entity = cty.lookup(call) else { return known }
        let country = cty.entity(primaryPrefix: entity.primaryPrefix) ?? entity
        var rough = SpotPlace(point: .init(latitude: entity.latitude, longitude: entity.longitude), source: .country)
        if entity.latitude != country.latitude || entity.longitude != country.longitude {
            rough.source = .area
        } else if entity.cqZone != country.cqZone || entity.ituZone != country.ituZone,
                  let p = areas["\(country.primaryPrefix)|\(entity.cqZone)|\(entity.ituZone)"] {
            rough = SpotPlace(point: .init(latitude: p.0, longitude: p.1), source: .area)
        }
        if let grid = grid(in: comment, near: rough.point), let p = Maidenhead.center(of: grid) { return SpotPlace(point: p, source: .spot(grid: grid)) }
        return known ?? rough
    }

    /// The one grid in a comment that can be the station's. FT8 spots often name the spotter's too ("EN52<>JN48"),
    /// and "RR73" reads as a grid.
    static func grid(in comment: String, near middle: Maidenhead.Point) -> String? {
        let words = Set(comment.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)).filter { w in
            (w.count == 4 || w.count == 6) && w.prefix(2).allSatisfy(\.isUppercase) && w != "RR73"
                && Maidenhead.center(of: w).map { Maidenhead.distanceKm(from: $0, to: middle) < 5000 } == true
        }
        return words.count == 1 ? words.first : nil
    }

    /// About the middle of the part of a country that the country file gives a zone pair of its own, by the country's
    /// prefix, CQ zone and ITU zone. The file has the zones but no places for them, and gives no zones to US call areas.
    private static let areas: [String: (Double, Double)] = [
        "BY|23|33": (42, 111), "BY|23|42": (41, 86), "BY|23|43": (37, 101), "BY|24|33": (45.5, 127), "BY|24|43": (27, 110),
        "CE|12|16": (-46, -73),
        "CE9|13|73": (-64, -60), "CE9|30|70": (-66.7, 140), "CE9|30|71": (-77.8, 166.8), "CE9|38|67": (-71.7, -2.8), "CE9|39|69": (-67.5, 85),
        "CP|10|14": (-19, -65),
        "JT|23|33": (47.5, 112),
        "K|3|6": (40, -118), "K|4|7": (37, -98), "K|4|8": (38, -87),
        "LU|13|16": (-45, -69),
        "PY|11|12": (-6, -62), "PY|11|13": (-10, -45),
        "UA|16|19": (65.5, 35), "UA|16|20": (67.6, 53), "UA|16|30": (55, 51.5), "UA|17|20": (64, 54), "UA|17|30": (58.5, 56.5),
        "UA9|16|30": (53.5, 56), "UA9|18|31": (55, 84), "UA9|18|32": (57, 105), "UA9|19|34": (48.5, 135),
        "UN|17|31": (47, 77),
        "VE|1|2": (62, -135), "VE|2|4": (65, -78), "VE|2|9": (54, -61), "VE|5|4": (47, -72),
        "VK|30|55": (-23, 148),
        "YB|28|51": (-8, 120),
    ]
}
