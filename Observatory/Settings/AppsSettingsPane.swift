import AppKit
import SwiftUI

/// One row of Settings → Apps (lyra::AppShortcut).
struct AppShortcutRow: Equatable {
    var name = ""
    var path = ""
    var args = ""
    var autoStart = false

    init(name: String = "", path: String = "", args: String = "", autoStart: Bool = false) {
        self.name = name
        self.path = path
        self.args = args
        self.autoStart = autoStart
    }

    init(_ value: SettingValue) {
        let m = value.mapValue
        name = m["name"]?.stringValue ?? ""
        path = m["path"]?.stringValue ?? ""
        args = m["args"]?.stringValue ?? ""
        autoStart = m["autoStart"]?.boolValue ?? false
    }

    var value: SettingValue {
        .map(["name": .string(name), "path": .string(path), "args": .string(args),
              "autoStart": .bool(autoStart)])
    }

    /// The program's name when the row has none (the file name without its extension).
    var displayName: String {
        if !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }
}

/// Settings → Apps, natively (SettingsDialog::buildAppsTab): the eight programs on the header
/// Apps chip. Every edit saves the whole list, as the classic grid does.
struct AppsSettingsPane: View {
    @Bindable var store: SettingsStore
    @State private var status: (row: Int, text: String)?

    static let rowCount = 8

    private var rows: [AppShortcutRow] {
        var r = store.page("apps.list", .list([])).listValue.map(AppShortcutRow.init)
        if r.count < Self.rowCount {
            r += Array(repeating: AppShortcutRow(), count: Self.rowCount - r.count)
        }
        return Array(r.prefix(Self.rowCount))
    }

    private func save(_ index: Int, _ edit: (inout AppShortcutRow) -> Void) {
        var r = rows
        edit(&r[index])
        store.setPage("apps.list", .list(r.map(\.value)))
    }

    private func field(_ index: Int, _ key: WritableKeyPath<AppShortcutRow, String>) -> Binding<String> {
        Binding(get: { rows[index][keyPath: key] },
                set: { v in save(index) { $0[keyPath: key] = v } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard("Companion apps",
                         subtitle: SettingsCatalog.isOne ? "Programs you use alongside Lyra. Press Launch to open one."
                            : "Programs you use alongside Lyra. They appear on the header Apps chip; click a name there to launch it.") {
                header
                ForEach(0..<Self.rowCount, id: \.self) { i in row(i) }
                if let status {
                    SettingsNote("Row \(status.row + 1): \(status.text)", tone: LyraDS.Palette.cyan)
                }
                SettingsNote(SettingsCatalog.isOne ? "Turn on Auto-start for an app that should open a few seconds after Lyra does."
                             : "Hardware → Startup (SDRLogger+ and its two path slots) is separate and still starts at boot. Tick Auto-start only if this app should also open a few seconds after Lyra starts.")
            }
            recommended
        }
    }

    /// Narrower on the one Settings window's narrower page.
    private static var widths: (name: CGFloat, program: CGFloat, args: CGFloat) { SettingsCatalog.isOne ? (110, 150, 90) : (130, 260, 120) }

    private var header: some View {
        HStack(spacing: 8) {
            columnTitle("Name").frame(width: Self.widths.name, alignment: .leading)
            columnTitle("Program").frame(maxWidth: .infinity, alignment: .leading)
            columnTitle("Args").frame(width: Self.widths.args, alignment: .leading)
            columnTitle("Auto-start").frame(width: 70)
            Spacer().frame(width: 70)
        }
    }

    private func columnTitle(_ s: String) -> some View {
        Text(s).font(.system(size: 11, weight: .semibold)).foregroundStyle(LyraDS.Palette.textMuted)
    }

    private func row(_ i: Int) -> some View {
        HStack(spacing: 8) {
            SettingsTextField("App \(i + 1) name", text: field(i, \.name), placeholder: "e.g. FLDigi", width: Self.widths.name)
            HStack(spacing: 6) {
                SettingsTextField("App \(i + 1) program", text: field(i, \.path),
                                  placeholder: "Choose the program", width: Self.widths.program)
                Button("Browse…") { browse(i) }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SettingsTextField("App \(i + 1) arguments", text: field(i, \.args), placeholder: "optional", width: Self.widths.args,
                              transform: { $0 })
            LyraToggle("", isOn: Binding(get: { rows[i].autoStart },
                                         set: { on in save(i) { $0.autoStart = on } }),
                       accent: LyraDS.Palette.cyan)
                .accessibilityLabel("App \(i + 1) auto-start")
                .frame(width: 70)
                .help(SettingsCatalog.isOne ? "Also start this app a few seconds after Lyra opens." : "Also start this app a few seconds after Lyra opens (same delay as Hardware → Startup).")
            Button("Launch") { launch(i) }
                .buttonStyle(ConsoleChipButtonStyle(.on))
                .frame(width: 70)
                .disabled(rows[i].path.isEmpty)
                .help("Start this program now (skipped if it is already running).")
        }
    }

    private func browse(_ i: Int) {
        let panel = NSOpenPanel()
        panel.title = "Choose program"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let current = rows[i].path
        if !current.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save(i) { $0.path = url.path }
    }

    private func launch(_ i: Int) {
        let text = store.perform("apps.launch", rows[i].value)?.stringValue ?? ""
        status = text.isEmpty ? nil : (i, text)
    }

    private var recommended: some View {
        SettingsCard("Tested with and recommended",
                     subtitle: "Lyra does not ship these programs. Install them yourself, then Browse to them in a row above.") {
            link("Digimode console", "STD", "https://github.com/N8SDR1/STD/releases",
                 note: "N8SDR's digital-modes app; connects to Lyra over TCI, which carries rig control and audio.")
            link("SSTV", "Open SSTV", "https://bucknova.github.io/Open-SSTV/")
            link("FT8 / FT4", "MSHV", "http://lz2hv.org/mshv", or: ("WSJT-X", "https://wsjtx.github.io/wsjtx/index.html"))
            link("VARA chat", "VarAC", "https://www.varac-hamradio.com/")
            link("MIDI controller", "midi2tci", "https://github.com/ftl/midi2tci",
                 note: "Not native: a MIDI to TCI sidecar. Point it at Lyra's TCI server, default port 40001.")
        }
    }

    private func link(_ use: String, _ title: String, _ url: String,
                      or second: (String, String)? = nil, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(use).font(.system(size: 12, weight: .semibold)).foregroundStyle(LyraDS.Palette.textPrimary)
                Text("·").foregroundStyle(LyraDS.Palette.textMuted)
                if let u = URL(string: url) { Link(title, destination: u).font(.system(size: 12)) }
                if let second, let u = URL(string: second.1) {
                    Text("or").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                    Link(second.0, destination: u).font(.system(size: 12))
                }
            }
            if let note { SettingsNote(note) }
        }
        .tint(LyraDS.Palette.cyan)
    }
}

#Preview("Apps") {
    let backend = MockSettingsBackend()
    backend.pageValues["apps.list"] = .list([
        AppShortcutRow(name: "WSJT-X", path: "/Applications/wsjtx.app", autoStart: true).value,
    ])
    return AppsSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
