import Foundation

/// What a CSN S.A.T. controller broadcasts: "SAT,<command>,...".
enum SatMessage: Equatable, Sendable {
    case boot(serial: String, firmware: String)
    case startTrack(satellite: String, catalogNumber: String)
    case aos(azimuth: String)
    case los(azimuth: String)
    case transponder(name: String, uplink: String, uplinkMode: String, downlink: String, downlinkMode: String)
    case qso(SatQso)
    case stop

    /// Nil for anything unknown or cut short.
    init?(_ text: String) {
        let p = text.trimmed.split(separator: ",", omittingEmptySubsequences: false).map { String($0).trimmed }
        guard p.count >= 2, p[0].uppercased() == "SAT" else { return nil }
        switch p[1].uppercased() {
        case "BOOT" where p.count >= 4: self = .boot(serial: p[2], firmware: p[3])
        case "START TRACK" where p.count >= 4: self = .startTrack(satellite: p[2], catalogNumber: p[3])
        case "AOS" where p.count >= 3: self = .aos(azimuth: p[2])
        case "LOS" where p.count >= 3: self = .los(azimuth: p[2])
        case "TRANSPONDER" where p.count >= 7:
            self = .transponder(name: p[2], uplink: p[3], uplinkMode: p[4], downlink: p[5], downlinkMode: p[6])
        case "QSO" where p.count >= 12:
            self = .qso(SatQso(satellite: p[2], callsign: p[3].uppercased(), grid: p[4], mode: p[5].uppercased(),
                               comment: p[6], rstSent: p[7], rstReceived: p[8], uplinkHz: p[9], downlinkHz: p[10], name: p[11]))
        case "STOP": self = .stop
        default: return nil
        }
    }
}

/// A contact the controller reports.
struct SatQso: Equatable, Sendable {
    var satellite, callsign, grid, mode, comment, rstSent, rstReceived, uplinkHz, downlinkHz, name: String

    /// The contact for the log. Its satellite fields are what LoTW gives satellite credit by.
    func logged(at now: Date, country: String?, continent: String?) -> Qso {
        let downKhz = Double(downlinkHz).flatMap { SafeFrequency.khz($0 / 1000) }
        var q = Qso(callsign: callsign, qsoDate: now, timeOn: UtcTime.hhmm(now),
                    band: downKhz.map { BandHelper.band(mhz: $0 / 1000) } ?? "", mode: mode)
        q.frequency = downKhz
        q.rstSent = rstSent
        q.rstRcvd = rstReceived
        q.comment = comment.nonBlank
        q.country = country
        q.continent = continent
        q.station = StationInfo(name: name.nonBlank, grid: grid.nonBlank, country: country)
        q.adifExtra = ["SAT_NAME": satellite, "PROP_MODE": "SAT"]
        if let up = Double(uplinkHz), SafeFrequency.khz(up / 1000) != nil { q.adifExtra["FREQ_RX"] = String(format: "%.6f", up / 1_000_000) }
        return q
    }
}

/// One answer from the controller's /track page.
struct SatTrack: Equatable, Sendable {
    struct Transponder: Equatable, Sendable {
        var name: String?
        // The published frequencies, in hertz.
        var uplinkHz = 0.0
        var downlinkHz = 0.0
        var uplinkMode: String?
        var downlinkMode: String?
        var dopplerUp: Double?
        var dopplerDown: Double?
        /// Where the operator sits in the passband.
        var offsetUp = 0.0
        var offsetDown = 0.0

        var isShifted: Bool { [dopplerUp ?? 0, dopplerDown ?? 0, offsetUp, offsetDown].contains { $0 != 0 } }
        var liveUplinkHz: Double { uplinkHz + (dopplerUp ?? 0) + offsetUp }
        var liveDownlinkHz: Double { downlinkHz + (dopplerDown ?? 0) + offsetDown }
    }

    /// 1 once a satellite is loaded, which may be hours before its pass.
    var mode: Int?
    var satellite: String?
    var catalogNumber: String?
    var firmware: String?
    var secondsToAos: Double?
    var secondsToLos: Double?
    var aosAzimuth: Double?
    var losAzimuth: Double?
    var azimuth: Double?
    var elevation: Double?
    var maxElevation: Double?
    var rangeKm: Double?
    var altitudeKm: Double?
    /// A diameter.
    var footprintKm: Double?
    var signalDbm: Double?
    // Where the antenna points, which is not where the satellite is.
    var antennaAzimuth: Double?
    var antennaElevation: Double?
    var latitude: Double?
    var longitude: Double?
    var transponders: [Transponder] = []

