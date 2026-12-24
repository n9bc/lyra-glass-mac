import AppKit
import SwiftUI

/// The quick-edit fields of a stored profile (lyra::profile::Profile).
struct ProfileEdits: Equatable {
    var rxBandwidth = 0
    var txBandwidth = 0
    var filterLow = 0
    var txFilterLow = 0
    var bwLocked = false
    var micSource = "mic1"
    var micGainDb = 0.0
    var micBoost = false
    var agcMode = "med"
    var levelerOn = false
    var phrotEnabled = true
    var autoMuteOnTx = true

    init() {}

    init(_ v: SettingValue) {
        rxBandwidth = v["rxBandwidth"]?.intValue ?? 0
        txBandwidth = v["txBandwidth"]?.intValue ?? 0
        filterLow = v["filterLow"]?.intValue ?? 0
        txFilterLow = v["txFilterLow"]?.intValue ?? 0
        bwLocked = v["bwLocked"]?.boolValue ?? false
        micSource = v["micSource"]?.stringValue ?? "mic1"
        micGainDb = v["micGainDb"]?.doubleValue ?? 0
        micBoost = v["micBoost"]?.boolValue ?? false
        agcMode = v["agcMode"]?.stringValue ?? "med"
        levelerOn = v["levelerOn"]?.boolValue ?? false
        phrotEnabled = v["phrotEnabled"]?.boolValue ?? true
        autoMuteOnTx = v["autoMuteOnTx"]?.boolValue ?? true
    }

    var value: SettingValue {
        .map(["rxBandwidth": .int(rxBandwidth), "txBandwidth": .int(txBandwidth), "filterLow": .int(filterLow),
              "txFilterLow": .int(txFilterLow), "bwLocked": .bool(bwLocked), "micSource": .string(micSource),
              "micGainDb": .double(micGainDb), "micBoost": .bool(micBoost), "agcMode": .string(agcMode),
              "levelerOn": .bool(levelerOn), "phrotEnabled": .bool(phrotEnabled), "autoMuteOnTx": .bool(autoMuteOnTx)])
    }

    /// With the lock on, the RX and TX filter lows move together (the classic spin boxes).
    mutating func setLow(_ v: Int, tx: Bool) {
        if tx { txFilterLow = v } else { filterLow = v }
        if bwLocked { filterLow = v; txFilterLow = v }
    }
}

/// A profile's companion app (CompanionLauncher::Config).
struct CompanionConfig: Equatable {
    var enabled = false
    var name = ""
    var command = ""
    var args = ""
    var delayMs = 2500

    init() {}

    init(_ v: SettingValue) {
        enabled = v["enabled"]?.boolValue ?? false
        name = v["name"]?.stringValue ?? ""
        command = v["command"]?.stringValue ?? ""
        args = v["args"]?.stringValue ?? ""
        delayMs = v["delayMs"]?.intValue ?? 2500
    }

    var value: SettingValue {
        .map(["enabled": .bool(enabled), "name": .string(name), "command": .string(command),
              "args": .string(args), "delayMs": .int(delayMs)])
    }
}

/// Settings → Profiles, natively (SettingsDialog::buildProfilesTab).
struct ProfilesSettingsPane: View {
    @Bindable var store: SettingsStore

    @State private var selected: String?
    @State private var edits = ProfileEdits()
    @State private var saved = ProfileEdits()

