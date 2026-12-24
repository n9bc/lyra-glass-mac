import Foundation

/// POTA spots, DXpeditions, DX news and the contest calendar from the web. Each answer must be a
/// success and under its size limit; what comes back is data, never followed.
struct DxFeeds: Sendable {
    let http: any HttpTransport
    let now: @Sendable () -> Date

    static let potaSpotsUrl = URL(string: "https://api.pota.app/spot/activator")!
    static let dxpeditionsUrl = URL(string: "https://www.ng3k.com/Misc/adxoplain.html")!
    static let newsUrl = URL(string: "https://www.dx-world.net/feed/")!
    static let contestsUrl = URL(string: "https://www.contestcalendar.com/calendar.rss")!

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    func potaSpots() async throws -> [PotaSpot] {
        try PotaSpot.parse(try await fetch(Self.potaSpotsUrl, limit: 2_000_000, accept: "application/json"))
    }

    func dxpeditions() async throws -> [Dxpedition] {
        Dxpedition.parse(html: String(decoding: try await fetch(Self.dxpeditionsUrl, limit: 2_000_000, accept: "text/html"), as: UTF8.self),
                         today: now())
    }

    func news() async throws -> [DxNewsItem] {
        guard let items = DxNewsItem.parse(try await fetch(Self.newsUrl, limit: 2_000_000, accept: Self.rss)) else {
            throw Failure(errorDescription: "DX-World sent something that is not a news feed")
        }
        return items
    }

    func contests() async throws -> [ContestEvent] {
        guard let events = ContestEvent.parse(try await fetch(Self.contestsUrl, limit: 2_000_000, accept: Self.rss), now: now()) else {
            throw Failure(errorDescription: "The contest calendar sent something that is not a feed")
        }
        return events
    }

    private static let rss = "application/rss+xml, application/xml, text/xml"

    private func fetch(_ url: URL, limit: Int, accept: String) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue(accept, forHTTPHeaderField: "Accept")
        let answer = try await http.send(r)
        guard answer.isSuccess else { throw Failure(errorDescription: "\(url.host() ?? "The site") answered \(answer.status)") }
        guard answer.body.count <= limit else { throw Failure(errorDescription: "\(url.host() ?? "The site") sent more than expected") }
        return answer.body
    }
}

/// One feed, asked no more often than its interval: within it the last answer is given again, and
/// after a failure the last good answer stays.
actor TimedFeed<Value: Sendable> {
    struct Reading: Sendable {
        var value: Value?
        var fetchedAt: Date?
        /// Why the latest try failed; nil after a success.
        var problem: String?
    }

    private let interval: TimeInterval
    private let now: @Sendable () -> Date
    private let load: @Sendable () async throws -> Value
    private var reading = Reading()
    private var triedAt: Date?

    init(every interval: TimeInterval, now: @escaping @Sendable () -> Date, load: @escaping @Sendable () async throws -> Value) {
        self.interval = interval
        self.now = now
        self.load = load
    }

    func read() async -> Reading {
        let t = now()
        if let triedAt, t.timeIntervalSince(triedAt) < interval { return reading }
        triedAt = t
        do {
            let value = try await load()
            reading = Reading(value: value, fetchedAt: t, problem: nil)
        } catch {
            reading.problem = error.localizedDescription
        }
        return reading
    }
}
