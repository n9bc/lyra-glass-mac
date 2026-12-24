import Foundation
import Testing
@testable import Observatory

@MainActor
struct LogCareModelTests {
    let paths = LoggerPaths(root: LoggerTest.temporaryFolder())

    /// A log with one of each problem the scan finds.
    static func troubledLog() async throws -> QsoStore {
        let s = try LoggerTest.store()
        let t = UtcTime.make(2026, 3, 10, 14, 30)
        try await s.create(LoggerTest.qso("W1AW", date: UtcTime.make(2026, 3, 10), timeOn: "1430") { $0.frequency = 14200 })
        try await s.create(LoggerTest.qso("DL6KVA", date: t, timeOn: "1430") { $0.frequency = 14025; $0.qrzSyncStatus = .synced })
        try await s.create(LoggerTest.qso("DL6KVA", date: t, timeOn: "1430") { $0.frequency = 14025 })
        try await s.create(LoggerTest.qso("K2B", band: "40m", mode: "CW", date: t, timeOn: "1430"))
        for (call, name) in [("N3DEF", "USA"), ("K4ABC", "United States"), ("W5XYZ", "United States")] {
            try await s.create(LoggerTest.qso(call, date: UtcTime.make(2026, 2, 1), timeOn: "0000") { $0.dxcc = 291; $0.country = name; $0.frequency = 7030 })
        }
        return s
    }

    func model(_ store: QsoStore, mirrorFolder: String = "") -> (LogCareModel, BackupService) {
        let settings = LoggerSettingsStore(url: nil)
        let backups = BackupService(store: store, settings: settings, paths: paths)
        let health = LogbookHealth(store: store, backup: { try await backups.safetyCopy(.beforeRepair) },
                                   countryName: { $0.first.map { "WKN".contains($0) } == true ? "United States" : nil })
        let mirror = LiveMirror(store: store, config: { .init(folder: mirrorFolder, stationCallsign: "N0CALL") })
        return (LogCareModel(health: health, backups: backups, mirror: mirror), backups)
    }

    @Test func aScanFindsEachProblemAndProposesTheExtraCopies() async throws {
        let store = try await Self.troubledLog()
        let (m, _) = model(store)
        await m.scan()
        #expect(m.times?.fixable == 1)
        #expect(m.duplicates?.redundant == 1)
        #expect(m.missing?.missing == 1)
        #expect(m.countries?.changeCount == 1)
        #expect(m.findings == 4)
        let extra = try #require(m.duplicates?.groups.first?.members.last)
        #expect(m.removing == [extra.id])
        #expect(try await store.count() == 7, "a scan changes nothing")
    }

    @Test func repairsBackUpFirstThenScanAgain() async throws {
        let store = try await Self.troubledLog()
        let (m, backups) = model(store)
        await m.scan()
        await m.repairTimes()
        #expect(m.message?.good == true)
        #expect(m.times?.fixable == 0)
        await m.mergeDuplicates()
        #expect(m.duplicates?.groupCount == 0)
        #expect(try await store.count() == 6)
        await m.normalizeCountries()
        #expect(m.countries?.groups.isEmpty == true)
        #expect(await backups.restorable().filter { $0.kind == .beforeRepair }.count == 3)
        #expect(m.restorable.count == 3)
    }

    @Test func repairTimesFixesMoreThanTheScanSample() async throws {
        let store = try LoggerTest.store()
        try await store.createBulk((0..<(LogbookHealth.sampleLimit + 50)).map {
            LoggerTest.qso("K\($0)AB", date: UtcTime.make(2026, 3, 10), timeOn: "1430")
        })
        let (m, backups) = model(store)
        await m.scan()
        #expect(m.times?.fixableSamples.count == LogbookHealth.sampleLimit)
        await m.repairTimes()
        #expect(m.message?.text.hasPrefix("Repaired the time of \(LogbookHealth.sampleLimit + 50) contacts") == true, "\(m.message?.text ?? "")")
        #expect(m.times?.fixable == 0)
        #expect(m.busy == nil)
        #expect(await backups.restorable().count { $0.kind == .beforeRepair } == 1)
    }

