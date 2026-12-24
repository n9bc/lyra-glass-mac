import Foundation

/// HamQTH.com's free XML callbook.
actor HamQthClient {
    static let url = "https://www.hamqth.com/xml.php"
    /// HamQTH drops a session after an hour; renewing sooner saves a failed lookup.
    private static let sessionAge: TimeInterval = 45 * 60

    private let http: any HttpTransport
    private let now: @Sendable () -> Date
    private var session: (id: String, login: [String], until: Date)?

    init(http: any HttpTransport, now: @escaping @Sendable () -> Date = { Date() }) {
        self.http = http
        self.now = now
    }

    /// Nil when HamQTH does not know the call.
    func lookup(_ call: String, username: String, password: String) async throws -> CallsignInfo? {
        for attempt in 0..<2 {
            let id = try await login(username, password)
            let answer = try await get([("id", id), ("callsign", call), ("prg", "LyraLogger")])
            guard let error = XmlFields.read(answer, record: "session")?["error"] else {
                guard let f = XmlFields.read(answer, record: "search") else {
                    throw LookupFailure.unreachable("HamQTH gave an answer that could not be read")
                }
                return f.isEmpty ? nil : Self.info(f, call: call)
            }
            if error.lowercased().contains("not found") { return nil }
            guard error.lowercased().contains("session"), attempt == 0 else { throw LookupFailure.refused(error.redacting(password)) }
            session = nil
        }
        return nil
    }

    @discardableResult func login(_ username: String, _ password: String) async throws -> String {
        guard let username = username.nonBlank, let password = password.unlessBlank else { throw LookupFailure.notSetUp }
        if let s = session, s.until > now(), s.login == [username, password] { return s.id }
        let answer = try await get([("u", username), ("p", password)])
        guard let f = XmlFields.read(answer, record: "session") else { throw LookupFailure.unreachable("HamQTH gave an answer that could not be read") }
        guard let id = f["session_id"] else {
            throw LookupFailure.refused((f["error"] ?? "HamQTH did not accept the login").redacting(password))
        }
        session = (id, [username, password], now().addingTimeInterval(Self.sessionAge))
        return id
    }

    /// HamQTH documents only GET, so the login travels in the address (over HTTPS). It must never
    /// be logged or shown, which is why a failed request does not pass its own error on.
    private func get(_ fields: [(String, String)]) async throws -> Data {
        guard let url = URL(string: Self.url + "?" + FormEncoding.encode(fields)) else { throw LookupFailure.unreachable("HamQTH could not be reached") }
        let r: HttpResponse
        do { r = try await http.get(url) } catch {
            throw LookupFailure.unreachable("HamQTH could not be reached: \((error as? URLError).map { "\($0.code.rawValue)" } ?? "no answer")")
        }
        guard r.isSuccess else { throw LookupFailure.unreachable("HamQTH answered HTTP \(r.status)") }
        return r.body
    }

    static func info(_ f: [String: String], call: String) -> CallsignInfo {
        var i = CallsignInfo(callsign: f["callsign"]?.uppercased() ?? call)
        i.source = "HamQTH"
        i.firstName = f["nick"]
        i.name = f["adr_name"] ?? f["nick"]
        i.city = f["adr_city"] ?? f["qth"]
        i.state = f["us_state"]
        i.county = f["us_county"]
        i.grid = f["grid"]
        i.country = f["country"]
        i.dxcc = f["adif"].flatMap(Int.init)
        i.cqZone = f["cq"].flatMap(Int.init)
        i.ituZone = f["itu"].flatMap(Int.init)
        (i.latitude, i.longitude) = CallsignInfo.position(f["latitude"], f["longitude"])
        i.imageUrl = CallsignInfo.webAddress(f["picture"])
        return i
    }
}
