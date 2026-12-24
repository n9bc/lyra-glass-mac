import Foundation

/// Brings an ADIF file into the log. Every record in the file is accounted for: added, already
/// there, unusable, or not reached when the import was stopped.
struct AdifImporter: Sendable {
    struct Options: Equatable, Sendable {
        var skipDuplicates = true
        /// Every contact in the file is in the QRZ logbook already, whatever the file says.
        var alreadyOnQrz = false
        /// Replace the whole log with the file.
        var replaceLog = false
        /// Contacts another program just made: whatever the record says about QSL cards, LoTW, eQSL or
        /// QRZ is dropped, so a forged or stale record cannot mark a contact confirmed or uploaded.
        var justMade = false
    }

    struct Progress: Equatable, Sendable {
        var total = 0, imported = 0, duplicates = 0, failed = 0
        var done: Int { imported + duplicates + failed }
    }

    /// One distinct problem with the values in the file, and how many records had it.
    struct Issue: Equatable, Sendable, Identifiable {
        var issue: AdifFieldIssue
        var count: Int
        var id: String { "\(issue.field)|\(issue.original)|\(issue.result)|\(issue.note)" }
    }

    struct Report: Equatable, Sendable {
        var total = 0
        var imported = 0
        var duplicates = 0
        /// Includes `unusable`.
        var failed = 0
        /// Records without a call or a date.
        var unusable = 0
        var notReached = 0
        /// The first failures; `failed` has the whole count.
        var errors: [String] = []
        var issues: [Issue] = []
        var stopped = false
        /// The copy made before the log was replaced.
        var backup: URL?

        mutating func fail(_ message: String) {
            failed += 1
            if errors.count < AdifImporter.maxErrors { errors.append(message) }
        }
    }

    static let maxErrors = 100
    private static let batch = 1000

    let store: QsoStore
    var entity: AdifEntityLookup = { _ in nil }
    /// Where the log is copied before it is replaced. Without one the log is never replaced.
    var backupFolder: URL?
    var now: @Sendable () -> Date = { Date() }

    init(store: QsoStore, entity: @escaping AdifEntityLookup = { _ in nil }, backupFolder: URL? = nil,
         now: @escaping @Sendable () -> Date = { Date() }) {
        (self.store, self.entity, self.backupFolder, self.now) = (store, entity, backupFolder, now)
    }

    /// Cancelling the task stops between batches; what is already added stays. Throws only when
    /// cancelled before anything was done.
    func run(_ data: Data, options: Options = .init(), progress: @Sendable (Progress) -> Void = { _ in }) async throws -> Report {
        // Compacting or restoring the log waits until the import is done.
        let job = try store.jobs.begin("an import")
        defer { store.jobs.end(job) }
        var report = Report(), issues: [AdifFieldIssue] = [], qsos: [Qso] = []
        var parser = AdifParser(data)
        while let record = parser.next() {
            try Task.checkCancellation()
            report.total += 1
            do {
                qsos.append(try AdifMapper.qso(from: record, entity: entity, issues: &issues))
            } catch let e as AdifMapper.Unusable {
                report.unusable += 1
                report.fail("Record \(report.total): skipped, \(e.reason)" + (e.call.map { " (call \($0))" } ?? ""))
            }
        }
        report.issues = Self.grouped(issues)
        func tell() {
            progress(Progress(total: report.total, imported: report.imported, duplicates: report.duplicates, failed: report.failed))
        }

        if options.replaceLog, qsos.isEmpty {
            // A header alone, an ADX file or a renamed text file would otherwise empty the log.
            var refusal = Report()
            refusal.fail("Refused to replace the log: no usable contact was found in the file, so the log would have been "
                         + "left empty. Nothing was deleted. The file must be ADI text with CALL and QSO_DATE in each record; "
                         + "ADX (XML) is not supported." + (report.errors.first.map { " First problem: \($0)" } ?? ""))
            return refusal
        }
        if options.skipDuplicates {
            let groups = AdifDuplicates.groups(qsos)
            report.duplicates += qsos.count - groups.count
            qsos = groups.map { $0.count == 1 ? $0[0] : AdifDuplicates.merged($0) }
        }
        if options.justMade {
            for i in qsos.indices { Self.forgetQsl(&qsos[i]) }
        }
        if options.alreadyOnQrz {
            for i in qsos.indices {
                qsos[i].qrzSyncStatus = .synced
                qsos[i].qrzSyncedAt = qsos[i].qrzSyncedAt ?? now()
                qsos[i].qrzLogId = qsos[i].qrzLogId ?? AdifMapper.unknownQrzLogId
            }
        }
        tell()
        try Task.checkCancellation()

        if options.replaceLog {
            do {
                report.backup = try await backUp()
                try await store.replaceAll(with: qsos)
            } catch {
                var refusal = Report()
                refusal.backup = report.backup
                refusal.fail("The log was not replaced: \(error.localizedDescription). Nothing was deleted.")
                return refusal
            }
            report.imported = qsos.count
            tell()
            return report
        }

        for start in stride(from: 0, to: qsos.count, by: Self.batch) {
            if Task.isCancelled {
                report.stopped = true
                break
            }
            let rows = Array(qsos[start..<min(start + Self.batch, qsos.count)])
            do {
                try await add(rows, options, &report)
            } catch {
                // One bad row must not take its neighbours with it.
                for q in rows {
                    do { try await add([q], options, &report) } catch {
                        report.fail("\(q.callsign) \(UtcTime.isoDay(q.qsoDate)) \(UtcTime.hhmm(q.qsoDate)): \(error.localizedDescription)")
                    }
                }
            }
            tell()
        }
        report.notReached = report.total - report.imported - report.duplicates - report.failed
        return report
    }

