import Foundation
import Testing
@testable import Observatory

/// Ported in spirit from LogRepairTests: a log that will not open is set aside whole, an empty log
/// is started, and a backup or a recovery can take its place. The C# diagnosis-then-confirm flow,
/// LiteDB's invalid-file mark and the field client have no counterpart here.
struct LogRescueTests {
    let paths = LoggerPaths(root: LoggerTest.temporaryFolder())

    static func bulky(_ i: Int) -> Qso { LogCompactionTests.bulky(i) }

    /// A closed log of `n` bulky contacts on disk; returns what it held.
    func writeLog(_ n: Int) async throws -> [Qso] {
        let store = try QsoStore(url: paths.log)
        try await store.createBulk((0..<n).map(Self.bulky))
        let all = try await store.all()
        await store.close()
        return all
    }

    func bytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    /// Zeroes one page in the middle, as a torn write would.
    func tearAPage() throws {
        var data = try bytes(paths.log)
        let page = 4096, at = (data.count / page / 2) * page
        data.replaceSubrange(at..<(at + page), with: Data(count: page))
        try data.write(to: paths.log)
    }

    func service(_ store: QsoStore) -> BackupService {
        BackupService(store: store, settings: LoggerSettingsStore(url: nil), paths: paths)
    }

    @Test func aHealthyLogOpensAsBefore() async throws {
        let held = try await writeLog(5)
        let (store, damaged) = try LogOpening.open(paths.log)
        #expect(damaged == nil)
        #expect(try await store.all() == held)
        #expect(!FileManager.default.fileExists(atPath: LogOpening.damagedFolder(near: paths.log).path))
    }

    @Test func aNewLogStillStartsEmpty() async throws {
        let (store, damaged) = try LogOpening.open(paths.log)
        let n = try await store.count()
        #expect(damaged == nil && n == 0)
    }

    @Test func aFileThatIsNotALogIsSetAsideByteForByteAndAnEmptyLogOpens() async throws {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        let junk = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try junk.write(to: paths.log)

        let (store, damaged) = try LogOpening.open(paths.log)

        let moved = try #require(damaged)
        #expect(try bytes(moved.file) == junk, "kept whole")
        #expect(moved.file.deletingLastPathComponent().deletingLastPathComponent() == LogOpening.damagedFolder(near: paths.log))
        #expect(try PrivateFileTests.mode(moved.file.deletingLastPathComponent()) == 0o700)
        #expect(try await store.count() == 0)
        try await store.create(Self.bulky(1))
        #expect(LogOpening.pending(near: paths.log) == moved, "remembered across a restart until settled")
    }

    @Test func aLogThatFailsItsCheckIsSetAsideWithItsWriteAheadFile() async throws {
        _ = try await writeLog(300)
        try tearAPage()
        let torn = try bytes(paths.log)
        try Data("wal".utf8).write(to: URL(filePath: paths.log.path + "-wal"))
        if case .fine = try LogOpening.check(paths.log) { Issue.record("a torn page passed the check") }

        let (store, damaged) = try LogOpening.open(paths.log)

        let moved = try #require(damaged)
        #expect(try bytes(moved.file) == torn)
        #expect(FileManager.default.fileExists(atPath: moved.file.path + "-wal"))
        #expect(try await store.count() == 0)
    }

    @Test func aLogFromANewerLyraIsNotMoved() async throws {
        _ = try await writeLog(3)
        let db = try SQLiteConnection(path: paths.log.path)
        try db.execute("PRAGMA user_version = 99")
        db.close()
        #expect(throws: SQLiteError.self) { try LogOpening.open(paths.log) }
        #expect(FileManager.default.fileExists(atPath: paths.log.path))
        #expect(!FileManager.default.fileExists(atPath: LogOpening.damagedFolder(near: paths.log).path))
    }

    @Test func aLogLyraMayNotOpenIsNotMoved() async throws {
        _ = try await writeLog(3)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: paths.log.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.log.path) }
        #expect(throws: (any Error).self) { try LogOpening.open(paths.log) }
        #expect(FileManager.default.fileExists(atPath: paths.log.path))
        #expect(!FileManager.default.fileExists(atPath: LogOpening.damagedFolder(near: paths.log).path))
    }

    @Test func recoveryKeepsEveryContactOffTheTornPageAndTheOnesLoggedSince() async throws {
        let held = try await writeLog(300)
        try tearAPage()
        let torn = try bytes(paths.log)
        let (store, damaged) = try LogOpening.open(paths.log)
        let moved = try #require(damaged)
        let since = try await store.create(Self.bulky(5000))
        let svc = service(store)

        let r = await svc.rescueByRecovery()

        #expect(r.ok, "\(r.message)")
        let now = try await store.all()
        let recovered = now.filter { $0.callsign != since.callsign }
        // The torn page may hold contacts or only index entries, which the other indexes cover.
        #expect(recovered.count > 200 && recovered.count <= 300, "at most the torn page's contacts are lost: \(recovered.count)")
        let original = Dictionary(uniqueKeysWithValues: held.map { ($0.id, $0) })
        #expect(recovered.allSatisfy { original[$0.id] == $0 }, "each recovered contact is as it was")
        #expect(now.contains { $0.callsign == since.callsign }, "the contact logged since is kept")
        if recovered.count == 300 { #expect(!r.message.contains("could not be read"), "\(r.message)") }
        #expect(try bytes(moved.file) == torn, "the damaged file is untouched")
        #expect(await svc.damagedLog() == nil, "settled")
    }

    @Test func aFileWithNothingReadableOffersABackupInstead() async throws {
        // A log, backed up, then its first pages lost.
        let store0 = try QsoStore(url: paths.log)
        try await store0.createBulk((0..<30).map(Self.bulky))
        let backup = await service(store0).runNow()
        #expect(backup.ok)
        await store0.close()
        try Data(count: 4096 * 3).write(to: paths.log)

        let (store, damaged) = try LogOpening.open(paths.log)
        #expect(damaged != nil)
        let svc = service(store)
        try await store.create(Self.bulky(777))

        let recovery = await svc.rescueByRecovery()
        #expect(!recovery.ok && recovery.message.contains("Restore a backup"), "\(recovery.message)")
        #expect(await svc.damagedLog() != nil, "still waiting")

        #expect(await svc.newestGoodBackup()?.contacts == 30)
        let r = await svc.rescueFromBackup()
        #expect(r.ok, "\(r.message)")
        #expect(try await store.count() == 31, "the backup plus the contact logged since")
        #expect(r.message.contains("The 1 logged since are kept"), "\(r.message)")
        #expect(await svc.damagedLog() == nil)
    }

    @Test func keepingTheNewLogSettlesIt() async throws {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        try Data(count: 9000).write(to: paths.log)
        let (store, damaged) = try LogOpening.open(paths.log)
        let svc = service(store)
        try await svc.keepNewLog()
        #expect(await svc.damagedLog() == nil)
        #expect(FileManager.default.fileExists(atPath: try #require(damaged).file.path), "the damaged log stays on disk")
    }
}
