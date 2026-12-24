import SwiftUI

/// The time-station measurement's latest state ("cal.status").
struct CalibrationStatus: Equatable {
    var available = false
    var measuring = false
    var haveReading = false
    var measuredHz = 0.0
    var snrDb = 0.0
    var windows = 0
    var strong = false
    var valid = false
    var suggested = 1.0
    var errorHz = 0.0
    /// The tone the station should make at the current dial.
    var expectedHz = 0.0

    init() {}

    init(_ v: SettingValue) {
        available = v["available"]?.boolValue ?? false
        measuring = v["measuring"]?.boolValue ?? false
        haveReading = v["haveReading"]?.boolValue ?? false
        measuredHz = v["measuredHz"]?.doubleValue ?? 0
        snrDb = v["snrDb"]?.doubleValue ?? 0
        windows = v["windows"]?.intValue ?? 0
        strong = v["strong"]?.boolValue ?? false
        valid = v["valid"]?.boolValue ?? false
        suggested = v["suggested"]?.doubleValue ?? 1
        errorHz = v["errorHz"]?.doubleValue ?? 0
        expectedHz = v["expectedHz"]?.doubleValue ?? 0
    }
}

/// Settings → Calibration, natively (SettingsDialog::buildCalibrationTab): the reference-oscillator
/// trim, and measuring it from a time station. Measuring retunes RX only; it never transmits.
struct CalibrationSettingsPane: View {
    @Bindable var store: SettingsStore
    @State private var pickedStation: Double = 0

    /// "+1.25 ppm" for a correction factor.
    nonisolated static func ppm(_ factor: Double) -> String {
        let p = (factor - 1) * 1e6
        return String(format: "%@%.2f ppm", p >= 0 ? "+" : "", p)
    }

    /// The suggestion's colour: spot on, a bit off, notably off (the classic thresholds).
    nonisolated static func errorTone(_ errorHz: Double) -> Int {
        let e = abs(errorHz)
        return e < 2 ? 0 : e < 20 ? 1 : 2
    }

    private var correction: Double { store.page("cal.correction", .double(1)).doubleValue ?? 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsNote("Your radio's reference oscillator is a hair off, so a signal on a known frequency lands a few hertz from where the dial says. Frequency calibration nudges every RX and TX frequency by a tiny factor so the dial reads true. 1.00000000 means no correction.")
            correctionCard
            measureCard
            SettingsNote("Reset always returns to exactly how the radio tunes today, so you can never get stuck. Restore previous undoes the last change. For a visual guide, the floating Freq Cal panel (its chip is in the header) runs the same measurement.")
        }
    }

    private var correctionCard: some View {
        SettingsCard("Frequency correction") {
            SettingsRow("Current") {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(String(format: "%.8f", correction))
                        .font(.system(size: 17, weight: .medium, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.textPrimary)
                    Text(Self.ppm(correction)).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                }
            }
            SettingsRow("Set correction", help: "Type a factor by hand, for example a known-good value from another app.") {
                SettingsNumberField("Set correction", value: store.pageDouble("cal.correction", 1),
                                    range: 0.999...1.001, step: 0.0000001, decimals: 8)
            }
            HStack(spacing: 8) {
                Button("Reset to 1.0 (no correction)") { store.perform("cal.reset") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                Button("Restore previous") { store.perform("cal.restorePrevious") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
            }
        }
    }

    private var measureCard: some View {
        SettingsCard("Measure from a time station (WWV / CHU)") {
            SettingsNote("Pick a time station: Lyra tunes it in USB about 1 kHz below the carrier and starts measuring. Let the reading settle, then Apply. Press Measure again to put the dial and mode back. USB is used on every band, even 2.5 and 5 MHz, so the sign stays consistent.")
            SettingsNote("Use a normal SSB filter (RX BW about 2.4 to 4 kHz) so the carrier sits well inside the passband. Sample rate makes no difference.")
            SettingsRow("Time station") {
                SettingsMenuPicker("Time station", selection: Binding(
                    get: { pickedStation },
                    set: { hz in
                        pickedStation = hz
                        if hz > 0 { store.perform("cal.pickStation", .double(hz)) }
                    }),
                    options: [(0.0, "Pick a station")] + store.list("cal.stations").compactMap { v in
                        guard let hz = v["freqHz"]?.doubleValue, let label = v["label"]?.stringValue else { return nil }
                        return (hz, label)
                    })
            }
            SettingsRow("Or exact frequency") {
                SettingsNumberField("Station frequency", value: store.pageDouble("cal.stationMHz", 10),
                                    range: 0.1...30, step: 0.001, decimals: 6, suffix: "MHz")
            }
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    measurement(CalibrationStatus(store.page("cal.status", .map([:]))))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func measurement(_ st: CalibrationStatus) -> some View {
        Button(st.measuring ? "Stop measuring" : "Measure") {
            store.setPage("cal.measuring", .bool(!st.measuring))
            if st.measuring { pickedStation = 0 }
        }
        .buttonStyle(ConsoleChipButtonStyle(st.measuring ? .armed : .on))
        .disabled(!st.available)
        SettingsRow("Carrier") {
            if st.haveReading {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(String(format: "%.1f Hz", st.measuredHz))
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.textPrimary)
                    Text(String(format: "SNR %.1f dB %@", st.snrDb, st.strong ? "✓" : "·"))
                        .font(.system(size: 12))
                        .foregroundStyle(st.strong ? LyraDS.Palette.green : LyraDS.Palette.textMuted)
                    Text("\(st.windows) win").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                }
            } else {
                Text(st.measuring ? "Listening…" : "Idle").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
            }
        }
        SettingsRow("Suggested") {
            if st.valid {
                let tone = [LyraDS.Palette.green, LyraDS.Palette.yellow, LyraDS.Palette.pink][Self.errorTone(st.errorHz)]
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(String(format: "%.8f", st.suggested))
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(tone)
                    Text(Self.ppm(st.suggested)).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                    Text(String(format: "error %.1f Hz", st.errorHz)).font(.system(size: 12)).foregroundStyle(tone)
                }
            } else {
                Text(!st.haveReading ? "—" : st.strong ? "Tune about 1 kHz below the station in USB"
                                                       : "Waiting for a strong carrier")
                    .font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
            }
        }
        Button("Apply suggested correction") { store.perform("cal.applySuggested") }
            .buttonStyle(ConsoleChipButtonStyle(.on))
            .disabled(!st.valid)
    }
}

#Preview("Calibration") {
    let backend = MockSettingsBackend()
    backend.pageValues["cal.correction"] = .double(1.0000012)
    backend.pageValues["cal.status"] = .map([
        "available": .bool(true), "measuring": .bool(true), "haveReading": .bool(true),
        "measuredHz": .double(1000.4), "snrDb": .double(22), "windows": .int(14),
        "strong": .bool(true), "valid": .bool(true), "suggested": .double(1.00000084), "errorHz": .double(0.4),
    ])
    return CalibrationSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
