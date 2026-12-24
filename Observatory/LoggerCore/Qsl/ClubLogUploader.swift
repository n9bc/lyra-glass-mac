import Foundation

/// Club Log's real-time upload over its REST API, with the operator's personal token as a bearer.
///
/// Club Log blocks an address that keeps sending refused requests, so a 401 (token) or 403 (call
/// not on the token's account) stops every upload until the token or call changes or a test
/// passes. The stop is kept in a file, because a restart must not try the refused login again.
actor ClubLogUploader: QslUploader {
    nonisolated let service = QslService.clubLog
    static let apiBase = "https://clublog.org/api/v1"

    private let account: QslAccount
    private let blockFile: ClubLogBlockFile?
    private(set) var block: ClubLogBlockFile.State?
    /// Set after a 429, until Club Log's Retry-After has passed.
    private var limitedUntil: Date?
    /// Set when the stop could not be saved, so a restart would forget it.
    private(set) var blockNotSaved: String?

    init(account: QslAccount, blockFile: ClubLogBlockFile?) {
        self.account = account
        self.blockFile = blockFile
        block = blockFile?.load()
    }

    var isBlocked: Bool { block != nil }

    /// Clears the stop: the token or call changed, or a test passed.
    func resetBlock() {
        block = nil
        save(nil)
    }

    private func setBlock(_ reason: String) {
        block = .init(blockedAt: account.now(), reason: reason)
        save(block)
    }

    private func save(_ state: ClubLogBlockFile.State?) {
        do { try blockFile?.save(state); blockNotSaved = nil } catch {
            blockNotSaved = "The Club Log stop could not be saved, so quitting Lyra would forget it: \(error.localizedDescription)"
        }
    }

    // MARK: Upload

    private var settings: LoggerSettings.ClubLog { account.settings().clubLog }
    private var token: String? { account.secrets.read(.clubLogToken)?.trimmed.nonBlank }

    nonisolated func notConfiguredReason() async -> String? {
        let s = account.settings().clubLog
        if !s.enabled { return "Club Log upload is off" }
        if account.secrets.read(.clubLogToken)?.nonBlank == nil { return "No Club Log token" }
        return account.call(override: s.callsign).isEmpty ? "No callsign set" : nil
    }

    func upload(_ q: Qso) async -> QslUploadResult {
        if isBlocked {
            return .fail(.auth, "Club Log uploads are stopped because Club Log refused the token or call. Fix it in \(SettingsCatalog.log("qsl")).")
        }
        if let reason = await notConfiguredReason() { return .notConfigured(reason) }
        guard let token else { return .notConfigured("No Club Log token") }
        let call = account.call(override: settings.callsign)
        if let until = limitedUntil, account.now() < until {
            return .fail(.temporary, "Club Log's request limit was reached; not sending until \(UtcTime.hhmmss(until))Z")
        }
        let adif = QslAdif.record(q, fields: QslAdif.basic, stationCallsign: call)
        do {
            let body = try JSONSerialization.data(withJSONObject: ["call": call, "adif": adif], options: [.sortedKeys, .withoutEscapingSlashes])
            let reply = try await send("POST", "\(Self.apiBase)/qso", token: token, body: body)
            return classify(reply, call: call, token: token)
        } catch {
            return .fail(.temporary, "Club Log upload failed: \(error.safeDescription(hiding: token))")
        }
    }

    private func classify(_ r: HttpResponse, call: String, token: String) -> QslUploadResult {
        if r.isSuccess {
            // "duplicate" and "updated" mean Club Log has it: both are success.
            if let status = Self.object(r.body)?["status"] as? String, ["created", "duplicate", "updated"].contains(status) {
                return .success
            }
            // It may well be stored; sending again is the repetition Club Log's firewall watches for.
            return .fail(.rejected, "Club Log: unexpected reply (HTTP \(r.status)): \(r.safeText(hiding: token))")
        }
        let detail = Self.errorMessage(r, token: token) ?? "HTTP \(r.status)"
        switch r.status {
        case 401:
            setBlock("HTTP 401: \(detail)")
            return .fail(.auth, "Club Log did not accept the token (\(detail)). Uploads are stopped until a new token is saved.")
        case 403:
            setBlock("HTTP 403: \(detail)")
            return .fail(.auth, "Club Log: \(call) isn't on the account that owns this token (\(detail)). Uploads are stopped.")
        case 429:
            let until = account.now() + (Self.retryAfter(r, now: account.now()) ?? 60)
            limitedUntil = until
            return .fail(.temporary, "Club Log's request limit was reached; not sending until \(UtcTime.hhmmss(until))Z")
        case 500...: return .fail(.temporary, "Club Log: server error (HTTP \(r.status)), will try again later")
        // 422 and any other 4xx: the request has to change before it can be accepted.
        default: return .fail(.rejected, "Club Log refused the contact: \(detail)")
        }
    }

    // MARK: Login test

    /// Checks a token and call with two read-only requests: the DXCC lookup (401 means the token is
    /// refused), then the call's log (403 means the call is not on the token's account). Nothing is
    /// written. A pass clears the stop. Pass the values typed in the window, or nil for the saved ones.
    func test(token draftToken: String? = nil, callsign draftCall: String? = nil) async -> (ok: Bool, message: String) {
        guard let token = (draftToken ?? token)?.trimmed.nonBlank else {
            return (false, "Paste your Club Log token first. Make one in Club Log under Settings → API.")
        }
        let call = account.call(override: draftCall ?? settings.callsign)
        guard !call.isEmpty else { return (false, "Set your callsign first, here or in My station.") }
        guard call.allSatisfy({ ($0.isASCII && ($0.isUppercase || $0.isNumber)) || $0 == "/" }) else {
            return (false, "\"\(call)\" isn't a call Club Log can use: letters, digits and / only.")
        }
        do {
            let lookup = try await send("GET", "\(Self.apiBase)/dxcc/lookup?call=\(FormEncoding.escape(call))", token: token)
            guard lookup.isSuccess else { return (false, Self.describe(lookup, call: call, token: token)) }
            // The call goes in the path as it is, slash and all, as Club Log asks.
            let log = try await send("GET", "\(Self.apiBase)/logs/\(call)/qsos", token: token)
            if log.isSuccess {
                resetBlock()
                return (true, "Club Log accepted the token, and \(call) is on that account.")
            }
            if log.status == 404 {
                let said = Self.errorMessage(log, token: token).map { " (\($0))" } ?? ""
                return (true, "Club Log accepted the token. It has no log for \(call) yet\(said); the first upload makes it, "
                    + "or says if the call isn't on your account.")
            }
            return (false, Self.describe(log, call: call, token: token))
        } catch {
            return (false, "Couldn't reach Club Log: \(error.safeDescription(hiding: token))")
        }
    }

    private static func describe(_ r: HttpResponse, call: String, token: String) -> String {
        let says = errorMessage(r, token: token).map { " Club Log says: \($0)" } ?? ""
        return switch r.status {
        case 401: "Club Log did not accept the token (HTTP 401).\(says) Copy it again exactly, or make a new one in Club Log under Settings → API."
        case 403: "The token works, but \(call) isn't on the Club Log account that owns it (HTTP 403).\(says)"
        case 429: "Club Log's request limit for your account has been reached (HTTP 429). Wait a while and try again.\(says)"
        default: "Club Log refused the request (HTTP \(r.status)).\(says)"
        }
    }

    // MARK: HTTP

    private func send(_ method: String, _ url: String, token: String, body: Data? = nil) async throws -> HttpResponse {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
        }
        return try await account.http.send(r)
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data.prefix(64 * 1024))) as? [String: Any]
    }

    /// Club Log's error body is {"error":{"code","message"}}.
    private static func errorMessage(_ r: HttpResponse, token: String) -> String? {
        guard let e = object(r.body)?["error"] as? [String: Any] else { return nil }
        return ((e["message"] as? String) ?? (e["code"] as? String))?.redacting(token)
    }

    private static func retryAfter(_ r: HttpResponse, now: Date) -> TimeInterval? {
        guard let v = r.headers["retry-after"]?.trimmed else { return nil }
        if let seconds = Double(v) { return max(0, seconds) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: v).map { max(0, $0.timeIntervalSince(now)) }
    }
}

/// The Club Log stop, kept beside the log. It is the machine's state, not a preference, so it is
/// not in the settings file.
struct ClubLogBlockFile: Sendable {
    struct State: Codable, Equatable, Sendable {
        var blockedAt: Date
        var reason: String
    }

    let url: URL

    /// A file that cannot be read counts as no stop. The other way would stop uploads for good
    /// because a file was cut short.
    func load() -> State? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(State?.self, from: data)
    }

    /// Written to a temporary file and moved into place, so a crash cannot leave half a file.
    func save(_ state: State?) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }
}
