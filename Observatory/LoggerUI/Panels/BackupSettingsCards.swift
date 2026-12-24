import AppKit
import SwiftUI

/// The Backups page of Log Settings.
struct BackupSettingsCards: View {
    let model: LoggerSettingsModel

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T> & Sendable) -> Binding<T> {
        Binding(get: { model.value[keyPath: field] }, set: { new in model.change { $0[keyPath: field] = new } })
    }

    var body: some View {
        LoggerCard("Backups", icon: "externaldrive.fill.badge.timemachine") {
            Toggle("Back up the log on a schedule", isOn: bind(\.backup.enabled))
            HStack(spacing: 12) {
                Picker("When", selection: bind(\.backup.interval)) {
                    Text("Every day").tag("daily")
                    Text("Every week").tag("weekly")
                    Text("When Lyra quits").tag("onExit")
                }
                .fixedSize()
                Stepper("Keep the newest \(model.value.backup.retention)", value: bind(\.backup.retention), in: 1...100)
            }
            .disabled(!model.value.backup.enabled)
            folder("Folder", bind(\.backup.destination), prompt: "Backups beside the log")
            ForEach(model.value.backup.extraDestinations.indices, id: \.self) { i in
                folder("Also to", Binding(
                    get: { model.value.backup.extraDestinations.indices.contains(i) ? model.value.backup.extraDestinations[i] : "" },
                    set: { new in model.change { b in
                        guard b.backup.extraDestinations.indices.contains(i) else { return }
                        if new.isEmpty { b.backup.extraDestinations.remove(at: i) } else { b.backup.extraDestinations[i] = new }
                    } }), prompt: "Another folder")
            }
            Button("Add a folder…") {
                if let path = Self.chooseFolder() { model.change { $0.backup.extraDestinations.append(path) } }
            }
            .buttonStyle(.loggerPlain)
            LoggerNote("Each backup goes to every folder that can be reached, such as a USB drive when it is plugged in, and holds a checked copy of the log, the log as ADIF and these settings. Passwords stay in the Keychain and are never in a backup.")
        }
        LoggerCard("Live copy", icon: "arrow.triangle.2.circlepath.doc.on.clipboard", tint: LoggerStyle.gray) {
            folder("Folder", bind(\.backup.liveMirror), prompt: "Off")
            LoggerNote("The whole log is kept here as \(LiveMirror.fileName), up to date within half a minute. Put it on another drive to carry the log to another computer.")
        }
    }

    private func folder(_ label: String, _ path: Binding<String>, prompt: String) -> some View {
        HStack(spacing: 8) {
            LoggerField(label, text: path, prompt: prompt)
            Button("Choose…") { if let chosen = Self.chooseFolder() { path.wrappedValue = chosen } }
            .buttonStyle(.loggerPlain)
            if !path.wrappedValue.isEmpty {
                Button("Clear") { path.wrappedValue = "" }.buttonStyle(.loggerPlain)
            }
        }
    }

    private static func chooseFolder() -> String? {
        let p = NSOpenPanel()
        (p.canChooseFiles, p.canChooseDirectories, p.canCreateDirectories) = (false, true, true)
        return p.runModal() == .OK ? p.url?.path : nil
    }
}
