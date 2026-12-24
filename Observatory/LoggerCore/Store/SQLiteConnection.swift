import Foundation
import SQLite3

struct SQLiteError: Error, CustomStringConvertible, LocalizedError {
    var code: Int32
    var message: String
    var description: String { "SQLite error \(code): \(message)" }
    var errorDescription: String? { description }
}

enum SQLiteValue: Sendable, Equatable {
    case null
    case int(Int64)
    case text(String)
    case blob(Data)

    static func optional(_ s: String?) -> SQLiteValue { s.map(SQLiteValue.text) ?? .null }
    static func optional(_ i: Int?) -> SQLiteValue { i.map { .int(Int64($0)) } ?? .null }
}

/// A thin wrapper over one SQLite handle. It belongs to one actor and is never shared.
final class SQLiteConnection {
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    /// Pass ":memory:" for a database that is not on disk. `readOnly` opens an existing file without
    /// ever writing to it, as a backup is checked.
    init(path: String, readOnly: Bool = false) throws {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let error = lastError()
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
        sqlite3_busy_timeout(handle, 5000)
        // A file from elsewhere (a backup, a damaged log) may carry views or triggers that call
        // functions; none of Lyra's own schema needs them, so they are never run.
        try execute("PRAGMA trusted_schema = OFF")
    }

    deinit { close() }

    func close() {
        for s in statements.values { sqlite3_finalize(s) }
        statements = [:]
        sqlite3_close_v2(handle)
        handle = nil
    }

    private func lastError() -> SQLiteError {
        SQLiteError(code: sqlite3_extended_errcode(handle), message: String(cString: sqlite3_errmsg(handle)))
    }

    /// Runs SQL that has no parameters and whose rows, if any, are not wanted.
    func execute(_ sql: String) throws {
        guard handle != nil else { throw SQLiteError(code: SQLITE_MISUSE, message: "the log is closed") }
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw lastError() }
    }

    /// Runs one statement, handing each row to `row`. Statements are cached by their text.
    func run(_ sql: String, _ values: [SQLiteValue] = [], row: (Row) throws -> Void = { _ in }) throws {
        guard handle != nil else { throw SQLiteError(code: SQLITE_MISUSE, message: "the log is closed") }
        let statement: OpaquePointer
        if let cached = statements[sql] {
            statement = cached
        } else {
            var made: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &made, nil) == SQLITE_OK, let made else { throw lastError() }
            statements[sql] = made
            statement = made
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            let rc: Int32
            switch value {
            case .null: rc = sqlite3_bind_null(statement, n)
            case .int(let v): rc = sqlite3_bind_int64(statement, n, v)
            case .text(let s): rc = sqlite3_bind_text(statement, n, s, -1, transient)
            case .blob(let d):
                rc = d.withUnsafeBytes { sqlite3_bind_blob(statement, n, $0.baseAddress, Int32(d.count), transient) }
            }
            guard rc == SQLITE_OK else { throw lastError() }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(Row(statement: statement))
            case SQLITE_DONE: return
            default: throw lastError()
            }
        }
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func text(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
        func blob(_ i: Int32) -> Data {
            guard let p = sqlite3_column_blob(statement, i) else { return Data() }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(statement, i)))
        }
        /// The column as stored, for copying a row whose columns' kinds vary.
        func value(_ i: Int32) -> SQLiteValue {
            switch sqlite3_column_type(statement, i) {
            case SQLITE_NULL: .null
            case SQLITE_INTEGER: .int(int(i))
            case SQLITE_BLOB: .blob(blob(i))
            default: .text(text(i))
            }
        }
    }

    /// A single integer result.
    func scalar(_ sql: String, _ values: [SQLiteValue] = []) throws -> Int64 {
        var result: Int64 = 0
        try run(sql, values) { result = $0.int(0) }
        return result
    }

    /// Rows changed by the last insert, update or delete.
    var changes: Int { Int(sqlite3_changes64(handle)) }

    /// All of `body`'s writes, or none of them. The write lock is taken at the start, so what
    /// `body` reads cannot change before it writes.
    func transaction<R>(_ body: () throws -> R) throws -> R {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
