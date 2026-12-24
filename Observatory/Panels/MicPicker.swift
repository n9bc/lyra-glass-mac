import SwiftUI

/// The microphones TX can use, as one list: the Mac's inputs, the radio's jack and a
/// digital-modes app. The engine keeps them as a source and a device number.
struct MicChoice: Equatable, Identifiable {
    var source: String
    /// The Mac input's number in "audio.micDevices"; 0 is the macOS default.
    var device: Int?
    var title: String
    var id: String { source + (device.map { ":\($0)" } ?? "") }

    @MainActor static func all(_ store: SettingsStore) -> [MicChoice] {
        let names = store.page("audio.micDevices", .list([])).listValue.compactMap(\.stringValue)
        return names.enumerated().map { MicChoice(source: "micpc", device: $0.offset, title: $0.element) }
            + [MicChoice(source: "mic1", device: nil, title: "Mic jack on the radio"),
               MicChoice(source: "tci", device: nil, title: "Digital-modes app (TCI)")]
    }

    @MainActor static func current(_ store: SettingsStore) -> MicChoice? {
        let source = store.string("micSource")
        let device = source == "micpc" ? store.page("audio.micDevice", .int(0)).intValue ?? 0 : nil
        return all(store).first { $0.source == source && $0.device == device }
    }

    /// The device first, so the Mac mic never opens on the wrong input.
    @MainActor func choose(_ store: SettingsStore) {
        if let device { store.setPage("audio.micDevice", .int(device)) }
        store.set("micSource", .string(source))
    }
}

/// The menu's rows, for any button that opens it.
struct MicMenuItems: View {
    let store: SettingsStore

    var body: some View {
        let current = MicChoice.current(store)
        ForEach(MicChoice.all(store)) { mic in
            Button { mic.choose(store) } label: {
                if mic == current { Label(mic.title, systemImage: "checkmark") } else { Text(mic.title) }
            }
        }
        Divider()
        // The Mac's list is read at launch, so one plugged in later needs this.
        Button("Look for a New Mic") { store.perform("audio.refreshDevices") }
    }
}

/// Which microphone TX uses, with its live level.
struct MicPicker: View {
    let store: SettingsStore

    var body: some View {
        HStack(spacing: 10) {
            Menu { MicMenuItems(store: store) } label: {
                Label(MicChoice.current(store)?.title ?? "Choose a mic", systemImage: "mic.fill").lineLimit(1)
            }
            .menuStyle(.button)
            .buttonStyle(ConsoleChipButtonStyle(.plain))
            .fixedSize()
            .help("The microphone Lyra records and transmits")
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let level = store.page("vox.levels", .map([:]))["mic"]?.doubleValue
                HStack(spacing: 6) {
                    GeometryReader { g in
                        Capsule().fill(LyraDS.Palette.chipFill)
                            .overlay(alignment: .leading) {
                                LinearGradient(colors: [LyraDS.Palette.green, LyraDS.Palette.yellow, LyraDS.Palette.pink],
                                               startPoint: .leading, endPoint: .trailing)
                                    .mask(alignment: .leading) {
                                        Rectangle().frame(width: g.size.width * VoxSettingsPane.fraction(level ?? -200))
                                    }
                            }
                            .clipShape(Capsule())
                    }
                    .frame(minWidth: 60)
                    .frame(height: 8)
                    Text(VoxSettingsPane.levelText(level))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.textMuted)
                        .frame(width: 64, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Mic level \(VoxSettingsPane.levelText(level))")
            }
        }
    }
}
