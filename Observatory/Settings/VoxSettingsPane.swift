import SwiftUI

/// Settings → VOX, natively (SettingsDialog::buildVoxTab).
///
/// The Enabled switch keys the radio on voice, so it runs the console's VOX press (through
/// TxController): while console TX is off, turning it on does nothing and the page says why.
struct VoxSettingsPane: View {
    @Bindable var store: SettingsStore

    /// The meter's span, as the classic VoxLevelBar draws it.
    nonisolated static let meterRange = -60.0...0.0

    /// 0...1 along the meter for a dBFS value (clamped).
    nonisolated static func fraction(_ dbfs: Double) -> Double {
        let r = meterRange
        return min(1, max(0, (dbfs - r.lowerBound) / (r.upperBound - r.lowerBound)))
    }

    /// "−35 dBFS", or "—" when there is no level yet.
    nonisolated static func levelText(_ dbfs: Double?) -> String {
        guard let d = dbfs, d > -199 else { return "—" }
        return "\(Int(d.rounded())) dBFS"
    }

    var body: some View {
        let enabled = store.page("vox.enabled", .bool(false)).boolValue ?? false
        let antiOn = store.pageBool("vox.antiVoxOn", true)
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard("VOX", subtitle: "Voice-operated transmit") {
                SettingsCheck("Enabled (key TX on voice)", isOn: Binding(get: { enabled }, set: { on in toggle(on) }))
                    .help("Keys the radio when your mic level rises above the threshold and drops back to receive after the hang time. Voice modes only, blocked by TX Inhibit, and never overrides a manual MOX or foot-switch. Needs console TX on (TX LIVE on the deck).")
                SettingsRow("Mic level", help: "Speak normally and set Threshold just below where your voice peaks, but above where the bar sits when you're silent.") {
                    meter("mic", threshold: store.page("vox.thresholdDbfs", .double(-35)).doubleValue ?? -35)
                }
                SettingsRow("Threshold", help: "Mic level your voice must exceed to key TX. Higher (toward 0) = speak louder; lower = more sensitive. Default −35 dBFS.") {
                    SettingsNumberField("VOX threshold", value: store.pageDouble("vox.thresholdDbfs", -35),
                                        range: -80...0, step: 1, suffix: "dBFS")
                }
                SettingsRow("Open delay", help: "How long your voice must stay above the threshold before VOX keys. Rejects clicks and thumps. Default 10 ms.") {
                    SettingsNumberField("VOX open delay", value: store.pageInt("vox.openMs", 10), range: 0...500, suffix: "ms")
                }
                SettingsRow("Hang time", help: "How long TX is held after your voice drops, bridging the gaps between words. Default 300 ms.") {
                    SettingsNumberField("VOX hang time", value: store.pageInt("vox.hangMs", 300), range: 0...3000,
                                        step: 50, suffix: "ms")
                }
                SettingsCheck("Anti-VOX (ignore speaker/monitor bleed)", isOn: antiOn)
                    .help("When on, VOX won't key while the received audio is above the anti-VOX level, so a loud RX signal spilling into your mic can't false-trigger transmit.")
                Group {
                    SettingsRow("RX level", help: "What you hear on the speaker. Set the Anti-VOX level just above where this sits when receiving voice.") {
                        meter("rx", threshold: store.page("vox.antiVoxDbfs", .double(-45)).doubleValue ?? -45)
                    }
                    SettingsRow("Anti-VOX level", help: "RX audio level above which anti-VOX blocks VOX. Lower = more aggressive. Default −45 dBFS.") {
                        SettingsNumberField("Anti-VOX level", value: store.pageDouble("vox.antiVoxDbfs", -45),
                                            range: -90...0, step: 1, suffix: "dBFS")
                    }
                }
                .disabled(!antiOn.wrappedValue)
            }
            SettingsCard("How to set it") {
                SettingsNote("""
                1. Pick a voice mode (USB/LSB/AM/FM). VOX ignores CW and digital.
                2. With VOX off, speak normally and watch Mic level. Note your speech peaks, and the quiet level when you stop.
                3. Set Threshold between the two: a few dB below your speech peaks, but above the room-noise level, so breathing, a fan or a keyboard can't key you.
                4. Turn VOX on and talk. If it clips the start of words, lower Open delay; if it drops between words, raise Hang time.
                5. On open speakers, keep Anti-VOX on and set its level just above your normal RX audio.
                VOX never overrides a manual MOX or foot-switch: those always win.
                """)
            }
        }
    }

    /// A live level bar ("mic" or "rx") with the threshold marked, polled ≈10 times a second.
    private func meter(_ which: String, threshold: Double) -> some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let level = store.page("vox.levels", .map([:]))[which]?.doubleValue
            HStack(spacing: 8) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(LyraDS.Palette.chipFill)
                        // Colour by position (green quiet, pink loud), revealed up to the level.
                        Capsule()
                            .fill(LinearGradient(colors: [LyraDS.Palette.green, LyraDS.Palette.yellow, LyraDS.Palette.pink],
                                                 startPoint: .leading, endPoint: .trailing))
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: g.size.width * Self.fraction(level ?? -200))
                            }
                        Rectangle().fill(LyraDS.Palette.cyan)
                            .frame(width: 2)
                            .offset(x: g.size.width * Self.fraction(threshold) - 1)
                    }
                }
                .frame(width: 200, height: 10)
                Text(Self.levelText(level))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(LyraDS.Palette.textMuted)
                    .frame(width: 64, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Level \(Self.levelText(level)), threshold \(Int(threshold)) dBFS")
        }
    }

    private func toggle(_ on: Bool) {
        let now = store.perform("vox.toggle")?.boolValue
        if on, now != true {
            SettingsDialogs.notify("VOX stays off",
                                   "Console transmit is off. Turn on TX LIVE on the transmit deck first; VOX keys the radio when you speak.")
        }
    }
}

#Preview("VOX") {
    let backend = MockSettingsBackend()
    backend.pageValues["vox.levels"] = .map(["mic": .double(-28), "rx": .double(-52)])
    return VoxSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
