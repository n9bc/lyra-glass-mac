import Foundation

/// The operator's QRZ Logbook, through its API key: uploads one contact at a time and fetches the
/// whole logbook for its confirmations.
struct QrzLogbook: QslUploader {
    let service = QslService.qrz
    let account: QslAccount
    let store: QsoStore
    static let api = URL(string: "https://logbook.qrz.com/api")!
    /// A safety valve against a paging loop that never ends.
    static let maxPages = 250
    static let maxPageBytes = 32 * 1024 * 1024

    private var key: String? { account.secrets.read(.qrzApiKey)?.trimmed.nonBlank }

    struct Insert: Equatable, Sendable {
        var result: QslUploadResult
        var logId: String?
    }

    func notConfiguredReason() async -> String? {
        if !account.settings().qrz.autoUpload { return "QRZ upload is off" }
        return key == nil ? "No QRZ Logbook API key" : nil
    }

    /// The upload-on-log and retry path: only a success marks the contact as on QRZ.
    func upload(_ q: Qso) async -> QslUploadResult {
        if let reason = await notConfiguredReason() { return .notConfigured(reason) }
        let r = await insert(q)
        if r.result.ok { _ = try? await store.markQrzSynced(q.id, logId: r.logId) }
        return r.result
    }

    /// Sends one contact. Needs only the key, so "send now" works with upload-on-log off.
    func insert(_ q: Qso) async -> Insert {
        guard let key else { return .init(result: .notConfigured("No QRZ Logbook API key")) }
        let adif = QslAdif.record(q, fields: QslAdif.qrz, stationCallsign: account.stationCall().uppercased())
        do {
            let r = try await account.http.postForm(Self.api, [("KEY", key), ("ACTION", "INSERT"), ("ADIF", adif)])
            return Self.classify(r, key: key)
        } catch {
            return .init(result: .fail(.temporary, "QRZ upload failed: \(error.safeDescription(hiding: key))"))
        }
    }

    /// RESULT=OK or REPLACE is success, as is a reason saying it is a duplicate. AUTH means the key
    /// is refused and is never retried; FAIL is QRZ refusing this record; anything else (a server
    /// fault, an outage page, no RESULT) is worth trying again.
    static func classify(_ r: HttpResponse, key: String) -> Insert {
        let parts = fields(String(r.text.prefix(64 * 1024)))
        let result = parts["RESULT"]?.uppercased(), reason = parts["REASON"]?.redacting(key), logId = parts["LOGID"]?.nonBlank
        if result == "OK" || result == "REPLACE" { return .init(result: .success, logId: logId) }
        if let reason, ["duplicate", "already exists", "dupe"].contains(where: reason.localizedCaseInsensitiveContains) {
            return .init(result: .success, logId: logId)
        }
        let kind: QslFailureKind
        if r.status >= 500 || r.status == 429 { kind = .temporary } else {
            kind = switch result {
            case "AUTH": .auth
            case "FAIL": .rejected
            default: .temporary
            }
        }
        return .init(result: .fail(kind, "QRZ: " + (reason ?? (result == nil ? "server answered HTTP \(r.status)" : "unknown error"))))
    }

    /// QRZ's KEY=value&KEY=value answer.
    private static func fields(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let value = String(kv[1]).replacingOccurrences(of: "+", with: " ")
            out[String(kv[0]).trimmed.uppercased()] = value.removingPercentEncoding ?? value
        }
        return out
    }

    /// Checks the key with QRZ's STATUS request, which changes nothing. Nil when it works.
    func testKey() async -> String? {
        guard let key else { return "Paste your QRZ Logbook API key first." }
        do {
            let r = try await account.http.postForm(Self.api, [("KEY", key), ("ACTION", "STATUS")])
            let parts = Self.fields(String(r.text.prefix(64 * 1024)))
            switch parts["RESULT"]?.uppercased() {
            case "OK": return nil
            case "AUTH": return "QRZ refused the API key."
            default: return "QRZ answered: " + (parts["REASON"]?.redacting(key) ?? "HTTP \(r.status)")
            }
        } catch {
            return "Couldn't reach QRZ: \(error.safeDescription(hiding: key))"
        }
    }

    /// The whole logbook as ADIF, a page at a time, each page after the highest log id seen.
    func fetch() async throws -> String {
        guard let key else { throw QslError("Set your QRZ Logbook API key in \(SettingsCatalog.log("qsl")) first.") }
        var all = "", after: Int64 = 0
        for page in 0..<Self.maxPages {
            try Task.checkCancellation()
            var form = [("KEY", key), ("ACTION", "FETCH")]
            if after > 0 { form.append(("OPTION", "AFTERLOGID:\(after)")) }
            let r: HttpResponse
            do { r = try await account.http.postForm(Self.api, form) } catch {
                throw QslError("Couldn't reach QRZ: \(error.safeDescription(hiding: key))")
            }
            guard r.body.count <= Self.maxPageBytes else { throw QslError("QRZ sent a page larger than Lyra reads.") }
            let body = r.text
            // The ADIF is the last field, after "ADIF=", with < > & written as HTML entities.
            guard let start = body.range(of: "ADIF=", options: .caseInsensitive) else {
                if page == 0, ["invalid", "AUTH", "not found", "wrong"].contains(where: body.localizedCaseInsensitiveContains) {
                    throw QslError("QRZ refused the API key. Check the QRZ Logbook key in \(SettingsCatalog.log("qsl")).")
                }
                if page == 0, !r.isSuccess { throw QslError("QRZ answered HTTP \(r.status).") }
                break
            }
            let meta = Self.fields(String(body[..<start.lowerBound]))
            let adif = Self.htmlDecoded(String(body[start.upperBound...]))
            guard (meta["COUNT"].flatMap { Int($0) } ?? 0) > 0, adif.nonBlank != nil else { break }
            all += adif.hasSuffix("\n") ? adif : adif + "\n"
            let ids = adif.matches(of: /(?i)<app_qrzlog_logid:\d+>(\d+)/).compactMap { Int64($0.output.1) }
            guard let top = ids.max(), top > after else { break }
            after = top
        }
        return all
    }

    private static func htmlDecoded(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
