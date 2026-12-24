import SwiftUI

/// Settings → DSP, natively: the filter type per mode family (SettingsDialog::buildDspTab).
struct DspSettingsPane: View {
    @Bindable var store: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard("Mode-family filter type") {
                SettingsNote("Linear Phase (default) is the cleanest, symmetric response. Low Latency uses a minimum-phase filter that trims group delay, which helps digital round trips (VarAC, WSJT-X) and CW monitoring at the cost of a little phase asymmetry. Buffer size is unchanged.")
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        header("Family")
                        header("RX")
                        header("TX")
                    }
                    ForEach(DspFamily.allCases) { family in
                        GridRow {
                            Text(family.title)
                                .font(.system(size: 12))
                                .foregroundStyle(LyraDS.Palette.chipText)
                            filterType(family, tx: false)
                            if family.hasTransmitFilter {
                                filterType(family, tx: true)
                            } else {
                                Text("—")
                                    .foregroundStyle(LyraDS.Palette.textDim)
                                    .help("CW transmit is handled by the keyer, not a TXA filter, so there is no CW-TX filter type.")
                            }
                        }
                    }
                }
            }
            SettingsCard("Why only this one control?") {
                SettingsNote("Lyra runs the DSP at a high-quality fixed buffer all the time, so there is no buffer or tap size to trade against CPU. The one thing that still changes the sound and feel is the filter type (group delay), which is what this page sets."
                             + (SettingsCatalog.isOne ? "" : " The digital-mode audio bridge latency to apps like VarAC and WSJT-X lives on the Audio page (VAC)."))
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.9)
            .foregroundStyle(LyraDS.Palette.textMuted)
    }

    private func filterType(_ family: DspFamily, tx: Bool) -> some View {
        LyraSegmentedControl("\(family.title) \(tx ? "TX" : "RX") filter type",
                             selection: Binding(get: { store.dspMinPhase(family, tx: tx) },
                                                set: { store.setDspMinPhase($0, family, tx: tx) }),
                             options: [false, true],
                             title: { $0 ? "Low Latency" : "Linear Phase" },
                             accent: LyraDS.Palette.cyan)
    }
}

#Preview("DSP") {
    DspSettingsPane(store: SettingsStore(backend: MockSettingsBackend()))
        .padding(20)
        .frame(width: 720)
        .background(LyraDS.Palette.void)
}