    private var state: SettingValue { store.page("prof.state", .map([:])) }
    private var names: [String] { state["names"]?.listValue.compactMap(\.stringValue) ?? [] }
    private var active: String { state["active"]?.stringValue ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsNote("A profile bundles the operator TX/RX chain (bandwidth and lock, mic source and gain, drive, TCI gains, AGC, auto-mute, TX timeout), not the operating mode. Switching is manual; the per-mode table recalls a profile when you change mode, and at startup for the restored mode.")
            listCard
            if let selected { editCard(selected) }
            SettingsColumns {
                if let selected { CompanionCard(store: store, profile: selected) }
                bindingsCard
            }
        }
        .onAppear { if selected == nil { select(active.isEmpty ? names.first : active) } }
        .onChange(of: names) { _, list in
            if let s = selected, !list.contains(s) { select(active.isEmpty ? list.first : active) }
        }
    }

    private func select(_ name: String?) {
        selected = name
        let e = name.flatMap { store.read("prof.get", .string($0)) }.map(ProfileEdits.init) ?? ProfileEdits()
        edits = e
        saved = e
    }

    private func saveAs() {
        guard let name = SettingsDialogs.prompt("Save profile as", "Capture the current live settings into a new profile.",
                                                placeholder: "Profile name", button: "Save") else { return }
        store.perform("prof.saveAs", .string(name))
        select(name)
    }

    private func rename(_ old: String) {
        guard let name = SettingsDialogs.prompt("Rename profile", text: old, placeholder: "Profile name",
                                                button: "Rename"), name != old else { return }
        store.perform("prof.rename", .map(["old": .string(old), "new": .string(name)]))
        select(name)
    }

    private func delete(_ name: String) {
        guard SettingsDialogs.confirm("Delete profile “\(name)”?", "This can't be undone.", button: "Delete",
                                      destructive: true) else { return }
        store.perform("prof.remove", .string(name))
        select(active.isEmpty ? names.first : active)
    }

    // MARK: List

    private var listCard: some View {
        let list = names
        let def = state["default"]?.stringValue ?? ""
        let modified = state["modified"]?.boolValue ?? false
        return SettingsCard("Profiles") {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 2) {
                    ForEach(list, id: \.self) { n in profileRow(n, active: n == active, isDefault: n == def) }
                    if list.isEmpty {
                        SettingsNote("No profiles yet. Set up your chain, then Save As.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(4)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .top)
                .background(RoundedRectangle(cornerRadius: 8).fill(LyraDS.Palette.void.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LyraDS.Palette.chipBorder))
                VStack(alignment: .leading, spacing: 6) {
                    button("Save", help: "Overwrite the active profile with the current live settings.") {
                        if active.isEmpty { saveAs() } else { store.perform("prof.saveActive") }
                    }
                    button("Save As…", help: "Capture the current live settings into a new profile.") { saveAs() }
                    button("Load", disabled: selected == nil) {
                        if let s = selected, store.perform("prof.load", .string(s))?.boolValue != true {
                            SettingsDialogs.notify("Profiles", "Profiles can't be switched while transmitting. Drop out of transmit and try again.")
                        }
                    }
                    button("Rename…", disabled: selected == nil) { if let s = selected { rename(s) } }
                    button("Delete", style: .warn, disabled: selected == nil) { if let s = selected { delete(s) } }
                    button("Set Default", help: "Load this profile at startup.", disabled: selected == nil) {
                        if let s = selected { store.perform("prof.setDefault", .string(s)) }
                    }
                }
                .frame(width: 120)
            }
            SettingsNote(list.isEmpty ? "" : active.isEmpty ? "\(list.count) profile\(list.count == 1 ? "" : "s")."
                         : "Active: \(active)\(modified ? "  ● modified" : "")",
                         tone: modified ? LyraDS.Palette.yellow : LyraDS.Palette.textMuted)
        }
    }

    private func button(_ title: String, help: String = "", style: ConsoleChipStyle = .plain,
                        disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(ConsoleChipButtonStyle(style, fullWidth: true))
            .disabled(disabled)
            .help(help)
    }

    private func profileRow(_ name: String, active: Bool, isDefault: Bool) -> some View {
        let isSel = selected == name
        return HStack(spacing: 8) {
            Text(name).font(.system(size: 12, weight: active ? .bold : .medium))
                .foregroundStyle(LyraDS.Palette.textPrimary)
            if isDefault { Text("default").font(.system(size: 10)).foregroundStyle(LyraDS.Palette.textMuted) }
            Spacer()
            if active {
                Text("ACTIVE").font(.system(size: 9, weight: .bold)).foregroundStyle(LyraDS.Palette.green)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(LyraDS.Palette.green.opacity(0.6)))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSel ? LyraDS.Palette.cyan.opacity(0.18) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { select(name) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSel ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Quick edit

    private func editCard(_ name: String) -> some View {
        let dirty = edits != saved
        let mics = store.page("prof.micSources", .list([])).listValue
        return SettingsCard("Selected profile: view and quick edit",
                            subtitle: name == active ? "Editing “\(name)”, the active profile. After Apply, Load it again to hear the change."
                                                     : "Editing “\(name)”") {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsRow("RX bandwidth") {
                        SettingsNumberField("RX bandwidth", value: $edits.rxBandwidth, range: 0...20000, step: 50, suffix: "Hz")
                    }
                    SettingsRow("RX filter low") {
                        SettingsNumberField("RX filter low", value: Binding(get: { edits.filterLow },
                                                                           set: { edits.setLow($0, tx: false) }),
                                            range: 0...5000, step: 10, suffix: "Hz")
                    }
                    SettingsRow("Mic source") {
                        SettingsMenuPicker("Mic source", selection: $edits.micSource,
                                           options: mics.compactMap { m in
                                               guard let t = m["token"]?.stringValue, m["enabled"]?.boolValue != false
                                               else { return nil }
                                               return (t, m["label"]?.stringValue ?? t)
                                           })
                    }
                    SettingsRow("AGC") {
                        SettingsMenuPicker("AGC", selection: $edits.agcMode,
                                           options: [("off", "Off"), ("fast", "Fast"), ("med", "Medium"), ("slow", "Slow")])
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    SettingsRow("TX bandwidth") {
                        SettingsNumberField("TX bandwidth", value: $edits.txBandwidth, range: 0...20000, step: 50, suffix: "Hz")
                    }
                    SettingsRow("TX filter low") {
                        SettingsNumberField("TX filter low", value: Binding(get: { edits.txFilterLow },
                                                                           set: { edits.setLow($0, tx: true) }),
                                            range: 0...5000, step: 10, suffix: "Hz")
                    }
                    SettingsRow("Mic gain") {
                        SettingsNumberField("Mic gain", value: $edits.micGainDb, range: -90...40, step: 0.5,
                                            decimals: 1, suffix: "dB")
                    }
                    SettingsCheck("Lock TX/RX BW", isOn: Binding(get: { edits.bwLocked }, set: { on in
                        edits.bwLocked = on
                        if on { edits.txFilterLow = edits.filterLow }
                    }))
                }
                if !SettingsCatalog.isOne { VStack(alignment: .leading, spacing: 10) { switches } }
            }
            // The one Settings window's page has no room for a third column.
            if SettingsCatalog.isOne { HStack(spacing: 18) { switches } }
            HStack(spacing: 8) {
                SettingsNote("Edits the saved profile only. Load it to apply live.")
                Spacer()
                if dirty {
                    Text("● Unsaved changes").font(.system(size: 11, weight: .bold)).foregroundStyle(LyraDS.Palette.yellow)
                }
                Button("Revert") { edits = saved }
                    .buttonStyle(ConsoleChipButtonStyle(.plain)).disabled(!dirty)
                Button("Apply changes") {
                    store.perform("prof.update", .map(["name": .string(name), "fields": edits.value]))
                    select(name)
                }
                .buttonStyle(ConsoleChipButtonStyle(.on)).disabled(!dirty)
            }
        }
    }

    @ViewBuilder private var switches: some View {
        SettingsCheck("20 dB mic boost", isOn: $edits.micBoost)
        SettingsCheck("Leveler on", isOn: $edits.levelerOn)
        SettingsCheck("PHROT on", isOn: $edits.phrotEnabled)
        SettingsCheck("Auto-mute on TX", isOn: $edits.autoMuteOnTx)
    }

    // MARK: Bindings

    private var bindingsCard: some View {
        let families = state["families"]?.listValue.compactMap(\.stringValue) ?? []
        let bindings = state["bindings"]?.mapValue ?? [:]
        let options: [(value: String, title: String)] = [("", "(none)")] + names.map { ($0, $0) }
        return SettingsCard("Auto-recall by mode family") {
            ForEach(families, id: \.self) { f in
                SettingsRow(f) {
                    SettingsMenuPicker("\(f) profile", selection: Binding(
                        get: { bindings[f]?.stringValue ?? "" },
                        set: { store.perform("prof.bind", .map(["family": .string(f), "name": .string($0)])) }),
                        options: options)
                }
            }
        }
    }
}

/// The selected profile's companion app; saved on every change, as the classic fields are.
struct CompanionCard: View {
    @Bindable var store: SettingsStore
    let profile: String
    @State private var result: String?

    private var config: CompanionConfig {
        store.read("comp.get", .string(profile)).map(CompanionConfig.init) ?? CompanionConfig()
    }

    private func save(_ edit: (inout CompanionConfig) -> Void) {
        var c = config
        edit(&c)
        store.perform("comp.set", .map(["profile": .string(profile), "config": c.value]))
    }

    private func field(_ key: WritableKeyPath<CompanionConfig, String>) -> Binding<String> {
        Binding(get: { config[keyPath: key] }, set: { v in save { $0[keyPath: key] = v } })
    }

    var body: some View {
        let c = config
        SettingsCard("Companion app", subtitle: "Launches when you select this profile") {
            SettingsCheck("Launch a program when this profile is selected",
                          isOn: Binding(get: { c.enabled }, set: { on in save { $0.enabled = on } }))
            Group {
                SettingsRow("Program name") {
                    SettingsTextField("Companion program name", text: field(\.name), placeholder: "e.g. VarAC")
                }
                SettingsRow("Program") {
                    HStack(spacing: 6) {
                        SettingsTextField("Companion program", text: field(\.command), placeholder: "Choose the program", width: 180)
                        Button("Browse…") { browse() }.buttonStyle(ConsoleChipButtonStyle(.plain)).fixedSize()
                    }
                }
                SettingsRow("Arguments") {
                    SettingsTextField("Companion arguments", text: field(\.args), placeholder: "optional")
                }
                SettingsRow("Start delay", help: "Wait this long after the profile applies before launching.") {
                    HStack(spacing: 8) {
                        SettingsNumberField("Start delay", value: Binding(
                            get: { Double(c.delayMs) / 1000 },
                            set: { v in save { $0.delayMs = Int((v * 1000).rounded()) } }),
                            range: 0...60, step: 0.5, decimals: 1, suffix: "s")
                        Button("Test launch") {
                            let ok = store.perform("comp.test", .map(["command": .string(c.command), "args": .string(c.args)]))?.boolValue
                            result = ok == true ? "Started." : "Couldn't start it (or it is already running)."
                        }
                        .buttonStyle(ConsoleChipButtonStyle(.on))
                        .disabled(c.command.isEmpty)
                    }
                }
                if let result { SettingsNote(result) }
            }
            .disabled(!c.enabled)
            SettingsNote("Close the program yourself when you switch away.")
        }
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.title = "Choose companion program"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save { $0.command = url.path }
    }
}

#Preview("Profiles") {
    let backend = MockSettingsBackend()
    backend.pageValues["prof.state"] = .map([
        "names": .list([.string("SSB rag"), .string("FT8")]), "active": .string("SSB rag"),
        "default": .string("FT8"), "modified": .bool(true),
        "families": .list([.string("SSB"), .string("Digital")]), "bindings": .map(["Digital": .string("FT8")]),
    ])
    return ProfilesSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
