import SwiftUI

// The Freq cal instrument (src/qml/CalibrationPanel.qml): tap a time station, Lyra tunes USB about
// 1 kHz below its carrier and measures, the marker slides toward the centre, then Apply. It runs on
// Settings → Calibration's own "cal.*" page values and actions, so the two share one measurement:
// picking a station saves the dial and mode once, and stopping puts them back. Receive only.

enum FreqCalMath {
    /// The scale runs ±50 Hz either side of the centre null.
    static let halfSpanHz = 50.0
    /// The green "in tune" band, ±2 Hz.
    static let inTuneHz = 2.0

    /// 0…1 across the scale, the error clamped to its ends.
    static func xFraction(_ errorHz: Double) -> Double {
        0.5 + min(max(errorHz, -halfSpanHz), halfSpanHz) / (2 * halfSpanHz)
    }

    /// "+0.4", "−12.0".
    static func errorText(_ errorHz: Double) -> String {
        String(format: "%@%.1f", errorHz >= 0 ? "+" : "−", abs(errorHz))
    }

    /// "→ 1.00000084  (+0.84 ppm)".
    static func suggestionText(_ factor: Double) -> String {
        String(format: "→ %.8f  (%@)", factor, CalibrationSettingsPane.ppm(factor))
    }

    /// The chip for the station being measured: measuring, and the saved station is this one.
    static func isSelected(stationHz: Double, measuring: Bool, stationMHz: Double) -> Bool {
        measuring && abs(stationMHz * 1e6 - stationHz) < 1
    }

    static func stations(_ v: [SettingValue]) -> [(label: String, hz: Double)] {
        v.compactMap {
            guard let hz = $0["freqHz"]?.doubleValue, let label = $0["label"]?.stringValue else { return nil }
            return (label, hz)
        }
    }
}

@MainActor @Observable
final class FreqCalPanelModel {
    @ObservationIgnored private let backend: any SettingsBackend
    /// Bumped by every action, so values read straight from the backend re-render.
    private(set) var revision = 0
    private(set) var stations: [(label: String, hz: Double)] = []
    private(set) var isOpen = false

    init(backend: any SettingsBackend) {
        self.backend = backend
    }

    var correction: Double {
        _ = revision
        return backend.pageValue("cal.correction", fallback: .double(1))?.doubleValue ?? 1
    }

    var stationMHz: Double {
        _ = revision
        return backend.pageValue("cal.stationMHz", fallback: .double(10))?.doubleValue ?? 10
    }

    /// Polled while the panel shows: the engine's readings do not report as setting changes.
    var status: CalibrationStatus {
        _ = revision
        return CalibrationStatus(backend.pageValue("cal.status", fallback: .map([:])) ?? .map([:]))
    }

    /// The stations the operator's region can hear, re-read each time the panel opens.
    func opened() {
        isOpen = true
        stations = FreqCalMath.stations(backend.performAction("cal.stations", argument: nil)?.listValue ?? [])
        revision &+= 1
    }

    /// Closing the panel stops measuring and puts the dial and mode back, as the Qt panel did.
    func closed() {
        isOpen = false
        stop()
    }

    func pick(_ hz: Double) {
        backend.performAction("cal.pickStation", argument: .double(hz))
        revision &+= 1
    }

    func stop() {
        guard status.measuring else { return }
        backend.setPageValue(.bool(false), for: "cal.measuring")
        revision &+= 1
    }

    func apply() {
        guard status.valid else { return }
        backend.performAction("cal.applySuggested", argument: nil)
        revision &+= 1
    }
}

struct FreqCalPanelView: View {
    let model: FreqCalPanelModel

    static var green: Color { LyraDS.Palette.schemed(Color(hex: "#78d28c")) }
    static var amber: Color { LyraDS.Palette.schemed(Color(hex: "#f2b749"), Color(white: 0.75)) }
    static var red: Color { LyraDS.Palette.schemed(Color(hex: "#e67878"), LoggerStyle.red) }
    static var cyan: Color { LyraDS.Palette.schemed(Color(hex: "#00e5ff")) }

    static func tone(_ errorHz: Double) -> Color {
        [green, amber, red][CalibrationSettingsPane.errorTone(errorHz)]
    }

