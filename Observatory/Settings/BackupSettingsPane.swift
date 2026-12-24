import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One saved snapshot (lyra::backup::SnapInfo).
struct BackupSnapshot: Equatable, Identifiable {
    var path = ""
    var name = ""
    var automatic = false
    var when = ""
    var id: String { path }

    init(path: String = "", name: String = "", automatic: Bool = false, when: String = "") {
        self.path = path; self.name = name; self.automatic = automatic; self.when = when
    }

    init(_ v: SettingValue) {
        path = v["path"]?.stringValue ?? ""
        name = v["name"]?.stringValue ?? ""
        automatic = v["automatic"]?.boolValue ?? false
        when = v["when"]?.stringValue ?? ""
    }

    /// "2026-11-26  14:05   name", as the classic list shows it.
    var label: String {
        let date = when.count >= 16 ? "\(when.prefix(10))  \(when.dropFirst(11).prefix(5))" : when
        let tail = !name.isEmpty ? name : automatic ? "(automatic)" : "(manual)"
        return "\(date)   \(tail)"
    }
}

/// One group a backup file can restore.
struct BackupSection: Equatable, Identifiable {
    var id: String
    var label: String
    var desc: String
    var layout: Bool

    init(_ v: SettingValue) {
        id = v["id"]?.stringValue ?? ""
        label = v["label"]?.stringValue ?? id
        desc = v["desc"]?.stringValue ?? ""
        layout = v["layout"]?.boolValue ?? false
    }

    /// The panel layout is disruptive, so it starts unticked.
    nonisolated static func defaultChosen(_ sections: [BackupSection]) -> Set<String> {
        Set(sections.filter { !$0.layout }.map(\.id))
    }

    /// The sections the engine applies as soon as they are restored, with no restart.
    nonisolated static let appliedLive: Set<String> = ["mcp"]

    /// Whether a restore of `chosen` needs Lyra restarted to take full effect.
    nonisolated static func needsRestart(_ chosen: [String]) -> Bool {
        !Set(chosen).isSubset(of: appliedLive)
    }
}

/// Settings → Backup & Restore, natively (SettingsDialog::buildBackupRestoreTab).
struct BackupSettingsPane: View {
    @Bindable var store: SettingsStore

    @State private var selected: String?

    private var snapshots: [BackupSnapshot] {
        store.page("backup.snapshots", .list([])).listValue.map(BackupSnapshot.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsNote("Back up your whole Lyra configuration, keep automatic dated snapshots, and restore just the parts you choose. Backups never include your radio's address, so a file is safe to share or carry to another Mac.")
            SettingsCard("Export a backup file", subtitle: "Save everything to a .lyra file") {
                Button("Export to a file…") { exportBackup() }.buttonStyle(ConsoleChipButtonStyle(.on))
            }
            snapshotsCard
            maintenanceCard
        }
    }

    // MARK: Snapshots

