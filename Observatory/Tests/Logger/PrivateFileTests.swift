import Foundation
import Testing
@testable import Observatory

/// Backups, safety copies and the live copy are readable by the operator only.
struct PrivateFileTests {
    let paths = LoggerPaths(root: LoggerTest.temporaryFolder())

    static func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func aBackupFolderAndEverythingInItAreTheOperatorsOnly() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let r = await BackupService(store: store, settings: LoggerSettingsStore(url: nil), paths: paths).runNow()
        #expect(r.ok, "\(r.message)")
        #expect(try Self.mode(paths.backups) == 0o700)
        #expect(try Self.mode(r.folder) == 0o700)
        for name in [BackupRunner.logName, BackupRunner.adifName, BackupRunner.settingsName] {
            #expect(try Self.mode(r.folder.appending(path: name)) == 0o600, "\(name)")
        }
    }

    @Test(arguments: [RestorableBackup.Kind.beforeRepair, .beforeRestore, .beforeCompact])
    func safetyCopiesAreTheOperatorsOnly(kind: RestorableBackup.Kind) async throws {
        let store = try await BackupRunnerTests.filledStore()
        let url = try await BackupService(store: store, settings: LoggerSettingsStore(url: nil), paths: paths).safetyCopy(kind)
        #expect(try Self.mode(url) == 0o600)
    }

    @Test func theImportsSafetyCopyIsTheOperatorsOnly() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let adif = "<EOH>\n<CALL:4>W1AW <QSO_DATE:8>20260101 <TIME_ON:4>1200 <BAND:3>20m <MODE:3>SSB <EOR>\n"
        let report = try await AdifImporter(store: store, backupFolder: paths.backups).run(Data(adif.utf8), options: .init(replaceLog: true))
        let copy = try #require(report.backup)
        #expect(try Self.mode(copy) == 0o600)
    }

    @Test func theLiveCopyIsTheOperatorsOnlyAndAChosenFolderIsLeftAlone() async throws {
        let store = try await BackupRunnerTests.filledStore()
        let chosen = LoggerTest.temporaryFolder()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chosen.path)
        let made = chosen.appending(path: "made-by-lyra")
        for folder in [chosen, made] {
            let mirror = LiveMirror(store: store, config: { .init(folder: folder.path, stationCallsign: "N0CALL") })
            _ = await mirror.mirrorOnce()
            #expect(try Self.mode(folder.appending(path: LiveMirror.fileName)) == 0o600)
            // A second write, an append, keeps it private too.
            try await store.create(LoggerTest.qso("N\(folder.lastPathComponent.count)NEW"))
            _ = await mirror.mirrorOnce()
            #expect(try Self.mode(folder.appending(path: LiveMirror.fileName)) == 0o600)
        }
        #expect(try Self.mode(chosen) == 0o755, "a folder the operator chose keeps its own permissions")
        #expect(try Self.mode(made) == 0o700)
    }

    @Test func writingOverAReadableFileMakesItPrivate() throws {
        let url = LoggerTest.temporaryFolder().appending(path: "x.txt")
        try Data("old".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try PrivateFile.write(Data("new".utf8), to: url)
        #expect(try Self.mode(url) == 0o600)
        #expect(try String(contentsOf: url, encoding: .utf8) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["x.txt"])
    }
}

/// The files are private from the moment they exist, not chmodded afterwards.
struct PrivateFileCreationTests {
    @Test func theWorkFolderIsTheOperatorsOnlyFromTheStart() throws {
        let work = try PrivateFile.makeWorkFolder(in: LoggerTest.temporaryFolder())
        #expect(try PrivateFileTests.mode(work) == 0o700)
    }

    @Test func aWrittenFileNeverFollowsALink() throws {
        let folder = LoggerTest.temporaryFolder()
        let target = folder.appending(path: "elsewhere.txt"), link = folder.appending(path: "link.adi")
        try Data("theirs".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try PrivateFile.write(Data("ours".utf8), to: link)
        #expect(try String(contentsOf: target, encoding: .utf8) == "theirs", "the link is replaced, not written through")
        #expect(try PrivateFileTests.mode(link) == 0o600)
    }

    /// Watches a folder while files are written into it, and notes any file others could read.
    static func watch(_ folder: URL, while work: () async throws -> Void) async throws -> [String] {
        let stop = Locked(false), seen = Locked<Set<String>>([])
        let watcher = Thread {
            while !stop.withLock({ $0 }) {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                    var info = stat()
                    if lstat(folder.appending(path: name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 != 0 {
                        seen.withLock { _ = $0.insert(name) }
                    }
                }
            }
        }
        watcher.start()
        defer { stop.withLock { $0 = true } }
        try await work()
        return seen.withLock { Array($0) }
    }

    @Test func noCopyOfTheLogIsEverReadableByOthers() async throws {
        let folder = LoggerTest.temporaryFolder()
        let store = try await BackupRunnerTests.filledStore(200)
        let exposed = try await Self.watch(folder) {
            for i in 0..<15 { try await store.copy(to: folder.appending(path: "copy-\(i).sqlite")) }
        }
        #expect(exposed.isEmpty, "\(exposed)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 15, "no partial file is left")
    }

    @Test func noWrittenFileIsEverReadableByOthers() async throws {
        let folder = LoggerTest.temporaryFolder()
        let data = Data(repeating: 65, count: 2_000_000)
        let exposed = try await Self.watch(folder) {
            for i in 0..<15 { try PrivateFile.write(data, to: folder.appending(path: "file-\(i % 3).adi")) }
        }
        #expect(exposed.isEmpty, "\(exposed)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["file-0.adi", "file-1.adi", "file-2.adi"])
    }
}
