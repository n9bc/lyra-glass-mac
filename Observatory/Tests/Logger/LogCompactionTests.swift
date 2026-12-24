import Foundation
import Testing
@testable import Observatory

/// Ported from LogCompactionTests: compacting a real log file on disk. The C# rebuild-and-swap
/// steps, the maintenance pause and the field-client case have no counterpart here: SQLite's
/// VACUUM is one transaction on the open log, and writes wait on the store's actor.
struct LogCompactionTests {
    let paths = LoggerPaths(root: LoggerTest.temporaryFolder())

    func service(_ store: QsoStore) -> BackupService {
        BackupService(store: store, settings: LoggerSettingsStore(url: nil), paths: paths)
    }

    static func bulky(_ i: Int) -> Qso {
        LoggerTest.qso("K\(i)ABC", date: UtcTime.make(2026, 1, 1).addingTimeInterval(Double(i) * 60)) {
            $0.comment = String(repeating: "x", count: 600)
        }
    }

    /// 3,000 bulky contacts written, 2,800 of them deleted: most of the file is empty pages.
    func bloatedLog() async throws -> QsoStore {
        let store = try QsoStore(url: paths.log)
        let rows = try await store.createBulk((0..<3000).map(Self.bulky))
        try await store.putDocument(["k": "v"], kind: "test", id: "one")
        try await store.delete(ids: rows.dropFirst(200).map(\.id))
        return store
    }

    func onDisk() -> Int64 {
        [paths.log.path, paths.log.path + "-wal"].reduce(0) {
            $0 + ((try? FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int64) ?? 0)
        }
    }

    @Test func compactingShrinksTheFileAndKeepsEveryContactAndTheSchema() async throws {
        let store = try await bloatedLog()
        let before = try await store.all()
        let sizeBefore = onDisk()

        let r = await service(store).compact()

        #expect(r.ok, "\(r.message)")
        #expect(r.sizeBefore == sizeBefore)
        #expect(r.sizeAfter < sizeBefore / 2, "most of the log was deleted")
        #expect(r.sizeAfter == onDisk())
        #expect(r.message.contains("Compacted the log from"), "\(r.message)")
        #expect(try await store.all() == before, "every contact reads back identical")
        #expect(try await store.document([String: String].self, kind: "test", id: "one") == ["k": "v"])
        #expect(try await store.freePageCount() == 0)
        let safety = try #require(r.safetyCopy)
        #expect(safety.lastPathComponent.hasPrefix("before-compact-"))
        #expect(try LogFileCheck.contacts(in: safety, thorough: true) == 200)
        // The log is still a log of this version, and it takes new contacts.
        try await store.create(Self.bulky(9999))
        #expect(try await store.count() == 201)
        await store.close()
        #expect(try LogFileCheck.contacts(in: paths.log, thorough: true) == 201)
    }

    @Test func contactsLoggedWhileCompactingAllLand() async throws {
        let store = try await bloatedLog()
        let svc = service(store)
        async let compacted = svc.compact()
        for i in 0..<40 { try await store.create(Self.bulky(10_000 + i)) }
        #expect(await compacted.ok)
        #expect(try await store.count() == 240)
    }

    @Test func aLogWithNothingToGiveBackIsLeftAlone() async throws {
        let store = try QsoStore(url: paths.log)
        try await store.createBulk((0..<20).map(Self.bulky))
        let r = await service(store).compact()
        #expect(r.ok, "\(r.message)")
        #expect(r.message.contains("already as small as it gets"), "\(r.message)")
        #expect(r.safetyCopy == nil, "nothing was going to change, so no copy was needed")
        #expect(try await store.count() == 20)
    }

    @Test func noCheckedSafetyCopyMeansNoCompaction() async throws {
        let store = try await bloatedLog()
        // A file where the Backups folder would go: the copy cannot be written.
        try Data("in the way".utf8).write(to: paths.backups)
        let free = try await store.freePageCount()

        let r = await service(store).compact()

        #expect(!r.ok)
        #expect(r.message.contains("Nothing was changed"), "\(r.message)")
        #expect(try await store.freePageCount() == free)
    }

    @Test(arguments: ["an import", "a restore"])
    func notWhileAnotherJobRuns(job: String) async throws {
        let store = try await bloatedLog()
        let token = try store.jobs.begin(job)
        let free = try await store.freePageCount()

        let r = await service(store).compact()

        #expect(!r.ok)
        #expect(r.message.contains("Not while \(job) is running"), "\(r.message)")
        #expect(try await store.freePageCount() == free)
        #expect(!FileManager.default.fileExists(atPath: paths.backups.path), "no copy was taken either")
        store.jobs.end(token)
        #expect(await service(store).compact().ok)
    }

    @Test func anImportHoldsOffCompaction() async throws {
        let store = try LoggerTest.store()
        let seen = Locked<String?>(nil)
        let adif = "<EOH>\n<CALL:4>W1AW <QSO_DATE:8>20260101 <TIME_ON:4>1200 <BAND:3>20m <MODE:3>SSB <EOR>\n"
        _ = try await AdifImporter(store: store).run(Data(adif.utf8)) { _ in seen.withLock { $0 = store.jobs.current } }
        #expect(seen.withLock { $0 } == "an import")
        #expect(store.jobs.current == nil, "the import let go when it finished")
    }

    @Test func aRestoreRunsAloneToo() async throws {
        let store = try await bloatedLog()
        let svc = service(store)
        let backup = await svc.runNow().folder.appending(path: BackupRunner.logName)
        let token = try store.jobs.begin("an import")
        let r = await svc.restore(backup)
        #expect(!r.ok && r.message.contains("Not while an import is running"), "\(r.message)")
        store.jobs.end(token)
    }

    @Test func jobsThatRunAloneRefuseEachOther() throws {
        let jobs = LogJobs()
        let a = try jobs.begin("compacting the log", alone: true)
        #expect(throws: LogJobs.Busy(running: "compacting the log")) { try jobs.begin("a restore", alone: true) }
        let b = try jobs.begin("an import")
        jobs.end(a)
        #expect(throws: LogJobs.Busy(running: "an import")) { try jobs.begin("a restore", alone: true) }
        jobs.end(b)
        #expect(jobs.current == nil)
    }
}
