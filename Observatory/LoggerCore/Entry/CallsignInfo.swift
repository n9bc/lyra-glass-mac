import Foundation

/// What is known about a station, from a callbook or the country file.
struct CallsignInfo: Equatable, Sendable {
    var callsign: String
    var name: String?
    /// What to call them on CW.
    var firstName: String?
    var nickname: String?
    /// Where a card is mailed.
    var street: String?
    var postalCode: String?
    var city: String?
    var state: String?
    var county: String?
    var grid: String?
    var country: String?
    var dxcc: Int?
    var continent: String?
    var cqZone: Int?
    var ituZone: Int?
    var latitude: Double?
    var longitude: Double?
    /// The position is only the middle of the country.
    var isApproximate = false
    var imageUrl: URL?
    var licenseClass: String?
    var qslManager: String?
    var email: String?
    /// How they confirm; nil when they never said.
    var acceptsLotw: Bool?
    var acceptsEqsl: Bool?
    var acceptsCard: Bool?
    var bio: String?
    /// QRZ holds a biography, which is asked for separately.
    var hasBiography = false
    var born: Int?
    /// Other calls they hold or held.
    var aliases: [String] = []
    /// "HB9GUX operating from France"
    var compoundNote: String?
    /// Where it came from: "QRZ", "HamQTH" or "cty.dat".
    var source = ""

    /// A callbook lists the call; cty.dat answers for anything that starts like one.
    var isListed: Bool { source.nonBlank != nil && source != "cty.dat" }

    init(callsign: String) { self.callsign = callsign }

    /// "Newington, CT"
    var qth: String? {
        [city?.nonBlank, state?.nonBlank].compactMap(\.self).joined(separator: ", ").nonBlank
    }

    var position: Maidenhead.Point? {
        guard let latitude, let longitude else { return nil }
        return .init(latitude: latitude, longitude: longitude)
    }

    /// This, with each empty field taken from `other`.
    func filling(from other: CallsignInfo) -> CallsignInfo {
        var i = self
        func fill<T>(_ field: WritableKeyPath<CallsignInfo, T?>) { if i[keyPath: field] == nil { i[keyPath: field] = other[keyPath: field] } }
        for f in [\CallsignInfo.name, \.firstName, \.city, \.state, \.county, \.grid, \.country, \.continent, \.licenseClass, \.qslManager, \.email] { fill(f) }
        for f in [\CallsignInfo.dxcc, \.cqZone, \.ituZone] { fill(f) }
        fill(\.imageUrl)
        // Half of one position and half of another would be nowhere.
        if i.position == nil { (i.latitude, i.longitude) = (other.latitude, other.longitude) }
        return i
    }

    /// A position from a service's text. Some records hold millionths of a degree; anything else
    /// out of range is dropped.
    static func position(_ latitude: String?, _ longitude: String?) -> (Double?, Double?) {
        func degrees(_ s: String?, _ limit: Double) -> Double? {
            guard var v = s.flatMap(Double.init), v.isFinite else { return nil }
            if abs(v) > limit { v /= 1_000_000 }
            return abs(v) <= limit ? v : nil
        }
        guard let lat = degrees(latitude, 90), let lon = degrees(longitude, 180), (lat, lon) != (0, 0) else { return (nil, nil) }
        return (lat, lon)
    }

    /// Only an ordinary web address is worth fetching a picture from.
    static func webAddress(_ s: String?) -> URL? {
        guard let u = s.flatMap({ URL(string: $0) }), ["http", "https"].contains(u.scheme?.lowercased()), u.host() != nil else { return nil }
        return u
    }
}

protocol CallsignLookup: Sendable {
    func lookup(_ callsign: String) async -> CallsignInfo?
}
