import Foundation
import Testing
@testable import Observatory

@MainActor
struct LogCarePictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func logCare() async throws {
        let paths = LoggerPaths(root: LoggerTest.temporaryFolder())
        let store = try await LogCareModelTests.troubledLog()
        let settings = LoggerSettingsStore(url: nil)
        let mirrorFolder = LoggerTest.temporaryFolder().appending(path: "LOGDRIVE").path
        try settings.update { $0.backup.enabled = true; $0.backup.liveMirror = mirrorFolder }
        let backups = BackupService(store: store, settings: settings, paths: paths)
        let mirror = LiveMirror(store: store, config: { .init(folder: mirrorFolder, stationCallsign: "N0CALL") })
        let health = LogbookHealth(store: store, backup: { try await backups.safetyCopy(.beforeRepair) },
                                   countryName: { $0.first.map { "WKN".contains($0) } == true ? "United States" : nil })
        let m = LogCareModel(health: health, backups: backups, mirror: mirror)
        _ = await backups.runNow()
        _ = try await backups.safetyCopy(.beforeImport)
        await m.mirrorNow()
        await m.refreshBackups()
        try PanelPictures.draw(LogCarePanelView(model: m), name: "logcare-start", size: CGSize(width: 560, height: 620))
        await m.scan()
        try PanelPictures.draw(LogCarePanelView(model: m), name: "logcare-findings", size: CGSize(width: 560, height: 1250))
        try settings.update { $0.backup.extraDestinations = ["/Volumes/LOGDRIVE/Lyra Backups"] }
        try PanelPictures.draw(LoggerPanelFrame { BackupSettingsCards(model: LoggerSettingsModel(store: settings, secrets: MemorySecretStore())) },
                               name: "backup-settings", size: CGSize(width: 600, height: 460))
    }

    /// A log that would not open, a backup to offer, and a backup run to two folders, one missing.
    @Test(.enabled(if: PanelPictures.folder != nil)) func logCareRescue() async throws {
        let paths = LoggerPaths(root: LoggerTest.temporaryFolder())
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.backup.extraDestinations = ["/Volumes/LOGDRIVE/Lyra Backups"] }
        let first = try QsoStore(url: paths.log)
        try await first.createBulk((0..<240).map { LogCompactionTests.bulky($0) })
        let before = BackupService(store: first, settings: settings, paths: paths)
        _ = await before.runNow()
        await first.close()
        try Data(count: 8192).write(to: paths.log)
        let (store, _) = try LogOpening.open(paths.log)
        let backups = BackupService(store: store, settings: settings, paths: paths)
        let m = LogCareModel(health: LogbookHealth(store: store, backup: {}), backups: backups,
                             mirror: LiveMirror(store: store, config: { .init(folder: "", stationCallsign: nil) }))
        await m.refreshBackups()
        try PanelPictures.draw(LogCarePanelView(model: m), name: "logcare-rescue", size: CGSize(width: 560, height: 980))
    }
}
