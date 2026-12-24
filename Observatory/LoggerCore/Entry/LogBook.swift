import Foundation

/// Sends new contacts to the services that upload as you log.
protocol UploadOnLog: Sendable {
    /// The services that will send this contact. Any that are off or not set up are left out.
    func services(for qso: Qso) async -> [QslService]
    /// Starts the uploads and returns at once. Each outcome is written to the contact's ledger.
    func start(_ qso: Qso, services: [QslService])
}

/// How contacts enter the log one at a time, whether typed, from WSJT-X or from a contest. A
/// contact is on disk before `log` returns, and logging never waits for an upload.
struct LogBook: Sendable {
    let store: QsoStore
    /// Contacts as they are logged live. Imports are not among them; `store.changes` has all.
    let logged = Broadcaster<Qso>()
    var uploads: (any UploadOnLog)?
    var now: @Sendable () -> Date = { Date() }

    /// How far back the same call, band and mode counts as a probable duplicate: long enough for
    /// "did I log him already?", short enough not to flag a later contact.
    static let dupeWindow: TimeInterval = 30 * 60

    init(store: QsoStore, uploads: (any UploadOnLog)? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.uploads = uploads
        self.now = now
    }

    @discardableResult func log(_ draft: QsoDraft) async throws -> Qso { try await log(draft.qso()) }

    @discardableResult func log(_ qso: Qso) async throws -> Qso { try await add(qso) { try await store.create($0) }! }

    /// Logs a contact another program reports, unless the log already holds it (`QsoIdentity`). Nil
    /// when it does: the same contact can arrive twice, or by two routes.
    @discardableResult func logIfNew(_ qso: Qso) async throws -> Qso? { try await add(qso) { try await store.createIfNew($0) } }

    private func add(_ qso: Qso, _ create: (Qso) async throws -> Qso?) async throws -> Qso? {
        var q = qso
        // A contact made under another call belongs to that call's accounts, not the operator's.
        let services = q.contest?.stationCallsign?.nonBlank == nil ? await uploads?.services(for: q) ?? [] : []
        if !services.isEmpty {
            // Written with the contact, so quitting before the answer leaves a mark to retry from.
            var ledger = q.qslSync ?? QslSyncLedger()
            for s in services { ledger[s] = QslServiceSync(lastAttemptAt: now(), failureKind: .pending) }
            q.qslSync = ledger
        }
        guard let stored = try await create(q) else { return nil }
        if !services.isEmpty { uploads?.start(stored, services: services) }
        logged.send(stored)
        return stored
    }

    /// Edits a contact; nil when it is no longer in the log.
    @discardableResult func edit(_ id: String, _ edit: QsoEdit) async throws -> Qso? {
        let stamp = now()
        return try await store.edit(id) { edit.apply(to: &$0, now: stamp) }
    }

    /// The same call, band and mode logged in the last half hour.
    func recentDuplicate(callsign: String, band: String, mode: String) async throws -> Qso? {
        guard callsign.nonBlank != nil, band.nonBlank != nil, mode.nonBlank != nil else { return nil }
        return try await store.recentDuplicate(callsign: callsign, band: band, mode: mode,
                                               createdSince: now().addingTimeInterval(-Self.dupeWindow))
    }

    /// "K1ABC already logged 12 min ago on 20m FT8"
    static func duplicateWarning(_ q: Qso, now: Date) -> String {
        let minutes = Int((now.timeIntervalSince(q.createdAt) / 60).rounded(.down))
        let age = minutes <= 0 ? "just now" : "\(minutes) min ago"
        return "\(q.callsign) already logged \(age) on \(q.band) \(q.mode)"
    }
}

extension QsoStore {
    /// Stores a contact unless the log already holds it. The check and the write are one step, so
    /// two copies arriving together cannot both get in.
    func createIfNew(_ qso: Qso) throws -> Qso? {
        guard try find(callsign: qso.callsign, at: qso.qsoDate, band: qso.band) == nil else { return nil }
        return try create(qso)
    }

    /// Changes one contact as an operator's edit. `change` returns whether the contact must be
    /// uploaded again.
    func edit(_ id: String, _ change: (inout Qso) -> Bool) throws -> Qso? {
        guard var q = try get(id) else { return nil }
        let bump = change(&q)
        return try mutate(id, bumpSyncState: bump) { stored in
            stored = q
            return true
        }
    }
}
