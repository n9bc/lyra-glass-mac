import Foundation

/// eQSL.cc: one contact per upload, and the inbox of received cards as confirmations.
struct EqslUploader: QslUploader {
    let service = QslService.eqsl
    let account: QslAccount
    static let importUrl = URL(string: "https://www.eQSL.cc/qslcard/importADIF.cfm")!
    /// Downloaded inboxes are data with a limit, like everything that comes from outside.
    static let maxDownload = 64 * 1024 * 1024

    private var login: (user: String, password: String, nickname: String)? {
        let s = account.settings().eqsl
        guard let user = s.username.trimmed.nonBlank, let password = account.secrets.read(.eqslPassword) else { return nil }
        return (user, password, s.qthNickname.trimmed)
    }

    func notConfiguredReason() async -> String? {
        if !account.settings().eqsl.enabled { return "eQSL upload is off" }
        return login == nil ? "No eQSL login" : nil
    }

    func upload(_ q: Qso) async -> QslUploadResult {
        if let reason = await notConfiguredReason() { return .notConfigured(reason) }
        guard let login else { return .notConfigured("No eQSL login") }
        // The account's call is its user name; eQSL matches the QTH by nickname when there are several.
        let adif = QslAdif.record(q, fields: QslAdif.basic, stationCallsign: login.user.uppercased(),
                                  extra: ["APP_EQSL_QTH_NICKNAME": login.nickname])
        do {
            let r = try await post(login, adif: adif)
            // Status first: a server fault is worth retrying, whatever the page says.
            if !r.isSuccess {
                return .fail(r.status >= 500 || r.status == 429 ? .temporary : .rejected, "eQSL: server answered HTTP \(r.status)")
            }
            // Judged on the raw body, reported redacted: a password that happens to hold a marker
            // word must not change the verdict.
            let body = r.text.trimmed
            if Self.badLogin(body) { return .fail(.auth, "eQSL refused the login. Fix it in \(SettingsCatalog.log("qsl")).") }
            // "Result: 1 out of 1 records added". A duplicate says so in the same sentence and is
            // also already there.
            if body.localizedCaseInsensitiveContains("out of"), body.localizedCaseInsensitiveContains("added") { return .success }
            if body.localizedCaseInsensitiveContains("duplicate") { return .success }
            if body.uppercased().hasPrefix("ERROR:") { return .fail(.rejected, r.safeText(hiding: login.password)) }
            return .fail(.rejected, "eQSL: unexpected answer: \(r.safeText(hiding: login.password))")
        } catch {
            return .fail(.temporary, "eQSL upload failed: \(error.safeDescription(hiding: login.password))")
        }
    }

    /// Signs in by sending no records: eQSL checks the login before it looks for any.
    func test() async -> (ok: Bool, message: String) {
        guard let login else { return (false, "Enter your eQSL user name and password first.") }
        do {
            let r = try await post(login, adif: "<EOH><EOR>")
            if Self.badLogin(r.text) || r.text.localizedCaseInsensitiveContains("USER not found") { return (false, "eQSL refused the login.") }
            guard r.isSuccess else { return (false, "eQSL answered HTTP \(r.status).") }
            return (true, "eQSL accepted the login for \(login.user.uppercased()).")
        } catch {
            return (false, "Couldn't reach eQSL: \(error.safeDescription(hiding: login.password))")
        }
    }

