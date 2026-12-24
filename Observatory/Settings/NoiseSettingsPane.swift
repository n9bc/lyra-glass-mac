import AppKit
import SwiftUI

/// One saved NR-C noise profile.
struct NoiseProfileItem: Identifiable, Equatable {
    let name: String
    let info: String
    var id: String { name }

    init(name: String, info: String = "") {
        self.name = name
        self.info = info
    }

    init(_ value: SettingValue) {
        name = value["name"]?.stringValue ?? ""
        info = value["info"]?.stringValue ?? ""
    }
}

/// Settings → Noise, natively (SettingsDialog::buildNoiseTab): the captured noise profiles,
/// rename / delete / open folder, and the profile to load at startup.
struct NoiseSettingsPane: View {
    @Bindable var store: SettingsStore

    @State private var selection: Set<String> = []

    static let autoLoadKey = "qs:dsp/noiseAutoLoadProfile"

    private var profiles: [NoiseProfileItem] {
        store.list("noise.list").map(NoiseProfileItem.init).filter { !$0.name.isEmpty }
    }

    private var folder: String { store.page("noise.dir", .string("")).stringValue ?? "" }

    /// "Delete 2 selected profiles?" — the classic dialog's wording.
    nonisolated static func deletePrompt(_ count: Int) -> String {
        "Delete \(count) selected profile\(count == 1 ? "" : "s")? This removes the file\(count == 1 ? "" : "s")."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            profilesCard
            autoLoadCard
            if !folder.isEmpty {
                SettingsNote("Profiles are stored as .lnp files in \(folder)")
            }
        }
        .onChange(of: profiles) { _, list in
            selection.formIntersection(list.map(\.name))
        }
    }

    private var profilesCard: some View {
        SettingsCard("Captured noise profiles") {
            if profiles.isEmpty {
                SettingsNote("No profiles yet. Capture one from the NR-C control on the console.")
            } else {
                VStack(spacing: 2) {
                    ForEach(profiles) { p in profileRow(p) }
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 8).fill(LyraDS.Palette.void.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LyraDS.Palette.chipBorder))
            }
            HStack(spacing: 8) {
                Button("Rename…") { if let old = selection.first { rename(old) } }
                .buttonStyle(ConsoleChipButtonStyle(.plain))
                .disabled(selection.count != 1)
                Button("Delete") { deleteSelected() }
                    .buttonStyle(ConsoleChipButtonStyle(.warn))
                    .disabled(selection.isEmpty)
                Spacer()
                Button("Open folder") {
                    if !folder.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
                }
                .buttonStyle(ConsoleChipButtonStyle(.plain))
                .disabled(folder.isEmpty)
            }
        }
    }

    private func profileRow(_ p: NoiseProfileItem) -> some View {
        let selected = selection.contains(p.name)
        return HStack(spacing: 10) {
            Text(p.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LyraDS.Palette.textPrimary)
            if !p.info.isEmpty {
                Text(p.info).font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(selected ? LyraDS.Palette.cyan.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture {
            // Command-click adds to the selection, as in the classic list.
            if NSEvent.modifierFlags.contains(.command) {
                if selected { selection.remove(p.name) } else { selection.insert(p.name) }
            } else {
                selection = [p.name]
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var autoLoadCard: some View {
        SettingsCard("Auto-load on startup") {
            SettingsRow("Profile") {
                SettingsMenuPicker("Auto-load profile",
                                   selection: store.pageString(Self.autoLoadKey, ""),
                                   options: [("", "None (start with NR-C off)")]
                                       + profiles.map { ($0.name, $0.name) })
            }
            SettingsNote("Loads this profile at launch and re-enables NR-C if it was on last time. Skipped (NR-C stays off) if the profile no longer matches your sample rate; recapture it at the new rate.")
        }
    }

    private func rename(_ old: String) {
        guard let name = SettingsDialogs.prompt("Rename profile", text: old, placeholder: "New name", button: "Rename"),
              name != old else { return }
        let ok = store.perform("noise.rename", .map(["old": .string(old), "new": .string(name)]))?.boolValue ?? false
        if ok { selection = [name] } else { SettingsDialogs.notify("Couldn't rename", "That name is already in use.") }
    }

    private func deleteSelected() {
        guard !selection.isEmpty,
              SettingsDialogs.confirm(Self.deletePrompt(selection.count), button: "Delete", destructive: true) else { return }
        store.perform("noise.delete", .list(selection.sorted().map { .string($0) }))
        selection.removeAll()
    }
}

#Preview("Noise") {
    let backend = MockSettingsBackend()
    backend.actionResults["noise.list"] = .list([
        .map(["name": .string("40m evening"), "info": .string("192 kHz · FFT 4096")]),
        .map(["name": .string("Plasma TV"), "info": .string("96 kHz · FFT 4096")]),
    ])
    return NoiseSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
