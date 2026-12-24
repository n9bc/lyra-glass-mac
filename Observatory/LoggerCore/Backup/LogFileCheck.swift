import Foundation

/// Opens a copy of the log without writing to it and says whether it can be restored. A backup that
/// does not read back is worthless exactly when it is needed, so each one is checked when it is made.
enum LogFileCheck {
    struct Problem: Error, LocalizedError, Equatable {
        var text: String
        var errorDescription: String? { text }
    }

    /// How many contacts the copy holds. `thorough` reads every page, so a torn or zeroed one is found;
    /// without it only the header and the count are read, which is enough to list a file.
    static func contacts(in url: URL, thorough: Bool) throws(Problem) -> Int {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Problem(text: "This file is missing.") }
        let db: SQLiteConnection
        do { db = try SQLiteConnection(path: url.path, readOnly: true) } catch {
            throw Problem(text: "This file can't be read as a log: \(error.localizedDescription)")
        }
        defer { db.close() }
        do {
            let version = try db.scalar("PRAGMA user_version")
            if version > QsoStore.schemaVersion {
                throw Problem(text: "It was made by a newer version of Lyra (log version \(version); this one reads up to "
                              + "\(QsoStore.schemaVersion)). Update Lyra to restore it.")
            }
            let tables = try db.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN ('qsos', 'documents')")
            if version < QsoStore.schemaVersion || tables != 2 {
                throw Problem(text: "It is not a log this version of Lyra can restore (log version \(version)).")
            }
            if thorough {
                var verdict = ""
                try db.run("PRAGMA integrity_check(1)") { verdict = $0.text(0) }
                guard verdict == "ok" else { throw Problem(text: "The file is damaged: \(verdict)") }
            }
            return Int(try db.scalar("SELECT COUNT(*) FROM qsos"))
        } catch let p as Problem {
            throw p
        } catch {
            throw Problem(text: "This file can't be read as a log: \(error.localizedDescription)")
        }
    }

    /// Nil when the copy reads back whole and holds `expected` contacts.
    static func verify(_ url: URL, expected: Int?) -> String? {
        do {
            let n = try contacts(in: url, thorough: true)
            if let expected, n != expected { return "the copy holds \(n) contacts but the log held \(expected)" }
            return nil
        } catch { return error.localizedDescription }
    }
}
