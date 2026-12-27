import SwiftUI

/// Settings → Meter, natively (SettingsDialog::buildMeterTab). Every value is a MeterModel
/// Q_PROPERTY, reached as "meter:<property>", so the Meter panel and this page share one model.
struct MeterSettingsPane: View {
    @Bindable var store: SettingsStore

    // MeterModel source ids, in the classic tab's signal-flow order.
    nonisolated static let rxSources: [(value: Int, title: String)] = [(0, "RX S-meter (signal strength)")]
    nonisolated static let txSources: [(value: Int, title: String)] = [
        (1, "PWR (forward power, watts)"), (2, "SWR (antenna match)"),
        (3, "ID: PA current (HL2 bias)"), (4, "VDD: PA volts (HL2 supply)"), (5, "Temp (HL2 board)"),
        (7, "MIC (mic peak, dBFS)"), (9, "LEV (leveler output peak, dBFS)"),
        (8, "LVL G (leveler gain, dB)"), (13, "ALC (ALC output peak, dBFS)"),
        (6, "ALC G (ALC gain reduction, dB)"), (14, "ALC Σ (ALC peak + ALC gain, dBFS)"),
    ]
    nonisolated static let secondaryReadouts: [(value: Int, title: String)] = [(-1, "None (hide line)")] + txSources
    // meterstyle::Style; the retired faces' ids are skipped.
    nonisolated static let styles: [(value: Int, title: String)] = [
        (0, "Horizon Arc"), (1, "Plasma Bar"), (2, "Vertical Ladder"), (7, "VFD"), (10, "Drum"),
        (11, "Iris"), (12, "Sonar"), (17, "Cluster"), (16, "Phosphor"), (18, "Helios"),
    ]
    // MeterModel::PwrBallistic.
    nonisolated static let pwrPeak = 1
    nonisolated static let ballistics: [(value: Int, title: String)] = [
        (0, "PEP: fast peak (500 ms hold)"),
        (pwrPeak, "Peak: held peak (adjustable hold)"),
        (2, "Avg: running average (calm needle)"),
    ]

    /// `value` when the list offers it, else the list's first entry (the classic combos show
    /// the first option for a value saved from another picker's list).
    nonisolated static func shown(_ value: Int, in options: [(value: Int, title: String)]) -> Int {
        options.contains { $0.value == value } ? value : options.first?.value ?? value
    }

    private func meterInt(_ property: String, _ fallback: Int) -> Binding<Int> {
        store.pageInt("meter:\(property)", fallback)
    }

    private func picker(_ label: String, _ property: String, _ fallback: Int,
                        _ options: [(value: Int, title: String)]) -> some View {
        let stored = meterInt(property, fallback)
        return SettingsMenuPicker(label, selection: Binding(
            get: { Self.shown(stored.wrappedValue, in: options) },
            set: { stored.wrappedValue = $0 }), options: options)
    }

    private var separate: Bool { store.page("meter:separateStyle", .bool(false)).boolValue ?? false }
    private var ballistic: Int { store.page("meter:pwrBallistic", .int(Self.pwrPeak)).intValue ?? Self.pwrPeak }
    private var maxPeakOn: Bool { store.page("meter:maxPeakEnabled", .bool(true)).boolValue ?? true }

    /// Lyra Glass's S-Meter card, which can keep its own look and only draws three of the faces.
    private let glass = SettingsCatalog.isOne
    private var follows: Bool { store.page("meterCard.follows", .bool(false)).boolValue ?? false }
    /// Whether the settings for the sources and faces do anything here.
    private var faces: Bool { !glass || follows }
    nonisolated static let ownLook = -1
    nonisolated static let glassFaces: [(value: Int, title: String)] = MeterCardStyle.allCases.map { ($0.rawValue, $0.title) }
    nonisolated static let glassStyles: [(value: Int, title: String)] = [(ownLook, "Lyra Glass")] + glassFaces

    var body: some View {
        SettingsColumns {
            VStack(spacing: 14) { if glass { card } else { sources }; powerCalibration }
            display
        }
    }

