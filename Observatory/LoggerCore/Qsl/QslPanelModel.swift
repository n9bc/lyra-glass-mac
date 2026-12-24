import Foundation
import Observation

/// The QSL window: where each service stands, what failed and why, and the buttons to send now
/// and fetch confirmations. Also what the Log History panel asks for one contact.
@Observable @MainActor
final class QslPanelModel {
    struct Row: Identifiable, Equatable {
        var service: QslService
        var id: QslService { service }
        /// Nil when the service is on and set up; else what is missing.
        var notReady: String?
        /// Started and not answered, or failed in a way the retry pass will try again.
        var waiting = 0
        var failed: [Failure] = []
        /// The soonest the retry pass tries one of them.
        var nextAttempt: Date?
        var lastResult: String?
    }

    struct Failure: Identifiable, Equatable {
        var id: String
        var callsign: String
        var band: String
        var mode: String
        var date: Date
        var kind: QslFailureKind
        var reason: String
    }

    struct Download: Identifiable, Equatable {
        var source: ConfirmationSource
        var id: ConfirmationSource { source }
        var ready: Bool
        var lastResult: String?
    }

    private(set) var rows: [Row] = []
    private(set) var downloads: [Download] = []
    private(set) var clubLogStopped: String?
    /// What is running now: a service's "send now" or a source's download.
    private(set) var busy: Set<String> = []
    private(set) var message: (text: String, good: Bool)?

    @ObservationIgnored let center: QslCenter
    @ObservationIgnored private var follow: [Task<Void, Never>] = []
    @ObservationIgnored private var clubLogCall: String
    /// How many failures each service lists.
    static let failuresShown = 20

    init(center: QslCenter) {
        self.center = center
        clubLogCall = center.account.settings().clubLog.callsign
        let logChanges = center.store.changes.stream(), updates = center.updated.stream()
        let settings = center.account.settingsStore.changes.stream()
        follow.append(Task { [weak self] in for await _ in logChanges { await self?.refresh() } })
        follow.append(Task { [weak self] in for await _ in updates { await self?.refresh() } })
        follow.append(Task { [weak self] in for await s in settings { await self?.settingsChanged(s) } })
    }

    deinit { follow.forEach { $0.cancel() } }

    // MARK: For the Log History panel

    /// When the retry pass next tries this contact on this service; nil when it will not.
    func nextAttempt(for q: Qso, _ service: QslService) -> Date? { center.nextAttempt(for: q, service) }

    /// Sends chosen contacts to one service now.
    @discardableResult func retryUpload(_ ids: [String], _ service: QslService) async -> [QslCenter.Attempt] {
        let r = await center.retryUpload(ids, service)
        let sent = r.filter(\.attempted).count
        message = (sent == 0 ? (r.first?.message ?? "Nothing was sent.") : "Sent \(sent) of \(ids.count) to \(service.title).", sent > 0)
        await refresh()
        return r
    }

    // MARK: Buttons

    func sendNow(_ service: QslService) async {
        let key = "send.\(service.rawValue)"
        guard busy.insert(key).inserted else { return }
        defer { busy.remove(key) }
        let r = await center.sendNow(service)
        let sent = r.filter(\.attempted).count
        message = r.isEmpty ? ("Nothing is waiting for \(service.title).", true)
            : (service == .lotw ? (r[0].message, r[0].attempted) : ("\(service.title): \(sent) of \(r.count) sent.", sent > 0))
        await refresh()
    }

    func fetch(_ source: ConfirmationSource) async {
        let key = "fetch.\(source.rawValue)"
        guard busy.insert(key).inserted else { return }
        defer { busy.remove(key) }
        switch await center.syncConfirmations(source) {
        case .success(let r): message = ("\(source.title): \(r.updated) newly confirmed, \(r.unmatched) not in the log.", true)
        case .failure(let e): message = (e.message, false)
        }
        await refresh()
    }

    func isBusy(sending s: QslService) -> Bool { busy.contains("send.\(s.rawValue)") }
    func isBusy(fetching s: ConfirmationSource) -> Bool { busy.contains("fetch.\(s.rawValue)") }

    /// Tries a stored login. Nil when it works.
    func testLogin(_ secret: LoggerSecret) async -> String? {
        switch secret {
        case .clubLogToken:
            let r = await center.clubLog.test()
            await refresh()
            return r.ok ? nil : r.message
        case .eqslPassword:
            let r = await center.eqsl.test()
            return r.ok ? nil : r.message
        case .qrzApiKey: return await center.qrz.testKey()
        case .lotwPassword: return await center.lotw.testLogin()
        default: return "This login has no test"
        }
    }

    /// TQSL's version, or why it cannot run.
    func testTqsl() async -> (ok: Bool, text: String) {
        if let problem = center.lotw.tqslProblem() { return (false, problem) }
        return await center.lotw.tqsl.version(tqsl: URL(filePath: center.account.settings().lotw.tqslPath.trimmed))
    }

    /// A new token clears Club Log's stop, as a new call does: the refused login is gone.
    func secretChanged(_ secret: LoggerSecret) {
        guard secret == .clubLogToken else { return }
        Task { await center.clubLog.resetBlock(); await refresh() }
    }

    private func settingsChanged(_ s: LoggerSettings) async {
        if s.clubLog.callsign != clubLogCall {
            clubLogCall = s.clubLog.callsign
            await center.clubLog.resetBlock()
        }
        await refresh()
    }

    // MARK: State

    func refresh() async {
        let log = (try? await center.store.all()) ?? []
        let account = center.account
        let now = account.now()
        var rows: [Row] = []
        for s in QslService.allCases {
            var row = Row(service: s)
            if let u = center.uploader(s) { row.notReady = await u.notConfiguredReason() } else { row.notReady = center.lotw.notConfiguredReason() }
            for q in log where account.isPersonal(q) {
                guard let e = q.qslSync?[s], e.status == .notSynced else { continue }
                if e.isPending || e.isRetryable {
                    row.waiting += 1
                    if let next = QslRetryPolicy.nextAttempt(e) { row.nextAttempt = min(row.nextAttempt ?? next, next) }
                } else if [.auth, .rejected, .exhausted].contains(e.failureKind), row.failed.count < Self.failuresShown {
                    row.failed.append(Failure(id: q.id, callsign: q.callsign, band: q.band, mode: q.mode, date: q.qsoDate,
                                              kind: e.failureKind, reason: e.lastError ?? e.failureKind.rawValue))
                }
            }
            if s == .lotw, row.notReady == nil {
                row.waiting = log.filter { account.isPersonal($0) && LotwService.isEligible($0) }.count
            }
            row.lastResult = await center.lastResult[s]
            if row.nextAttempt.map({ $0 < now }) == true { row.nextAttempt = now }
            rows.append(row)
        }
        self.rows = rows
        let last = await center.lastConfirmation
        downloads = [ConfirmationSource.lotw, .eqsl, .qrz].map { Download(source: $0, ready: center.canDownload($0), lastResult: last[$0]) }
        clubLogStopped = await center.clubLog.block?.reason
    }
}

extension QslService {
    var title: String {
        switch self {
        case .clubLog: "Club Log"
        case .hrdLog: "HRDLog"
        case .eqsl: "eQSL"
        case .qrz: "QRZ Logbook"
        case .lotw: "LoTW"
        }
    }
}

extension ConfirmationSource {
    var title: String {
        switch self {
        case .lotw: "LoTW"
        case .eqsl: "eQSL"
        case .qrz: "QRZ"
        case .card: "Card"
        }
    }
}
