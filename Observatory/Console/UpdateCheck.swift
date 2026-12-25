import Foundation

/// Asks GitHub, once and only when the operator chooses it, which version of the original Lyra is out.
/// Lyra Glass is built separately from a modified copy of that code, so an answer is news and never a download.
/// No menu uses this now. It is kept for when Lyra Glass has numbered releases of its own to look up.
enum UpdateCheck {
    static let releasesPage = URL(string: "https://github.com/N8SDR1/Lyra-SDR-cpp/releases")!
    /// All of the newest releases, as the original's own check asked for: `/releases/latest` leaves out pre-releases.
    static let api = URL(string: "https://api.github.com/repos/N8SDR1/Lyra-SDR-cpp/releases?per_page=30")!

    /// One plain GET. The User-Agent GitHub insists on names a program, not the operator or their radio.
    nonisolated static func request() -> URLRequest {
        var r = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        r.httpMethod = "GET"
        r.httpShouldHandleCookies = false
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("update-check", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// "v0.25.46" or "0.25.46.1", with anything after it ("-beta") left off, as the original read its tags.
    struct Version: Comparable, CustomStringConvertible, Sendable {
        let parts: [Int]

        nonisolated init?(_ text: String) {
            guard let m = text.firstMatch(of: /(?:^|[^0-9.])(\d{1,6})\.(\d{1,6})\.(\d{1,6})(?:\.(\d{1,6}))?(?![0-9])/) else { return nil }
            parts = [m.1, m.2, m.3, m.4 ?? "0"].compactMap { Int($0) }
        }

        nonisolated static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
        nonisolated var description: String { (parts[3] == 0 ? Array(parts.prefix(3)) : parts).map(String.init).joined(separator: ".") }
    }

    struct Release: Equatable, Sendable {
        var version: Version
        var page: URL
    }

    enum Problem: Error, Equatable, Sendable {
        case offline
        /// When GitHub will answer again, if it said.
        case rateLimited(until: Date?)
        case refused(Int)
        case unreadable
        /// Releases came, but none has a version number.
        case noVersion
    }

    private struct Listed: Decodable {
        var tag_name: String?
        var html_url: String?
        var draft: Bool?
    }

    /// The highest version GitHub listed.
    nonisolated static func release(status: Int, headers: [String: String] = [:], body: Data) throws(Problem) -> Release {
        let headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        if status == 429 || status == 403 && (headers["x-ratelimit-remaining"] == "0" || headers["retry-after"] != nil) {
            throw .rateLimited(until: headers["x-ratelimit-reset"].flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil })
        }
        guard status == 200 else { throw .refused(status) }
        guard let list = try? JSONDecoder().decode([Listed].self, from: body) else { throw .unreadable }
        let found = list.filter { $0.draft != true }.compactMap { r in
            Version(r.tag_name ?? "").map { Release(version: $0, page: page(r.html_url)) }
        }
        guard let best = found.max(by: { $0.version < $1.version }) else { throw .noVersion }
        return best
    }

    /// The page the answer names, only where it is one of the project's own release pages.
    /// A browser reads "%2e%2e" as "..", so nothing written with a percent sign is followed.
    nonisolated static func page(_ link: String?) -> URL {
        guard let link, let url = URL(string: link)?.standardized, url.scheme == "https", url.host() == "github.com", url.user() == nil, url.port == nil else { return releasesPage }
        let path = url.path()
        guard path.hasPrefix("/N8SDR1/Lyra-SDR-cpp/releases/"), !path.contains(".."), !path.contains("%"), !path.contains("\\") else { return releasesPage }
        return url
    }

    /// `fetch` is the network; tests answer in its place.
    @MainActor static func latest(fetch: @MainActor (URLRequest) async throws -> (Data, URLResponse)) async -> Result<Release, Problem> {
        guard let (data, response) = try? await fetch(request()) else { return .failure(.offline) }
        guard let http = response as? HTTPURLResponse else { return .failure(.unreadable) }
        let headers = Dictionary(http.allHeaderFields.map { ("\($0.key)", "\($0.value)") }, uniquingKeysWith: { a, _ in a })
        do { return .success(try release(status: http.statusCode, headers: headers, body: data)) } catch { return .failure(error) }
    }

    /// What to tell the operator, and the page its button opens.
    struct Answer: Equatable, Sendable {
        var title: String
        var text: String
        var page: URL
    }

    nonisolated static func answer(_ result: Result<Release, Problem>, builtOn: String, time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }) -> Answer {
        let mine = Version(builtOn), built = "Lyra Glass is built on \(mine.map { "Lyra \($0)" } ?? "an unknown version of Lyra")."
        let rebuild = "Lyra Glass itself is built separately. It changes only when you rebuild it, and nothing was downloaded."
        switch result {
        case .success(let r):
            let title = mine.map { r.version > $0 ? "Lyra \(r.version) is out" : r.version == $0 ? "Lyra \(r.version) is the newest" : "Lyra Glass is ahead of the newest Lyra" }
                ?? "The newest Lyra is \(r.version)"
            return Answer(title: title, text: "The newest release of the original Lyra is \(r.version). \(built)\n\n\(rebuild)", page: r.page)
        case .failure(let problem):
            let why = switch problem {
            case .offline: "GitHub could not be reached. Check the internet connection and try again."
            case .rateLimited(let until): "GitHub is not answering more questions from this connection for now. Try again \(until.map { "after \(time($0))" } ?? "in an hour")."
            case .refused(let status): "GitHub answered with an error (\(status)). Try again later."
            case .unreadable: "GitHub\u{2019}s answer could not be read. Try again later."
            case .noVersion: "GitHub listed no release with a version number."
            }
            return Answer(title: "Could not check for updates", text: "\(why)\n\n\(built) \(rebuild)", page: releasesPage)
        }
    }
}