    private var card: some View {
        let style = meterInt("style", 0)
        return SettingsCard("S-Meter card", subtitle: follows ? "Swaps to the transmit source when you key, and back." : "Shows the signal strength.") {
            SettingsRow("Face") {
                SettingsMenuPicker("Face", selection: Binding(
                    get: { follows ? Self.shown(style.wrappedValue, in: Self.glassFaces) : Self.ownLook },
                    set: {
                        if $0 != Self.ownLook { style.wrappedValue = $0 }
                        store.setPage("meterCard.follows", .bool($0 != Self.ownLook))
                    }), options: Self.glassStyles)
            }
            if follows {
                SettingsRow("Source on transmit") { picker("Source on transmit", "txSource", 1, Self.txSources) }
                SettingsCheck("Another face on transmit", isOn: store.pageBool("meter:separateStyle", false))
                if separate { SettingsRow("Face on transmit") { picker("Face on transmit", "txStyle", 0, Self.glassFaces) } }
            }
        }
    }

    private var sources: some View {
        SettingsCard("Meter sources",
                     subtitle: "Swaps to the TX source when you key, and back on unkey.") {
            SettingsRow("RX source (at rest)") { picker("RX source", "rxSource", 0, Self.rxSources) }
            SettingsRow("TX source (on MOX)",
                        help: "Switching mid-transmit takes effect on the next meter tick.") {
                picker("TX source", "txSource", 1, Self.txSources)
            }
            SettingsCheck("Separate RX / TX meter style", isOn: store.pageBool("meter:separateStyle", false))
                .help("Use a different meter face on transmit and swap it automatically when you key and unkey.")
            SettingsRow("RX meter style") { picker("RX meter style", "style", 0, Self.styles) }
            SettingsRow("TX meter style") { picker("TX meter style", "txStyle", 0, Self.styles) }
                .disabled(!separate)
        }
    }

    private var powerCalibration: some View {
        SettingsCard("Power calibration",
                     subtitle: "Per-band watt calibration against an external meter is on the \(SettingsCatalog.name("pagain")) page.") {
            SettingsRow("PWR rated max",
                        help: "Where the PWR meter's red zone starts. The scale runs to twice this value.") {
                SettingsNumberField("PWR rated max", value: store.pageDouble("meter:pwrRatedMaxW", 5),
                                    range: 0.5...1500, step: 0.5, decimals: 1, suffix: "W")
            }
            if faces {
                SettingsRow("TX secondary readout",
                            help: "An extra readout under the main needle while transmitting. Hidden when it matches the primary.") {
                    picker("TX secondary readout", "txSecondary", -1, Self.secondaryReadouts)
                }
                SettingsRow("TX secondary readout 2") {
                    picker("TX secondary readout 2", "txSecondary2", -1, Self.secondaryReadouts)
                }
            }
        }
    }

    private var display: some View {
        SettingsCard("Display behaviour") {
            SettingsRow("S-meter calibration",
                        help: "Tune to a known-level signal and adjust until the S reading matches.") {
                SettingsNumberField("S-meter calibration", value: store.pageDouble("meter:calDb", 0),
                                    range: -60...60, step: 0.5, decimals: 1, suffix: "dB")
            }
            if faces { peaks }
            SettingsNote("Set the S-meter calibration once against a known signal. The meter compensates for the LNA gain, so you can calibrate at any LNA setting.")
        }
    }

    private var peaks: some View {
        Group {
            SettingsRow("Meter peak-hold",
                        help: "How long the peak marker hangs at a new high before it decays.") {
                SettingsNumberField("Meter peak-hold", value: meterInt("peakHoldMs", 800),
                                    range: 100...5000, step: 100, suffix: "ms")
            }
            SettingsRow("PWR ballistic") { picker("PWR ballistic", "pwrBallistic", Self.pwrPeak, Self.ballistics) }
            SettingsRow("PWR peak-hold", help: "Applies in Peak mode only; PEP holds 500 ms and Avg smooths.") {
                SettingsNumberField("PWR peak-hold", value: meterInt("pwrPeakHoldMs", 700),
                                    range: 100...10000, step: 100, suffix: "ms")
            }
            .disabled(ballistic != Self.pwrPeak)
            SettingsCheck("Show max-peak marker", isOn: store.pageBool("meter:maxPeakEnabled", true))
                .help("A red high-water mark that latches the highest level and falls back gently.")
            SettingsRow("Max-peak hold") {
                // Stored in milliseconds; set in whole seconds, as the classic spin box does.
                SettingsNumberField("Max-peak hold", value: Binding(
                    get: { (meterInt("maxHoldMs", 3000).wrappedValue) / 1000 },
                    set: { meterInt("maxHoldMs", 3000).wrappedValue = $0 * 1000 }),
                    range: 1...60, suffix: "s")
            }
            .disabled(!maxPeakOn)
        }
    }
}

#Preview("Meter") {
    MeterSettingsPane(store: SettingsStore(backend: MockSettingsBackend()))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
