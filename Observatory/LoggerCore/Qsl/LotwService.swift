import Foundation

/// LoTW: contacts are signed and sent by the operator's TQSL, and confirmations are downloaded
/// from LoTW's report.
struct LotwService: Sendable {
    let account: QslAccount
    let store: QsoStore
    var tqsl = TqslRunner()
    /// Where an upload's file is kept when it fails, to be looked at or sent by hand.
    let uploadsFolder: URL
    static let reportUrl = "https://lotw.arrl.org/lotwuser/lotwreport.adi"
    static let maxReport = 256 * 1024 * 1024

    struct Upload: Equatable, Sendable {
        var count = 0
        var ok = false
        var exitCode: Int32?
        var message: String
        var marked = 0
    }

    /// Which contacts a whole-log upload may take. Only a hand-picked selection sends a contact
    /// already marked sent ("Y") again, so a whole-log upload cannot double the online log.
    static func isEligible(_ q: Qso, includeIgnored: Bool = false, includeNotSent: Bool = false) -> Bool {
        switch q.qsl?.lotw?.sent?.trimmed.uppercased() {
        case nil, "", "R", "Q": true
        case "I": includeIgnored
        case "N": includeNotSent
        default: false
        }
    }

    /// Why TQSL cannot be run, or nil.
    func tqslProblem() -> String? {
        let path = account.settings().lotw.tqslPath.trimmed
        guard !path.isEmpty else { return "Choose the TQSL program in \(SettingsCatalog.log("qsl"))." }
        guard FileManager.default.isExecutableFile(atPath: path) else { return "TQSL is not at \(path). Check \(SettingsCatalog.log("qsl"))." }
        // Running the wrong program by mistake (Lyra itself, say) would start it instead of failing.
        guard URL(filePath: path).deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains("tqsl") else {
            return "\(URL(filePath: path).lastPathComponent) does not look like TQSL. Choose the tqsl program in \(SettingsCatalog.log("qsl"))."
        }
        return nil
    }

    func notConfiguredReason() -> String? {
        account.settings().lotw.enabled ? tqslProblem() : "LoTW upload is off"
    }

    /// The personal contacts LoTW has not had yet.
    func waiting() async throws -> [Qso] {
        try await store.all().filter { account.isPersonal($0) && Self.isEligible($0) }
    }

