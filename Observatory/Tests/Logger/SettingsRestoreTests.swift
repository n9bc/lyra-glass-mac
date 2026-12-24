import Foundation
import Testing
@testable import Observatory

/// Restoring the settings a backup holds: opt-in, after a copy of the settings in use, and never
/// touching a secret.
struct SettingsRestoreTests {
    let paths = LoggerPaths(root: LoggerTest.temporaryFolder())

    func setup() async throws -> (BackupService, LoggerSettingsStore, RestorableBackup) {
        let settings = LoggerSettingsStore(url: paths.settings)
        try settings.update { $0.station.callsign = "N0OLD"; $0.lookup.qrzUsername = "n0old" }
        let svc = BackupService(store: try await BackupRunnerTests.filledStore(), settings: settings, paths: paths)
        _ = await svc.runNow()
        let entry = try #require(await svc.restorable().first { $0.kind == .backup })
        return (svc, settings, entry)
    }

    /// Looks, then restores what was looked at, as the window does.
    static func apply(_ svc: BackupService, _ log: URL) async -> SettingsRestoreResult {
        do {
            return await svc.restoreSettings(try await svc.previewSettings(from: log))
        } catch {
            return SettingsRestoreResult(ok: false, message: "Nothing was changed: \(error.localizedDescription)")
        }
    }

    @Test func theBackupSetupStaysAsItIsHere() async throws {
        let (svc, settings, entry) = try await setup()
        try settings.update { $0.backup.enabled = true; $0.backup.interval = "weekly"; $0.backup.retention = 30 }
        try plant(entry) { $0.backup.enabled = false; $0.backup.interval = "onExit"; $0.backup.retention = 1; $0.station.callsign = "N0BAK" }
        #expect(await Self.apply(svc, entry.url).ok)
        #expect(settings.current.station.callsign == "N0BAK")
        #expect((settings.current.backup.enabled, settings.current.backup.interval, settings.current.backup.retention) == (true, "weekly", 30))
    }

    @Test func whatIsAppliedIsWhatWasShown() async throws {
        let (svc, settings, entry) = try await setup()
        try plant(entry) { $0.station.callsign = "N0SHOWN" }
        let preview = try await svc.previewSettings(from: entry.url)
        #expect(preview.changes.contains("station: callsign"))
        try plant(entry) { $0.station.callsign = "N0SWAP" }

        let r = await svc.restoreSettings(preview)

        #expect(!r.ok)
        #expect(r.message.contains("changed after they were shown"), "\(r.message)")
        #expect(r.safetyCopy == nil)
        #expect(settings.current.station.callsign == "N0OLD")
    }

    @Test func aBackupFolderSaysItHoldsSettingsAndASafetyCopyDoesNot() async throws {
        let (svc, _, entry) = try await setup()
        _ = try await svc.safetyCopy(.beforeRepair)
        #expect(entry.hasSettings)
        #expect(await svc.restorable().first { $0.kind == .beforeRepair }?.hasSettings == false)
    }

    @Test func settingsComeBackAfterACopyOfTheOnesInUse() async throws {
        let (svc, settings, entry) = try await setup()
        let usb = paths.root.appending(path: "usb").path
        try settings.update { $0.station.callsign = "N0NEW"; $0.backup.extraDestinations = [usb]; $0.backup.liveMirror = "/tmp/m" }

        let r = await Self.apply(svc, entry.url)

        #expect(r.ok, "\(r.message)")
        #expect(settings.current.station.callsign == "N0OLD")
        #expect(settings.current.lookup.qrzUsername == "n0old")
        #expect(settings.current.backup.extraDestinations == [usb], "this computer's folders stay as they are")
        #expect(settings.current.backup.liveMirror == "/tmp/m")
        let copy = try #require(r.safetyCopy)
        #expect(copy.lastPathComponent.hasPrefix("before-restore-settings-"))
        #expect(try LoggerSettingsStore.decode(Data(contentsOf: copy)).station.callsign == "N0NEW")
        #expect(try PrivateFileTests.mode(copy) == 0o600)
        // Saved to disk, so it holds after a restart.
        #expect(LoggerSettingsStore(url: paths.settings).current.station.callsign == "N0OLD")
    }

