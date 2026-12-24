import Foundation

/// A file the log can be restored from.
struct RestorableBackup: Equatable, Sendable, Identifiable {
    enum Kind: String, Sendable {
        /// A scheduled or manual backup folder.
        case backup
        /// The copy taken before an import replaced the log.
        case beforeImport = "before-import"
        /// The copy taken before a restore, so a restore can itself be undone.
        case beforeRestore = "before-restore"
        /// The copy taken before a logbook health repair.
        case beforeRepair = "before-repair"
        /// The copy taken before the log was compacted.
        case beforeCompact = "before-compact"
    }

    var url: URL
    var kind: Kind
    var created: Date
    var contacts: Int?
    var size: Int
    /// Why it cannot be restored; nil when it can.
    var problem: String?
    /// A backup folder also holds the settings, which can be restored on their own choice.
    var hasSettings = false
    var id: String { url.path }
}

struct BackupStatus: Equatable, Sendable {
    var enabled: Bool
    var interval: String
    var retention: Int
    var destination: URL
    /// Every folder a backup is written to, the first one first.
    var destinations: [URL] = []
    var last: BackupState
    var nextDue: Date?
    /// The log and its write-ahead file on disk, in bytes.
    var logSize: Int64 = 0
}

struct CompactResult: Equatable, Sendable {
    var ok: Bool
    var message: String
    var sizeBefore: Int64 = 0
    var sizeAfter: Int64 = 0
    var safetyCopy: URL?
}

struct SettingsRestoreResult: Equatable, Sendable {
    var ok: Bool
    var message: String
    /// The settings that were in use, saved first.
    var safetyCopy: URL?
}

/// A backup's settings as read for the restore sheet, and what restoring them would change.
struct SettingsPreview: Equatable, Sendable {
    var log: URL
    /// The file as read; a restore goes ahead only while the file still holds exactly these.
    var bytes: Data
    var backup: LoggerSettings
    var changes: [String]
}

struct RestoreResult: Equatable, Sendable {
    var ok: Bool
    var message: String
    var safetyCopy: URL?
    var contactsBefore = 0
    var contactsAfter = 0
}