    /// Drops every claim a record makes about QSL cards and uploads. For contacts that come from
    /// a source that could be forged, such as a UDP datagram.
    static func forgetQsl(_ q: inout Qso) {
        q.qsl = nil
        (q.qrzSyncStatus, q.qrzLogId, q.qrzSyncedAt) = (.notSynced, nil, nil)
        (q.lotwSyncStatus, q.lotwSyncedAt) = (.notSynced, nil)
        q.qslSync = nil
        // The same claims in fields Lyra does not read itself would still go out in an export.
        for f in q.adifExtra where isQslField(f.name.uppercased()) { q.adifExtra[f.name] = nil }
    }

    private static func isQslField(_ name: String) -> Bool {
        name.hasPrefix("QSL") || name.hasPrefix("DCL_") || name.hasPrefix("APP_QRZLOG_") || name == "APP_LYRA_QRZ_QSL_SENT"
            || name == "EQSL_AG" || ["_QSL_RCVD", "_QSL_SENT", "_QSLRDATE", "_QSLSDATE", "_UPLOAD_STATUS", "_UPLOAD_DATE"].contains { name.hasSuffix($0) }
    }

    private func add(_ rows: [Qso], _ options: Options, _ report: inout Report) async throws {
        let added = try await options.skipDuplicates ? store.createNew(rows) : store.createBulk(rows)
        report.imported += added.count
        report.duplicates += rows.count - added.count
    }

    private func backUp() async throws -> URL {
        guard let backupFolder else { throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "there is no place to keep a copy of it"]) }
        let stamp = now(), name = "before-import-\(UtcTime.yyyyMMdd(stamp))-\(UtcTime.hhmmss(stamp))"
        var url = backupFolder.appending(path: "\(name).sqlite"), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = backupFolder.appending(path: "\(name)-\(n).sqlite")
            n += 1
        }
        try await store.copy(to: url)
        return url
    }

    private static func grouped(_ issues: [AdifFieldIssue]) -> [Issue] {
        var places: [String: Int] = [:], out: [Issue] = []
        for i in issues {
            let one = Issue(issue: i, count: 1)
            if let p = places[one.id] { out[p].count += 1 } else {
                places[one.id] = out.count
                out.append(one)
            }
        }
        return out.enumerated().sorted { ($1.element.count, $0.offset) < ($0.element.count, $1.offset) }.map(\.element)
    }
}

extension CtyDatabase {
    /// This file as the lookup an import fills blanks from.
    var adifEntity: AdifEntityLookup {
        { [self] call in lookup(call).map { AdifEntity(country: $0.name, dxcc: $0.dxcc, continent: $0.continent) } }
    }
}
