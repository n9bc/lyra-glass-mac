import Foundation

/// Why a callbook could not answer. "Not in the callbook" is not one: that is a nil answer.
enum LookupFailure: Error, Equatable, LocalizedError {
    case notSetUp
    case refused(String)
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp: "Enter a user name and password first"
        case .refused(let why), .unreachable(let why): why
        }
    }
}

/// QRZ.com's XML callbook. It needs a QRZ login; a paid subscription returns every field.
actor QrzClient {
    static let url = URL(string: "https://xmldata.qrz.com/xml/current/")!
    /// QRZ keeps a session for up to 24 hours. A lookup that finds it gone logs in again.
    private static let sessionAge: TimeInterval = 3600

    private let http: any HttpTransport
    private let now: @Sendable () -> Date
    private var session: (key: String, login: [String], until: Date)?
    /// The login QRZ last said is wrong. It is not sent again until it changes, `forget`, or a while has passed.
    private var refused: (login: [String], why: String, until: Date)?
    private static let refusalAge: TimeInterval = 900
    /// A login on its way. Everyone who needs the same one waits for it.
    private var signingIn: (login: [String], number: Int, answer: Task<String, any Error>)?
    private var signIns = 0

    init(http: any HttpTransport, now: @escaping @Sendable () -> Date = { Date() }) {
        self.http = http
        self.now = now
    }

    /// Nil when QRZ does not know the call.
    func lookup(_ call: String, username: String, password: String) async throws -> CallsignInfo? {
        var key = try await login(username, password)
        var (record, error) = try await fetch(call, key: key)
        if record.isEmpty, let e = error?.lowercased(), e.contains("session") {
            session = nil
            key = try await login(username, password)
            (record, error) = try await fetch(call, key: key)
        }
        if record.isEmpty {
            if let error, !error.lowercased().contains("not found") { throw LookupFailure.refused(error.redacting(password)) }
            return nil
        }
        return Self.info(record, call: call)
    }

    func forget() { (session, refused, signingIn) = (nil, nil, nil) }

    @discardableResult func login(_ username: String, _ password: String) async throws -> String {
        guard let username = username.nonBlank, let password = password.unlessBlank else { throw LookupFailure.notSetUp }
        let login = [username, password]
        if let s = session, s.until > now(), s.login == login { return s.key }
        if let r = refused, r.until > now(), r.login == login { throw LookupFailure.refused(r.why) }
        if signingIn?.login != login {
            signIns += 1
            signingIn = (login, signIns, Task { [number = signIns] in
                defer { if signingIn?.number == number { signingIn = nil } }
                return try await signIn(username, password, number)
            })
        }
        // A caller that gives up stops waiting; the login goes on, and its answer is kept for the next one.
        let (answers, answer) = AsyncThrowingStream<String, any Error>.makeStream()
        Task { [signingIn] in
            do {
                if let key = try await signingIn?.answer.value { answer.yield(key) }
                answer.finish()
            } catch { answer.finish(throwing: error) }
        }
        for try await key in answers { return key }
        throw CancellationError()
    }

    /// Its answer is remembered only while it is still the login wanted.
    private func signIn(_ username: String, _ password: String, _ number: Int) async throws -> String {
        // POST keeps the password out of the address, and so out of any proxy's log.
        let answer = try await post([("username", username), ("password", password), ("agent", UrlSessionTransport.userAgent)])
        guard let fields = XmlFields.read(answer, record: "Session") else { throw LookupFailure.unreachable("QRZ gave an answer that could not be read") }
        guard let key = fields["key"] else {
            // QRZ quotes the rejected credential back in some errors.
            let why = (fields["error"] ?? "QRZ did not accept the login").redacting(password)
            // Other errors, such as "Connection refused", may pass.
            if let e = fields["error"]?.lowercased(), e.contains("password") || e.contains("username"), signingIn?.number == number {
                refused = ([username, password], why, now().addingTimeInterval(Self.refusalAge))
            }
            throw LookupFailure.refused(why)
        }
        if signingIn?.number == number { session = (key, [username, password], now().addingTimeInterval(Self.sessionAge)) }
        return key
    }

    private func fetch(_ call: String, key: String) async throws -> (record: [String: String], error: String?) {
        let answer = try await post([("s", key), ("callsign", call)])
        guard let record = XmlFields.read(answer, record: "Callsign") else { throw LookupFailure.unreachable("QRZ gave an answer that could not be read") }
        return (record, XmlFields.read(answer, record: "Session")?["error"])
    }

    /// What the station wrote about itself, as plain text. QRZ sends this one as a web page, not XML.
    func biography(_ call: String, username: String, password: String) async throws -> String? {
        func fetch() async throws -> (page: Data, error: String?) {
            let page = try await post([("s", try await login(username, password)), ("html", call)])
            guard page.count <= QrzBiography.maxPageBytes else { return (page, "Too long") }
            // An error comes back as XML: the session had ended, or there is no biography.
            return (page, XmlFields.read(page, record: "Session")?["error"])
        }
        var (page, error) = try await fetch()
        if let e = error?.lowercased(), e.contains("session") {
            session = nil
            (page, error) = try await fetch()
        }
        guard error == nil else { return nil }
        // An opener without its end hides the rest, as in a browser. It also keeps a hostile page from making
        // the pattern look for a missing end again and again.
        let hidden = "(?s)<(style|script|head)\\b.*?(?:</\\1>|\\z)|<!--.*?(?:-->|\\z)"
        let shown = String(decoding: page, as: UTF8.self).replacingOccurrences(of: hidden, with: " ", options: [.regularExpression, .caseInsensitive])
        return QrzBiography.plainText(fromHtml: shown)
    }

    private func post(_ fields: [(String, String)]) async throws -> Data {
        let r = try await http.postForm(Self.url, fields)
        guard r.isSuccess else { throw LookupFailure.unreachable("QRZ answered HTTP \(r.status)") }
        return r.body
    }

    /// QRZ's yes, no and never-answered: a blank is not a refusal.
    static func triState(_ s: String?) -> Bool? {
        switch s?.trimmed {
        case "1": true
        case "0": false
        default: nil
        }
    }

    static func info(_ f: [String: String], call: String) -> CallsignInfo {
        var i = CallsignInfo(callsign: f["call"]?.uppercased() ?? call)
        i.source = "QRZ"
        i.firstName = f["fname"]
        i.name = [f["fname"], f["name"]].compactMap(\.self).joined(separator: " ").nonBlank
        i.nickname = f["nickname"]
        i.street = f["addr1"]
        i.postalCode = f["zip"]
        i.city = f["addr2"]
        i.state = f["state"]
        i.county = f["county"]
        i.grid = f["grid"]
        // "land" is the DXCC entity; "country" is only where to mail a card.
        i.country = f["land"] ?? f["country"]
        i.dxcc = f["dxcc"].flatMap(Int.init)
        i.cqZone = f["cqzone"].flatMap(Int.init)
        i.ituZone = f["ituzone"].flatMap(Int.init)
        (i.latitude, i.longitude) = CallsignInfo.position(f["lat"], f["lon"])
        i.imageUrl = CallsignInfo.webAddress(f["image"])
        i.licenseClass = f["class"]
        i.qslManager = f["qslmgr"]
        i.email = f["email"]
        i.born = f["born"].flatMap(Int.init)
        i.aliases = (f["aliases"] ?? "").split(separator: ",").map { String($0).trimmed.uppercased() }.filter { !$0.isEmpty }
        i.hasBiography = (f["bio"].flatMap(Int.init) ?? 0) > 0
        i.acceptsLotw = triState(f["lotw"])
        i.acceptsEqsl = triState(f["eqsl"])
        i.acceptsCard = triState(f["mqsl"])
        return i
    }
}

extension String {
    /// The text with a secret taken out, for messages a service may have quoted it in.
    func redacting(_ secret: String?) -> String {
        guard let secret = secret?.nonBlank else { return self }
        return replacingOccurrences(of: secret, with: "•••", options: .caseInsensitive)
    }
}
