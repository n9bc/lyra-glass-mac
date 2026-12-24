import Foundation
import Testing
@testable import Observatory

/// Ported from BackupScheduleTests and BackupStateStoreTests.
struct BackupScheduleTests {
    static let now = UtcTime.make(2026, 6, 10, 12)

    @Test(arguments: [("daily", 1.0), ("weekly", 7.0)])
    func nextDueCountsFromTheLastRun(interval: String, days: Double) {
        let last = Self.now - 7200
        #expect(BackupSchedule.nextDue(interval, lastRun: last) == last + days * 86_400)
    }

    @Test func dueTimes() {
        #expect(BackupSchedule.nextDue("onExit", lastRun: Self.now) == nil)
        #expect(BackupSchedule.nextDue("daily", lastRun: nil) == nil)
        #expect(BackupSchedule.isDue("daily", lastRun: nil, now: Self.now))
        #expect(!BackupSchedule.isDue("daily", lastRun: Self.now - 23 * 3600, now: Self.now))
        #expect(BackupSchedule.isDue("daily", lastRun: Self.now - 25 * 3600, now: Self.now))
        #expect(!BackupSchedule.isDue("onExit", lastRun: nil, now: Self.now), "on exit never runs from the timer")
        #expect(BackupSchedule.isDue("bogus", lastRun: Self.now - 25 * 3600, now: Self.now), "unknown is daily")
    }

    @Test func stateRoundTripsAndAMissingOrDamagedFileIsNoHistory() throws {
        let url = LoggerTest.temporaryFolder().appending(path: "backup-state.json")
        let store = BackupStateStore(url: url)
        #expect(store.load() == BackupState())
        let s = BackupState(lastRun: UtcTime.make(2026, 6, 10, 3), ok: true, message: "Wrote log.sqlite", folder: "/x/Lyra-2026-06-10_030000")
        store.save(s)
        #expect(BackupStateStore(url: url).load() == s)
        try Data("{ not json".utf8).write(to: url)
        #expect(store.load().lastRun == nil)
    }
}

/// Ported from BackupRunnerTests, with a real log copied by the store.
struct BackupRunnerTests {
    let root = LoggerTest.temporaryFolder()
    var dest: URL { root.appending(path: "backups") }
    var state: BackupStateStore { BackupStateStore(url: root.appending(path: "backup-state.json")) }

    static func filledStore(_ n: Int = 3) async throws -> QsoStore {
        let s = try LoggerTest.store()
        for i in 0..<n { try await s.create(LoggerTest.qso("K\(i)ABC", date: UtcTime.make(2026, 1, 1, 0, i))) }
        return s
    }

    func runner(store: QsoStore? = nil, retention: Int = 10, now: Date = Date(),
                copy: (@Sendable (URL) async throws -> Int)? = nil,
                adif: @escaping @Sendable () async throws -> String = { "<EOH>\n<CALL:4>W1AW <EOR>" }) async throws -> BackupRunner {
        let store = if let store { store } else { try await Self.filledStore() }
        return BackupRunner(destination: dest, retention: retention, state: state,
                            copyLog: copy ?? { try await store.copy(to: $0) }, exportAdif: adif,
                            settingsJson: { try LoggerSettingsStore.encode(LoggerSettings()) }, now: { now })
    }

