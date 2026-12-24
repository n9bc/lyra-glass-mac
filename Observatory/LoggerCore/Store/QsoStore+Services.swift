import Foundation

/// The field-level writes the services make. None but the QRZ stamp moves `updatedAt`, and none
/// touches a flag that is not its own.
extension QsoStore {
    // MARK: QRZ Logbook state

    func unsyncedToQrz() throws -> [Qso] { try all().filter { $0.qrzSyncStatus != .synced } }

    func pendingQrzCount() throws -> Int { try unsyncedToQrz().count }

    @discardableResult func markQrzSynced(_ id: String, logId: String?) throws -> Bool {
        try markQrzSynced([(id, logId)]) == 1
    }

    @discardableResult func markQrzSynced(_ results: [(id: String, logId: String?)]) throws -> Int {
        let logIds = Dictionary(results.map { ($0.id, $0.logId) }, uniquingKeysWith: { $1 })
        let stamp = Date()
        return try mutate(ids: results.map(\.id)) { q in
            if let logId = logIds[q.id] ?? nil { q.qrzLogId = logId }
            q.qrzSyncStatus = .synced
            q.qrzSyncedAt = stamp
            q.updatedAt = stamp
            return true
        }.count
    }

    /// For a log that was exported from QRZ: everything here is already there.
    @discardableResult func markAllQrzSynced() throws -> Int {
        try markQrzSynced(unsyncedToQrz().map { ($0.id, nil) })
    }

    // MARK: Upload ledger

    @discardableResult func setQslSync(_ id: String, _ service: QslService, _ sync: QslServiceSync?) throws -> Bool {
        try mutate(id) { q in
            var ledger = q.qslSync ?? QslSyncLedger()
            ledger[service] = sync
            q.qslSync = ledger
            return true
        } != nil
    }

    /// Marks every included contact the service does not have as already there. `syncedAt` stays
    /// empty: the log does not know when the operator's own upload happened.
    @discardableResult func markAllQslSynced(_ service: QslService, including include: (Qso) -> Bool) throws -> Int {
        let ids = try all().filter { $0.qslSync?[service]?.status != .synced && include($0) }.map(\.id)
        return try mutate(ids: ids) { q in
            guard q.qslSync?[service]?.status != .synced else { return false }
            var ledger = q.qslSync ?? QslSyncLedger()
            var entry = ledger[service] ?? QslServiceSync()
            entry.status = .synced
            entry.lastError = nil
            entry.failureKind = .none
            entry.attempts = 0
            ledger[service] = entry
            q.qslSync = ledger
            return true
        }.count
    }

    /// Contacts whose last upload failed in a way that is worth retrying, newest first.
    func qslFailures(_ service: QslService) throws -> [Qso] {
        try all().filter { $0.qslSync?[service]?.isRetryable == true }
    }

    // MARK: Confirmations

    @discardableResult func applyConfirmations(_ source: ConfirmationSource, _ confirmations: [QsoConfirmation]) throws -> Int {
        let dates = Dictionary(confirmations.map { ($0.id, $0.rcvdDate) }, uniquingKeysWith: { a, _ in a })
        return try mutate(ids: confirmations.map(\.id)) { q in
            ConfirmationPolicy.record(&q, source: source, rcvdDate: dates[q.id] ?? nil)
        }.count
    }

    @discardableResult func markLotwSent(_ ids: [String], at sentAt: Date) throws -> Int {
        try mutate(ids: ids) { q in
            var qsl = q.qsl ?? QslStatus()
            var lotw = qsl.lotw ?? .init()
            (lotw.sent, lotw.sentDate) = ("Y", sentAt)
            qsl.lotw = lotw
            q.qsl = qsl
            q.lotwSyncedAt = sentAt
            q.lotwSyncStatus = .synced
            return true
        }.count
    }

    // MARK: Contests

    @discardableResult func updateContestScores(_ scores: [ContestScore]) throws -> Int {
        let byId = Dictionary(scores.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return try mutate(ids: scores.map(\.id)) { q in
            guard q.contest != nil, let s = byId[q.id] else { return false }
            q.contest!.qsoPoints = s.qsoPoints
            q.contest!.isDupe = s.isDupe
            q.contest!.mults = s.mults
            return true
        }.count
    }

    // MARK: Repairs

    // A repair corrects how a contact was stored, not what happened, so it never sends anything
    // for upload again.

    @discardableResult func repairDates(_ repairs: [(id: String, date: Date)]) throws -> Int {
        let byId = Dictionary(repairs.map { ($0.id, $0.date) }, uniquingKeysWith: { $1 })
        return try mutate(ids: repairs.map(\.id)) { q in
            guard let d = byId[q.id] else { return false }
            q.qsoDate = d
            return true
        }.count
    }

    @discardableResult func repairCountries(_ repairs: [(id: String, country: String)]) throws -> Int {
        let byId = Dictionary(repairs.map { ($0.id, $0.country) }, uniquingKeysWith: { $1 })
        return try mutate(ids: repairs.map(\.id)) { q in
            guard let c = byId[q.id] else { return false }
            q.country = c
            if q.station != nil { q.station!.country = c }
            return true
        }.count
    }

    /// Scales every frequency that was stored in MHz.
    @discardableResult func repairFrequencies() throws -> FrequencyRepair.Report {
        let log = try all()
        let broken = log.filter { FrequencyRepair.needsRepair(band: $0.band, frequencyKhz: $0.frequency) }
        var report = FrequencyRepair.Report(examined: log.count)
        try mutate(ids: broken.map(\.id)) { q in
            guard let before = q.frequency, FrequencyRepair.needsRepair(band: q.band, frequencyKhz: before) else { return false }
            let after = FrequencyRepair.repaired(before)
            q.frequency = after
            report.details.append("\(q.id)  \(q.callsign) \(q.band) \(UtcTime.isoDay(q.qsoDate)) \(before) -> \(after) kHz")
            return true
        }
        return report
    }
}
