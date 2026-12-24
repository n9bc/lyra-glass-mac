import Foundation

/// Lightning as NOAA's two GOES satellites see it, over the Americas and most of the Atlantic and Pacific. Each
/// publishes a file for every 20 seconds, some 15 seconds after they end, free for all to read. The requests say
/// nothing about the operator.
actor LiveLightning {
    struct Strike: Equatable, Sendable { var place: Maidenhead.Point; var at: Date }

    static let satellites = ["noaa-goes19", "noaa-goes18"]
    /// A strike is shown this long after it happened, when its file is sure to be here.
    static let delay: TimeInterval = 60
    /// Files read at first, and at most after a pause: two minutes.
    private static let most = 6

    private let http: any HttpTransport
    private let now: @Sendable () -> Date
    private var last: [String: String] = [:]

    init(http: any HttpTransport, now: @escaping @Sendable () -> Date = { Date() }) { (self.http, self.now) = (http, now) }

    /// What the satellites hold that is new since last asked. Throws only when neither could be read.
    func new() async throws -> [Strike] {
        async let east = read(Self.satellites[0]), west = read(Self.satellites[1])
        let both = await [east, west]
        guard both.contains(where: { $0 != nil }) else { throw DxFeeds.Failure(errorDescription: "The lightning satellites could not be reached") }
        return both.flatMap { $0 ?? [] }
    }

    /// Whether the satellites watch a place, so that slower sources are not needed there.
    static func covers(_ p: Maidenhead.Point) -> Bool { abs(p.latitude) <= 52 && (p.longitude <= -22 || p.longitude >= 170) }

    static func listUrl(_ satellite: String, hour: Date, after: String?) -> URL {
        let c = UtcTime.calendar.dateComponents([.year, .hour], from: hour), day = UtcTime.calendar.ordinality(of: .day, in: .year, for: hour) ?? 1
        let prefix = String(format: "GLM-L2-LCFA/%04d/%03d/%02d/", c.year ?? 0, day, c.hour ?? 0)
        let start = after.map { "&start-after=\($0)" } ?? ""
        return URL(string: "https://\(satellite).s3.amazonaws.com/?list-type=2&prefix=\(prefix)\(start)")!
    }

    /// The files a listing names. Only names made as NOAA makes them are taken.
    static func keys(in listing: String) -> [String] {
        listing.matches(of: /<Key>(GLM-L2-LCFA\/[0-9]{4}\/[0-9]{3}\/[0-9]{2}\/OR_GLM-L2-LCFA_G[0-9]{2}_s[0-9]{14}_e[0-9]{14}_c[0-9]{14}\.nc)<\/Key>/).map { String($0.1) }
    }

    /// When a file's 20 seconds began: year, day of the year, hour, minute, second and tenths.
    static func start(of key: String) -> Date? {
        guard let m = key.firstMatch(of: /_s([0-9]{4})([0-9]{3})([0-9]{2})([0-9]{2})([0-9]{2})([0-9])_/), let year = Int(m.1), let day = Int(m.2),
              let h = Int(m.3), let min = Int(m.4), let s = Int(m.5) else { return nil }
        return UtcTime.make(year, 1, 1).addingTimeInterval(Double((day - 1) * 86400 + h * 3600 + min * 60 + s))
    }

    private func read(_ satellite: String) async -> [Strike]? {
        let t = now(), known = last[satellite]
        var keys: [String] = []
        // The hour's folder is new just after the hour, so the one before is read too.
        for hour in [t.addingTimeInterval(-180), t].reduce(into: [Date]()) { if $0.isEmpty || !UtcTime.calendar.isDate($0[0], equalTo: $1, toGranularity: .hour) { $0.append($1) } } {
            guard let body = await fetch(Self.listUrl(satellite, hour: hour, after: known)) else { return nil }
            keys += Self.keys(in: String(decoding: body, as: UTF8.self))
        }
        let wanted = keys.filter { $0 > known ?? "" }.sorted().suffix(Self.most)
        let host = "https://\(satellite).s3.amazonaws.com/"
        let found = await withTaskGroup(of: [Strike]?.self) { group in
            for key in wanted {
                group.addTask {
                    guard let start = Self.start(of: key), let url = URL(string: host + key), let body = await self.fetch(url),
                          let places = LightningFile.flashes(in: body) else { return nil }
                    // They are in order, and spread evenly is near enough within 20 seconds.
                    return places.enumerated().map { Strike(place: $1, at: start.addingTimeInterval(20 * (Double($0) + 0.5) / Double(places.count))) }
                }
            }
            var all: [[Strike]?] = []
            for await strikes in group { all.append(strikes) }
            return all
        }
        if !wanted.isEmpty, found.allSatisfy({ $0 == nil }) { return nil }
        last[satellite] = wanted.last ?? known
        return found.flatMap { $0 ?? [] }
    }

    private nonisolated func fetch(_ url: URL) async -> Data? {
        guard let r = try? await http.get(url), r.isSuccess, r.body.count <= 5_000_000 else { return nil }
        return r.body
    }
}