    func folders() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dest.path).sorted() }
    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func writesACheckedLogCopyTheAdifAndTheSettingsIntoATimedFolder() async throws {
        let r = try await runner(now: UtcTime.make(2026, 3, 4, 5, 6, 7)).run()
        #expect(r.ok, "\(r.message)")
        #expect(try folders() == ["Lyra-2026-03-04_050607"])
        #expect(try LogFileCheck.contacts(in: r.folder.appending(path: "log.sqlite"), thorough: true) == 3)
        #expect(try String(contentsOf: r.folder.appending(path: "log.adi"), encoding: .utf8).contains("W1AW"))
        #expect(exists(r.folder.appending(path: "settings.json")))
        #expect(state.load().ok == true && state.load().lastRun == UtcTime.make(2026, 3, 4, 5, 6, 7))
    }

    @Test func aFailedAdifStillKeepsTheLogCopy() async throws {
        let r = try await runner(adif: { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "boom"]) }).run()
        #expect(r.ok, "partial success is success")
        #expect(r.message.contains("boom"))
        #expect(exists(r.folder.appending(path: "log.sqlite")))
    }

    @Test func aCopyThatFailsItsCheckIsRemovedAndReported() async throws {
        // The copy says it holds a different number of contacts than it does.
        let store = try await Self.filledStore()
        let r = try await runner(store: store, copy: { try await store.copy(to: $0) + 1 }).run()
        #expect(r.ok)
        #expect(r.message.contains("failed its check"))
        #expect(!exists(r.folder.appending(path: "log.sqlite")))
        #expect(exists(r.folder.appending(path: "log.adi")))
    }

    @Test func aFailedCopyLeavesNoLogFileBehind() async throws {
        let r = try await runner(copy: { _ in throw CocoaError(.fileWriteOutOfSpace) }).run()
        #expect(r.ok)
        #expect(r.message.contains("log:"))
        #expect(!exists(r.folder.appending(path: "log.sqlite")))
    }

    @Test func nothingWrittenIsAFailureThatPrunesNothing() async throws {
        let old = dest.appending(path: "Lyra-2026-01-01_000000")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let r = try await runner(retention: 1, copy: { _ in throw CocoaError(.fileWriteOutOfSpace) },
                                 adif: { throw CocoaError(.fileWriteUnknown) }).run()
        #expect(!r.ok)
        #expect(exists(old))
        #expect(!exists(r.folder.appending(path: "settings.json")), "settings alone are not a backup")
        #expect(state.load().ok == false)
    }

    @Test func anUncreatableDestinationIsAFailure() async throws {
        let blocker = root.appending(path: "file")
        try Data("x".utf8).write(to: blocker)
        let store = try await Self.filledStore()
        let r = await BackupRunner(destination: blocker.appending(path: "impossible"), retention: 10, state: state,
                                   copyLog: { try await store.copy(to: $0) }, exportAdif: { "" }, settingsJson: { Data() }).run()
        #expect(!r.ok)
    }

    @Test func prunesTheOldestBeyondRetentionAndNothingElse() async throws {
        let names = ["Lyra-2026-01-01_000000", "Lyra-2026-01-02_000000", "Lyra-2026-01-02_000000-2", "Lyra-my-notes", "other"]
        for n in names { try FileManager.default.createDirectory(at: dest.appending(path: n), withIntermediateDirectories: true) }
        let r = try await runner(retention: 3, now: UtcTime.make(2026, 2, 1)).run()
        #expect(r.message.contains("removed 1 old backup"))
        #expect(try folders() == ["Lyra-2026-01-02_000000", "Lyra-2026-01-02_000000-2", "Lyra-2026-02-01_000000", "Lyra-my-notes", "other"])
    }

    @Test func twoBackupsInOneSecondKeepBoth() async throws {
        let r = try await runner(now: UtcTime.make(2026, 3, 4, 5, 6, 7))
        let a = await r.run(), b = await r.run()
        #expect(a.folder != b.folder)
        #expect(b.folder.lastPathComponent == "Lyra-2026-03-04_050607-2")
        #expect(exists(a.folder.appending(path: "log.sqlite")) && exists(b.folder.appending(path: "log.sqlite")))
    }

    @Test(arguments: [
        ("Lyra-2026-01-01_093015", true), ("Lyra-2026-01-01_093015-12", true),
        ("Lyra-2026-01-01_0930", false), ("Lyra-2026-01-01_093015-1", false), ("Lyra-my-notes", false),
        ("Lyra-2026-01-01", false), ("log.sqlite", false), ("Lyra-2026-01-01_093015-x", false),
    ])
    func knowsItsOwnFolderNames(name: String, ours: Bool) {
        #expect((BackupRunner.folderTime(name) != nil) == ours)
    }
}

/// Ported from BackupServiceTests, RestorableBackupsTests and LogRestoreTests.
struct BackupServiceTests {
    let paths = LoggerPaths(root: LoggerTest.temporaryFolder())

