import Foundation

/// The log. Every call that returns after a write has put that write on the disk.
///
/// Each contact is one row: the whole record as JSON, beside the few columns searches and sorting
/// need. Add only optional fields to `Qso`, so that rows written before the field existed still
/// decode.
///
/// Writes from the services (an upload's outcome, a confirmation, a score) go through `mutate`,
/// which re-reads the row inside the write and changes only its own fields. A whole-record
/// `update` from a stale copy would undo an edit the operator made meanwhile.
actor QsoStore {
    /// Every committed change, in order.
    nonisolated let changes = Broadcaster<LogChange>()
    /// The long jobs on the log, so compacting or restoring waits for an import to finish.
    nonisolated let jobs = LogJobs()

    private let db: SQLiteConnection
    private let now: @Sendable () -> Date
    private let encoder = QsoStore.makeEncoder()
    private let decoder = QsoStore.makeDecoder()

    // The whole log decoded, once something has asked for it.
    private var cache: [String: Qso]?
    private var ordered: [Qso]?
    private var dataVersion: Int64 = 0
    /// Rows that would not decode. They stay in the file untouched.
    private(set) var unreadableRows: [String] = []

    /// How many rows a change may list before it is announced as `.reset`.
    private static let listedChangeLimit = 200

    // MARK: Opening

    /// Opens or creates the log at `path` (":memory:" for a log that is not kept).
    init(path: String, now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.now = now
        db = try SQLiteConnection(path: path)
        try db.execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = FULL;
            PRAGMA fullfsync = ON;
            PRAGMA checkpoint_fullfsync = ON;
            """)
        try Self.migrate(db)
    }

    init(url: URL, now: @escaping @Sendable () -> Date = { Date() }) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try self.init(path: url.path, now: now)
    }

    static let schemaVersion: Int64 = 1

    private static func migrate(_ db: SQLiteConnection) throws {
        let version = try db.scalar("PRAGMA user_version")
        guard version <= schemaVersion else {
            throw SQLiteError(code: 1, message: "this log was written by a newer version of Lyra (schema \(version))")
        }
        guard version < 1 else { return }
        try db.transaction {
            // Another process may have built the schema while this one waited for the lock.
            guard try db.scalar("PRAGMA user_version") < 1 else { return }
            try db.execute("""
                CREATE TABLE qsos (
                    id TEXT PRIMARY KEY NOT NULL,
                    date INTEGER NOT NULL,
                    time_on TEXT NOT NULL,
                    call TEXT NOT NULL,
                    name TEXT,
                    band TEXT NOT NULL,
                    mode TEXT NOT NULL,
                    dxcc INTEGER,
                    contest_session TEXT,
                    created INTEGER NOT NULL,
                    qrz_status TEXT NOT NULL,
                    data BLOB NOT NULL
                ) WITHOUT ROWID;
                CREATE INDEX qsos_order ON qsos (date DESC, time_on DESC, id);
                CREATE INDEX qsos_call ON qsos (call, date);
                CREATE INDEX qsos_dxcc ON qsos (dxcc);
                CREATE INDEX qsos_session ON qsos (contest_session) WHERE contest_session IS NOT NULL;
                CREATE INDEX qsos_created ON qsos (created);
                CREATE TABLE documents (
                    kind TEXT NOT NULL,
                    id TEXT NOT NULL,
                    data BLOB NOT NULL,
                    PRIMARY KEY (kind, id)
                ) WITHOUT ROWID;
                PRAGMA user_version = 1;
                """)
        }
    }

    func close() { db.close() }

    // MARK: Encoding

    /// Dates are whole milliseconds since 1970, so a stored QSO reads back equal to itself.
    static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(UtcTime.milliseconds(date))
        }
        return e
    }

    static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            UtcTime.date(milliseconds: try decoder.singleValueContainer().decode(Int64.self))
        }
        return d
    }

    /// A new 24-hex-digit id: seconds, then 64 random bits.
    static func newId(at date: Date = Date()) -> String {
        String(format: "%08x%016llx", UInt32(truncatingIfNeeded: Int64(date.timeIntervalSince1970)), UInt64.random(in: 0 ... .max))
    }

    private func write(_ q: Qso) throws -> Qso {
        let data = try encoder.encode(q)
        try db.run("""
            INSERT OR REPLACE INTO qsos
                (id, date, time_on, call, name, band, mode, dxcc, contest_session, created, qrz_status, data)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                .text(q.id), .int(UtcTime.milliseconds(q.qsoDate)), .text(q.timeOn),
                .text(q.callsign.uppercased()), .optional(q.displayName?.uppercased()),
                .text(q.band.uppercased()), .text(q.mode.uppercased()), .optional(q.displayDxcc),
                .optional(q.contest?.sessionId), .int(UtcTime.milliseconds(q.createdAt)),
                .text(q.qrzSyncStatus.rawValue), .blob(data),
            ])
        // What a reader will get: dates at their stored precision.
        return try decoder.decode(Qso.self, from: data)
    }

    private func read(_ id: String) throws -> Qso? {
        var data: Data?
        try db.run("SELECT data FROM qsos WHERE id = ?", [.text(id)]) { data = $0.blob(0) }
        return try data.map { try decoder.decode(Qso.self, from: $0) }
    }

    private func contains(_ id: String) throws -> Bool {
        try db.scalar("SELECT COUNT(*) FROM qsos WHERE id = ?", [.text(id)]) > 0
    }

    // MARK: The decoded log

    /// Drops the decoded log when another process has written to the file.
    private func checkForeignWrites() throws {
        let v = try db.scalar("PRAGMA data_version")
        if v != dataVersion {
            dataVersion = v
            cache = nil
            ordered = nil
        }
    }

    private func loaded() throws -> [String: Qso] {
        try checkForeignWrites()
        if let cache { return cache }
        var rows: [(String, Data)] = []
        try db.run("SELECT id, data FROM qsos") { rows.append(($0.text(0), $0.blob(1))) }
        let decoded = Self.decodeAll(rows.map(\.1))
        var all: [String: Qso] = Dictionary(minimumCapacity: rows.count)
        unreadableRows = []
        for (i, row) in rows.enumerated() {
            if let q = decoded[i] { all[row.0] = q } else { unreadableRows.append(row.0) }
        }
        cache = all
        ordered = nil
        return all
    }

    /// Decoding is nearly all of the cost of reading a whole log, so it is spread over the cores.
    private static func decodeAll(_ rows: [Data]) -> [Qso?] {
        let chunk = 500
        let chunks = (rows.count + chunk - 1) / chunk
        let results = Locked<[[Qso?]]>(Array(repeating: [], count: chunks))
        DispatchQueue.concurrentPerform(iterations: chunks) { n in
            let decoder = makeDecoder()
            let part = rows[(n * chunk)..<min(rows.count, (n + 1) * chunk)].map { try? decoder.decode(Qso.self, from: $0) }
            results.withLock { $0[n] = part }
        }
        return results.withLock { $0.flatMap { $0 } }
    }

    /// Newest first: date, then time-on text, then id so that ties have one order.
    static func isOrderedBefore(_ a: Qso, _ b: Qso) -> Bool {
        if a.qsoDate != b.qsoDate { return a.qsoDate > b.qsoDate }
        if a.timeOn != b.timeOn { return a.timeOn > b.timeOn }
        return a.id < b.id
    }

    private func committed(_ change: LogChange, rows: [Qso] = [], removed: [String] = []) {
        if rows.count + removed.count > Self.listedChangeLimit {
            cache = nil
        } else {
            for q in rows { cache?[q.id] = q }
            for id in removed { cache?.removeValue(forKey: id) }
        }
        ordered = nil
        changes.send(rows.count + removed.count > Self.listedChangeLimit ? .reset : change)
    }

    // MARK: Reading

    func get(_ id: String) throws -> Qso? { try read(id) }

    func get(ids: [String]) throws -> [Qso] { try ids.compactMap(read) }

    /// The whole log, newest first.
    func all() throws -> [Qso] {
        let all = try loaded()
        if let ordered { return ordered }
        let sorted = all.values.sorted(by: Self.isOrderedBefore)
        ordered = sorted
        return sorted
    }

    func recent(_ limit: Int = 100) throws -> [Qso] { try search(QsoSearch(limit: limit)).items }

    func count() throws -> Int { Int(try db.scalar("SELECT COUNT(*) FROM qsos")) }

    func search(_ s: QsoSearch) throws -> QsoPage {
        var clauses: [String] = [], values: [SQLiteValue] = []
        func add(_ sql: String, _ v: SQLiteValue) { clauses.append(sql); values.append(v) }
        if let c = s.callsign, !c.isEmpty { add("instr(call, ?) > 0", .text(c.uppercased())) }
        if let n = s.name, !n.isEmpty { add("instr(name, ?) > 0", .text(n.uppercased())) }
        if let b = s.band, !b.isEmpty { add("band = ?", .text(b.uppercased())) }
        if let m = s.mode, !m.isEmpty { add("mode = ?", .text(m.uppercased())) }
        if let d = s.fromDate { add("date >= ?", .int(UtcTime.milliseconds(UtcTime.startOfDay(d)))) }
        if let d = s.toDate { add("date < ?", .int(UtcTime.milliseconds(UtcTime.startOfDay(d)) + 86_400_000)) }
        if let d = s.dxcc { add("dxcc = ?", .int(Int64(d))) }
        let whereSql = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")

        let total = Int(try db.scalar("SELECT COUNT(*) FROM qsos" + whereSql, values))
        if let l = s.limit, l <= 0 { return QsoPage(items: [], total: total) }
        var items: [Qso] = []
        try db.run("SELECT data FROM qsos" + whereSql + " ORDER BY date DESC, time_on DESC, id LIMIT ? OFFSET ?",
                   values + [.int(Int64(s.limit ?? -1)), .int(Int64(max(0, s.skip)))]) {
            if let q = try? decoder.decode(Qso.self, from: $0.blob(0)) { items.append(q) }
        }
        return QsoPage(items: items, total: total)
    }

    /// Contacts with exactly this callsign, newest first.
    func contacts(with callsign: String) throws -> [Qso] {
        var found: [Qso] = []
        try db.run("SELECT data FROM qsos WHERE call = ? ORDER BY date DESC, time_on DESC, id",
                   [.text(callsign.trimmed.uppercased())]) {
            if let q = try? decoder.decode(Qso.self, from: $0.blob(0)) { found.append(q) }
        }
        return found
    }

    func mostRecent(callsign: String) throws -> Qso? { try contacts(with: callsign).first }

    /// The log's own copy of a contact, by `QsoIdentity`.
    func find(callsign: String, at date: Date, band: String?) throws -> Qso? {
        let key = QsoIdentity.key(callsign: callsign, qsoDate: date, band: band)
        return try contacts(with: callsign).first { QsoIdentity.key($0) == key }
    }

    /// Every identity in the log, for matching a batch against it.
    func identities() throws -> [String: String] {
        try all().reduce(into: [:]) { $0[QsoIdentity.key($1)] = $1.id }
    }

    /// The newest contact with this call, band and mode that was logged since `created`.
    func recentDuplicate(callsign: String, band: String, mode: String, createdSince: Date) throws -> Qso? {
        try contacts(with: callsign)
            .filter { $0.createdAt >= createdSince && $0.band.equalsIgnoringCase(band) && $0.mode.equalsIgnoringCase(mode) }
            .max { $0.createdAt < $1.createdAt }
    }

    func distinctCallsigns() throws -> [String] {
        var calls: [String] = []
        try db.run("SELECT DISTINCT call FROM qsos ORDER BY call") { calls.append($0.text(0)) }
        return calls
    }

    /// One contest session's contacts, in the order they were made.
    func contacts(inSession id: String) throws -> [Qso] {
        var found: [Qso] = []
        try db.run("SELECT data FROM qsos WHERE contest_session = ? ORDER BY date, time_on, created", [.text(id)]) {
            if let q = try? decoder.decode(Qso.self, from: $0.blob(0)) { found.append(q) }
        }
        return found
    }

    /// Totals over the operator's own contacts.
    func statistics(myCall: String? = nil) throws -> QsoStatistics {
        let mine = try all().filter { QsoOwnership.isPersonal($0, myCall: myCall) }
        let today = UtcTime.startOfDay(now())
        var s = QsoStatistics()
        var calls = Set<String>(), countries = Set<String>(), grids = Set<String>()
        for q in mine {
            calls.insert(q.callsign.uppercased())
            // The number settles which of a country's spellings is meant.
            if let n = q.displayDxcc, n > 0 {
                countries.insert(String(n))
            } else if let c = (q.station?.country ?? q.country)?.nonBlank, !"NON-DXCC".equalsIgnoringCase(c) {
                countries.insert(c.uppercased())
            }
            if let g = Maidenhead.workedSquare(q.station?.grid?.nonBlank ?? q.grid, call: q.callsign) { grids.insert(g) }
            if UtcTime.startOfDay(q.qsoDate) == today { s.qsosToday += 1 }
            if ConfirmationPolicy.lotw(q) { s.lotwConfirmed += 1 }
            if let b = q.band.nonBlank { s.byBand[b.lowercased(), default: 0] += 1 }
            if let m = q.mode.nonBlank { s.byMode[m.uppercased(), default: 0] += 1 }
        }
        s.totalQsos = mine.count
        s.uniqueCallsigns = calls.count
        s.uniqueCountries = countries.count
        s.uniqueGrids = grids.count
        return s
    }

    // MARK: Writing

    /// Stores a contact. Storing one whose id is already here returns the stored copy, so a retry
    /// after a lost answer cannot log the contact twice.
    @discardableResult func create(_ qso: Qso) throws -> Qso {
        try checkForeignWrites()
        var q = qso
        if q.id.isEmpty { q.id = Self.newId(at: now()) }
        (q.createdAt, q.updatedAt) = (now(), now())
        let (stored, isNew) = try db.transaction { () throws -> (Qso, Bool) in
            if let existing = try read(q.id) { return (existing, false) }
            return (try write(q), true)
        }
        if isNew { committed(.added([stored]), rows: [stored]) }
        return stored
    }

    /// Stores many contacts in one write: all of them, or on an error none. Ids already in the log
    /// are left as they are. Returns the contacts that were added.
    @discardableResult func createBulk(_ qsos: [Qso]) throws -> [Qso] {
        guard !qsos.isEmpty else { return [] }
        try checkForeignWrites()
        let stamp = now()
        let added = try db.transaction { () throws -> [Qso] in
            var added: [Qso] = []
            for var q in qsos {
                if q.id.isEmpty { q.id = Self.newId(at: stamp) } else if try contains(q.id) { continue }
                (q.createdAt, q.updatedAt) = (stamp, stamp)
                added.append(try write(q))
            }
            return added
        }
        if !added.isEmpty { committed(.added(added), rows: added) }
        return added
    }

    /// Adds the contacts that are not in the log yet, by `QsoIdentity`, in one write. Checking and
    /// adding are one step, so two programs reporting the same contact cannot both add it.
    @discardableResult func createNew(_ qsos: [Qso]) throws -> [Qso] {
        try checkForeignWrites()
        var seen = Set<String>()
        return try createBulk(qsos.filter { q in
            guard seen.insert(QsoIdentity.key(q)).inserted else { return false }
            return try find(callsign: q.callsign, at: q.qsoDate, band: q.band) == nil
        })
    }

    /// Puts these contacts in the place of the whole log, in one write: on an error the old log stays.
    func replaceAll(with qsos: [Qso]) throws {
        let stamp = now()
        try db.transaction {
            try db.run("DELETE FROM qsos")
            for var q in qsos {
                q.id = Self.newId(at: stamp)
                (q.createdAt, q.updatedAt) = (stamp, stamp)
                _ = try write(q)
            }
        }
        cache = nil
        ordered = nil
        changes.send(.reset)
    }

    /// Replaces a whole record. `bumpSyncState` marks a real edit: it moves `updatedAt`, and a QSO
    /// QRZ already has becomes `modified` so it goes up again. False if the id is not in the log.
    @discardableResult func update(_ qso: Qso, bumpSyncState: Bool = true) throws -> Bool {
        try updateMany([qso], bumpSyncState: bumpSyncState) == 1
    }

    @discardableResult func updateMany(_ qsos: [Qso], bumpSyncState: Bool) throws -> Int {
        var byId: [String: Qso] = [:]
        for q in qsos where !q.id.isEmpty { byId[q.id] = q }
        return try mutate(ids: qsos.map(\.id), bumpSyncState: bumpSyncState) { stored in
            guard var replacement = byId[stored.id] else { return false }
            replacement.createdAt = stored.createdAt
            stored = replacement
            return true
        }.count
    }

    /// Changes stored rows in one write. `change` gets each row as it is in the log at that moment
    /// and returns false to leave it alone. Returns the rows that were written; ids that are not in
    /// the log are skipped, and nothing is ever inserted.
    @discardableResult func mutate(
        ids: [String], bumpSyncState: Bool = false, _ change: (inout Qso) throws -> Bool
    ) throws -> [Qso] {
        guard !ids.isEmpty else { return [] }
        try checkForeignWrites()
        let written = try db.transaction { () throws -> [Qso] in
            var written: [Qso] = [], seen = Set<String>()
            for id in ids where !id.isEmpty && seen.insert(id).inserted {
                guard var q = try read(id), try change(&q) else { continue }
                q.id = id
                if bumpSyncState {
                    q.updatedAt = now()
                    if q.qrzSyncStatus == .synced { q.qrzSyncStatus = .modified }
                }
                written.append(try write(q))
            }
            return written
        }
        if !written.isEmpty { committed(.updated(written), rows: written) }
        return written
    }

    @discardableResult func mutate(
        _ id: String, bumpSyncState: Bool = false, _ change: (inout Qso) throws -> Bool
    ) throws -> Qso? {
        try mutate(ids: [id], bumpSyncState: bumpSyncState, change).first
    }

    @discardableResult func delete(_ id: String) throws -> Bool { try delete(ids: [id]) == 1 }

    @discardableResult func delete(ids: [String]) throws -> Int {
        try checkForeignWrites()
        let gone = try db.transaction { () throws -> [String] in
            try ids.filter {
                try db.run("DELETE FROM qsos WHERE id = ?", [.text($0)])
                return db.changes > 0
            }
        }
        if !gone.isEmpty { committed(.deleted(gone), removed: gone) }
        return gone.count
    }

    @discardableResult func deleteAll() throws -> Int {
        try db.run("DELETE FROM qsos")
        let n = db.changes
        cache = nil
        ordered = nil
        changes.send(.reset)
        return n
    }

    // MARK: Copies

    /// Writes a consistent copy of the log, taken while it stays open. The copy appears under its
    /// name only when it is complete. An existing file there is replaced. Returns how many contacts
    /// the copy holds, for checking it.
    @discardableResult func copy(to url: URL) throws -> Int {
        let fm = FileManager.default
        try PrivateFile.makeFolder(url.deletingLastPathComponent())
        // SQLite makes the copy with the default mode, so it is written where only this account can
        // reach it, made private, then renamed into place.
        let work = try PrivateFile.makeWorkFolder(in: url.deletingLastPathComponent())
        defer { try? fm.removeItem(at: work) }
        let partial = work.appending(path: "copy.sqlite")
        // Nothing else in this process writes between the count and the copy: this actor runs both.
        let count = try self.count()
        try db.run("VACUUM INTO ?", [.text(partial.path)])
        try PrivateFile.moveIntoPlace(partial, url)
        return count
    }

    /// Puts the contents of a copy made by `copy(to:)` in the place of the log, in one write, while the
    /// log stays open: on an error the log is as it was. The copy must be of this schema version.
    /// Returns how many contacts the log now holds.
    func restore(from url: URL) throws -> Int {
        try db.run("ATTACH DATABASE ? AS restored", [.text(url.path)])
        defer { try? db.execute("DETACH DATABASE restored") }
        let count = try db.transaction { () throws -> Int in
            let version = try db.scalar("PRAGMA restored.user_version")
            guard version == Self.schemaVersion else {
                throw SQLiteError(code: 1, message: "the copy is log version \(version); this version of Lyra restores only version \(Self.schemaVersion)")
            }
            // The copy may come from a shared folder: copy only real tables with the same columns,
            // by name, so a view or a reordered table cannot put anything else in the log.
            var copies: [String] = []
            for table in ["qsos", "documents"] {
                var kind = ""
                try db.run("SELECT type FROM restored.sqlite_schema WHERE name = ?", [.text(table)]) { kind = $0.text(0) }
                guard kind == "table" else {
                    throw SQLiteError(code: 1, message: "the copy's \(table) is not a table, so it is not a log Lyra wrote")
                }
                let live = try columns("main", table), theirs = try columns("restored", table)
                guard Set(live) == Set(theirs), live.count == theirs.count else {
                    throw SQLiteError(code: 1, message: "the copy's \(table) table has other columns than this log's")
                }
                let list = live.map { "\"\($0)\"" }.joined(separator: ", ")
                copies.append("DELETE FROM main.\(table); INSERT INTO main.\(table) (\(list)) SELECT \(list) FROM restored.\(table);")
            }
            try db.execute(copies.joined(separator: "\n"))
            return Int(try db.scalar("SELECT COUNT(*) FROM main.qsos"))
        }
        cache = nil
        ordered = nil
        changes.send(.reset)
        return count
    }

    /// A table's column names, in their order.
    private func columns(_ schema: String, _ table: String) throws -> [String] {
        var names: [String] = []
        try db.run("SELECT name FROM pragma_table_info(?, ?)", [.text(table), .text(schema)]) { names.append($0.text(0)) }
        return names
    }

    // MARK: Compacting

    /// Pages that deleted rows left empty; compacting gives them back to the disk.
    func freePageCount() throws -> Int { Int(try db.scalar("PRAGMA freelist_count")) }

    /// Rebuilds the file without its empty pages, then folds the write-ahead file into it so the
    /// file on disk shrinks now. VACUUM is all or nothing: on an error the log is as it was.
    /// Writes from elsewhere wait, as this actor runs one call at a time.
    func compact() throws {
        try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        try db.execute("VACUUM")
        try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Documents

    // Small records that belong with the log, such as contest sessions. One JSON value per
    // (kind, id).

    func putDocument<T: Encodable & Sendable>(_ value: T, kind: String, id: String) throws {
        try db.run("INSERT OR REPLACE INTO documents (kind, id, data) VALUES (?, ?, ?)",
                   [.text(kind), .text(id), .blob(try encoder.encode(value))])
    }

    func document<T: Decodable & Sendable>(_ type: T.Type, kind: String, id: String) throws -> T? {
        var data: Data?
        try db.run("SELECT data FROM documents WHERE kind = ? AND id = ?", [.text(kind), .text(id)]) { data = $0.blob(0) }
        return try data.map { try decoder.decode(T.self, from: $0) }
    }

    func documents<T: Decodable & Sendable>(_ type: T.Type, kind: String) throws -> [T] {
        var found: [T] = []
        try db.run("SELECT data FROM documents WHERE kind = ? ORDER BY id", [.text(kind)]) {
            found.append(try decoder.decode(T.self, from: $0.blob(0)))
        }
        return found
    }

    @discardableResult func deleteDocument(kind: String, id: String) throws -> Bool {
        try db.run("DELETE FROM documents WHERE kind = ? AND id = ?", [.text(kind), .text(id)])
        return db.changes > 0
    }

    /// The plan SQLite picks for a query, so tests can pin that a page walks the index.
    func queryPlan(_ sql: String) throws -> String {
        var lines: [String] = []
        try db.run("EXPLAIN QUERY PLAN " + sql) { lines.append($0.text(3)) }
        return lines.joined(separator: "\n")
    }
}