    @Test func aRefusedRepairSaysNothingChanged() async throws {
        let store = try await Self.troubledLog()
        let health = LogbookHealth(store: store, backup: { throw CocoaError(.fileWriteOutOfSpace) })
        let m = LogCareModel(health: health, backups: BackupService(store: store, settings: LoggerSettingsStore(url: nil), paths: paths),
                             mirror: LiveMirror(store: store, config: { .init(folder: "", stationCallsign: nil) }))
        await m.scan()
        await m.mergeDuplicates()
        #expect(m.message?.good == false)
        #expect(m.message?.text.hasPrefix("Nothing was changed") == true)
        #expect(try await store.count() == 7)
    }

    @Test func backUpAndRestore() async throws {
        let store = try await Self.troubledLog()
        let (m, _) = model(store)
        await m.backUpNow()
        #expect(m.message?.good == true)
        #expect(m.backup?.last.ok == true)
        let entry = try #require(m.restorable.first)
        try await store.deleteAll()
        await m.restore(entry)
        #expect(m.message?.good == true, "\(m.message?.text ?? "")")
        #expect(try await store.count() == 7)
        #expect(m.restorable.contains { $0.kind == .beforeRestore })
    }

    @Test func compactReportsTheSizesAndRefreshesTheStatus() async throws {
        let store = try QsoStore(url: paths.log)
        let rows = try await store.createBulk((0..<1500).map { LogCompactionTests.bulky($0) })
        try await store.delete(ids: rows.dropFirst(100).map(\.id))
        let (m, _) = model(store)
        await m.refreshBackups()
        let before = try #require(m.backup?.logSize)
        await m.compact()
        #expect(m.message?.good == true, "\(m.message?.text ?? "")")
        #expect(m.message?.text.hasPrefix("Compacted the log from") == true)
        #expect(try #require(m.backup?.logSize) < before)
        #expect(m.restorable.contains { $0.kind == .beforeCompact })
    }

    @Test func settingsAreRestoredOnlyWhenChosen() async throws {
        let store = try await Self.troubledLog()
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.station.callsign = "N0OLD" }
        let backups = BackupService(store: store, settings: settings, paths: paths)
        let m = LogCareModel(health: LogbookHealth(store: store, backup: {}), backups: backups,
                             mirror: LiveMirror(store: store, config: { .init(folder: "", stationCallsign: nil) }))
        await m.backUpNow()
        try settings.update { $0.station.callsign = "N0NEW" }
        let entry = try #require(m.restorable.first { $0.kind == .backup })
        await m.restore(entry)
        #expect(settings.current.station.callsign == "N0NEW", "the log alone")
        await m.restore(entry, log: false, settings: true)
        #expect(m.message?.good == false, "not before the changes were shown")
        #expect(settings.current.station.callsign == "N0NEW")
        await m.previewSettings(entry)
        #expect(m.settingsPreview?.changes == ["station: callsign"])
        await m.restore(entry, log: false, settings: true)
        #expect(m.message?.good == true, "\(m.message?.text ?? "")")
        #expect(settings.current.station.callsign == "N0OLD")
    }

    @Test func aLogSetAsideAtLaunchIsOfferedItsNewestBackup() async throws {
        let first = try QsoStore(url: paths.log)
        try await first.createBulk((0..<12).map { LogCompactionTests.bulky($0) })
        _ = await BackupService(store: first, settings: LoggerSettingsStore(url: nil), paths: paths).runNow()
        await first.close()
        try Data(count: 8192).write(to: paths.log)
        let (store, damaged) = try LogOpening.open(paths.log)
        #expect(damaged != nil)
        let (m, _) = model(store)

        await m.refreshBackups()
        #expect(m.rescue == damaged)
        #expect(m.rescueBackup?.contacts == 12)
        await m.rescueFromBackup()
        #expect(m.message?.good == true, "\(m.message?.text ?? "")")
        #expect(m.rescue == nil)
        #expect(try await store.count() == 12)
    }

    @Test func keepingTheNewLogClearsTheRescue() async throws {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        try Data(count: 8192).write(to: paths.log)
        let (store, _) = try LogOpening.open(paths.log)
        let (m, _) = model(store)
        await m.refreshBackups()
        #expect(m.rescue != nil && m.rescueBackup == nil)
        await m.keepNewLog()
        #expect(m.rescue == nil)
    }

    @Test func theMirrorStatusFollowsTheMirror() async throws {
        let store = try await Self.troubledLog()
        let folder = LoggerTest.temporaryFolder().path
        let (m, _) = model(store, mirrorFolder: folder)
        await m.mirrorNow()
        #expect(m.mirror?.contacts == 7)
        #expect(m.mirror?.file?.lastPathComponent == LiveMirror.fileName)
    }
}
