import Foundation

/// Where a QSO stands with a service that holds a copy of it.
enum SyncStatus: String, Codable, Sendable {
    case notSynced = "NotSynced"
    case synced = "Synced"
    /// Was synced, then edited: it needs sending again.
    case modified = "Modified"
}

/// The services whose per-QSO upload outcome is kept in the ledger.
enum QslService: String, Codable, Sendable, CaseIterable {
    case clubLog = "clublog", hrdLog = "hrdlog", eqsl, qrz
    /// Signed and sent by the operator's TQSL, many contacts at a time.
    case lotw
}

/// Why an upload did not succeed. Decided where the HTTP status is known, because the difference
/// decides whether the QSO may ever be retried.
enum QslFailureKind: String, Codable, Sendable {
    case none = "None"
    /// The service is off or lacks credentials: nothing was sent. Never recorded on a QSO.
    case notConfigured = "NotConfigured"
    /// Credentials rejected. Never retried: Club Log bans addresses that repeat refused requests.
    case auth = "Auth"
    /// The service refused this QSO; sending the same thing again cannot help.
    case rejected = "Rejected"
    /// Server error, timeout or network failure. The only kind retried.
    case temporary = "Temporary"
    /// An upload started and no outcome is recorded yet; written before the request goes out, so
    /// a crash mid-upload leaves a mark the retry service finds.
    case pending = "Pending"
    /// Kept failing until the retry budget ran out. Only "retry now" sends it again.
    case exhausted = "Exhausted"
}

/// The outcome of one upload attempt.
struct QslUploadResult: Equatable, Sendable {
    var ok: Bool
    var error: String?
    var kind: QslFailureKind

    static let success = QslUploadResult(ok: true, error: nil, kind: .none)
    static func fail(_ kind: QslFailureKind, _ error: String) -> QslUploadResult { .init(ok: false, error: error, kind: kind) }
    static func notConfigured(_ reason: String) -> QslUploadResult { .init(ok: false, error: reason, kind: .notConfigured) }

    /// Whether this attempt belongs in the QSO's ledger.
    var isRecordable: Bool { kind != .notConfigured }
}

/// One service's upload state for one QSO.
struct QslServiceSync: Codable, Equatable, Sendable {
    var status: SyncStatus = .notSynced
    /// Set on success only, and kept through later failures: it did arrive on this date.
    var syncedAt: Date?
    var lastAttemptAt: Date?
    var lastError: String?
    var failureKind: QslFailureKind = .none
    /// Failed attempts in a row; zero again on success.
    var attempts = 0

    var isRetryable: Bool { status == .notSynced && failureKind == .temporary }
    var isPending: Bool { status == .notSynced && failureKind == .pending }
}

/// The upload ledger of one QSO. No ledger, or no entry in it, means "logged before tracking
/// existed" (or imported): the true state is unknown, which is not "not sent", and such a QSO is
/// never swept up in a bulk upload.
struct QslSyncLedger: Codable, Equatable, Sendable {
    var clubLog: QslServiceSync?
    var hrdLog: QslServiceSync?
    var eqsl: QslServiceSync?
    /// The QRZ upload-on-log attempt only. QRZ's real state is `Qso.qrzSyncStatus`.
    var qrz: QslServiceSync?
    /// The last TQSL upload of this contact. LoTW's own state is `Qso.qsl.lotw` and `lotwSyncStatus`.
    var lotw: QslServiceSync?

    subscript(service: QslService) -> QslServiceSync? {
        get {
            switch service {
            case .clubLog: clubLog
            case .hrdLog: hrdLog
            case .eqsl: eqsl
            case .qrz: qrz
            case .lotw: lotw
            }
        }
        set {
            switch service {
            case .clubLog: clubLog = newValue
            case .hrdLog: hrdLog = newValue
            case .eqsl: eqsl = newValue
            case .qrz: qrz = newValue
            case .lotw: lotw = newValue
            }
        }
    }
}
