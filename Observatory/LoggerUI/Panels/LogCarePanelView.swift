import SwiftUI

/// Logbook health, backups and the live copy. Every change to the log asks first and is preceded
/// by a copy of it.
struct LogCarePanelView: View {
    @Bindable var model: LogCareModel
    @State private var confirmsMerge = false
    @State private var restoring: RestorableBackup?

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            if let r = model.rescue { rescue(r) }
            LoggerCard("Logbook health", icon: "stethoscope", tint: LoggerStyle.green) {
                Button("Check the log") { Task { await model.scan() } }.buttonStyle(.loggerBold(LoggerStyle.green)).disabled(model.isBusy)
            } content: { summary }
            if let busy = model.busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); LoggerNote(busy) }
            }
            if let m = model.message { LoggerNote(m.text, kind: m.good ? .good : .problem) }
            if let t = model.times, t.fixable + t.ambiguous > 0 { LoggerCard("Lost times", icon: "clock.badge.exclamationmark", tint: LoggerStyle.orange) { times(t) } }
            if let d = model.duplicates, !d.groups.isEmpty { LoggerCard("Duplicates", icon: "square.on.square", tint: LoggerStyle.red, detail: d.groupCount == 1 ? "1 group" : "\(d.groupCount) groups") { duplicates(d) } }
            if let m = model.missing, m.missing > 0 { LoggerCard("No frequency", icon: "waveform.slash", tint: LoggerStyle.purple, detail: "\(m.missing)") { missing(m) } }
            if let c = model.countries, !c.groups.isEmpty { LoggerCard("Country names", icon: "globe.europe.africa.fill", tint: LoggerStyle.blue) { countries(c) } }
            LoggerCard("Backups", icon: "externaldrive.fill.badge.timemachine", tint: LoggerStyle.blue) {
                Button("Back up now") { Task { await model.backUpNow() } }.buttonStyle(.loggerBold()).disabled(model.isBusy)
            } content: { backups }
            LoggerCard("Log file", icon: "internaldrive.fill", tint: LoggerStyle.purple) {
                Button("Compact") { Task { await model.compact() } }.buttonStyle(.loggerPlain).disabled(model.isBusy)
            } content: {
                LoggerStat("Size on disk", model.backup.map { BackupService.size($0.logSize) } ?? "–")
                LoggerNote("Compacting gives back the room deleted contacts left. A checked copy of the log is saved first.")
            }
            LoggerCard("Live copy", icon: "arrow.triangle.2.circlepath.doc.on.clipboard", tint: LoggerStyle.gray) { mirror }
        }
        .task { await model.refreshBackups() }
        .task(id: restoring?.id) { await model.previewSettings(restoring) }
        .confirmationDialog("Remove \(model.removing.count) duplicate contacts?", isPresented: $confirmsMerge) {
            Button("Merge and remove", role: .destructive) { Task { await model.mergeDuplicates() } }
        } message: {
            Text("What they hold is added to the copy that stays, then they are removed. A copy of the log is saved first.")
        }
        .confirmationDialog("Replace the whole log with this backup?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button("Restore the log", role: .destructive) { if let r = restoring { Task { await model.restore(r) } } }
            if restoring?.hasSettings == true, let preview = model.settingsPreview, !preview.changes.isEmpty {
                Button("Restore the log and settings", role: .destructive) { if let r = restoring { Task { await model.restore(r, settings: true) } } }
                Button("Restore the settings only") { if let r = restoring { Task { await model.restore(r, log: false, settings: true) } } }
            }
        } message: {
            Text(restoring.map {
                "Contacts logged since \(Self.when($0.created)) will be gone from the log. The log as it is now is saved first, so this can be undone."
                    + ($0.hasSettings ? Self.settingsNote(model.settingsPreview?.changes ?? []) : "")
            } ?? "")
        }
    }

    // MARK: A log that would not open

    private func rescue(_ r: DamagedLog) -> some View {
        LoggerCard("Your log would not open", icon: "cross.case.fill", tint: LoggerStyle.red) {
            LoggerNote("Lyra moved it aside whole, nothing deleted, and started an empty log so you can keep logging. \(r.reason)", kind: .problem)
            path("Kept in", r.file.deletingLastPathComponent())
            if let b = model.rescueBackup {
                Button("Restore the backup of \(Self.when(b.created)) (\(b.contacts ?? 0) contacts)") { Task { await model.rescueFromBackup() } }
                    .buttonStyle(.loggerBold(LoggerStyle.green)).disabled(model.isBusy)
            } else {
                LoggerNote("No backup that reads whole was found.", kind: .warning)
            }
            HStack(spacing: 8) {
                Button("Recover what can be read") { Task { await model.rescueByRecovery() } }.buttonStyle(.loggerPlain).disabled(model.isBusy)
                Button("Keep the new log") { Task { await model.keepNewLog() } }.buttonStyle(.loggerPlain).disabled(model.isBusy)
            }
            LoggerNote("Either way, contacts you log now are kept, and the log as it is now is saved first.")
        }
    }

    // MARK: Health

    @ViewBuilder private var summary: some View {
        if model.times == nil {
            LoggerNote("Looks for lost times, duplicates, missing frequencies and differently spelled countries. Nothing changes until you choose a repair.")
        } else {
            HStack(spacing: 22) {
                LoggerStat("Lost times", "\(model.times?.fixable ?? 0)")
                LoggerStat("Duplicates", "\(model.duplicates?.redundant ?? 0)")
                LoggerStat("No frequency", "\(model.missing?.missing ?? 0)")
                LoggerStat("Country spellings", "\(model.countries?.changeCount ?? 0)")
            }
            if model.findings == 0 { LoggerNote("All \(model.times?.total ?? 0) contacts look right.", kind: .good) }
        }
    }

    @ViewBuilder private func times(_ t: LogbookHealth.TimeAudit) -> some View {
        if t.fixable > 0 {
            LoggerNote("Stored at midnight, though their TimeOn says otherwise. The time is rebuilt from TimeOn:")
            ForEach(t.fixableSamples.prefix(5)) { s in
                row(s.callsign, "\(Self.when(s.qsoDate)) → \(s.proposed.map(UtcTime.hhmm) ?? "")")
            }
            if t.fixable > 5 { LoggerNote("and \(t.fixable - 5) more") }
            Button("Repair times (\(t.fixable))") { Task { await model.repairTimes() } }
                .buttonStyle(.loggerBold(LoggerStyle.orange)).disabled(model.isBusy)
        }
        if t.ambiguous > 0 {
            LoggerNote("Times that disagree with TimeOn in a way nothing can settle: \(t.ambiguous). Check them in Log History.", kind: .warning)
        }
    }

    @ViewBuilder private func duplicates(_ d: LogbookHealth.DuplicateScan) -> some View {
        LoggerNote("Same call, minute and band. Ticked copies are folded into the one that stays, then removed.")
        ForEach(d.groups.prefix(8)) { g in
            VStack(alignment: .leading, spacing: 4) {
                ForEach(g.members) { m in
                    Toggle(isOn: Binding(get: { model.removing.contains(m.id) }, set: { _ in model.toggleRemoval(m.id) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text("\(m.callsign)  \(Self.when(m.qsoDate))  \(m.band) \(m.mode)").font(LoggerStyle.text(12, .semibold))
                                    .monospacedDigit().lineLimit(1)
                                if m.synced { LoggerPill("On QRZ/LoTW", color: LoggerStyle.green) }
                            }
                            if let r = m.keepReason { Text("Kept: \(r)").font(LoggerStyle.text(11)).foregroundStyle(LoggerStyle.secondary) }
                        }
                    }
                }
                if g.modeMismatch { LoggerNote("The modes differ, so one may be wrong rather than doubled. Nothing is ticked.", kind: .warning) }
            }
            .padding(8)
            .background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
        }
        if d.groups.count > 8 { LoggerNote("and \(d.groupCount - 8) more groups; merge these and check again") }
        Button("Merge and remove \(model.removing.count)…") { confirmsMerge = true }
            .buttonStyle(.loggerBold(LoggerStyle.red)).disabled(model.removing.isEmpty || model.isBusy)
    }

    @ViewBuilder private func missing(_ m: LogbookHealth.MissingFrequency) -> some View {
        ForEach(m.qsos.prefix(6)) { q in row(q.callsign, "\(Self.when(q.qsoDate))  \(q.band) \(q.mode)") }
        if m.missing > 6 { LoggerNote("and \(m.missing - 6) more") }
        LoggerNote("These are not filled in for you: the band does not say where in it the contact was. Enter each in Log History.")
    }

    @ViewBuilder private func countries(_ c: LogbookHealth.CountryAudit) -> some View {
        ForEach(c.groups.prefix(8)) { g in
            row(g.canonical, g.variants.filter { $0.name != g.canonical }.map { "\($0.name) (\($0.count))" }.joined(separator: ", "))
        }
        if c.groups.count > 8 { LoggerNote("and \(c.groups.count - 8) more entities") }
        Button("Unify names (\(c.changeCount))") { Task { await model.normalizeCountries() } }
            .buttonStyle(.loggerBold()).disabled(model.isBusy)
    }

    private func row(_ title: String, _ detail: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(LoggerStyle.text(13, .bold)).frame(minWidth: 70, alignment: .leading)
            Text(detail).font(LoggerStyle.text(12, .medium)).foregroundStyle(LoggerStyle.secondary).monospacedDigit().lineLimit(1)
        }
    }

    // MARK: Backups

    @ViewBuilder private var backups: some View {
        if let b = model.backup {
            HStack(spacing: 22) {
                LoggerStat("Last backup", b.last.lastRun.map(Self.short) ?? "Never")
                LoggerStat("Next", b.enabled ? (b.interval == "onExit" ? "On quit" : b.nextDue.map(Self.short) ?? "Soon") : "Off")
                LoggerStat("Kept", "\(b.retention)")
            }
            if let places = b.last.places, places.count > 1 {
                ForEach(places, id: \.folder) { p in
                    LoggerNote("\(Self.backupFolder(p.folder)): \(p.message)", kind: p.ok ? (p.message.contains("partial") ? .warning : .good) : .problem)
                }
            } else if let m = b.last.message {
                LoggerNote(m, kind: b.last.ok == false ? .problem : m.contains("partial") ? .warning : .good)
            }
            ForEach(b.destinations, id: \.self) { path("To", $0) }
        }
        if model.restorable.isEmpty {
            LoggerNote("No backups yet.")
        } else {
            Text("RESTORE FROM").font(LoggerStyle.text(9.5, .bold)).foregroundStyle(LoggerStyle.secondary).padding(.top, 4)
            ForEach(model.restorable.prefix(8)) { r in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.when(r.created)).font(LoggerStyle.text(13, .bold)).monospacedDigit()
                        Text(r.problem ?? "\(Self.kind(r.kind)) · \(r.contacts ?? 0) contacts · \(ByteCountFormatter.string(fromByteCount: Int64(r.size), countStyle: .file))")
                            .font(LoggerStyle.text(11, .medium))
                            .foregroundStyle(r.problem == nil ? LoggerStyle.secondary : LoggerStyle.red)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("Restore…") { restoring = r }.buttonStyle(.loggerPlain).disabled(r.problem != nil || model.isBusy)
                }
            }
        }
    }

    @ViewBuilder private var mirror: some View {
        if let s = model.mirror, let file = s.file {
            HStack(spacing: 22) {
                LoggerStat("Contacts", "\(s.contacts)")
                LoggerStat("Written", s.lastWrite.map(Self.short) ?? "Not yet")
            }
            path("In", file)
            if let p = s.problem { LoggerNote(p, kind: .problem) }
            Button("Write now") { Task { await model.mirrorNow() } }.buttonStyle(.loggerPlain).disabled(model.isBusy)
        } else {
            LoggerNote("Off. Choose a folder in \(SettingsCatalog.log("backup")), such as a USB drive, and the whole log is kept there as ADIF.")
        }
    }

    private func path(_ label: String, _ url: URL) -> some View {
        Text("\(label) \(url.path)").font(LoggerStyle.text(12, .semibold)).foregroundStyle(LoggerStyle.secondary)
            .lineLimit(1).truncationMode(.middle).help(url.path)
    }

    /// The backup folder a place is about, rather than the timed folder inside it.
    private static func backupFolder(_ path: String) -> String {
        let url = URL(filePath: path)
        return BackupRunner.folderTime(url.lastPathComponent) != nil ? url.deletingLastPathComponent().path : path
    }

    private static func settingsNote(_ changes: [String]) -> String {
        if changes.isEmpty { return " Its settings match the ones in use." }
        return " Restoring its settings would change \(changes.prefix(8).joined(separator: ", "))\(changes.count > 8 ? " and \(changes.count - 8) more" : "")."
            + " Paths, hosts, network and upload switches and passwords stay as they are here; the settings in use are saved first."
    }

    private static func kind(_ k: RestorableBackup.Kind) -> String {
        switch k {
        case .backup: "Backup"
        case .beforeImport: "Before an import"
        case .beforeRestore: "Before a restore"
        case .beforeRepair: "Before a repair"
        case .beforeCompact: "Before compacting"
        }
    }

    /// Month, day and time, for the big numbers.
    static func short(_ d: Date) -> String {
        let c = UtcTime.components(d)
        return String(format: "%02d-%02d %02d:%02dz", c.month, c.day, c.hour, c.minute)
    }

    static func when(_ d: Date) -> String {
        let c = UtcTime.components(d)
        return UtcTime.isoDay(d) + String(format: " %02d:%02dz", c.hour, c.minute)
    }
}