    init?(_ json: Data) {
        guard let o = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return nil }
        mode = Self.number(o, "mode").flatMap { Int(exactly: $0.rounded()) }
        satellite = Self.text(o, "satname")
        catalogNumber = Self.text(o, "catno")
        firmware = Self.text(o, "fw")
        // Negative means it does not know.
        secondsToAos = Self.number(o, "ttaos").flatMap { $0 >= 0 ? $0 : nil }
        secondsToLos = Self.number(o, "ttlos").flatMap { $0 >= 0 ? $0 : nil }
        aosAzimuth = Self.number(o, "aosAZ")
        losAzimuth = Self.number(o, "losAZ")
        antennaAzimuth = Self.number(o, "az")
        antennaElevation = Self.number(o, "el")
        // Older firmware gives only the antenna's direction.
        azimuth = Self.number(o, "satAZ") ?? antennaAzimuth
        elevation = Self.number(o, "satEL") ?? antennaElevation
        maxElevation = Self.number(o, "maxEL")
        rangeKm = Self.number(o, "rng") ?? Self.number(o, "range")
        altitudeKm = Self.number(o, "satAlt")
        footprintKm = Self.number(o, "satFootprint")
        signalDbm = Self.number(o, "rssi")
        // These two come in radians.
        latitude = Self.number(o, "satLat").map { $0 * 180 / .pi }
        longitude = Self.number(o, "satLon").map { $0 * 180 / .pi }
        transponders = (o["freq"] as? [[String: Any]] ?? []).map { f in
            Transponder(name: Self.text(f, "descr"), uplinkHz: Self.number(f, "upFreq") ?? 0, downlinkHz: Self.number(f, "downFreq") ?? 0,
                        uplinkMode: Self.text(f, "upMode"), downlinkMode: Self.text(f, "downMode"),
                        dopplerUp: Self.number(f, "dop_up"), dopplerDown: Self.number(f, "dop_down"),
                        offsetUp: Self.number(f, "off_up") ?? 0, offsetDown: Self.number(f, "off_down") ?? 0)
        }
    }

    /// The transponder in use. The controller shifts only that one, so a shift marks it; near the
    /// closest approach the Doppler passes through zero, and then the name last heard does.
    func active(named name: String?) -> Transponder? {
        transponders.first(where: \.isShifted)
            ?? name.flatMap { n in transponders.first { n.equalsIgnoringCase($0.name) } }
    }

    /// Whether a pass is under way or starts within `lead` seconds.
    func isPassInPlay(lead: Int) -> Bool {
        guard mode == 1 else { return false }
        if let s = secondsToAos, s > 0 { return s <= Double(lead) }
        return (secondsToLos ?? 0) > 0
    }

    private static func number(_ o: [String: Any], _ key: String) -> Double? {
        guard let n = o[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }
    private static func text(_ o: [String: Any], _ key: String) -> String? {
        (o[key] as? String)?.nonBlank ?? (o[key] as? NSNumber)?.stringValue
    }
}

/// Satellite geometry on a round Earth, good to 0.3% in low orbit.
enum SatGeometry {
    private static let earthRadiusKm = 6371.0

    struct Point: Equatable, Sendable {
        var latitude: Double
        var longitude: Double
        var altitudeKm: Double
    }

    /// The radius of the circle on the ground that sees the satellite.
    static func footprintRadiusKm(altitudeKm h: Double) -> Double {
        h > 0 ? earthRadiusKm * acos(earthRadiusKm / (earthRadiusKm + h)) : 0
    }

    /// The point under a satellite, from where a station sees it and how far away it is.
    static func subpoint(stationLatitude: Double, stationLongitude: Double,
                         azimuth: Double, elevation: Double, rangeKm: Double) -> Point? {
        guard rangeKm > 0 else { return nil }
        let rad = Double.pi / 180
        let (az, el, lat, lon) = (azimuth * rad, elevation * rad, stationLatitude * rad, stationLongitude * rad)
        // The direction as east, north and up.
        let (e, n, u) = (cos(el) * sin(az), cos(el) * cos(az), sin(el))
        // From the Earth's centre: the station, plus the range along that direction.
        let x = earthRadiusKm * cos(lat) * cos(lon) + rangeKm * (-sin(lon) * e - sin(lat) * cos(lon) * n + cos(lat) * cos(lon) * u)
        let y = earthRadiusKm * cos(lat) * sin(lon) + rangeKm * (cos(lon) * e - sin(lat) * sin(lon) * n + cos(lat) * sin(lon) * u)
        let z = earthRadiusKm * sin(lat) + rangeKm * (cos(lat) * n + sin(lat) * u)
        let r = (x * x + y * y + z * z).squareRoot()
        return Point(latitude: asin(z / r) / rad, longitude: atan2(y, x) / rad, altitudeKm: r - earthRadiusKm)
    }
}
