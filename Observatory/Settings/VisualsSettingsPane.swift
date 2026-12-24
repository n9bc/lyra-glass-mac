import SwiftUI

/// Settings → Visuals, natively: the settings the Metal console draws with. Every control
/// writes its Prefs property, so the change applies live and persists as before.
///
/// The classic tab's other options (trace and fill colours, glow, glass sheen, meteors,
/// watermark, crosshair, Qt panel layout, ...) belong to the Qt panadapter and are left out;
/// their saved values stay on disk.
struct VisualsSettingsPane: View {
    @Bindable var store: SettingsStore
    /// The console's top bar layout: this Mac's, not a profile's (see `TopBarLayout`).
    @AppStorage(TopBarLayout.storageKey) private var hiddenTopBarChips = ""

    /// The tools the top bar can show: every native panel that is not a DSP chip.
    nonisolated static var topBarTools: [String] {
        NativePanels.nativeNames.filter { !TopBarLayout.txDSP.contains($0) && $0 != TopBarLayout.rxEQ }
    }

    /// Frame rates offered; the display's own maximum still applies (60 or 120 Hz).
    nonisolated static let frameRates = [30, 60, 120]

    /// The frame-rate menu: the standard rates, plus a stored rate that isn't one of them.
    nonisolated static func frameRateOptions(current: Int) -> [(value: Int, title: String)] {
        let rates = frameRates.contains(current) ? frameRates : (frameRates + [current]).sorted()
        return rates.map { ($0, $0 == 120 ? "120 fps (ProMotion)" : "\($0) fps") }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) { waterfall; interface; if !SettingsCatalog.isOne { topBar } }
                VStack(spacing: 14) { spectrum }
            }
            .frame(minWidth: 860)
            VStack(spacing: 14) { waterfall; spectrum; interface; if !SettingsCatalog.isOne { topBar } }
        }
    }

    // MARK: - Waterfall

    private var paletteOptions: [(value: Int, title: String)] {
        store.paletteNames.enumerated().map { ($0.offset, $0.element) }
            + [(store.paletteNames.count, "Custom color…")]
    }

    private var customPaletteIndex: Int { store.paletteNames.count }

    private var waterfall: some View {
        SettingsCard("Waterfall", subtitle: "palette, speed, levels") {
            SettingsRow("Palette") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsMenuPicker("Waterfall palette", selection: store.intBinding("waterfallPalette"),
                                       options: paletteOptions)
                    SettingsPalettePreview(
                        lut: store.paletteLUT(store.int("waterfallPalette")),
                        customBase: store.int("waterfallPalette") == customPaletteIndex
                            ? store.string("waterfallColor") : nil)
                    if store.int("waterfallPalette") == customPaletteIndex {
                        SettingsColorWell("Waterfall base colour", hex: store.stringBinding("waterfallColor"))
                    }
                }
            }
            SettingsRow("Waterfall speed",
                        help: "How fast the waterfall scrolls (decoupled from the render frame rate). Between rows, incoming frames are peak-held so brief signals still show at slow speeds.") {
                SettingsNumberField("Waterfall speed", value: store.intBinding("waterfallSpeed"),
                                    range: 1...120, suffix: "rows/s")
            }
            SettingsRow("Waterfall dB",
                        help: "Track the band automatically (noise floor − 15 dB to peak + 15 dB). Off = use the floor and ceiling below.") {
                SettingsCheck("Auto-fit the waterfall dB range", isOn: store.boolBinding("waterfallDbAuto"))
            }
            Group {
                dbRow("RX floor", key: "rxWaterfallDbMin", range: -200...0,
                      help: "Waterfall floor: levels at or below this map to the darkest palette colour.")
                dbRow("RX ceiling", key: "rxWaterfallDbMax", range: -200...20,
                      help: "Waterfall ceiling: levels at or above this map to the brightest palette colour.")
                dbRow("TX floor", key: "txWaterfallDbMin", range: -200...30,
                      help: "TX-state waterfall floor, active only while MOX is on. Main pan only.")
                dbRow("TX ceiling", key: "txWaterfallDbMax", range: -200...60,
                      help: "TX-state waterfall ceiling, active only while MOX is on. Main pan only.")
            }
            .disabled(store.bool("waterfallDbAuto"))
        }
    }

    // MARK: - Spectrum

    private var spectrum: some View {
        SettingsCard("Spectrum", subtitle: "levels, peaks, noise floor, grid") {
            SettingsRow("Spectrum dB",
                        help: "Track the band automatically. Dragging the right-edge dB scale also turns this off.") {
                SettingsCheck("Auto-fit the spectrum dB range", isOn: store.boolBinding("dbAuto"))
            }
            Group {
                dbRow("Floor", key: "dbMin", range: -200...0)
                dbRow("Ceiling", key: "dbMax", range: -200...30)
            }
            .disabled(store.bool("dbAuto"))
            if store.bool("dualAdc") {
                dbRow("SUB RX floor", key: "rx2DbMin", range: -200...0,
                      help: "SUB receiver spectrum and waterfall floor. Two-converter radios only.")
                dbRow("SUB RX ceiling", key: "rx2DbMax", range: -200...30,
                      help: "SUB receiver spectrum and waterfall ceiling. Two-converter radios only.")
            }
            SettingsRow("Peak markers") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsCheck("Show peak markers", isOn: store.boolBinding("peakEnabled"))
                    HStack(spacing: 8) {
                        Text("Decay").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
                        SettingsNumberField("Peak decay", value: Binding(
                            get: { store.double("peakDecayDbps").rounded() },
                            set: { store.set("peakDecayDbps", .double($0)) }),
                            range: 1...120, suffix: "dB/s")
                            .help("How fast held peaks fall once past their hold window (timed modes).")
                    }
                    HStack(spacing: 12) {
                        Text("Label peaks with").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
                        SettingsCheck("Audio frequency", isOn: store.boolBinding("peakShowAudioHz"))
                        SettingsCheck("dB", isOn: store.boolBinding("peakShowDb"))
                        SettingsColorWell("Peak label colour", hex: store.stringBinding("peakColor"))
                    }
                    .disabled(!store.bool("peakEnabled"))
                    .help("Flags the strongest peaks in the receive passband (up to eight) with their audio frequency and level. They read the peak-hold trace, so they need peak markers on.")
                }
            }
            SettingsRow("Spot labels", help: "Most spot labels on the spectrum at once (landmarks not counted). The rest are counted in a “+N” at the right of the top step: worked spots give way first, then the oldest. Also beside the Spots switch.") {
                SettingsNumberField("Spot labels at most", value: store.pageInt("spots.displayMax", 30), range: 0...1000,
                                    step: 10, zeroText: "unlimited")
            }
            SettingsRow("Noise floor", help: "A dashed line at the spectrum's rolling noise floor (its 20th percentile), labelled in dBFS.") {
                HStack(spacing: 12) {
                    SettingsCheck("Show noise-floor line", isOn: store.boolBinding("noiseFloorEnabled"))
                    SettingsColorWell("Noise-floor line colour", hex: store.stringBinding("noiseFloorColor"))
                }
            }
            SettingsRow("Trace smoothing", help: "Smooths the trace over time (higher = smoother but slower response). 0 = off.") {
                SettingsNumberField("Trace smoothing", value: store.intBinding("smoothing"),
                                    range: 0...10, zeroText: "Off")
            }
            SettingsRow("Grid brightness", help: "How bright the spectrum's dB and division lines are. 0 hides them.") {
                SettingsNumberField("Grid brightness", value: store.intBinding("gridLevel"),
                                    range: 0...100, step: 5, zeroText: "Off")
            }
            SettingsRow("Frame rate", help: "How often the spectrum and waterfall redraw. Lower saves battery; 120 needs a ProMotion display. Low Power Mode caps it at 30.") {
                SettingsMenuPicker("Frame rate", selection: store.intBinding("targetFps"),
                                   options: Self.frameRateOptions(current: store.int("targetFps")))
            }
        }
    }

    private func dbRow(_ label: String, key: String, range: ClosedRange<Double>, help: String? = nil) -> some View {
        SettingsRow(label, help: help) {
            SettingsNumberField(label, value: store.doubleBinding(key), range: range,
                                step: 1, decimals: 1, suffix: "dB")
        }
    }

    // MARK: - Interface

    private var interface: some View {
        SettingsCard("Interface", subtitle: "tuning aids") {
            SettingsRow("Cursor readout", help: "A small label that follows the pointer over the spectrum and waterfall, showing the frequency under it.") {
                SettingsCheck("Show frequency readout at the cursor", isOn: store.boolBinding("cursorReadout"))
            }
            SettingsRow("Zero-beat", help: "A small ± tuning needle under the frequency readout showing how far a CW / AM / SAM / FM carrier sits from your dialled frequency.") {
                SettingsCheck("Show zero-beat markers", isOn: store.boolBinding("zeroBeatMarkers"))
            }
        }
    }

    // MARK: - Top bar

    private func topBarBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { TopBarLayout(stored: hiddenTopBarChips).shows(id) },
                set: { shown in
                    var layout = TopBarLayout(stored: hiddenTopBarChips)
                    layout.setShown(id, shown)
                    hiddenTopBarChips = layout.stored
                })
    }

    /// One switch per chip. Power is always shown; a hidden tool stays in the Tools menu.
    private var topBar: some View {
        SettingsCard("Top bar", subtitle: "chips shown on this Mac") {
            SettingsRow("Chips", help: "Choose which chips the console's top bar shows. This belongs to this Mac, not to a profile. The power chip is always shown; a hidden tool or DSP panel stays in the Tools menu; the MCP badge and its Stop always show while an MCP client is keying.") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(TopBarLayout.items(tools: Self.topBarTools), id: \.id) { item in
                        SettingsCheck(item.title, isOn: topBarBinding(item.id))
                    }
                }
            }
        }
    }
}

#Preview("Visuals") {
    ScrollView {
        VisualsSettingsPane(store: SettingsStore(backend: MockSettingsBackend()))
            .padding(20)
    }
    .frame(width: 1000, height: 900)
    .background(LyraDS.Palette.void)
}
