import Foundation
import Testing
@testable import Observatory

/// More than one backup folder, such as the one beside the log plus a USB drive.
struct BackupFoldersTests {
    let paths = LoggerPaths(root: LoggerTest.temporaryFolder())

    func service(_ store: QsoStore, _ settings: LoggerSettingsStore) -> BackupService {
        BackupService(store: store, settings: settings, paths: paths, stationCallsign: { "N0CALL" })
    }

    @Test func anOldSettingsFileWithOneFolderStillReads() throws {
        let old = #"{"backup": {"enabled": true, "destination": "/Volumes/LOGDRIVE/Lyra", "retention": 5}}"#
        let s = try LoggerSettingsStore.decode(Data(old.utf8))
        #expect(s.backup.destination == "/Volumes/LOGDRIVE/Lyra")
        #expect(s.backup.extraDestinations.isEmpty)
        #expect(s.backup.retention == 5)
    }

    @Test func everyFolderIsListedOnceWithTheFirstFirst() async throws {
        let settings = LoggerSettingsStore(url: nil)
        let usb = paths.root.appending(path: "usb").path
        try settings.update { $0.backup.extraDestinations = [usb, "  ", paths.backups.path, usb] }
        let folders = await service(try LoggerTest.store(), settings).destinations
        #expect(folders.map(\.standardizedFileURL.path) == [paths.backups.standardizedFileURL.path, URL(filePath: usb).standardizedFileURL.path])
    }

    @Test func aBackupGoesToEveryReachableFolderAndReportsEach() async throws {
        let settings = LoggerSettingsStore(url: nil)
        let usb = paths.root.appending(path: "usb", directoryHint: .isDirectory)
        let gone = paths.root.appending(path: "Volumes/NOTMOUNTED/Lyra", directoryHint: .isDirectory)
        try settings.update { $0.backup.extraDestinations = [usb.path, gone.path] }
        let svc = service(try await BackupRunnerTests.filledStore(), settings)

        let r = await svc.runNow()

        #expect(r.ok, "one unreachable folder does not fail the others: \(r.message)")
        #expect(r.places.count == 3)
        #expect(r.places.map(\.ok) == [true, true, false])
        #expect(r.places[2].message.contains("not reachable"), "\(r.places[2].message)")
        #expect(!FileManager.default.fileExists(atPath: gone.path), "nothing is made on the disk in place of a missing drive")
        for place in r.places.prefix(2) {
            let folder = URL(filePath: place.folder)
            #expect(try LogFileCheck.contacts(in: folder.appending(path: BackupRunner.logName), thorough: true) == 3)
        }
        #expect(r.message.contains("not reachable"))
        let status = await svc.status()
        #expect(status.last.ok == true)
        #expect(status.last.places?.map(\.ok) == [true, true, false])
        #expect(status.destinations.count == 3)
        // Both reachable copies can be restored from.
        #expect(await svc.restorable().count { $0.kind == .backup } == 2)
    }

    @Test func noReachableFolderIsAFailure() async throws {
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.backup.destination = paths.root.appending(path: "a/b/c").path }
        let r = await service(try await BackupRunnerTests.filledStore(), settings).runNow()
        #expect(!r.ok)
        #expect(r.places.map(\.ok) == [false])
    }

    @Test func eachFolderKeepsItsOwnRetention() async throws {
        let settings = LoggerSettingsStore(url: nil)
        let usb = paths.root.appending(path: "usb", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: usb, withIntermediateDirectories: true)
        try settings.update { $0.backup.extraDestinations = [usb.path]; $0.backup.retention = 2 }
        let clock = TestClock()
        let svc = BackupService(store: try await BackupRunnerTests.filledStore(), settings: settings, paths: paths, now: clock.read)
        for _ in 0..<4 { _ = await svc.runNow(); clock.advance(60) }
        for folder in [paths.backups, usb] {
            let ours = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { BackupRunner.folderTime($0) != nil }
            #expect(ours.count == 2, "\(folder.lastPathComponent)")
        }
    }
}