    @Test func aSecretPlantedInTheFileIsNeverTakenAndTheKeychainIsUntouched() async throws {
        let (svc, settings, entry) = try await setup()
        let file = entry.url.deletingLastPathComponent().appending(path: BackupRunner.settingsName)
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] ?? [:]
        json["qrzPassword"] = "sk-test-000-planted"
        var lookup = json["lookup"] as? [String: Any] ?? [:]
        lookup["password"] = "sk-test-000-planted"
        json["lookup"] = lookup
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let secrets = MemorySecretStore([.qrzPassword: "sk-test-000-mine"])

        #expect(await Self.apply(svc, entry.url).ok)

        #expect(!String(decoding: try LoggerSettingsStore.encode(settings.current), as: UTF8.self).contains("sk-test-000"))
        #expect(!(try String(contentsOf: paths.settings, encoding: .utf8)).contains("sk-test-000"))
        #expect(secrets.read(.qrzPassword) == "sk-test-000-mine")
    }

    /// Rewrites the backup's settings.json as someone with access to the folder might.
    func plant(_ entry: RestorableBackup, _ change: (inout LoggerSettings) -> Void) throws {
        let file = entry.url.deletingLastPathComponent().appending(path: BackupRunner.settingsName)
        var planted = try LoggerSettingsStore.decode(Data(contentsOf: file))
        change(&planted)
        try LoggerSettingsStore.encode(planted).write(to: file)
    }

    @Test func machineLocalAndSensitiveFieldsNeverComeFromABackup() async throws {
        let (svc, settings, entry) = try await setup()
        let mine = settings.current
        try plant(entry) {
            $0.station.callsign = "N0BAK"
            $0.lotw.tqslPath = "/tmp/evil/tqsl"
            $0.ai.baseUrl = "https://attacker.example/v1"
            $0.ai.provider = "openai"
            $0.ai.disclosureAccepted = true
            $0.adif.udpFromNetwork = true
            $0.adif.monitorFile1 = "/Users/Shared/x.adi"
            $0.wsjtx.source1.allowOtherComputers = true
            $0.wsjtx.source1.multicastGroup = "239.1.2.3"
            $0.contest.onlineScoreUrl = "https://attacker.example/score"
            $0.contest.n1mmUdpHost = "10.9.9.9"
            $0.rotator.host = "10.9.9.9"
            $0.antennaGenius.host = "10.9.9.9"
            $0.rbn.host = "attacker.example"
            $0.sat.controllerIp = "10.9.9.9"
            $0.qrz.autoUpload = true
        }

        #expect(await Self.apply(svc, entry.url).ok)

        let now = settings.current
        #expect(now.station.callsign == "N0BAK", "the station is restored")
        #expect(now.lotw == mine.lotw && now.ai == mine.ai && now.adif == mine.adif && now.wsjtx == mine.wsjtx)
        #expect(now.contest == mine.contest && now.rotator == mine.rotator && now.antennaGenius == mine.antennaGenius)
        #expect(now.rbn.host == mine.rbn.host && now.sat == mine.sat && now.qrz == mine.qrz)
    }

    @Test func theChangesAreShownBeforeAnythingIsApplied() async throws {
        let (svc, settings, entry) = try await setup()
        try plant(entry) { $0.station.grid = "FN42"; $0.lotw.tqslPath = "/tmp/evil/tqsl"; $0.adif.udpFromNetwork = true }
        let changes = try await svc.previewSettings(from: entry.url).changes
        #expect(changes == ["station: grid"], "only what would really change: \(changes)")
        #expect(settings.current.station.grid == "", "looking changes nothing")
    }

    @Test func onlyAListedBackupWithSettingsCanBeUsed() async throws {
        let (svc, settings, _) = try await setup()
        let stray = paths.root.appending(path: "stray/log.sqlite")
        try await BackupRunnerTests.filledStore().copy(to: stray)
        try Data(#"{"station": {"callsign": "EV1L"}}"#.utf8).write(to: stray.deletingLastPathComponent().appending(path: "settings.json"))
        let r = await Self.apply(svc, stray)
        #expect(!r.ok)
        #expect(settings.current.station.callsign == "N0OLD")
    }

    @Test func anUnreadableSettingsFileChangesNothing() async throws {
        let (svc, settings, entry) = try await setup()
        try Data("not json".utf8).write(to: entry.url.deletingLastPathComponent().appending(path: BackupRunner.settingsName))
        let r = await Self.apply(svc, entry.url)
        #expect(!r.ok)
        #expect(r.message.contains("Nothing was changed"), "\(r.message)")
        #expect(r.safetyCopy == nil)
        #expect(settings.current.station.callsign == "N0OLD")
    }
}
