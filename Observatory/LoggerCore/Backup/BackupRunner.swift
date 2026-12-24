import Foundation

/// When scheduled backups fall due. The schedule counts from the last backup that worked, kept on
/// disk, so a daily backup already made today does not run again when Lyra starts.
enum BackupSchedule {
    /// "onExit" is never due from the timer; anything unknown counts as daily.
    static func interval(_ name: String) -> TimeInterval? {
        switch name {
        case "onExit": nil
        case "weekly": 7 * 86_400
        default: 86_400
        }
    }

    static func nextDue(_ name: String, lastRun: Date?) -> Date? {
        guard let i = interval(name), let lastRun else { return nil }
        return lastRun + i
    }

    static func isDue(_ name: String, lastRun: Date?, now: Date) -> Bool {
        guard let i = interval(name) else { return false }
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= i
    }
}

/// How the last backup went.
struct BackupState: Codable, Equatable, Sendable {
    var lastRun: Date?
    var ok: Bool?
    var message: String?
    var folder: String?
    /// How each folder went, when the backup went to more than one.
    var places: [BackupPlace]?
}

/// One folder's part of a backup.
struct BackupPlace: Codable, Equatable, Sendable {
    /// The backup's own folder, or the backup folder itself when it could not be reached.
    var folder: String
    var ok: Bool
    var message: String
}

/// The last backup's outcome in a small file of its own, so the schedule survives a restart.
struct BackupStateStore: Sendable {
    let url: URL

    /// A missing or damaged file is no history at all.
    func load() -> BackupState {
        guard let data = try? Data(contentsOf: url) else { return BackupState() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(BackupState.self, from: data)) ?? BackupState()
    }

    /// A state that cannot be saved must not fail the backup it describes.
    func save(_ state: BackupState) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? e.encode(state).write(to: url, options: .atomic)
    }
}

struct BackupRunResult: Equatable, Sendable {
    var ok: Bool
    var message: String
    var folder: URL
    /// Each backup folder's outcome, in the settings' order.
    var places: [BackupPlace] = []
}

/// One backup: a folder named for the moment, holding a checked copy of the log, the log as ADIF and
/// the settings (which hold no secrets), then the oldest folders beyond the retention are removed.
/// Pruning happens only after a backup that wrote something, so a failing one never costs an old one.
struct BackupRunner: Sendable {
    static let folderPrefix = "Lyra-"
    static let logName = "log.sqlite"
    static let adifName = "log.adi"
    static let settingsName = "settings.json"

    let destination: URL
    let retention: Int
    let state: BackupStateStore
    /// Writes a consistent copy of the open log and returns how many contacts it holds.
    let copyLog: @Sendable (URL) async throws -> Int
    let exportAdif: @Sendable () async throws -> String
    let settingsJson: @Sendable () throws -> Data
    var now: @Sendable () -> Date = { Date() }

    func run() async -> BackupRunResult {
        let stamp = now()
        let folder = Self.uniqueFolder(in: destination, at: stamp)
        do {
            try PrivateFile.makeFolder(folder)
        } catch {
            return finish(BackupRunResult(ok: false, message: "Cannot make the backup folder: \(error.localizedDescription)", folder: folder), at: stamp)
        }
        var written: [String] = [], failures: [String] = []

        let log = folder.appending(path: Self.logName)
        do {
            let expected = try await copyLog(log)
            if let problem = LogFileCheck.verify(log, expected: expected) {
                try? FileManager.default.removeItem(at: log)
                failures.append("log: the copy failed its check (\(problem))")
            } else {
                written.append(Self.logName)
            }
        } catch {
            try? FileManager.default.removeItem(at: log)
            failures.append("log: \(error.localizedDescription)")
        }
        do {
            try PrivateFile.write(Data(try await exportAdif().utf8), to: folder.appending(path: Self.adifName))
            written.append(Self.adifName)
        } catch { failures.append("ADIF: \(error.localizedDescription)") }

        guard !written.isEmpty else {
            return finish(BackupRunResult(ok: false, message: "Nothing was written. " + failures.joined(separator: "; "), folder: folder), at: stamp)
        }
        do {
            try PrivateFile.write(settingsJson(), to: folder.appending(path: Self.settingsName))
            written.append(Self.settingsName)
        } catch { failures.append("settings: \(error.localizedDescription)") }

        let pruned = prune()
        var message = "Wrote " + written.joined(separator: ", ")
        if !failures.isEmpty { message += " (partial: " + failures.joined(separator: "; ") + ")" }
        if pruned > 0 { message += ", removed \(pruned) old backup\(pruned == 1 ? "" : "s")" }
        return finish(BackupRunResult(ok: true, message: message, folder: folder), at: stamp)
    }

    private func finish(_ r: BackupRunResult, at stamp: Date) -> BackupRunResult {
        state.save(BackupState(lastRun: stamp, ok: r.ok, message: r.message, folder: r.folder.path))
        return r
    }

    /// Named to the second, with -2, -3… when a backup in the same second already took the name.
    static func uniqueFolder(in root: URL, at date: Date) -> URL {
        let base = folderPrefix + UtcTime.isoDay(date) + "_" + UtcTime.hhmmss(date)
        var url = root.appending(path: base, directoryHint: .isDirectory), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appending(path: "\(base)-\(n)", directoryHint: .isDirectory)
            n += 1
        }
        return url
    }

    /// The time and same-second number in a folder name this runner writes; nil for anything else.
    static func folderTime(_ name: String) -> (stamp: String, n: Int)? {
        guard name.hasPrefix(folderPrefix) else { return nil }
        let rest = name.dropFirst(folderPrefix.count)
        let stamp = rest.prefix(17), tail = rest.dropFirst(17)
        // yyyy-MM-dd_HHmmss
        let shape = stamp.enumerated().allSatisfy { i, c in [4, 7].contains(i) ? c == "-" : i == 10 ? c == "_" : c.isASCII && c.isNumber }
        guard stamp.count == 17, shape else { return nil }
        if tail.isEmpty { return (String(stamp), 1) }
        guard tail.first == "-", let n = Int(tail.dropFirst()), n > 1, tail.dropFirst().allSatisfy(\.isNumber) else { return nil }
        return (String(stamp), n)
    }

    /// Keeps the newest `retention` backup folders, by the time in their names, and touches nothing else.
    private func prune() -> Int {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: destination.path)) ?? []
        let ours = names.compactMap { n in Self.folderTime(n).map { (n, $0) } }
            .sorted { ($0.1.stamp, $0.1.n) > ($1.1.stamp, $1.1.n) }
        var pruned = 0
        for (name, _) in ours.dropFirst(max(1, retention)) where (try? fm.removeItem(at: destination.appending(path: name))) != nil {
            pruned += 1
        }
        return pruned
    }
}