/// Scheduled and manual backups, the safety copies taken before anything that rewrites the log, and
/// restoring.
actor BackupService {
    /// Copies of each kind taken before a change that are kept.
    static let safetyRetention = 10

    /// Every backup that ran, as it finished.
    nonisolated let finished = Broadcaster<BackupRunResult>()

    private let store: QsoStore
    private let settings: LoggerSettingsStore
    private let paths: LoggerPaths
    private let stationCallsign: @Sendable () async -> String?
    private let now: @Sendable () -> Date
    private let state: BackupStateStore
    private var running: Task<BackupRunResult, Never>?

    init(store: QsoStore, settings: LoggerSettingsStore, paths: LoggerPaths,
         stationCallsign: @escaping @Sendable () async -> String? = { nil }, now: @escaping @Sendable () -> Date = { Date() }) {
        (self.store, self.settings, self.paths, self.stationCallsign, self.now) = (store, settings, paths, stationCallsign, now)
        state = BackupStateStore(url: paths.root.appending(path: "backup-state.json"))
    }

    /// The folder set in the settings, else Backups beside the log.
    var destination: URL {
        settings.current.backup.destination.nonBlank.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? paths.backups
    }

    /// The first folder, then each extra one, each once.
    var destinations: [URL] {
        var seen = Set<String>()
        let extras = settings.current.backup.extraDestinations.compactMap { $0.trimmed.nonBlank }
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
        return ([destination] + extras).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// A folder can be written to when it exists or its parent does. Only the last part is ever
    /// made, so a drive that is not connected does not turn into a folder on the startup disk.
    static func reachable(_ folder: URL) -> Bool {
        var isFolder: ObjCBool = false
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.path, isDirectory: &isFolder) { return isFolder.boolValue }
        return fm.fileExists(atPath: folder.deletingLastPathComponent().path, isDirectory: &isFolder) && isFolder.boolValue
    }

    func status() -> BackupStatus {
        let b = settings.current.backup, last = state.load()
        return BackupStatus(enabled: b.enabled, interval: b.interval, retention: b.retention, destination: destination,
                            destinations: destinations, last: last,
                            nextDue: BackupSchedule.nextDue(b.interval, lastRun: last.lastRun), logSize: logSize())
    }

    // MARK: Backups

    /// One backup now, into every backup folder. A second call waits for the first, so two never
    /// write at once.
    func runNow() async -> BackupRunResult {
        let previous = running
        let folders = destinations, retention = settings.current.backup.retention
        let (store, settings, stationCallsign, now, state) = (store, settings, stationCallsign, now, state)
        let task = Task {
            _ = await previous?.value
            let stamp = now()
            var results: [BackupRunResult] = []
            for folder in folders {
                guard Self.reachable(folder) else {
                    results.append(BackupRunResult(ok: false, message: "not reachable; is the drive connected?", folder: folder))
                    continue
                }
                let runner = BackupRunner(
                    destination: folder, retention: retention, state: state,
                    copyLog: { url in try await store.copy(to: url) },
                    exportAdif: { try await AdifExporter(store: store).export(stationCallsign: await stationCallsign()).text },
                    settingsJson: { try LoggerSettingsStore.encode(settings.current) },
                    now: now)
                results.append(await runner.run())
            }
            return Self.combine(results, state: state, at: stamp)
        }
        running = task
        let result = await task.value
        finished.send(result)
        return result
    }

    /// One result for the whole run: it worked when any folder got a backup. With one folder its
    /// result is the run's; with more, the message names each folder.
    private static func combine(_ results: [BackupRunResult], state: BackupStateStore, at stamp: Date) -> BackupRunResult {
        var label: (URL) -> String { Self.label }
        let places = results.map { BackupPlace(folder: $0.folder.path, ok: $0.ok, message: $0.message) }
        var r = results.first(where: \.ok) ?? results[0]
        r.ok = results.contains(where: \.ok)
        if results.count > 1 {
            r.message = results.map { "\(label($0.folder)): \($0.message)" }.joined(separator: "; ")
        } else if !r.ok, results[0].message.hasPrefix("not reachable") {
            r.message = "The backup folder is \(results[0].message)"
        }
        r.places = places
        state.save(BackupState(lastRun: stamp, ok: r.ok, message: r.message, folder: r.folder.path, places: places))
        return r
    }

    /// The backup folder a result is about: a backup's parent, or the folder that was not reached.
    private static func label(_ folder: URL) -> String {
        BackupRunner.folderTime(folder.lastPathComponent) != nil ? folder.deletingLastPathComponent().path : folder.path
    }

    /// Runs a scheduled backup when one is due.
    func tick() async {
        let b = settings.current.backup
        guard b.enabled, BackupSchedule.isDue(b.interval, lastRun: state.load().lastRun, now: now()) else { return }
        _ = await runNow()
    }

    /// The backup set to run when Lyra quits, if there is one.
    func runOnExit() async -> BackupRunResult? {
        let b = settings.current.backup
        guard b.enabled, b.interval == "onExit" else { return nil }
        return await runNow()
    }

    /// Checks for a due backup every minute until cancelled.
    func runSchedule() async {
        while !Task.isCancelled {
            await tick()
            try? await Task.sleep(for: .seconds(60))
        }
    }

    // MARK: Safety copies

    /// Copies the log to Backups as `<kind>-<time>.sqlite` and checks the copy, before something
    /// rewrites the log. Throws when the copy could not be made or does not read back, and then
    /// nothing should be changed.
    @discardableResult func safetyCopy(_ kind: RestorableBackup.Kind) async throws -> URL {
        let fm = FileManager.default, stamp = now()
        try PrivateFile.makeFolder(paths.backups)
        let name = "\(kind.rawValue)-\(UtcTime.yyyyMMdd(stamp))-\(UtcTime.hhmmss(stamp))"
        var url = paths.backups.appending(path: "\(name).sqlite"), n = 2
        while fm.fileExists(atPath: url.path) {
            url = paths.backups.appending(path: "\(name)-\(n).sqlite")
            n += 1
        }
        let expected = try await store.copy(to: url)
        if let problem = LogFileCheck.verify(url, expected: expected) {
            try? fm.removeItem(at: url)
            throw LogFileCheck.Problem(text: "The copy of the log failed its check: \(problem)")
        }
        pruneSafetyCopies(kind)
        return url
    }

    private func pruneSafetyCopies(_ kind: RestorableBackup.Kind) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: paths.backups.path)) ?? [])
            .compactMap { n in Self.safetyCopy(n).flatMap { $0.kind == kind ? (n, $0.created) : nil } }
            .sorted { ($0.1, $0.0) > ($1.1, $1.0) }
        for (name, _) in names.dropFirst(Self.safetyRetention) {
            try? FileManager.default.removeItem(at: paths.backups.appending(path: name))
        }
    }

    /// The kind and time of a safety copy's file name ("before-restore-20260301-080000-2.sqlite").
    static func safetyCopy(_ name: String) -> (kind: RestorableBackup.Kind, created: Date)? {
        guard name.hasSuffix(".sqlite") else { return nil }
        for kind in [RestorableBackup.Kind.beforeImport, .beforeRestore, .beforeRepair, .beforeCompact] where name.hasPrefix(kind.rawValue + "-") {
            let rest = name.dropFirst(kind.rawValue.count + 1).dropLast(".sqlite".count)
            let parts = rest.split(separator: "-")
            guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
                  parts[0].count == 8, parts[1].count == 6,
                  let date = UtcTime.parse(day: String(parts[0]), time: String(parts[1])) else { return nil }
            return (kind, date)
        }
        return nil
    }

    // MARK: Restoring

    /// Newest first. A file that cannot be read is listed with its problem rather than hidden.
    func restorable() -> [RestorableBackup] {
        let fm = FileManager.default
        var found: [RestorableBackup] = []
        for root in Set((destinations + [paths.backups]).map(\.standardizedFileURL)) {
            for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                if let t = BackupRunner.folderTime(name) {
                    let file = root.appending(path: name).appending(path: BackupRunner.logName)
                    let created = UtcTime.parse(day: String(t.stamp.prefix(10)).replacingOccurrences(of: "-", with: ""),
                                                time: String(t.stamp.suffix(6))) ?? .distantPast
                    if fm.fileExists(atPath: file.path) { found.append(describe(file, .backup, created)) }
                } else if let s = Self.safetyCopy(name) {
                    found.append(describe(root.appending(path: name), s.kind, s.created))
                }
            }
        }
        return found.sorted { ($0.created, $1.url.path) > ($1.created, $0.url.path) }
    }

    private func describe(_ url: URL, _ kind: RestorableBackup.Kind, _ created: Date) -> RestorableBackup {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var entry = RestorableBackup(url: url, kind: kind, created: created, size: size)
        entry.hasSettings = kind == .backup && FileManager.default.fileExists(atPath: Self.settingsFile(beside: url).path)
        do {
            entry.contacts = try LogFileCheck.contacts(in: url, thorough: false)
        } catch {
            entry.problem = error.localizedDescription
        }
        return entry
    }

    private static func settingsFile(beside log: URL) -> URL {
        log.deletingLastPathComponent().appending(path: BackupRunner.settingsName)
    }

    /// The most a settings file may be; a real one is a few kilobytes.
    static let settingsSizeLimit = 1 << 20

    /// The bytes of a listed backup folder's settings, read as untrusted data: a backup folder may
    /// be on a shared or external drive.
    private func backupSettingsData(_ log: URL) throws -> Data {
        guard let entry = restorable().first(where: { $0.url.standardizedFileURL == log.standardizedFileURL }), entry.hasSettings else {
            throw LogFileCheck.Problem(text: "That isn't a backup Lyra made that holds settings.")
        }
        let file = Self.settingsFile(beside: entry.url)
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw LogFileCheck.Problem(text: "the backup's settings are not a plain file")
        }
        guard (values.fileSize ?? 0) <= Self.settingsSizeLimit else { throw LogFileCheck.Problem(text: "the file is too big to be settings") }
        return try Data(contentsOf: file)
    }

    /// Reads a backup's settings once, for the window to show what would change; restoring applies
    /// exactly this, and only while the file still holds these bytes.
    func previewSettings(from log: URL) throws -> SettingsPreview {
        let data = try backupSettingsData(log)
        let backup = try LoggerSettingsStore.decode(data)
        let now = settings.current
        return SettingsPreview(log: log, bytes: data, backup: backup, changes: Self.changes(from: now, to: Self.restorable(backup, onto: now)))
    }

    /// Puts the previewed settings in place of the ones in use, after saving those to Backups. Only
    /// `restorable(_:onto:)`'s fields come back; passwords are not in settings at all, so none is
    /// read or written. Refused when the file changed after the preview.
    func restoreSettings(_ preview: SettingsPreview) async -> SettingsRestoreResult {
        guard (try? backupSettingsData(preview.log)) == preview.bytes else {
            return SettingsRestoreResult(ok: false, message: "Nothing was changed: the backup's settings changed after they were shown. Look at them again.")
        }
        var result = SettingsRestoreResult(ok: false, message: "")
        do {
            result.safetyCopy = try saveSettingsFirst()
            try settings.update { $0 = Self.restorable(preview.backup, onto: $0) }
        } catch {
            result.message = "Nothing was changed: \(error.localizedDescription)"
            return result
        }
        result.ok = true
        result.message = "Restored the settings. The ones you had are saved as \(result.safetyCopy?.lastPathComponent ?? "")."
        return result
    }

    /// The settings that come back from a backup, listed field by field: who and where the station
    /// is, entry habits, display, alert and award choices, account names and rotator presets.
    /// Everything else stays as it is on this Mac: paths, hosts, ports and URLs, anything that lets
    /// other computers in or sends data out (uploads, the AI helper, network inputs), the switches
    /// that turn those on, and the whole backup setup, so an old or planted file cannot turn backups
    /// off or prune good ones.
    static func restorable(_ b: LoggerSettings, onto current: LoggerSettings) -> LoggerSettings {
        var s = current
        (s.station, s.entry, s.spots, s.hotList, s.decodeAlerts, s.awards, s.dxCoach, s.voice) =
            (b.station, b.entry, b.spots, b.hotList, b.decodeAlerts, b.awards, b.dxCoach, b.voice)
        (s.lookup.qrzUsername, s.lookup.hamqthUsername) = (b.lookup.qrzUsername, b.lookup.hamqthUsername)
        (s.lotw.username, s.lotw.stationLocation) = (b.lotw.username, b.lotw.stationLocation)
        (s.eqsl.username, s.eqsl.qthNickname) = (b.eqsl.username, b.eqsl.qthNickname)
        (s.clubLog.callsign, s.hrdLog.callsign) = (b.clubLog.callsign, b.hrdLog.callsign)
        s.contest.hiddenContestIds = b.contest.hiddenContestIds
        s.rotator.presets = b.rotator.presets
        (s.rbn.bands, s.rbn.distance, s.rbn.distanceInMiles, s.rbn.cooldownMinutes, s.rbn.voice) =
            (b.rbn.bands, b.rbn.distance, b.rbn.distanceInMiles, b.rbn.cooldownMinutes, b.rbn.voice)
        return s
    }

    /// The fields that differ, as "section: field" (first level of a nested value).
    static func changes(from a: LoggerSettings, to b: LoggerSettings) -> [String] {
        func object(_ s: LoggerSettings) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: LoggerSettingsStore.encode(s))) as? [String: Any] ?? [:]
        }
        let (old, new) = (object(a), object(b))
        var lines: [String] = []
        for section in new.keys.sorted() {
            let o = old[section] as? [String: Any] ?? [:], n = new[section] as? [String: Any] ?? [:]
            for field in n.keys.sorted() where !same(o[field], n[field]) { lines.append("\(section): \(field)") }
        }
        return lines
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        let data = { (v: Any) in try? JSONSerialization.data(withJSONObject: [v], options: .sortedKeys) }
        return data(a) == data(b)
    }

    private func saveSettingsFirst() throws -> URL {
        let stamp = now()
        try PrivateFile.makeFolder(paths.backups)
        let name = "before-restore-settings-\(UtcTime.yyyyMMdd(stamp))-\(UtcTime.hhmmss(stamp))"
        var url = paths.backups.appending(path: "\(name).json"), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = paths.backups.appending(path: "\(name)-\(n).json")
            n += 1
        }
        try PrivateFile.write(LoggerSettingsStore.encode(settings.current), to: url)
        return url
    }

    /// Puts a listed backup in the place of the log, after checking every page of it and saving the
    /// log as it is now. Refused, with the log unchanged, when any of that fails.
    func restore(_ url: URL) async -> RestoreResult {
        guard let entry = restorable().first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else {
            return RestoreResult(ok: false, message: "That file isn't one of the backups listed, so it was not restored.")
        }
        if let problem = entry.problem ?? LogFileCheck.verify(entry.url, expected: nil) {
            return RestoreResult(ok: false, message: "This backup can't be restored: \(problem)")
        }
        let job: LogJobs.Token
        do { job = try store.jobs.begin("a restore", alone: true) } catch {
            return RestoreResult(ok: false, message: "Nothing was restored. \(error.localizedDescription)")
        }
        defer { store.jobs.end(job) }
        var result = RestoreResult(ok: false, message: "")
        do {
            result.contactsBefore = try await store.count()
            result.safetyCopy = try await safetyCopy(.beforeRestore)
        } catch {
            result.message = "The log as it is now could not be saved first, so nothing was restored: \(error.localizedDescription)"
            return result
        }
        do {
            result.contactsAfter = try await store.restore(from: entry.url)
            result.ok = true
            result.message = "Restored \(result.contactsAfter) contacts. The log you had is saved as \(result.safetyCopy?.lastPathComponent ?? "")."
        } catch {
            result.message = "The restore failed: \(error.localizedDescription). Your log is unchanged and open."
        }
        return result
    }

    // MARK: Compacting

    /// The log and its write-ahead file, as they take room on the disk.
    func logSize() -> Int64 {
        [paths.log.path, paths.log.path + "-wal"].reduce(0) {
            $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int64) ?? 0)
        }
    }

    /// Gives the room that deleted contacts left back to the disk, after a checked safety copy. Not
    /// while an import or a restore runs; a log with no empty pages is left alone.
    func compact() async -> CompactResult {
        let job: LogJobs.Token
        do { job = try store.jobs.begin("compacting the log", alone: true) } catch {
            return CompactResult(ok: false, message: "Nothing was changed. \(error.localizedDescription)")
        }
        defer { store.jobs.end(job) }
        let before = logSize()
        var result = CompactResult(ok: false, message: "", sizeBefore: before, sizeAfter: before)
        do {
            guard try await store.freePageCount() > 0 else {
                result.ok = true
                result.message = "The log is already as small as it gets (\(Self.size(before))); nothing was changed."
                return result
            }
            result.safetyCopy = try await safetyCopy(.beforeCompact)
        } catch {
            result.message = "Nothing was changed: the log could not be saved first. \(error.localizedDescription)"
            return result
        }
        do {
            try await store.compact()
        } catch {
            result.message = "Compaction failed: \(error.localizedDescription). Your log is unchanged and open."
            return result
        }
        result.sizeAfter = logSize()
        result.ok = true
        result.message = "Compacted the log from \(Self.size(before)) to \(Self.size(result.sizeAfter))."
        return result
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    // MARK: A log that would not open

    /// The log set aside at launch that is waiting for the operator, if any.
    func damagedLog() -> DamagedLog? { LogOpening.pending(near: paths.log) }

    /// The newest copy that reads whole and holds contacts, to offer in place of a damaged log.
    func newestGoodBackup() -> RestorableBackup? {
        restorable().first { $0.problem == nil && ($0.contacts ?? 0) > 0 && LogFileCheck.verify($0.url, expected: nil) == nil }
    }

    /// Puts the newest good backup in place of the empty log started at launch.
    func rescueFromBackup() async -> RestoreResult {
        guard let damaged = damagedLog() else { return RestoreResult(ok: false, message: "No log is waiting to be repaired.") }
        guard let backup = newestGoodBackup() else {
            return RestoreResult(ok: false, message: "There is no backup that reads whole. Try recovering the damaged file instead.")
        }
        return await replaceRescued(damaged, with: backup.url, from: "the copy of \(UtcTime.isoDay(backup.created))")
    }

    /// Reads what can be read out of the damaged log into a new file next to it, and puts that in
    /// place of the empty log started at launch. The damaged file stays as it was.
    func rescueByRecovery() async -> RestoreResult {
        guard let damaged = damagedLog() else { return RestoreResult(ok: false, message: "No log is waiting to be repaired.") }
        let stamp = now()
        let target = damaged.file.deletingLastPathComponent()
            .appending(path: "recovered-\(UtcTime.yyyyMMdd(stamp))-\(UtcTime.hhmmss(stamp)).sqlite")
        let salvage: LogSalvage.Result
        do {
            salvage = try await LogSalvage.recover(damaged.file, into: target)
        } catch {
            return RestoreResult(ok: false, message: "Nothing could be recovered: \(error.localizedDescription). Restore a backup instead.")
        }
        guard salvage.recovered > 0 else {
            return RestoreResult(ok: false, message: "No contact could be read from the damaged file. Restore a backup instead.")
        }
        var r = await replaceRescued(damaged, with: target, from: "the damaged file")
        if r.ok, let expected = salvage.expected, expected > salvage.recovered {
            r.message += " \(expected - salvage.recovered) of the \(expected) it held could not be read; a backup may have them."
        }
        return r
    }

    /// Leaves the new log as it is; the damaged one stays in its folder.
    func keepNewLog() throws {
        guard var damaged = damagedLog() else { return }
        damaged.settled = true
        try LogOpening.save(damaged)
    }

    /// Restores `url` over the log in use, then adds back the contacts logged since the launch that
    /// set the damaged log aside, so none of them is lost.
    private func replaceRescued(_ damaged: DamagedLog, with url: URL, from source: String) async -> RestoreResult {
        let job: LogJobs.Token
        do { job = try store.jobs.begin("a restore", alone: true) } catch {
            return RestoreResult(ok: false, message: "Nothing was restored. \(error.localizedDescription)")
        }
        defer { store.jobs.end(job) }
        if let problem = LogFileCheck.verify(url, expected: nil) {
            return RestoreResult(ok: false, message: "This copy can't be restored: \(problem)")
        }
        var result = RestoreResult(ok: false, message: "")
        let since: [Qso]
        do {
            since = try await store.all()
            result.contactsBefore = since.count
            result.safetyCopy = try await safetyCopy(.beforeRestore)
        } catch {
            result.message = "The log as it is now could not be saved first, so nothing was restored: \(error.localizedDescription)"
            return result
        }
        let restored: Int
        do {
            restored = try await store.restore(from: url)
        } catch {
            result.message = "The restore failed: \(error.localizedDescription). Your log is unchanged and open."
            return result
        }
        result.ok = true
        result.contactsAfter = restored
        result.message = "Restored \(restored) contacts from \(source)."
        do {
            let kept = try await store.createNew(since).count
            result.contactsAfter += kept
            if kept > 0 { result.message += " The \(kept) logged since are kept." }
        } catch {
            result.message += " The contacts logged since could not be added back (\(error.localizedDescription)); they are in \(result.safetyCopy?.lastPathComponent ?? "the safety copy")."
        }
        var settled = damaged
        settled.settled = true
        try? LogOpening.save(settled)
        return result
    }
}
