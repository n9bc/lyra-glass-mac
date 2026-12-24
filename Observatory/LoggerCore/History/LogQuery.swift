import Foundation

/// The columns of Log History.
enum LogColumn: String, CaseIterable, Sendable {
    case date, call, op, band, frequency, mode, sent, received, qsl, uploads, grid, name, country, contest, remarks

    /// What the column shows. The badge columns are words here, so text can find them.
    func text(_ q: Qso, myCall: String?) -> String {
        switch self {
        case .date: UtcTime.isoMinute(q.qsoDate)
        case .call: q.callsign
        // Only a call that is not the operator's own: those contacts stay out of their uploads and awards.
        case .op: QsoOwnership.isPersonal(q, myCall: myCall) ? "" : q.contest?.stationCallsign?.trimmed.uppercased() ?? ""
        case .band: q.band
        case .frequency: LogFrequency.text(khz: q.frequency)
        case .mode: q.mode
        case .sent: q.rstSent ?? ""
        case .received: q.rstRcvd ?? ""
        case .qsl: ConfirmationBadge.badges(q).map(\.title).joined(separator: ", ")
        case .uploads: UploadBadge.badges(q.qslSync).map(\.title).joined(separator: ", ")
        case .grid: q.displayGrid ?? ""
        case .name: q.displayName ?? ""
        case .country: q.displayCountry ?? ""
        case .contest: q.contest?.contestId ?? ""
        case .remarks: q.comment ?? ""
        }
    }
}

/// Which contacts Log History shows. Every part that is set must match.
struct LogFilter: Equatable, Sendable {
    enum Confirmation: Hashable, Sendable {
        case confirmed, unconfirmed
        case by(ConfirmationSource)
    }
    enum Upload: Hashable, Sendable {
        /// No service has reported: logged before uploads were tracked, or none is on.
        case untracked
        case state(UploadBadge.State)
    }

    var callsign = ""
    var name = ""
    var band = ""
    var mode = ""
    /// Whole UTC days, both included.
    var fromDate: Date?
    var toDate: Date?
    var confirmation: Confirmation?
    var upload: Upload?
    /// Limits `upload` to one service, or alone finds the contacts it has reported on.
    var uploadService: QslService?
    /// Text to find anywhere in a column.
    var columns: [LogColumn: String] = [:]

    var isEmpty: Bool {
        callsign.isBlank && name.isBlank && band.isBlank && mode.isBlank && fromDate == nil && toDate == nil
            && confirmation == nil && upload == nil && uploadService == nil && columns.values.allSatisfy(\.isBlank)
    }

    func matches(_ q: Qso, myCall: String? = nil) -> Bool { test(myCall: myCall)(q) }

    /// The filter made ready for a whole log. Band and mode match in any case, because real logs
    /// hold both "40m" and "40M".
    func test(myCall: String?) -> (Qso) -> Bool {
        let call = callsign.nonBlank?.uppercased(), name = name.nonBlank?.uppercased()
        let band = band.nonBlank?.uppercased(), mode = mode.nonBlank?.uppercased()
        let from = fromDate.map(UtcTime.startOfDay), to = toDate.map { UtcTime.startOfDay($0) + 86_400 }
        let columns = columns.compactMap { column, text in text.nonBlank.map { (column, $0.uppercased()) } }
        return { [confirmation, upload, uploadService] q in
            if let from, q.qsoDate < from { return false }
            if let to, q.qsoDate >= to { return false }
            if let band, q.band.trimmed.uppercased() != band { return false }
            if let mode, q.mode.trimmed.uppercased() != mode { return false }
            if let call, !q.callsign.uppercased().contains(call) { return false }
            if let name, q.displayName?.uppercased().contains(name) != true { return false }
            if let confirmation, !Self.has(confirmation, q) { return false }
            if upload != nil || uploadService != nil, !Self.has(upload, uploadService, q) { return false }
            return columns.allSatisfy { $0.text(q, myCall: myCall).uppercased().contains($1) }
        }
    }

    private static func has(_ c: Confirmation, _ q: Qso) -> Bool {
        switch c {
        case .confirmed: ConfirmationPolicy.any(q)
        case .unconfirmed: !ConfirmationPolicy.any(q)
        case .by(let source): ConfirmationBadge.badges(q).contains { $0.source == source }
        }
    }

    private static func has(_ upload: Upload?, _ service: QslService?, _ q: Qso) -> Bool {
        let badges = UploadBadge.badges(q.qslSync).filter { service == nil || $0.service == service }
        switch upload {
        case nil: return !badges.isEmpty
        case .untracked: return badges.isEmpty
        case .state(let state): return badges.contains { $0.state == state }
        }
    }
}

/// One column to sort by.
struct LogSort: SortComparator, Sendable {
    typealias Compared = Qso
    var column: LogColumn
    var order: SortOrder = .forward

    static let newestFirst = LogSort(column: .date, order: .reverse)

    func compare(_ a: Qso, _ b: Qso) -> ComparisonResult { compare(key(a, myCall: nil), key(b, myCall: nil)) }

    struct Key: Sendable {
        var number = 0.0
        var text = ""
    }

    func key(_ q: Qso, myCall: String?) -> Key {
        switch column {
        case .date: Key(number: q.qsoDate.timeIntervalSince1970)
        case .band: Key(number: Double(LogFieldOptions.bandRank(q.band)), text: q.band.uppercased())
        case .frequency: Key(number: q.frequency ?? 0)
        case .qsl: Key(number: Double(ConfirmationBadge.sortKey(q)))
        case .uploads: Key(number: Double(UploadBadge.sortKey(q.qslSync)))
        default: Key(text: column.text(q, myCall: myCall).uppercased())
        }
    }

    func compare(_ a: Key, _ b: Key) -> ComparisonResult {
        let up: ComparisonResult = order == .forward ? .orderedAscending : .orderedDescending
        let down: ComparisonResult = order == .forward ? .orderedDescending : .orderedAscending
        if a.number != b.number { return a.number < b.number ? up : down }
        if a.text != b.text { return a.text < b.text ? up : down }
        return .orderedSame
    }
}

/// A filter and an order over the whole log.
struct LogQuery: Equatable, Sendable {
    var filter = LogFilter()
    var sort: [LogSort] = [.newestFirst]
    var myCall: String?

    /// Every match, however many. `log` is newest first, and ties keep that order.
    func run(_ log: [Qso]) -> [Qso] {
        let found = filter.isEmpty ? log : log.filter(filter.test(myCall: myCall))
        guard !sort.isEmpty, sort != [.newestFirst] else { return found }
        // Each key is made once; making them inside the comparison costs far more.
        let keys = found.map { q in sort.map { $0.key(q, myCall: myCall) } }
        return found.indices.sorted { a, b in
            for (i, s) in sort.enumerated() {
                let order = s.compare(keys[a][i], keys[b][i])
                if order != .orderedSame { return order == .orderedAscending }
            }
            return a < b
        }.map { found[$0] }
    }
}

private extension String {
    var isBlank: Bool { nonBlank == nil }
}