    /// Signs and sends contacts with TQSL: `ids` exactly (a deliberate "send again"), or nil for
    /// every contact waiting. Every outcome is written on each contact.
    func upload(ids: [String]? = nil) async -> Upload {
        if let problem = tqslProblem() { return Upload(message: problem) }
        let chosen: [Qso]
        do {
            if let ids { chosen = try await store.get(ids: ids).filter(account.isPersonal) } else { chosen = try await waiting() }
        } catch { return Upload(message: "The log could not be read: \(error.localizedDescription)") }
        guard !chosen.isEmpty else { return Upload(message: "Nothing to send to LoTW.") }

        let s = account.settings().lotw, call = account.stationCall().uppercased(), now = account.now()
        let text = AdifWriter.header(at: now) + chosen.map { QslAdif.record($0, fields: QslAdif.lotw, stationCallsign: call) + "\n" }.joined()
        let file = uploadsFolder.appending(path: "lotw-\(UtcTime.yyyyMMdd(now))-\(UUID().uuidString.prefix(8)).adi")
        let qsoIds = chosen.map(\.id)
        var keep = true
        defer { if !keep { try? FileManager.default.removeItem(at: file) } }
        do {
            try FileManager.default.createDirectory(at: uploadsFolder, withIntermediateDirectories: true)
            // A copy of the operator's contacts, kept when the upload fails: theirs alone to read.
            guard FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "the upload file could not be written"])
            }
            _ = try? await store.markUploads(qsoIds, .lotw, pendingAt: now)
            let run = try await tqsl.upload(tqsl: URL(filePath: s.tqslPath.trimmed), file: file, stationLocation: s.stationLocation)
            let (result, said) = run.timedOut ? (QslUploadResult.fail(.temporary, "TQSL did not finish in time"), "TQSL did not finish in time.")
                : Self.outcome(exitCode: run.exitCode, count: chosen.count)
            keep = !result.ok
            var marked = 0
            if result.ok {
                marked = (try? await store.markLotwSent(qsoIds, at: account.now())) ?? 0
                try? account.settingsStore.update { $0.lotw.lastUploadAt = account.now() }
            }
            for id in qsoIds { _ = try? await store.recordUpload(id, .lotw, result, at: account.now()) }
            var message = said
            if let summary = Self.summary(run) { message += "\n\nTQSL said:\n\(summary)" }
            if keep { message += "\n\nThe file is kept at \(file.path)" }
            return Upload(count: chosen.count, ok: result.ok, exitCode: run.exitCode, message: message, marked: marked)
        } catch {
            let result = QslUploadResult.fail(.temporary, "TQSL could not be run: \(error.localizedDescription)")
            for id in qsoIds { _ = try? await store.recordUpload(id, .lotw, result, at: account.now()) }
            return Upload(count: chosen.count, message: result.error ?? "")
        }
    }

    /// TQSL's exit codes (ARRL's command-line page). 9, "some were duplicates", is success: the
    /// rest went and the duplicates were already there.
    static func outcome(exitCode: Int32, count: Int) -> (QslUploadResult, String) {
        func fail(_ kind: QslFailureKind, _ m: String) -> (QslUploadResult, String) { (.fail(kind, "TQSL: \(m)"), m) }
        return switch exitCode {
        case 0: (.success, "\(count) contact(s) signed and sent to LoTW. They show in your LoTW log within a few minutes.")
        case 9: (.success, "Sent. Some contacts were already at LoTW or outside the certificate's dates.")
        case 8: (.success, "Every contact was already at LoTW or outside the certificate's dates.")
        case 1: fail(.rejected, "the upload was cancelled")
        case 2: fail(.rejected, "LoTW refused the upload")
        case 3: fail(.temporary, "unexpected answer from the LoTW server")
        case 4: fail(.rejected, "TQSL error")
        case 5: fail(.rejected, "TQSL library error (often a missing or expired certificate)")
        case 6: fail(.rejected, "TQSL could not open the file")
        case 7: fail(.rejected, "TQSL could not write its output file")
        case 10: fail(.rejected, "TQSL command error")
        case 11: fail(.temporary, "could not reach LoTW")
        default: fail(.rejected, "TQSL stopped with code \(exitCode)")
        }
    }

    /// The last few lines TQSL printed.
    private static func summary(_ run: TqslRunner.Run) -> String? {
        let lines = (run.output.nonBlank ?? run.errors).split(whereSeparator: \.isNewline).map { String($0).trimmed }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.suffix(10).joined(separator: "\n")
    }

    // MARK: Confirmations

    /// Downloads confirmations received since the last download and merges them into the log.
    ///
    /// LoTW's report takes the website login only in its address. It goes over HTTPS and is never
    /// shown or logged.
    func downloadConfirmations() async throws -> ConfirmationMerge.Report {
        let started = account.now()
        // LoTW filters on the date the confirmation arrived. The first download takes everything.
        let r = try await report(since: account.settings().lotw.lastConfirmationSync)
        let merged = try await ConfirmationMerge.run(r.body, source: .lotw, into: store)
        try? account.settingsStore.update { $0.lotw.lastConfirmationSync = started }
        return merged
    }

    /// Asks for today's confirmations only, to check the login. Nil when it works.
    func testLogin() async -> String? {
        do {
            _ = try await report(since: account.now())
            return nil
        } catch { return error.localizedDescription }
    }

    private func report(since: Date?) async throws -> HttpResponse {
        let s = account.settings().lotw
        guard let user = s.username.trimmed.nonBlank, let password = account.secrets.read(.lotwPassword) else {
            throw QslError("Set your LoTW website login in \(SettingsCatalog.log("qsl")) first.")
        }
        var c = URLComponents(string: Self.reportUrl)!
        c.queryItems = [.init(name: "login", value: user), .init(name: "password", value: password),
                        .init(name: "qso_query", value: "1"), .init(name: "qso_qsl", value: "yes"), .init(name: "qso_qsldetail", value: "yes")]
        if let since { c.queryItems!.append(.init(name: "qso_qslsince", value: UtcTime.isoDay(since))) }
        let r: HttpResponse
        do { r = try await account.http.get(c.url!) } catch {
            throw QslError("Couldn't reach LoTW: \(error.safeDescription(hiding: password, FormEncoding.escape(password)))")
        }
        guard r.body.count <= Self.maxReport else { throw QslError("LoTW's report is larger than Lyra reads.") }
        // A real report has an ADIF header; a refused login gets a page instead. Saying "none
        // confirmed" then would hide the problem.
        guard r.text.range(of: "<eoh>", options: .caseInsensitive) != nil else {
            if ["Username/password", "invalid", "incorrect"].contains(where: r.text.localizedCaseInsensitiveContains) {
                throw QslError("LoTW refused the login. Check the LoTW website user name and password.")
            }
            throw QslError("LoTW did not send a report (HTTP \(r.status)).")
        }
        return r
    }
}

extension QsoStore {
    /// Pending marks for many contacts at once, for a batch upload.
    @discardableResult func markUploads(_ ids: [String], _ service: QslService, pendingAt now: Date) throws -> Int {
        try mutate(ids: ids) { q in
            var ledger = q.qslSync ?? QslSyncLedger()
            var e = ledger[service] ?? QslServiceSync()
            (e.status, e.failureKind, e.lastAttemptAt) = (.notSynced, .pending, now)
            ledger[service] = e
            q.qslSync = ledger
            return true
        }.count
    }
}
