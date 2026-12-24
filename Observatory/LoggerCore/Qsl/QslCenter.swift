import Foundation

/// Every QSL service in one place: sends new contacts as they are logged, retries what did not
/// finish, sends again on request, and downloads confirmations on a timer.
///
/// The retry pass only touches ledger entries this code wrote (pending or a temporary failure).
/// Contacts with no entry, logged before tracking or imported, are never swept up, so it can never
/// become a bulk re-send of the log. A refused login or a refused contact is never retried on its own.
actor QslCenter: UploadOnLog {
    nonisolated let store: QsoStore
    nonisolated let account: QslAccount
    nonisolated let clubLog: ClubLogUploader
    nonisolated let eqsl: EqslUploader
    nonisolated let hrdLog: HrdLogUploader
    nonisolated let qrz: QrzLogbook
    nonisolated let lotw: LotwService
    /// Told when an upload or download finished, for the panels.
    nonisolated let updated = Broadcaster<Void>()

    /// The gap between uploads in one retry pass, so a backlog drains gently.
    var spacing: Duration = .seconds(1)
    static let maxPerPass = 20
    static let retryEvery: Duration = .seconds(180)
    static let confirmationTickEvery: Duration = .seconds(900)

    /// (contact, service) uploads running now. The upload made at logging and a retry both enter
    /// here, so a retry never starts a second upload of the same contact. Across a restart the
    /// pending grace plays this part.
    private var inFlight = Set<String>()
    private(set) var lastResult: [QslService: String] = [:]
    private(set) var lastConfirmation: [ConfirmationSource: String] = [:]
    private var lastConfirmationRun: Date?
    private var loops: [Task<Void, Never>] = []

    struct Attempt: Equatable, Sendable {
        var attempted: Bool
        var message: String
    }

    init(store: QsoStore, account: QslAccount, clubLogBlockFile: ClubLogBlockFile?, lotwUploads: URL) {
        self.store = store
        self.account = account
        clubLog = ClubLogUploader(account: account, blockFile: clubLogBlockFile)
        eqsl = EqslUploader(account: account)
        hrdLog = HrdLogUploader(account: account)
        qrz = QrzLogbook(account: account, store: store)
        lotw = LotwService(account: account, store: store, uploadsFolder: lotwUploads)
    }

    func setSpacing(_ d: Duration) { spacing = d }

    /// The services that send one contact at a time. LoTW goes in batches through TQSL.
    nonisolated func uploader(_ s: QslService) -> (any QslUploader)? {
        switch s {
        case .clubLog: clubLog
        case .eqsl: eqsl
        case .hrdLog: hrdLog
        case .qrz: qrz
        case .lotw: nil
        }
    }

    // MARK: Upload on log

    func services(for q: Qso) async -> [QslService] {
        guard account.isPersonal(q) else { return [] }
        var on: [QslService] = []
        for s in QslService.allCases {
            if let u = uploader(s), await u.notConfiguredReason() == nil { on.append(s) }
        }
        return on
    }

    nonisolated func start(_ qso: Qso, services: [QslService]) {
        Task { await self.uploadNew(qso.id, services) }
    }

    /// The uploads for a contact just logged; its pending marks are already on disk.
    func uploadNew(_ id: String, _ services: [QslService]) async {
        await withTaskGroup(of: Void.self) { group in
            for s in services { group.addTask { _ = await self.attempt(id, s, .onLog) } }
        }
    }

    // MARK: Retry and send again

    enum Mode { case onLog, retry, manual }

    /// One upload of one contact, with every rail: personal only, service set up, Club Log's stop,
    /// nothing already running, and (for the retry pass) its time has come.
    func attempt(_ id: String, _ service: QslService, _ mode: Mode) async -> Attempt {
        guard let uploader = uploader(service) else { return await sendToLotw([id]) }
        let key = "\(id)|\(service.rawValue)"
        guard inFlight.insert(key).inserted else { return .init(attempted: false, message: "An upload of this contact is already running.") }
        defer { inFlight.remove(key) }

        // Read afresh inside the in-flight section: the snapshot may be stale.
        guard let q = try? await store.get(id) else { return .init(attempted: false, message: "This contact is no longer in the log.") }
        let entry = q.qslSync?[service]
        if mode != .manual, entry == nil { return .init(attempted: false, message: "This contact has no upload record.") }
        guard account.isPersonal(q) else { return .init(attempted: false, message: "This contact was logged under another call.") }
        if entry?.status == .synced { return .init(attempted: false, message: "Already uploaded.") }
        if mode == .retry, !QslRetryPolicy.isDue(entry, now: account.now()) { return .init(attempted: false, message: "Not due yet.") }

        if mode != .onLog, await clubLog.isBlocked, service == .clubLog {
            // Another request with a login Club Log refused is what gets the address blocked.
            return .init(attempted: false, message: "Club Log uploads are stopped after it refused the login. Save the token again or test it.")
        }
        if let reason = await uploader.notConfiguredReason() {
            if mode == .onLog { try? await store.clearUploadPending(id, service) }
            return .init(attempted: false, message: reason)
        }
        // QRZ may have it already from another path. Close the entry instead of sending it twice.
        if service == .qrz, q.qrzSyncStatus == .synced {
            _ = try? await store.recordUpload(id, service, .success, at: account.now())
            return .init(attempted: false, message: "Already on QRZ.")
        }
        // A fresh mark stamps the attempt time, so a crash now waits out the grace instead of
        // retrying at once.
        if mode != .onLog { _ = try? await store.markUploadPending(id, [service], at: account.now()) }
        let result = await uploader.upload(q)
        guard result.isRecordable else {
            try? await store.clearUploadPending(id, service)
            return .init(attempted: false, message: result.error ?? "Not set up.")
        }
        _ = try? await store.recordUpload(id, service, result, at: account.now())
        let message = result.ok ? "Uploaded \(q.callsign)." : (result.error ?? "Upload failed.")
        note(service, message)
        return .init(attempted: true, message: message)
    }

    /// Sends chosen contacts to one service now, whatever the retry clock says. Contacts that were
    /// never sent are sent too; ones already there are left alone.
    func retryUpload(_ ids: [String], _ service: QslService) async -> [Attempt] {
        if service == .lotw { return [await sendToLotw(ids)] }
        var out: [Attempt] = []
        for id in ids { out.append(await attempt(id, service, .manual)) }
        return out
    }

    /// Every contact waiting on, or failed at, one service, sent now.
    func sendNow(_ service: QslService) async -> [Attempt] {
        if service == .lotw { return [await sendToLotw(nil)] }
        let ids = ((try? await store.all()) ?? []).filter { q in
            guard let e = q.qslSync?[service], e.status == .notSynced, account.isPersonal(q) else { return false }
            return e.failureKind != .auth || service != .clubLog
        }.map(\.id)
        return await retryUpload(ids, service)
    }

    /// The time the retry pass will next try this contact on this service; nil when it will not.
    nonisolated func nextAttempt(for q: Qso, _ service: QslService) -> Date? {
        account.isPersonal(q) ? QslRetryPolicy.nextAttempt(q.qslSync?[service]) : nil
    }

    /// One retry pass. Returns how many uploads it made.
    func retryPass() async -> Int {
        let now = account.now()
        var due: [(id: String, service: QslService, at: Date)] = []
        for q in (try? await store.all()) ?? [] where q.qslSync != nil && account.isPersonal(q) {
            for s in QslService.allCases {
                let e = q.qslSync?[s]
                if QslRetryPolicy.isDue(e, now: now), let at = QslRetryPolicy.nextAttempt(e) { due.append((q.id, s, at)) }
            }
        }
        var made = 0
        for d in due.filter({ $0.service != .lotw }).sorted(by: { $0.at < $1.at }).prefix(Self.maxPerPass) {
            guard !Task.isCancelled else { break }
            guard await attempt(d.id, d.service, .retry).attempted else { continue }
            made += 1
            if spacing > .zero { try? await Task.sleep(for: spacing) }
        }
        let lotwDue = due.filter { $0.service == .lotw }.map(\.id)
        if !lotwDue.isEmpty, lotw.notConfiguredReason() == nil, await sendToLotw(lotwDue).attempted { made += lotwDue.count }
        return made
    }

    /// One TQSL run, for chosen contacts or (nil) every one waiting.
    private func sendToLotw(_ ids: [String]?) async -> Attempt {
        let keys = (ids ?? []).map { "\($0)|lotw" }
        guard keys.allSatisfy({ !inFlight.contains($0) }), !inFlight.contains("lotw") else {
            return .init(attempted: false, message: "A LoTW upload is already running.")
        }
        inFlight.formUnion(keys + ["lotw"])
        defer { inFlight.subtract(keys + ["lotw"]) }
        let r = await lotw.upload(ids: ids)
        note(.lotw, r.message)
        return .init(attempted: r.exitCode != nil, message: r.message)
    }

    private func note(_ service: QslService, _ message: String) {
        lastResult[service] = "\(UtcTime.hhmmss(account.now()).prefix(4))Z  \(message)"
        updated.send(())
    }

    // MARK: Confirmations

    /// Downloads one source's confirmations and merges them into the log.
    @discardableResult func syncConfirmations(_ source: ConfirmationSource) async -> Result<ConfirmationMerge.Report, QslError> {
        let started = account.now()
        let result: Result<ConfirmationMerge.Report, QslError>
        do {
            switch source {
            case .lotw: result = .success(try await lotw.downloadConfirmations())
            case .eqsl:
                let since = account.settings().eqsl.lastConfirmationSync
                let report = try await ConfirmationMerge.run(Data(try await eqsl.downloadInbox(since: since).utf8), source: .eqsl, into: store)
                try? account.settingsStore.update { $0.eqsl.lastConfirmationSync = started }
                result = .success(report)
            // The whole logbook each time: the merge only stamps what QRZ marks confirmed, and
            // stamping twice changes nothing.
            case .qrz: result = .success(try await ConfirmationMerge.run(Data(try await qrz.fetch().utf8), source: .qrz, into: store))
            case .card: result = .failure(QslError("Cards are not downloaded."))
            }
        } catch let e as QslError {
            result = .failure(e)
        } catch {
            result = .failure(QslError(error.localizedDescription))
        }
        let time = "\(UtcTime.hhmmss(started).prefix(4))Z  "
        let said: String = switch result {
        case .success(let r): "\(r.updated) newly confirmed, \(r.already) already, \(r.unmatched) not in the log"
        case .failure(let e): e.message
        }
        lastConfirmation[source] = time + said
        updated.send(())
        return result
    }

    /// Whether a source has what a download needs.
    nonisolated func canDownload(_ source: ConfirmationSource) -> Bool {
        let s = account.settings(), secrets = account.secrets
        return switch source {
        case .lotw: s.lotw.username.nonBlank != nil && secrets.read(.lotwPassword) != nil
        case .eqsl: s.eqsl.username.nonBlank != nil && secrets.read(.eqslPassword) != nil
        case .qrz: secrets.read(.qrzApiKey) != nil
        case .card: false
        }
    }

    /// The automatic download, checked every 15 minutes: runs when the chosen interval has passed,
    /// and once at the first check if "on startup" is set. Returns the sources it downloaded.
    @discardableResult func confirmationTick() async -> [ConfirmationSource] {
        let cfg = account.settings().confirmationSync, now = account.now()
        guard cfg.auto else { return [] }
        if let last = lastConfirmationRun {
            guard now.timeIntervalSince(last) >= Double(max(1, cfg.intervalHours)) * 3600 else { return [] }
        } else if !cfg.onStartup {
            lastConfirmationRun = now
            return []
        }
        var ran: [ConfirmationSource] = []
        for (source, on) in [(ConfirmationSource.lotw, cfg.lotw), (.eqsl, cfg.eqsl), (.qrz, cfg.qrz)] where on && canDownload(source) {
            await syncConfirmations(source)
            ran.append(source)
        }
        lastConfirmationRun = now
        return ran
    }

    // MARK: Timers

    /// Starts the retry pass (two minutes after launch, then every three) and the confirmation check.
    func startTimers() {
        guard loops.isEmpty else { return }
        loops.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            while !Task.isCancelled, let self {
                _ = await self.retryPass()
                try? await Task.sleep(for: Self.retryEvery)
            }
        })
        loops.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            while !Task.isCancelled, let self {
                await self.confirmationTick()
                try? await Task.sleep(for: Self.confirmationTickEvery)
            }
        })
    }

    func stopTimers() {
        loops.forEach { $0.cancel() }
        loops = []
    }
}
