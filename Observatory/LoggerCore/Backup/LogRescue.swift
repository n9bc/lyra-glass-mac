import Foundation
import SQLite3

/// A log that would not open at launch, moved aside whole so nothing in it is lost.
struct DamagedLog: Codable, Equatable, Sendable {
    /// The log as it was, beside its write-ahead file, in a folder of its own under Damaged.
    var file: URL
    var reason: String
    var movedAt: Date
    /// Set once the operator restored a backup, recovered what could be read, or kept the new log.
    var settled: Bool?
}

/// Opening the log at launch. A log that is damaged (SQLite says so, or its check fails) is moved
/// aside, never deleted, and an empty log is started so contacts can be logged meanwhile; Log Care
/// then offers a backup or a recovery. Problems moving cannot help (another program holds the log,
/// no permission, a newer Lyra wrote it) still stop the logger, as before, with the file in place.
enum LogOpening {
    static let damagedFolderName = "Damaged"
    static let recordName = "rescue.json"

    enum Verdict: Equatable, Sendable {
        case fine
        case damaged(String)
    }

    static func open(_ url: URL, now: @escaping @Sendable () -> Date = { Date() }) throws -> (store: QsoStore, damaged: DamagedLog?) {
        if case .damaged(let reason) = try check(url) {
            let moved = try moveAside(url, reason: reason, at: now())
            return (try QsoStore(url: url, now: now), moved)
        }
        do {
            return (try QsoStore(url: url, now: now), nil)
        } catch let e as SQLiteError where isDamage(e) {
            let moved = try moveAside(url, reason: e.description, at: now())
            return (try QsoStore(url: url, now: now), moved)
        }
    }

    /// Whether the log at `url` reads whole. Throws for problems that are not damage to the file.
    static func check(_ url: URL) throws -> Verdict {
        guard FileManager.default.fileExists(atPath: url.path) else { return .fine }
        do {
            let db = try SQLiteConnection(path: url.path)
            defer { db.close() }
            // A newer Lyra's log is not damaged: the store refuses it with its own message.
            if try db.scalar("PRAGMA user_version") > QsoStore.schemaVersion { return .fine }
            var verdict = ""
            try db.run("PRAGMA quick_check(1)") { verdict = $0.text(0) }
            return verdict == "ok" ? .fine : .damaged("SQLite's check of the file found: \(verdict)")
        } catch let e as SQLiteError where isDamage(e) {
            return .damaged(e.description)
        }
    }

    private static func isDamage(_ e: SQLiteError) -> Bool {
        [SQLITE_CORRUPT, SQLITE_NOTADB].contains(e.code & 0xff)
    }

    /// Moves the log and its write-ahead and index files, keeping their names so they still pair,
    /// into Damaged/log-<time>, with a record of why.
    static func moveAside(_ url: URL, reason: String, at stamp: Date) throws -> DamagedLog {
        let fm = FileManager.default, root = damagedFolder(near: url)
        try PrivateFile.makeFolder(root)
        let base = "log-\(UtcTime.yyyyMMdd(stamp))-\(UtcTime.hhmmss(stamp))"
        var folder = root.appending(path: base, directoryHint: .isDirectory), n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = root.appending(path: "\(base)-\(n)", directoryHint: .isDirectory)
            n += 1
        }
        try PrivateFile.makeFolder(folder)
        let moved = folder.appending(path: url.lastPathComponent)
        try fm.moveItem(at: url, to: moved)
        for suffix in ["-wal", "-shm"] where fm.fileExists(atPath: url.path + suffix) {
            try fm.moveItem(atPath: url.path + suffix, toPath: moved.path + suffix)
        }
        // Whole seconds, as the record keeps them.
        let record = DamagedLog(file: moved, reason: reason, movedAt: Date(timeIntervalSince1970: stamp.timeIntervalSince1970.rounded(.down)))
        try save(record)
        return record
    }

    static func damagedFolder(near log: URL) -> URL {
        log.deletingLastPathComponent().appending(path: damagedFolderName, directoryHint: .isDirectory)
    }

    /// The newest log set aside that the operator has not dealt with yet.
    static func pending(near log: URL) -> DamagedLog? {
        let root = damagedFolder(near: log)
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .compactMap { try? Data(contentsOf: root.appending(path: $0).appending(path: recordName)) }
            .compactMap { try? d.decode(DamagedLog.self, from: $0) }
            .filter { $0.settled != true }
            .max { $0.movedAt < $1.movedAt }
    }

    static func save(_ record: DamagedLog) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PrivateFile.write(e.encode(record), to: record.file.deletingLastPathComponent().appending(path: recordName))
    }
}

