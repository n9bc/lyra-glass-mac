import Foundation

/// A confirmation received, as a one-letter badge.
struct ConfirmationBadge: Equatable, Sendable, Identifiable {
    var source: ConfirmationSource
    var letter: String
    var title: String
    var id: String { letter }

    /// One badge for each channel that has confirmed the contact, strongest first.
    static func badges(_ q: Qso) -> [ConfirmationBadge] {
        var found: [ConfirmationBadge] = []
        if ConfirmationPolicy.lotw(q) { found.append(.init(source: .lotw, letter: "L", title: "LoTW confirmed")) }
        if ConfirmationPolicy.received(q.qsl?.eqsl?.rcvd) { found.append(.init(source: .eqsl, letter: "E", title: "eQSL confirmed")) }
        if ConfirmationPolicy.received(q.qsl?.qrz?.rcvd) { found.append(.init(source: .qrz, letter: "Q", title: "QRZ Logbook confirmed")) }
        if ConfirmationPolicy.card(q) { found.append(.init(source: .card, letter: "C", title: "Paper card received")) }
        return found
    }

    /// Orders contacts by how strongly they are confirmed.
    static func sortKey(_ q: Qso) -> Int {
        badges(q).reduce(0) { sum, badge in
            switch badge.source {
            case .lotw: sum + 8
            case .eqsl: sum + 4
            case .qrz: sum + 2
            case .card: sum + 1
            }
        }
    }
}

/// How one service's upload of a contact stands, as a one-letter badge.
struct UploadBadge: Equatable, Sendable, Identifiable {
    enum State: String, CaseIterable, Sendable {
        case synced, pending, retryable, blocked
        /// Worse states weigh more, so problems sort to the top.
        var weight: Int {
            switch self {
            case .blocked: 3
            case .retryable: 2
            case .pending, .synced: 1
            }
        }
    }

    var service: QslService
    var letter: String
    var state: State
    var title: String
    var id: QslService { service }
    /// Whether "retry now" makes sense.
    var canRetry: Bool { state != .synced }

    /// No badge for a service that never reported. Contacts logged before uploads were tracked
    /// have an unknown state: calling them "not sent" would invite a bulk re-send, which gets an
    /// address banned by Club Log.
    /// `nextAttempt` says when the background retry will try an entry again, if it will.
    static func badges(_ ledger: QslSyncLedger?, nextAttempt: (QslServiceSync) -> Date? = { _ in nil }) -> [UploadBadge] {
        guard let ledger else { return [] }
        return QslService.allCases.compactMap { service in
            guard let entry = ledger[service] else { return nil }
            let (state, text) = describe(entry, next: nextAttempt(entry))
            return UploadBadge(service: service, letter: service.letter, state: state, title: "\(service.title): \(text)")
        }
    }

    /// Zero for a contact no service has reported on.
    static func sortKey(_ ledger: QslSyncLedger?) -> Int { badges(ledger).map(\.state.weight).max() ?? 0 }

    private static func describe(_ e: QslServiceSync, next: Date?) -> (State, String) {
        if e.status == .synced { return (.synced, "uploaded" + (e.syncedAt.map { " " + when($0) } ?? "")) }
        let attempts = e.attempts > 1 ? " after \(e.attempts) attempts" : ""
        let reason = e.lastError?.nonBlank.map { ": " + $0 } ?? ""
        if e.isPending {
            // In flight, or Lyra quit part way. Not a failure.
            return (.pending, "upload started, no result yet" + (next.map { ", will retry \(when($0)) if still unresolved" } ?? "") + reason)
        }
        if e.isRetryable {
            return (.retryable, "upload failed\(attempts), will retry" + (next.map { ", next retry \(when($0))" } ?? "") + reason)
        }
        if e.failureKind == .exhausted { return (.blocked, "gave up after \(e.attempts) attempts, needs attention\(reason)") }
        // These do not resolve themselves, so the text must not promise a retry.
        return (.blocked, "upload failed\(attempts), \(e.failureKind == .auth ? "check credentials" : "needs attention")\(reason)")
    }

    private static func when(_ d: Date) -> String { UtcTime.isoMinute(d) + " UTC" }
}

extension QslService {
    var letter: String {
        switch self {
        case .clubLog: "C"
        case .hrdLog: "H"
        case .eqsl: "E"
        case .qrz: "Q"
        case .lotw: "L"
        }
    }
}

extension UtcTime {
    /// "2026-11-21 23:30"
    static func isoMinute(_ d: Date) -> String {
        let t = hhmm(d)
        return "\(isoDay(d)) \(t.prefix(2)):\(t.suffix(2))"
    }
}
