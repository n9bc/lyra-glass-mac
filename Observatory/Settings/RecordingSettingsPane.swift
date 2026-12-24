import AppKit
import SwiftUI

/// One saved recorder session folder.
struct RecordingSession: Identifiable, Equatable {
    let name: String
    let path: String
    let bytes: Int
    var id: String { path }

    init(name: String, path: String, bytes: Int) {
        self.name = name
        self.path = path
        self.bytes = bytes
    }

    init(_ v: SettingValue) {
        name = v["name"]?.stringValue ?? ""
        path = v["path"]?.stringValue ?? ""
        bytes = v["bytes"]?.intValue ?? 0
    }
}

/// Settings → Recording, natively (SettingsDialog::buildRecordingTab): where sessions are
/// saved, snapshots, limits, the storage cap, the saved sessions and Convert to MP4.
struct RecordingSettingsPane: View {
    @Bindable var store: SettingsStore

    @State private var selection: Set<String> = []

    /// "1.5 MB" / "2.25 GB", as the classic list shows sizes.
    nonisolated static func size(_ bytes: Int) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        return mb >= 1024 ? String(format: "%.2f GB", mb / 1024) : String(format: "%.1f MB", mb)
    }

    /// "3 sessions · 1.2 GB of 5.00 GB cap", and whether the total is over the cap.
    nonisolated static func summary(count: Int, total: Int, capMB: Int) -> (text: String, over: Bool) {
        var text = "\(count) session\(count == 1 ? "" : "s") · \(size(total))"
        let capBytes = capMB * 1024 * 1024
        if capMB > 0 { text += " of \(size(capBytes)) cap" }
        return (text, capMB > 0 && total > capBytes)
    }

    nonisolated static func deletePrompt(_ names: [String]) -> String {
        names.count == 1
            ? "Permanently delete this session folder? This cannot be undone.\n\n\(names[0])"
            : "Permanently delete these \(names.count) session folders? This cannot be undone.\n\n"
                + names.joined(separator: "\n")
    }

    private var sessions: [RecordingSession] {
        store.list("rec.sessions").map(RecordingSession.init).filter { !$0.path.isEmpty }
    }
    private var root: String { store.page("rec.root", .string("")).stringValue ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsNote("Record the receive audio to a timestamped session folder, with snapshots of the panadapter and waterfall. Start and stop from the Recorder chip in the header; this page sets where sessions are saved, how they are limited, and lists what you've saved.")
            folderCard
            SettingsColumns {
                VStack(spacing: 14) { snapshotsCard; storageCard }
                limitsCard
            }
            sessionsCard
            ffmpegCard
        }
        .onChange(of: sessions) { _, list in selection.formIntersection(list.map(\.path)) }
    }

    private var folderCard: some View {
        SettingsCard("Recordings folder") {
            SettingsRow("Save to") {
                HStack(spacing: 8) {
                    Text(root).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Browse…") { chooseFolder() }.buttonStyle(ConsoleChipButtonStyle(.plain))
                    Button("Default") { store.setPage("rec.path", .string("")) }
                        .buttonStyle(ConsoleChipButtonStyle(.plain))
                        .help("Use the default folder, ~/Lyra/Recordings")
                }
            }
        }
    }

    private var snapshotsCard: some View {
        SettingsCard("Snapshots") {
            SettingsCheck("Capture panadapter / waterfall snapshots",
                          isOn: store.pageBool("recorder:snapshotsOn", true))
            SettingsRow("Rate") {
                SettingsNumberField("Snapshot rate", value: Binding(
                    get: { (store.page("rec.snapshotsPerMin", .double(5)).doubleValue ?? 5).rounded() },
                    set: { store.setPage("rec.snapshotsPerMin", .double($0)) }),
                    range: 1...30, suffix: "/ min")
            }
        }
    }

    private var limitsCard: some View {
        SettingsCard("Auto-split and time limit") {
            SettingsRow("Split every") {
                SettingsNumberField("Split every", value: store.pageInt("rec.splitMinutes", 0),
                                    range: 0...600, suffix: "min", zeroText: "Off")
            }
            SettingsRow("…or every") {
                let saved = store.page("rec.splitMB", .int(0)).intValue ?? 0
                // Keep a legacy custom size selectable, as the classic combo does.
                let sizes = [5, 10, 15, 25] + ([0, 5, 10, 15, 25].contains(saved) ? [] : [saved])
                SettingsMenuPicker("Split size", selection: store.pageInt("rec.splitMB", 0),
                                   options: [(0, "Off")] + sizes.map { ($0, "\($0) MB") })
            }
            SettingsRow("Hard stop after", help: "The “did I leave it running?” guard.") {
                SettingsNumberField("Hard stop after", value: store.pageInt("rec.hardLimitMin", 10),
                                    range: 0...600, suffix: "min", zeroText: "Off")
            }
        }
    }

    private var storageCard: some View {
        SettingsCard("Storage cap") {
            SettingsRow("Max total") {
                SettingsNumberField("Storage cap", value: store.pageInt("rec.capMB", 5120),
                                    range: 0...1_000_000, step: 512, suffix: "MB", zeroText: "No cap")
            }
            SettingsCheck("Auto-delete oldest sessions when over the cap",
                          isOn: store.pageBool("rec.autoPrune", false))
        }
    }

    private var sessionsCard: some View {
        let list = sessions
        let cap = store.page("rec.capMB", .int(5120)).intValue ?? 0
        let sum = Self.summary(count: list.count, total: list.reduce(0) { $0 + $1.bytes }, capMB: cap)
        let one = selection.count == 1 ? list.first { selection.contains($0.path) } : nil
        return SettingsCard("Recorded sessions") {
            if list.isEmpty {
                SettingsNote("No sessions yet.")
            } else {
                ScrollView {
                    VStack(spacing: 2) { ForEach(list) { sessionRow($0) } }.padding(4)
                }
                .frame(maxHeight: 220)
                .background(RoundedRectangle(cornerRadius: 8).fill(LyraDS.Palette.void.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LyraDS.Palette.chipBorder))
            }
            SettingsNote(sum.text, tone: sum.over ? LyraDS.Palette.pink : LyraDS.Palette.textMuted)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                conversionControls(one)
            }
        }
    }

    @ViewBuilder
    private func conversionControls(_ one: RecordingSession?) -> some View {
        let busy = store.page("converter:busy", .bool(false)).boolValue ?? false
        let ffmpeg = store.page("converter:ffmpegAvailable", .bool(false)).boolValue ?? false
        let status = store.page("rec.convertStatus", .map([:]))
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(busy ? "Converting…" : "Convert to MP4") {
                    if let one { store.perform("rec.convert", .string(one.path)) }
                }
                .buttonStyle(ConsoleChipButtonStyle(.on))
                .disabled(busy || !ffmpeg || one == nil)
                Button("Open folder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: one?.path ?? root))
                }
                .buttonStyle(ConsoleChipButtonStyle(.plain))
                .disabled(busy || root.isEmpty)
                Button("Rename…") { if let one { rename(one) } }
                .buttonStyle(ConsoleChipButtonStyle(.plain))
                .disabled(busy || one == nil)
                Button("Delete") { deleteSelected() }
                    .buttonStyle(ConsoleChipButtonStyle(.warn))
                    .disabled(busy || selection.isEmpty)
                Spacer()
                Button("Refresh") { store.refreshAll() }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .disabled(busy)
            }
            if busy {
                ProgressView(value: Double(store.page("converter:progress", .int(0)).intValue ?? 0), total: 100)
                    .tint(LyraDS.Palette.cyan)
            }
            if let msg = status["message"]?.stringValue, !msg.isEmpty {
                SettingsNote(msg, tone: status["failed"]?.boolValue == true ? LyraDS.Palette.pink
                                                                            : LyraDS.Palette.textMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sessionRow(_ s: RecordingSession) -> some View {
        let selected = selection.contains(s.path)
        return HStack(spacing: 10) {
            Text(s.name).font(.system(size: 12, weight: .medium)).foregroundStyle(LyraDS.Palette.textPrimary)
            Text(Self.size(s.bytes)).font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? LyraDS.Palette.cyan.opacity(0.18) : .clear))
        .contentShape(Rectangle())
        .onTapGesture {
            // Command-click selects several (the classic "Select multiple").
            if NSEvent.modifierFlags.contains(.command) {
                if selected { selection.remove(s.path) } else { selection.insert(s.path) }
            } else {
                selection = [s.path]
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var ffmpegCard: some View {
        SettingsCard("Video encoder (ffmpeg)") {
            SettingsRow("ffmpeg") {
                HStack(spacing: 8) {
                    let path = store.page("converter:ffmpegPath", .string("")).stringValue ?? ""
                    Text(path.isEmpty ? "Not found" : path)
                        .font(.system(size: 12))
                        .foregroundStyle(path.isEmpty ? LyraDS.Palette.pink : LyraDS.Palette.green)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Browse…") { chooseFfmpeg() }.buttonStyle(ConsoleChipButtonStyle(.plain))
                }
            }
            SettingsNote("Convert to MP4 uses ffmpeg. Install it (for example with Homebrew: brew install ffmpeg), then Browse to it if Lyra doesn't find it.")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose recordings folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if !root.isEmpty { panel.directoryURL = URL(fileURLWithPath: root) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.setPage("rec.path", .string(url.path))
    }

    private func chooseFfmpeg() {
        let panel = NSOpenPanel()
        panel.title = "Locate ffmpeg"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.setPage("converter:ffmpegPath", .string(url.path))
    }

    private func rename(_ s: RecordingSession) {
        guard let name = SettingsDialogs.prompt("Rename session", text: s.name, placeholder: "New folder name",
                                                button: "Rename"), name != s.name else { return }
        let reason = store.perform("rec.rename", .map(["path": .string(s.path), "new": .string(name)]))?
            .stringValue ?? ""
        if reason.isEmpty { selection.removeAll() } else { SettingsDialogs.notify("Rename session", reason) }
    }

    private func deleteSelected() {
        let names = sessions.filter { selection.contains($0.path) }.map(\.name)
        guard !names.isEmpty,
              SettingsDialogs.confirm(Self.deletePrompt(names), button: "Delete", destructive: true) else { return }
        store.perform("rec.delete", .list(selection.sorted().map { .string($0) }))
        selection.removeAll()
    }
}

#Preview("Recording") {
    let backend = MockSettingsBackend()
    backend.pageValues["rec.root"] = .string("/Users/op/Lyra/Recordings")
    backend.actionResults["rec.sessions"] = .list([
        RecordingSession(name: "2026-11-26_1830", path: "/r/a", bytes: 48_000_000).value,
    ])
    return RecordingSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}

extension RecordingSession {
    var value: SettingValue { .map(["name": .string(name), "path": .string(path), "bytes": .int(bytes)]) }
}