    /// The inbox as ADIF; "" when nothing came in since `since`. eQSL builds the file and answers
    /// with a page that links to it.
    ///
    /// eQSL's download takes the login only in the address; it goes over HTTPS and is never shown
    /// or logged.
    func downloadInbox(since: Date?) async throws -> String {
        guard let login else { throw QslError("Set your eQSL user name and password in \(SettingsCatalog.log("qsl")) first.") }
        var c = URLComponents(string: "https://www.eQSL.cc/qslcard/DownloadInBox.cfm")!
        c.queryItems = [.init(name: "UserName", value: login.user), .init(name: "Password", value: login.password)]
        if let since {
            let t = UtcTime.components(since)
            c.queryItems?.append(.init(name: "RcvdSince", value: UtcTime.yyyyMMdd(since) + String(format: "%02d%02d", t.hour, t.minute)))
        }
        do {
            let page = try await account.http.get(c.url!)
            let html = String(decoding: page.body.prefix(1024 * 1024), as: UTF8.self)
            guard let link = html.firstMatch(of: /(?i)\/downloadedfiles\/[^"'<>\s]+?\.adi/) else {
                if ["Bad", "Error", "not found", "Authenticity"].contains(where: html.localizedCaseInsensitiveContains) {
                    throw QslError("eQSL refused the login, or the account is not Authenticity Guaranteed, which inbox downloads need.")
                }
                return ""
            }
            guard let address = URL(string: "https://www.eQSL.cc" + link.output) else {
                throw QslError("eQSL's inbox page linked to a file Lyra could not read the address of.")
            }
            let file = try await account.http.get(address)
            guard file.body.count <= Self.maxDownload else { throw QslError("eQSL's inbox file is larger than Lyra reads.") }
            return file.text
        } catch let e as QslError { throw e } catch {
            throw QslError("Couldn't reach eQSL: \(error.safeDescription(hiding: login.password, FormEncoding.escape(login.password)))")
        }
    }

    private func post(_ login: (user: String, password: String, nickname: String), adif: String) async throws -> HttpResponse {
        var fields = [("EQSL_USER", login.user), ("EQSL_PSWD", login.password), ("ADIFData", adif)]
        if !login.nickname.isEmpty { fields.append(("EQSL_QTHNICKNAME", login.nickname)) }
        return try await account.http.postForm(Self.importUrl, fields)
    }

    private static func badLogin(_ body: String) -> Bool {
        body.localizedCaseInsensitiveContains("Bad Callsign/Password") || body.localizedCaseInsensitiveContains("Bad password")
    }
}

/// HRDLog.net: one contact per upload with the account's call and upload code.
struct HrdLogUploader: QslUploader {
    let service = QslService.hrdLog
    let account: QslAccount
    static let endpoint = URL(string: "https://robot.hrdlog.net/NewEntry.aspx")!

    func notConfiguredReason() async -> String? {
        let s = account.settings().hrdLog
        if !s.enabled { return "HRDLog upload is off" }
        if account.secrets.read(.hrdLogUploadCode)?.nonBlank == nil { return "No HRDLog upload code" }
        return account.call(override: s.callsign).isEmpty ? "No callsign set" : nil
    }

    func upload(_ q: Qso) async -> QslUploadResult {
        if let reason = await notConfiguredReason() { return .notConfigured(reason) }
        guard let code = account.secrets.read(.hrdLogUploadCode)?.trimmed else { return .notConfigured("No HRDLog upload code") }
        let call = account.call(override: account.settings().hrdLog.callsign)
        let adif = QslAdif.record(q, fields: QslAdif.basic, stationCallsign: call)
        do {
            let r = try await account.http.postForm(Self.endpoint, [("Callsign", call), ("Code", code), ("App", "Lyra"), ("ADIFData", adif)])
            if !r.isSuccess {
                return .fail(r.status >= 500 || r.status == 429 ? .temporary : .rejected, "HRDLog: server answered HTTP \(r.status)")
            }
            // HRDLog documents no answer format, so any 2xx is taken as accepted unless the body
            // plainly refuses. A refused code is a login problem, not this contact's.
            let body = r.text
            for marker in ["not authorized", "unauthorized", "denied", "invalid", "rejected"] where body.localizedCaseInsensitiveContains(marker) {
                let kind: QslFailureKind = ["not authorized", "unauthorized", "denied"].contains(marker) ? .auth : .rejected
                return .fail(kind, "HRDLog refused the contact: \(r.safeText(hiding: code))")
            }
            return .success
        } catch {
            return .fail(.temporary, "HRDLog upload failed: \(error.safeDescription(hiding: code))")
        }
    }
}

/// A failure with a message fit to show.
struct QslError: Error, LocalizedError, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