    func service(_ store: QsoStore, settings: LoggerSettingsStore = LoggerSettingsStore(url: nil),
                 now: @escaping @Sendable () -> Date = { Date() }) -> BackupService {
        BackupService(store: store, settings: settings, paths: paths, stationCallsign: { "N0CALL" }, now: now)
    }

    static func ids(_ store: QsoStore) async throws -> [String] { try await store.all().map(\.id).sorted() }

    @Test func statusDefaultsToOffDailyBesideTheLog() async throws {
        let s = await service(try LoggerTest.store()).status()
        #expect(!s.enabled && s.interval == "daily" && s.destination == paths.backups && s.last.lastRun == nil)
    }

    @Test func aManualBackupShowsInTheStatus() async throws {
        let svc = service(try await BackupRunnerTests.filledStore())
        let finished = svc.finished.stream()
        let r = await svc.runNow()
        #expect(r.ok, "\(r.message)")
        #expect(r.folder.deletingLastPathComponent().standardizedFileURL == paths.backups.standardizedFileURL)
        let s = await svc.status()
        #expect(s.last.ok == true && s.nextDue != nil)
        var it = finished.makeAsyncIterator()
        #expect(await it.next() == r)
    }

    @Test func theTimerRunsOnlyWhenOnAndDue() async throws {
        let settings = LoggerSettingsStore(url: nil)
        let clock = TestClock()
        let svc = service(try await BackupRunnerTests.filledStore(), settings: settings, now: clock.read)
        await svc.tick()
        #expect(await svc.status().last.lastRun == nil, "off")
        try settings.update { $0.backup.enabled = true }
        await svc.tick()
        #expect(await svc.status().last.lastRun == clock.now, "on with no history runs at once")
        clock.advance(3600)
        await svc.tick()
        #expect(await svc.status().last.lastRun == clock.now - 3600, "not due again yet")
        try settings.update { $0.backup.interval = "onExit" }
        clock.advance(86_400 * 3)
        await svc.tick()
        #expect(await svc.status().last.lastRun == clock.now - 3600 - 86_400 * 3)
        #expect(await svc.runOnExit()?.ok == true)
    }

    @Test func theDestinationInTheSettingsIsUsed() async throws {
        let settings = LoggerSettingsStore(url: nil)
        let custom = paths.root.appending(path: "elsewhere")
        try settings.update { $0.backup.destination = custom.path }
        let r = await service(try await BackupRunnerTests.filledStore(), settings: settings).runNow()
        #expect(r.folder.path.hasPrefix(custom.path))
    }

