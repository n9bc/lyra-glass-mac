import Foundation
import Observation

/// The Log Care window: logbook health, backups and the live mirror.
@Observable @MainActor
final class LogCareModel {
    struct Message: Equatable, Sendable {
        var text: String
        var good: Bool
    }

    private(set) var times: LogbookHealth.TimeAudit?
    private(set) var duplicates: LogbookHealth.DuplicateScan?
    /// The copies to fold into their kept copy and remove; starts as the scan's proposal.
    var removing: Set<String> = []
    private(set) var missing: LogbookHealth.MissingFrequency?
    private(set) var countries: LogbookHealth.CountryAudit?
    private(set) var backup: BackupStatus?
    private(set) var restorable: [RestorableBackup] = []
    private(set) var mirror: LiveMirror.Status?
    /// A log set aside at launch because it would not open, until the operator deals with it.
    private(set) var rescue: DamagedLog?
    /// The newest backup that reads whole, offered in its place.
    private(set) var rescueBackup: RestorableBackup?
    /// What is running, such as "Backing up…".
    private(set) var busy: String?
    private(set) var message: Message?

    private let health: LogbookHealth
    private let backups: BackupService
    private let liveMirror: LiveMirror
    @ObservationIgnored private var follow: [Task<Void, Never>] = []

    init(health: LogbookHealth, backups: BackupService, mirror: LiveMirror) {
        (self.health, self.backups, self.liveMirror) = (health, backups, mirror)
        let finished = backups.finished.stream(), mirrored = mirror.statusChanges.stream()
        follow.append(Task { [weak self] in
            for await _ in finished { await self?.refreshBackups() }
        })
        follow.append(Task { [weak self] in
            for await s in mirrored { self?.mirror = s }
        })
    }

    deinit { for t in follow { t.cancel() } }

    var isBusy: Bool { busy != nil }

    /// The fixes a scan found, for the window's headline.
    var findings: Int {
        (times?.fixable ?? 0) + (duplicates?.redundant ?? 0) + (missing?.missing ?? 0) + (countries?.changeCount ?? 0)
    }

    // MARK: Health

    func scan() async {
        await run("Checking the log…") {
            async let t = health.auditTimes(), d = health.findDuplicates(), m = health.auditMissingFrequency(), c = health.auditCountries()
            (times, duplicates, missing, countries) = try await (t, d, m, c)
            removing = Set(duplicates?.groups.flatMap { $0.members.filter { !$0.keep }.map(\.id) } ?? [])
            return nil
        }
    }

    /// Every lost time, not only the scan's sample, in batches that report their progress.
    func repairTimes() async {
        await repair("Repairing times…") {
            try await health.repairAllTimes { done, total in
                await MainActor.run { [weak self] in self?.busy = "Repairing times… \(done) of \(total)" }
            }
        } describe: { "Repaired the time of \($0.changed) contacts" }
    }

    func mergeDuplicates() async {
        let ids = Array(removing)
        await repair("Merging duplicates…") { try await health.mergeDuplicates(removing: ids) } describe: {
            "Merged and removed \($0.changed) duplicate contacts"
        }
    }

    func normalizeCountries() async {
        await repair("Unifying country names…") { try await health.normalizeCountries() } describe: {
            "Unified the country name of \($0.changed) contacts"
        }
    }

    func toggleRemoval(_ id: String) {
        if removing.contains(id) { removing.remove(id) } else { removing.insert(id) }
    }

    private func repair(_ what: String, _ work: () async throws -> LogbookHealth.RepairResult,
                        describe: (LogbookHealth.RepairResult) -> String) async {
        var done: Message?
        await run(what) {
            let r = try await work()
            done = Message(text: describe(r) + (r.skipped > 0 ? "; \(r.skipped) had changed and were left alone." : "."), good: true)
            return nil
        }
        // A refused repair keeps its message; a finished one is followed by a fresh scan.
        guard let done else { return }
        await scan()
        message = done
        await refreshBackups()
    }

    // MARK: Backups

    func refreshBackups() async {
        backup = await backups.status()
        restorable = await backups.restorable()
        mirror = await liveMirror.status
        rescue = await backups.damagedLog()
        rescueBackup = rescue == nil ? nil : await backups.newestGoodBackup()
    }

    func rescueFromBackup() async {
        await run("Restoring the backup…") {
            let r = await backups.rescueFromBackup()
            return Message(text: r.message, good: r.ok)
        }
        await refreshBackups()
    }

    func rescueByRecovery() async {
        await run("Recovering the damaged log…") {
            let r = await backups.rescueByRecovery()
            return Message(text: r.message, good: r.ok)
        }
        await refreshBackups()
    }

    func keepNewLog() async {
        await run("Keeping the new log…") {
            try await backups.keepNewLog()
            return Message(text: "Kept the new log. The one that would not open stays in its folder.", good: true)
        }
        await refreshBackups()
    }

    func backUpNow() async {
        await run("Backing up…") {
            let r = await backups.runNow()
            return Message(text: r.ok ? r.message : "The backup failed. \(r.message)", good: r.ok)
        }
        await refreshBackups()
    }

    /// A backup's settings as read for the restore sheet; restoring settings applies exactly this.
    private(set) var settingsPreview: SettingsPreview?

    /// Reads the chosen backup's settings, for the window to show what would change before asking.
    func previewSettings(_ entry: RestorableBackup?) async {
        settingsPreview = nil
        guard let entry, entry.hasSettings else { return }
        settingsPreview = try? await backups.previewSettings(from: entry.url)
    }

    /// The window asks before calling this: it replaces the whole log, the settings, or both. The
    /// settings come back only when asked for, and not when the log's restore failed.
    func restore(_ entry: RestorableBackup, log: Bool = true, settings: Bool = false) async {
        await run("Restoring…") {
            var parts: [String] = [], good = true
            if log {
                let r = await backups.restore(entry.url)
                parts.append(r.message)
                good = r.ok
            }
            if settings, good {
                if let preview = settingsPreview, preview.log.standardizedFileURL == entry.url.standardizedFileURL {
                    let r = await backups.restoreSettings(preview)
                    parts.append(r.message)
                    good = r.ok
                } else {
                    parts.append("The settings were not restored: look at what they would change first.")
                    good = false
                }
            }
            return Message(text: parts.joined(separator: " "), good: good)
        }
        await refreshBackups()
    }

    /// Gives the room deleted contacts left back to the disk; makes a safety copy first.
    func compact() async {
        await run("Compacting the log…") {
            let r = await backups.compact()
            return Message(text: r.message, good: r.ok)
        }
        await refreshBackups()
    }

    func mirrorNow() async {
        await run("Writing the live copy…") {
            _ = await liveMirror.mirrorOnce()
            mirror = await liveMirror.status
            return nil
        }
    }

    private func run(_ what: String, _ work: () async throws -> Message?) async {
        guard busy == nil else { return }
        busy = what
        defer { busy = nil }
        do {
            message = try await work()
        } catch {
            message = Message(text: "Nothing was changed: \(error.localizedDescription)", good: false)
        }
    }
}
