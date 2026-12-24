import Foundation
import Testing
@testable import Observatory

/// A backup can sit in a shared folder, so the restore copies only real tables with the log's own
/// columns, by name.
struct RestoreSchemaTests {
    let folder = LoggerTest.temporaryFolder()

    func filled() async throws -> QsoStore {
        let s = try LoggerTest.store()
        for i in 0..<4 { try await s.create(LoggerTest.qso("K\(i)ABC", date: UtcTime.make(2026, 1, 1, 0, i))) }
        return s
    }

    /// A real copy of `store`, then `rework` run on it.
    func copy(of store: QsoStore, _ rework: String) async throws -> URL {
        let url = folder.appending(path: "planted.sqlite")
        try await store.copy(to: url)
        let db = try SQLiteConnection(path: url.path)
        try db.execute(rework)
        db.close()
        return url
    }

    @Test func aBackupWhoseQsosIsAViewIsRefused() async throws {
        let store = try await filled()
        let before = try await store.all()
        let url = try await copy(of: store, """
            ALTER TABLE qsos RENAME TO real_qsos;
            CREATE VIEW qsos AS SELECT * FROM real_qsos;
            """)
        await #expect(throws: SQLiteError.self) { try await store.restore(from: url) }
        #expect(try await store.all() == before)
    }

    @Test func aBackupWhoseDocumentsIsAViewIsRefused() async throws {
        let store = try await filled()
        let url = try await copy(of: store, """
            DROP TABLE documents;
            CREATE VIEW documents AS SELECT 'k' AS kind, 'i' AS id, x'00' AS data;
            """)
        await #expect(throws: SQLiteError.self) { try await store.restore(from: url) }
    }

    @Test func aBackupWithReorderedColumnsRestoresByName() async throws {
        let source = try await filled()
        let expected = try await source.all()
        let url = try await copy(of: source, """
            CREATE TABLE q2 (data BLOB NOT NULL, qrz_status TEXT NOT NULL, created INTEGER NOT NULL, contest_session TEXT,
                dxcc INTEGER, mode TEXT NOT NULL, band TEXT NOT NULL, name TEXT, call TEXT NOT NULL, time_on TEXT NOT NULL,
                date INTEGER NOT NULL, id TEXT PRIMARY KEY NOT NULL) WITHOUT ROWID;
            INSERT INTO q2 (id, date, time_on, call, name, band, mode, dxcc, contest_session, created, qrz_status, data)
                SELECT id, date, time_on, call, name, band, mode, dxcc, contest_session, created, qrz_status, data FROM qsos;
            DROP TABLE qsos;
            ALTER TABLE q2 RENAME TO qsos;
            """)
        let store = try LoggerTest.store()
        #expect(try await store.restore(from: url) == expected.count)
        #expect(try await store.all() == expected)
    }

    @Test func aBackupWithAnExtraColumnIsRefused() async throws {
        let store = try await filled()
        let before = try await store.all()
        let url = try await copy(of: store, "ALTER TABLE qsos ADD COLUMN extra TEXT")
        await #expect(throws: SQLiteError.self) { try await store.restore(from: url) }
        #expect(try await store.all() == before)
    }
}