    private var snapshotsCard: some View {
        let list = snapshots
        let dir = store.page("backup.dir", .string("")).stringValue ?? ""
        return SettingsCard("Snapshots", subtitle: "Automatic dated backups plus any you save by hand") {
            HStack(spacing: 18) {
                SettingsRow("Auto-snapshot every", help: "0 = don't take automatic snapshots") {
                    SettingsNumberField("Auto-snapshot every", value: store.pageInt("backup.autoEvery", 10),
                                        range: 0...100, suffix: "launches", zeroText: "Off")
                }
                SettingsRow("Keep the newest", help: "Older automatic snapshots beyond this are deleted; snapshots you name are always kept.") {
                    SettingsNumberField("Keep the newest", value: store.pageInt("backup.keepCount", 8), range: 1...50)
                }
            }
            VStack(spacing: 2) {
                ForEach(list) { s in snapshotRow(s) }
                if list.isEmpty {
                    SettingsNote("No snapshots yet.").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 8).fill(LyraDS.Palette.void.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LyraDS.Palette.chipBorder))
            HStack(spacing: 8) {
                Text("Stored in: \(dir)").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
                    .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: dir, isDirectory: true))
                }
                .buttonStyle(ConsoleChipButtonStyle(.plain)).disabled(dir.isEmpty)
            }
            HStack(spacing: 8) {
                Button("Save snapshot now…") { saveSnapshot() }
                    .buttonStyle(ConsoleChipButtonStyle(.on))
                Button("Restore selected…") { if let s = selected { beginRestore(s) } }
                    .buttonStyle(ConsoleChipButtonStyle(.plain)).disabled(selected == nil)
                Button("Export selected…") { if let s = selected { exportSnapshot(s) } }
                    .buttonStyle(ConsoleChipButtonStyle(.plain)).disabled(selected == nil)
                Button("Delete") { deleteSelected() }
                    .buttonStyle(ConsoleChipButtonStyle(.warn)).disabled(selected == nil)
                Spacer()
                Button("Restore from file…") { restoreFromFile() }.buttonStyle(ConsoleChipButtonStyle(.plain))
            }
        }
    }

    private func snapshotRow(_ s: BackupSnapshot) -> some View {
        let isSel = selected == s.path
        return Text(s.label)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(s.automatic ? LyraDS.Palette.textMuted : LyraDS.Palette.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(isSel ? LyraDS.Palette.cyan.opacity(0.18) : .clear))
            .contentShape(Rectangle())
            .onTapGesture { selected = isSel ? nil : s.path }
            .accessibilityAddTraits(isSel ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Maintenance

    private var maintenanceCard: some View {
        SettingsCard("Maintenance & recovery", subtitle: "Both take effect on the next launch") {
            SettingsNote("On first run Lyra tunes its FFT math to your Mac and caches it, so later launches start fast. If you move to a different Mac, rebuild it so it re-tunes to the new hardware.")
            Button("Rebuild FFT optimization on next start") { rebuildWisdom() }
                .buttonStyle(ConsoleChipButtonStyle(.plain))
            SettingsNote("The panic button: put every Lyra setting back to how a fresh install behaves. A snapshot is saved first, so you can restore your old setup from the list above. Your saved snapshots and the FFT cache are kept.")
            Button("Reset to factory defaults…") { factoryReset() }
                .buttonStyle(ConsoleChipButtonStyle(.warn))
        }
    }

    // MARK: Files

    private static let lyraType = UTType(filenameExtension: "lyra") ?? .data

    private var lastExportDir: URL {
        let d = store.page("qs:backup/lastExportDir", .string("")).stringValue ?? ""
        return d.isEmpty ? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                         : URL(fileURLWithPath: d, isDirectory: true)
    }

    private func savePanel(_ title: String, name: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        panel.directoryURL = lastExportDir
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [Self.lyraType]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func exportBackup() {
        guard let url = savePanel("Export Lyra settings", name: "lyra-backup.lyra") else { return }
        if store.perform("backup.export", .string(url.path))?.boolValue == true {
            SettingsDialogs.notify("Exported", "Saved your settings to:\n\(url.path)")
        } else {
            SettingsDialogs.notify("Export failed", "Couldn't write the file:\n\(url.path)", warning: true)
        }
    }

    private func exportSnapshot(_ path: String) {
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard let url = savePanel("Export snapshot to a file", name: name) else { return }
        if store.perform("backup.exportSnapshot", .map(["from": .string(path), "to": .string(url.path)]))?.boolValue == true {
            SettingsDialogs.notify("Exported", "Copied the snapshot to:\n\(url.path)")
        } else {
            SettingsDialogs.notify("Export failed", "Couldn't copy to:\n\(url.path)\n\nPick a folder other than the snapshot's own.",
                                   warning: true)
        }
    }

    private func restoreFromFile() {
        let panel = NSOpenPanel()
        panel.title = "Restore from a backup file"
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        panel.allowedContentTypes = [Self.lyraType, .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        beginRestore(url.path)
    }

    private func beginRestore(_ path: String) {
        let sections = store.list("backup.sections", .string(path)).map(BackupSection.init)
        guard !sections.isEmpty else {
            SettingsDialogs.notify("Restore", "That file doesn't look like a Lyra backup.", warning: true)
            return
        }
        guard let chosen = SettingsDialogs.checklist(
            "Choose what to bring back",
            "Tick the groups to restore from this backup. Unticked groups stay exactly as they are now, so you can revert just the part you broke. Your radio address is never touched.",
            items: sections.map { ($0.id, $0.label, $0.desc) },
            initiallyOn: BackupSection.defaultChosen(sections), button: "Restore"),
            !chosen.isEmpty else { return }
        let n = store.perform("backup.restore", .map(["path": .string(path),
                                                       "sections": .list(chosen.map(SettingValue.string))]))?.intValue ?? 0
        guard n > 0 else { return }
        let restored = "Restored \(n) setting\(n == 1 ? "" : "s") from the backup."
        guard BackupSection.needsRestart(chosen) else {
            SettingsDialogs.notify("Restore", restored + " They are in effect now.")
            return
        }
        offerRestart(restored + " Restart Lyra now so every change takes effect cleanly?")
    }

    // MARK: Actions

    private func saveSnapshot() {
        guard let name = SettingsDialogs.prompt("Save snapshot", "Name this snapshot (optional).",
                                                placeholder: "Name (optional)", button: "Save", allowEmpty: true)
        else { return }
        if store.perform("backup.snapshot", .string(name))?.boolValue != true {
            SettingsDialogs.notify("Snapshot", "Couldn't save the snapshot.", warning: true)
        }
    }

    private func deleteSelected() {
        guard let s = selected else { return }
        let label = snapshots.first { $0.path == s }?.label ?? ""
        guard SettingsDialogs.confirm("Delete this snapshot?", label, button: "Delete", destructive: true) else { return }
        store.perform("backup.deleteSnapshot", .string(s))
        selected = nil
    }

    private func rebuildWisdom() {
        guard SettingsDialogs.confirm(
            "Rebuild FFT optimization",
            "Delete the cached FFT plans so Lyra rebuilds them the next time you start it? The rebuild is a one-time step that can take several minutes, during which the window stays unresponsive. This is normal.",
            button: "Rebuild on next start") else { return }
        if store.perform("backup.rebuildWisdom")?.boolValue == true {
            SettingsDialogs.notify("Rebuild armed", "The FFT optimization will rebuild the next time you start Lyra.")
        } else {
            let path = store.page("backup.wisdomPath", .string("")).stringValue ?? ""
            SettingsDialogs.notify("Couldn't clear the cache", "Lyra couldn't delete the cached file:\n\(path)", warning: true)
        }
    }

    private func factoryReset() {
        guard SettingsDialogs.confirm(
            "Reset to factory defaults",
            "This puts EVERY Lyra setting back to its default: bands, profiles, calibrations, network, all of it. A snapshot is saved first so you can undo this from the Snapshots list. Your saved snapshots and the FFT cache are not touched.",
            button: "Reset", destructive: true) else { return }
        store.perform("backup.factoryReset")
        offerRestart("Restart Lyra to finish the reset. Everything comes back at factory defaults. If it wasn't what you wanted, restore the “Before factory reset” snapshot.")
    }

    private func offerRestart(_ message: String) {
        guard SettingsDialogs.confirm("Restart Lyra", message, button: "Restart now") else { return }
        if store.perform("backup.restart")?.boolValue != true {
            SettingsDialogs.notify("Restart", "Couldn't restart automatically. Quit and reopen Lyra.", warning: true)
        }
    }
}

#Preview("Backup") {
    let backend = MockSettingsBackend()
    backend.pageValues["backup.snapshots"] = .list([
        BackupSnapshot(path: "/a", name: "Before contest", when: "2026-11-26T14:05:00").value,
        BackupSnapshot(path: "/b", automatic: true, when: "2026-11-20T08:00:00").value,
    ])
    backend.pageValues["backup.dir"] = .string("~/Library/Application Support/Lyra/snapshots")
    return BackupSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}

extension BackupSnapshot {
    var value: SettingValue {
        .map(["path": .string(path), "name": .string(name), "automatic": .bool(automatic), "when": .string(when)])
    }
}