    var body: some View {
        if model.isOpen {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in content }
        } else {
            content
        }
    }

    private var content: some View {
        let st = model.status
        return VStack(alignment: .leading, spacing: 10) {
            PanelHeader("Frequency calibration", subtitle: String(format: "correction %.8f", model.correction))
            Text("Tap an open band's time station. Lyra tunes USB and measures:")
                .font(.system(size: 12))
                .foregroundStyle(LyraDS.Palette.textMuted)
            stationChips(st)
            if st.measuring {
                hero(st)
                HStack(spacing: 8) {
                    Text(st.valid ? FreqCalMath.suggestionText(st.suggested)
                                  : "Waiting for a strong carrier. Is the band open?")
                        .font(.system(size: 13, design: st.valid ? .monospaced : .default))
                        .foregroundStyle(st.valid ? LyraDS.Palette.textPrimary : LyraDS.Palette.textMuted)
                    Spacer()
                    Button("Apply") { model.apply() }
                        .buttonStyle(ConsoleChipButtonStyle(.on))
                        .disabled(!st.valid)
                        .help("Set the suggested correction so the dial reads true.")
                    Button("Stop") { model.stop() }
                        .buttonStyle(ConsoleChipButtonStyle(.plain))
                        .help("Stop measuring and put the dial and mode back.")
                }
            } else {
                Text("Pick a station above (10 and 15 MHz WWV are usually open by day). Lyra tunes USB about 1 kHz below the carrier, measures the offset and suggests a correction. Watch the marker slide to the green centre, then Apply so the dial reads true. Reset and manual entry are in Settings → Calibration.")
                    .font(.system(size: 12))
                    .foregroundStyle(LyraDS.Palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .disabled(!st.available)
    }

    private func stationChips(_ st: CalibrationStatus) -> some View {
        let mhz = model.stationMHz
        return FlowLayout(spacing: 6) {
            ForEach(model.stations, id: \.hz) { station in
                let on = FreqCalMath.isSelected(stationHz: station.hz, measuring: st.measuring, stationMHz: mhz)
                Button(station.label) { model.pick(station.hz) }
                    .buttonStyle(ConsoleChipButtonStyle(on ? .on : .plain))
                    .help(String(format: "Tune USB 1 kHz below %.3f MHz and measure", station.hz / 1e6))
            }
        }
    }

    private func hero(_ st: CalibrationStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(st.valid ? FreqCalMath.errorText(st.errorHz) : "—")
                    .font(.system(size: 30, weight: .bold, design: .monospaced))
                    .foregroundStyle(st.valid ? Self.tone(st.errorHz) : LyraDS.Palette.textMuted)
                Text("Hz off")
                    .font(.system(size: 13))
                    .foregroundStyle(LyraDS.Palette.textMuted)
                Spacer()
                Text(st.strong ? String(format: "SNR %.0f dB  ✓", st.snrDb) : "listening…")
                    .font(.system(size: 12))
                    .foregroundStyle(st.strong ? Self.green : LyraDS.Palette.textMuted)
            }
            FreqCalScale(errorHz: st.valid ? st.errorHz : nil)
                .frame(height: 44)
            Text(String(format: "carrier %.1f Hz  ·  target %.0f Hz  ·  %d win", st.measuredHz, st.expectedHz, st.windows))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(LyraDS.Palette.textMuted)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(LyraDS.Palette.schemed(Color(hex: "#0a1218"), .white.opacity(0.05))))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(LyraDS.Palette.schemed(Color(hex: "#22323d"), .white.opacity(0.12))))
    }
}

/// The centre-null scale: ±50 Hz, a green ±2 Hz band and centre line, and the carrier marker.
struct FreqCalScale: View {
    /// Nil hides the marker (no valid reading yet).
    let errorHz: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let x = { (hz: Double) in CGFloat(FreqCalMath.xFraction(hz)) * w }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(LyraDS.Palette.schemed(Color(hex: "#0d141b"), .white.opacity(0.08)))
                RoundedRectangle(cornerRadius: 6).stroke(LyraDS.Palette.schemed(Color(hex: "#22323d"), .white.opacity(0.12)))
                RoundedRectangle(cornerRadius: 3)
                    .fill(FreqCalPanelView.green.opacity(0.18))
                    .frame(width: x(FreqCalMath.inTuneHz) - x(-FreqCalMath.inTuneHz), height: h - 8)
                    .offset(x: x(-FreqCalMath.inTuneHz), y: 4)
                Rectangle()
                    .fill(FreqCalPanelView.green)
                    .frame(width: 2, height: h)
                    .offset(x: w / 2 - 1)
                if let errorHz {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(FreqCalPanelView.tone(errorHz))
                        .frame(width: 4, height: h - 6)
                        .offset(x: x(errorHz) - 2, y: 3)
                        .animation(.easeOut(duration: 0.14), value: errorHz)
                }
                HStack {
                    Text("−50 Hz")
                    Spacer()
                    Text("+50 Hz")
                }
                .font(.system(size: 10))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .padding(.horizontal, 5)
                .frame(width: w, height: h)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Carrier offset")
        .accessibilityValue(errorHz.map { String(format: "%.1f hertz", $0) } ?? "no reading")
    }
}