/// Reads what it can out of a damaged log into a new one. The damaged file itself is only copied,
/// never opened: SQLite may write to a file it opens. macOS's SQLite has no recovery extension, so
/// this first tries a plain copy, which works when the damage is in pages nothing uses, and
/// otherwise reads the contacts one by one, finding their ids through every index of the table,
/// so a lost page costs only the rows on it.
enum LogSalvage {
    struct Result: Equatable, Sendable {
        var recovered: Int
        /// How many the damaged log held, when it could still say.
        var expected: Int?
    }

    static func recover(_ damaged: URL, into target: URL) async throws -> Result {
        let fm = FileManager.default
        let work = try PrivateFile.makeWorkFolder(in: target.deletingLastPathComponent())
        defer { try? fm.removeItem(at: work) }
        let copy = work.appending(path: damaged.lastPathComponent)
        try fm.copyItem(at: damaged, to: copy)
        if fm.fileExists(atPath: damaged.path + "-wal") { try fm.copyItem(atPath: damaged.path + "-wal", toPath: copy.path + "-wal") }

        let source = try SQLiteConnection(path: copy.path)
        defer { source.close() }
        let expected = try? Int(source.scalar("SELECT COUNT(*) FROM qsos"))

        let whole = work.appending(path: "whole.sqlite")
        if (try? source.run("VACUUM INTO ?", [.text(whole.path)])) != nil, LogFileCheck.verify(whole, expected: nil) == nil {
            try PrivateFile.moveIntoPlace(whole, target)
            return Result(recovered: try LogFileCheck.contacts(in: target, thorough: true), expected: expected)
        }

        let partial = work.appending(path: "rows.sqlite")
        let schema = try QsoStore(url: partial)
        await schema.close()
        let out = try SQLiteConnection(path: partial.path)
        let recovered: Int
        do {
            defer { out.close() }
            recovered = try copyRows(from: source, to: out)
            // A copy is one plain file, like the ones VACUUM INTO makes, so it can be checked read-only.
            try out.execute("PRAGMA journal_mode = DELETE")
        }
        try PrivateFile.moveIntoPlace(partial, target)
        return Result(recovered: recovered, expected: expected)
    }

    private static let columns = "id, date, time_on, call, name, band, mode, dxcc, contest_session, created, qrz_status, data"

    private static func copyRows(from source: SQLiteConnection, to out: SQLiteConnection) throws -> Int {
        var ids: [String] = [], seen = Set<String>()
        for walk in ["", "INDEXED BY qsos_order", "INDEXED BY qsos_call", "INDEXED BY qsos_created", "INDEXED BY qsos_dxcc"] {
            // A walk stops at the first unreadable page; another index may reach past it.
            try? source.run("SELECT id FROM qsos \(walk)") { row in
                let id = row.text(0)
                if seen.insert(id).inserted { ids.append(id) }
            }
        }
        let decoder = QsoStore.makeDecoder()
        return try out.transaction { () throws -> Int in
            var recovered = 0
            for id in ids {
                var values: [SQLiteValue] = []
                try? source.run("SELECT \(columns) FROM qsos WHERE id = ?", [.text(id)]) { r in
                    values = (0..<12).map { r.value(Int32($0)) }
                }
                // Only a row whose record still reads as a contact is kept.
                guard values.count == 12, case .blob(let data) = values[11], (try? decoder.decode(Qso.self, from: data)) != nil
                else { continue }
                try out.run("INSERT OR IGNORE INTO qsos (\(columns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", values)
                recovered += out.changes
            }
            try? source.run("SELECT kind, id, data FROM documents") { r in
                try out.run("INSERT OR IGNORE INTO documents (kind, id, data) VALUES (?, ?, ?)", [r.value(0), r.value(1), r.value(2)])
            }
            return recovered
        }
    }
}
