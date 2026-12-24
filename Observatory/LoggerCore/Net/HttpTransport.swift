import Foundation

struct HttpResponse: Sendable {
    var status: Int
    var body: Data
    /// Header names in lower case.
    var headers: [String: String] = [:]
    var text: String { String(decoding: body, as: UTF8.self) }
    var isSuccess: Bool { (200..<300).contains(status) }
}

/// The one way out to the web, so that every service can be tested against recorded answers.
protocol HttpTransport: Sendable {
    /// Returns whatever the server answered. Throws only when there was no answer.
    func send(_ request: URLRequest) async throws -> HttpResponse
}

struct UrlSessionTransport: HttpTransport {
    /// Names the program and nothing about the operator.
    static let userAgent = "LyraLogger/1.0"
    private let session: URLSession

    init(timeout: TimeInterval = 30) {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = max(timeout, 300)
        c.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: c, delegate: RedirectGuard(), delegateQueue: nil)
    }

    func send(_ request: URLRequest) async throws -> HttpResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields { headers["\(k)".lowercased()] = "\(v)" }
        return HttpResponse(status: http.statusCode, body: data, headers: headers)
    }
}

/// Follows a redirect only to the same host and port, and never from https to http: a redirect
/// carries the request's headers, the Authorization header and API keys among them. One refused
/// comes back as the 3xx answer itself, which every service reads as a failure.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    static func allows(from: URL, to: URL) -> Bool {
        guard let old = from.scheme?.lowercased(), let new = to.scheme?.lowercased(), ["http", "https"].contains(new),
              old == new || (old, new) == ("http", "https") else { return false }
        return from.host()?.lowercased() == to.host()?.lowercased() && from.port == to.port
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let from = task.currentRequest?.url ?? response.url, let to = request.url, Self.allows(from: from, to: to) else { return nil }
        return request
    }
}

extension HttpTransport {
    func get(_ url: URL, headers: [String: String] = [:]) async throws -> HttpResponse {
        var r = URLRequest(url: url)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return try await send(r)
    }

    /// Posts form fields in the body, where a password belongs: never in the address.
    func postForm(_ url: URL, _ fields: [(String, String)], headers: [String: String] = [:]) async throws -> HttpResponse {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = Data(FormEncoding.encode(fields).utf8)
        return try await send(r)
    }
}

enum FormEncoding {
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
    static func encode(_ fields: [(String, String)]) -> String {
        fields.map { escape($0.0) + "=" + escape($0.1) }.joined(separator: "&")
    }
}

/// Answers requests from a closure and remembers them.
final class FakeHttpTransport: HttpTransport {
    private let handler: @Sendable (URLRequest) async throws -> HttpResponse
    private let seen = Locked<[URLRequest]>([])
    var requests: [URLRequest] { seen.withLock { $0 } }
    /// The bodies sent, as text.
    var bodies: [String] { requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) } }

    init(_ handler: @escaping @Sendable (URLRequest) async throws -> HttpResponse) { self.handler = handler }

    convenience init(status: Int = 200, _ body: String) {
        self.init { _ in HttpResponse(status: status, body: Data(body.utf8)) }
    }

    func send(_ request: URLRequest) async throws -> HttpResponse {
        seen.withLock { $0.append(request) }
        return try await handler(request)
    }
}
