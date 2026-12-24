import SwiftUI

/// Settings → Audio, natively (SettingsDialog::buildAudioTab): output device, RX / TX filter low
/// and voice-keyer recording. The classic ASIO card is left out (ASIO is Windows-only), and so
/// are the virtual audio cables (dropped from the native console).
struct AudioSettingsPane: View {
    @Bindable var store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsColumns {
                outputCard
                voiceKeyerCard
            }
        }
    }

    private var outputCard: some View {
        SettingsCard("Output") {
            SettingsRow("Output") {
                let devices = store.page("audio.outputDevices", .list([])).listValue.compactMap(\.stringValue)
                HStack(spacing: 8) {
                    SettingsMenuPicker("Audio output", selection: store.pageInt("audio.outputDevice", 0),
                                       options: devices.enumerated().map { ($0.offset, $0.element) })
                    Button("Refresh") { store.perform("audio.refreshDevices") }
                        .buttonStyle(ConsoleChipButtonStyle(.plain))
                        .help("Look for audio devices again, such as a USB speaker or mic plugged in after Lyra started. Sound stops for a moment. Not while transmitting.")
                }
            }
            SettingsNote("“HL2 audio jack (AK4951)” plays out the radio's headphone jack, with the lowest latency. Choose a Mac device to use the computer's sound output instead. For a device plugged in after Lyra started, press Refresh. Volume and mute stay on the Audio panel.")
            SettingsRow("RX filter low", help: "100–200 Hz cuts rumble; 50–70 Hz keeps low-end body. SSB and digital only.") {
                SettingsNumberField("RX filter low", value: store.intBinding("filterLow"),
                                    range: 0...500, step: 10, suffix: "Hz")
            }
            SettingsRow("TX filter low", help: "With the lock on, this follows the receive low.") {
                SettingsNumberField("TX filter low", value: store.intBinding("txFilterLow"),
                                    range: 0...500, step: 10, suffix: "Hz")
            }
        }
    }

    private var voiceKeyerCard: some View {
        SettingsCard("Voice keyer recording") {
            SettingsRow("Max recorded length", help: "Recording stops and saves at this length.") {
                SettingsNumberField("Max recorded length", value: store.pageInt("voicekeyer:recordMaxSec", 300),
                                    range: 5...300, step: 5, suffix: "s")
            }
            SettingsRow("Record countdown") {
                SettingsMenuPicker("Record countdown", selection: store.pageInt("voicekeyer:recordDelaySec", 0),
                                   options: [(0, "Off: record immediately"), (5, "5 s countdown"),
                                             (10, "10 s countdown")])
            }
        }
    }
}

#Preview("Audio") {
    let backend = MockSettingsBackend()
    backend.pageValues["audio.outputDevices"] = .list([.string("HL2 audio jack (AK4951)"), .string("MacBook Pro Speakers")])
    return AudioSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 1000)
        .background(LyraDS.Palette.void)
}