    @Test func aBackupHoldsTheSettingsButNoSecret() async throws {
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.lookup.qrzUsername = "n0call" }
        let secrets = MemorySecretStore([.qrzPassword: "sk-test-000-backup"])
        #expect(secrets.read(.qrzPassword) != nil)
        let r = await service(try await BackupRunnerTests.filledStore(), settings: settings).runNow()
        let folder = try FileManager.default.contentsOfDirectory(atPath: r.folder.path)
        var text = ""
        for name in folder { text += (try? String(contentsOf: r.folder.appending(path: name), encoding: .isoLatin1)) ?? "" }
        #expect(text.contains("n0call"))
        #expect(!text.contains("sk-test-000"))
    }

    // MARK: Listing

    @Test func listsBackupsAndSafetyCopiesNewestFirstWithTheirCounts() async throws {
        let store = try await BackupRunnerTests.filledStore(2)
        let clock = TestClock(UtcTime.make(2026, 1, 2, 3, 4, 5))
        let svc = service(store, now: clock.read)
        let older = await svc.runNow()
        try await store.create(LoggerTest.qso("K9ZZZ"))
        clock.advance(86_400)
        let repair = try await svc.safetyCopy(.beforeRepair)
        clock.advance(86_400)
        let newer = await svc.runNow()
        try FileManager.default.createDirectory(at: paths.backups.appending(path: "unrelated"), withIntermediateDirectories: true)
        try await store.copy(to: paths.backups.appending(path: "unrelated/x.sqlite"))

        let list = await svc.restorable()
        #expect(list.map(\.url.lastPathComponent) == ["log.sqlite", repair.lastPathComponent, "log.sqlite"])
        #expect(list.first?.url.deletingLastPathComponent().lastPathComponent == newer.folder.lastPathComponent)
        #expect(list.last?.url.deletingLastPathComponent().lastPathComponent == older.folder.lastPathComponent)
        #expect(list.map(\.kind) == [.backup, .beforeRepair, .backup])
        #expect(list.map(\.contacts) == [3, 3, 2])
        #expect(list.last?.created == UtcTime.make(2026, 1, 2, 3, 4, 5))
        #expect(list.allSatisfy { $0.problem == nil && $0.size > 0 })
    }

    @Test func anUnreadableFileIsListedWithItsProblem() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let svc = service(store)
        _ = await svc.runNow()
        let bad = paths.backups.appending(path: "Lyra-2026-02-02_030405/log.sqlite")
        try FileManager.default.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 100).write(to: bad)
        let list = await svc.restorable()
        #expect(list.count == 2)
        let entry = try #require(list.first { $0.url.standardizedFileURL == bad.standardizedFileURL })
        #expect(entry.contacts == nil && entry.problem?.contains("can't be read") == true)
    }

    @Test func nothingToListIsEmpty() async throws {
        #expect(await service(try LoggerTest.store()).restorable().isEmpty)
    }

    // MARK: Restoring

    @Test func aRestoreMakesTheLogEqualTheBackupAndSavesWhatItReplaced() async throws {
        let store = try await BackupRunnerTests.filledStore(40)
        let svc = service(store)
        let backup = await svc.runNow().folder.appending(path: "log.sqlite")
        let backedUp = try await Self.ids(store)
        for i in 0..<15 { try await store.create(LoggerTest.qso("N\(i)NEW", date: UtcTime.make(2026, 2, 1, 0, i))) }
        try await store.delete(ids: Array(backedUp.prefix(10)))
        let before = try await Self.ids(store)
        let changes = store.changes.stream()

        let r = await svc.restore(backup)

        #expect(r.ok, "\(r.message)")
        #expect((r.contactsBefore, r.contactsAfter) == (before.count, backedUp.count))
        #expect(try await Self.ids(store) == backedUp)
        var it = changes.makeAsyncIterator()
        if case .reset = await it.next() {} else { Issue.record("the restore was not announced") }
        let safety = try #require(r.safetyCopy)
        #expect(safety.lastPathComponent.hasPrefix("before-restore-"))
        let saved = try QsoStore(url: safety)
        #expect(try await Self.ids(saved) == before)
        await saved.close()
        // The log keeps working, and the backup itself is untouched.
        try await store.create(LoggerTest.qso("K7777A"))
        #expect(try await store.count() == backedUp.count + 1)
        #expect(try LogFileCheck.contacts(in: backup, thorough: true) == backedUp.count)
        #expect(await svc.restorable().contains { $0.kind == .beforeRestore })
    }

    @Test func aRestoreWorksOnALogKeptOnDisk() async throws {
        let store = try QsoStore(url: paths.log)
        for i in 0..<5 { try await store.create(LoggerTest.qso("K\(i)A", date: UtcTime.make(2026, 1, 1, 0, i))) }
        let svc = service(store)
        let backup = await svc.runNow().folder.appending(path: "log.sqlite")
        try await store.deleteAll()
        #expect(await svc.restore(backup).ok)
        await store.close()
        let reopened = try QsoStore(url: paths.log)
        #expect(try await reopened.count() == 5)
    }

    func assertRefused(_ svc: BackupService, _ store: QsoStore, _ url: URL, saying text: String) async throws {
        let before = try await Self.ids(store)
        let r = await svc.restore(url)
        #expect(!r.ok)
        #expect(r.message.contains(text), "\(r.message)")
        #expect(try await Self.ids(store) == before)
        #expect(r.safetyCopy == nil)
        #expect(await !svc.restorable().contains { $0.kind == .beforeRestore }, "nothing was replaced, so no copy was needed")
    }

    @Test func aBackupFromANewerLyraIsRefused() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let svc = service(store)
        let backup = await svc.runNow().folder.appending(path: "log.sqlite")
        let other = try SQLiteConnection(path: backup.path)
        try other.execute("PRAGMA user_version = 9")
        other.close()
        #expect(await svc.restorable().first?.problem?.contains("newer version") == true)
        try await assertRefused(svc, store, backup, saying: "newer version")
    }

    @Test func aBackupOlderThanSupportedIsRefused() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let svc = service(store)
        let backup = await svc.runNow().folder.appending(path: "log.sqlite")
        let other = try SQLiteConnection(path: backup.path)
        try other.execute("PRAGMA user_version = 0")
        other.close()
        try await assertRefused(svc, store, backup, saying: "can't be restored")
    }

    @Test func garbageIsRefused() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let svc = service(store)
        let garbage = paths.backups.appending(path: "Lyra-2025-05-05_050505/log.sqlite")
        try FileManager.default.createDirectory(at: garbage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: garbage)
        try await assertRefused(svc, store, garbage, saying: "can't be restored")
    }

    @Test func aBackupWithDamagedPagesIsRefused() async throws {
        let store = try await BackupRunnerTests.filledStore(400)
        let svc = service(store)
        let backup = await svc.runNow().folder.appending(path: "log.sqlite")
        // The header and schema still read, so it lists, but a run of pages is zeroed.
        let handle = try FileHandle(forWritingTo: backup)
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: size / 2)
        try handle.write(contentsOf: Data(count: 4096 * 8))
        try handle.close()
        try await assertRefused(svc, store, backup, saying: "can't be restored")
    }

    @Test func onlyAListedFileCanBeRestored() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let svc = service(store)
        let stranger = paths.root.appending(path: "elsewhere/other.sqlite")
        try await store.copy(to: stranger)
        try await assertRefused(svc, store, stranger, saying: "isn't one of the backups listed")
        let sneaky = paths.backups.appending(path: "Lyra-2026-01-02_030405/../../elsewhere/other.sqlite")
        try await assertRefused(svc, store, sneaky, saying: "isn't one of the backups listed")
    }

    @Test func noSafetyCopyMeansNoRestore() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let svc = service(store)
        let backup = await svc.runNow().folder.appending(path: "log.sqlite")
        try await store.create(LoggerTest.qso("K9NEW"))
        let before = try await Self.ids(store)
        // Backups is no longer a folder, so the copy of the present log cannot be made.
        let fm = FileManager.default
        let moved = paths.root.appending(path: "moved")
        try fm.moveItem(at: paths.backups, to: moved)
        try Data("x".utf8).write(to: paths.backups)
        defer { try? fm.removeItem(at: paths.backups); try? fm.moveItem(at: moved, to: paths.backups) }
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.backup.destination = moved.path }
        let r = await service(store, settings: settings).restore(moved.appending(path: backup.deletingLastPathComponent().lastPathComponent + "/log.sqlite"))
        #expect(!r.ok)
        #expect(r.message.contains("nothing was restored"), "\(r.message)")
        #expect(try await Self.ids(store) == before)
    }

    @Test func safetyCopiesAreCheckedAndPrunedToTheirRetention() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let clock = TestClock()
        let svc = service(store, now: clock.read)
        for _ in 0..<(BackupService.safetyRetention + 2) {
            try await svc.safetyCopy(.beforeRepair)
            clock.advance(1)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: paths.backups.path).filter { $0.hasPrefix("before-repair-") }
        #expect(names.count == BackupService.safetyRetention)
    }

    @Test func safetyCopyNames() {
        #expect(BackupService.safetyCopy("before-restore-20260301-080000-2.sqlite")?.kind == .beforeRestore)
        #expect(BackupService.safetyCopy("before-import-20260215-120000.sqlite")?.created == UtcTime.make(2026, 2, 15, 12))
        #expect(BackupService.safetyCopy("before-import-20260215.sqlite") == nil)
        #expect(BackupService.safetyCopy(".abc.partial") == nil)
        #expect(BackupService.safetyCopy("before-repair-20260215-120000.adi") == nil)
    }
}
