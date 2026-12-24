import Foundation

/// When an upload that did not finish is next worth trying. Pure functions of the ledger entry, so
/// the retry pass, the ledger writes and the panels cannot disagree.
///
/// Attempt 1 is the upload made when the contact was logged, so eight attempts are the original and
/// seven retries over about two days. After that the entry is exhausted and only "send again" tries.
enum QslRetryPolicy {
    static let maxAttempts = 8

    /// How long a pending mark is taken to mean "an upload is running". Well past any request's
    /// time limit, so an older mark was left by a quit or a crash.
    static let pendingGrace: TimeInterval = 10 * 60

    private static let schedule: [TimeInterval] = [5 * 60, 15 * 60, 3600, 4 * 3600, 12 * 3600]

    /// The wait after the Nth failed attempt, counting from 1.
    static func backoff(attempts: Int) -> TimeInterval {
        schedule[min(max(attempts - 1, 0), schedule.count - 1)]
    }

    /// The earliest the retry pass may try this entry; nil when it never will. An entry with no
    /// attempt time is due now.
    static func nextAttempt(_ entry: QslServiceSync?) -> Date? {
        guard let entry, entry.status == .notSynced else { return nil }
        let last = entry.lastAttemptAt ?? .distantPast
        if entry.isPending { return entry.lastAttemptAt == nil ? last : last + pendingGrace }
        guard entry.isRetryable, entry.attempts < maxAttempts else { return nil }
        return entry.lastAttemptAt == nil ? last : last + backoff(attempts: entry.attempts)
    }

    static func isDue(_ entry: QslServiceSync?, now: Date) -> Bool {
        nextAttempt(entry).map { $0 <= now } ?? false
    }
}

/// The ledger writes. Each is one `mutate`, so it reads the contact inside the write and changes
/// only the one service's entry: no `updatedAt` move, no QRZ re-queue, and two services reporting
/// at once cannot erase each other.
extension QsoStore {
    /// Records one attempt. False when nothing was written: a service that is off is not a failure,
    /// and a contact deleted meanwhile is gone.
    @discardableResult func recordUpload(_ id: String, _ service: QslService, _ result: QslUploadResult, at now: Date) throws -> Bool {
        guard result.isRecordable else { return false }
        return try mutate(id) { q in
            var ledger = q.qslSync ?? QslSyncLedger()
            var e = ledger[service] ?? QslServiceSync()
            e.lastAttemptAt = now
            if result.ok {
                (e.status, e.syncedAt, e.lastError, e.failureKind, e.attempts) = (.synced, now, nil, .none, 0)
            } else {
                // `syncedAt` stays: if it arrived last week, a failure today does not undo that.
                e.status = .notSynced
                e.lastError = result.error.map { String($0.prefix(300)) }
                e.failureKind = result.kind
                e.attempts += 1
                if result.kind == .temporary, e.attempts >= QslRetryPolicy.maxAttempts { e.failureKind = .exhausted }
            }
            ledger[service] = e
            q.qslSync = ledger
            return true
        } != nil
    }

    /// Marks uploads as started before any request goes out, so a quit mid-upload leaves a trace.
    /// Attempts and the last error are kept; an entry already synced is left alone.
    @discardableResult func markUploadPending(_ id: String, _ services: [QslService], at now: Date) throws -> Bool {
        guard !services.isEmpty else { return false }
        return try mutate(id) { q in
            var ledger = q.qslSync ?? QslSyncLedger()
            var changed = false
            for s in services {
                var e = ledger[s] ?? QslServiceSync()
                guard e.status != .synced else { continue }
                (e.status, e.failureKind, e.lastAttemptAt) = (.notSynced, .pending, now)
                ledger[s] = e
                changed = true
            }
            q.qslSync = ledger
            return changed
        } != nil
    }

    /// Withdraws a pending mark that turned out to be unneeded (the service was switched off before
    /// anything was sent). Only a mark with no history goes; one with a past failure stays for the
    /// retry pass.
    func clearUploadPending(_ id: String, _ service: QslService) throws {
        try mutate(id) { q in
            guard let e = q.qslSync?[service], e.isPending, e.attempts == 0, e.syncedAt == nil, e.lastError == nil else { return false }
            q.qslSync![service] = nil
            return true
        }
    }
}
