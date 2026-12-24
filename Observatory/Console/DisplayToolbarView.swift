import SwiftUI

/// Display toolbar (mockup centre panel, top row): zoom, wheel step, peak hold and display toggles.
/// Every control is gated on `.displaySettings` (Spots on the spots feature) and sends a command;
/// every selection renders from the snapshot (the engine owns them), so nothing here can
/// disagree with the rest of the console. Falls back to a compact variant, then
/// to horizontal scrolling, when the panel is narrow.
struct DisplayToolbarView: View {
    let display: DisplaySnapshot
    let capabilities: BackendCapabilities
    let send: (RadioCommand) -> Void
    /// Wipes the held peak trace. View-side only (the renderers own the trace), so it is not a command.
    let clearPeaks: () -> Void

    static let height: CGFloat = 36
    nonisolated static let zoomSteps = [1, 2, 4, 8, 16]
    nonisolated static let wheelOptions = ["50 Hz", "100 Hz", "500 Hz", "1 kHz"]
    nonisolated static let peakOptions = ["Off", "Hold", "Live", "0.5 s", "2 s", "5 s"]
    /// The most spot labels shown at once, beside the Spots switch; "All" is no limit.
    nonisolated static let maxLabelsOptions = ["10", "20", "30", "50", "100", "All"]

    nonisolated static func maxLabelsLabel(_ n: Int) -> String { n > 0 ? "\(n)" : "All" }

    nonisolated static func maxLabels(option: String) -> Int? {
        option == "All" ? 0 : Int(option).flatMap { $0 > 0 ? $0 : nil }
    }

    /// The chip's text for the engine's peak-hold setting.
    nonisolated static func peakLabel(_ p: PeakHoldSetting) -> String {
        switch p {
        case .off: "Off"
        case .hold: "Hold"
        case .live: "Live"
        case .seconds(let s): String(format: "%g s", s)
        }
    }

    init(display: DisplaySnapshot, capabilities: BackendCapabilities,
         send: @escaping (RadioCommand) -> Void = { _ in },
         clearPeaks: @escaping () -> Void = {}) {
        self.display = display
        self.capabilities = capabilities
        self.send = send
        self.clearPeaks = clearPeaks
    }

    enum Toggle { case exact, averaging, spots, bandPlan }

    /// What the toolbar's chips show, read from the snapshot alone.
    struct ChipState: Equatable {
        var wheel: String
        var peak: String
        var exact: Bool
        var averaging: Bool
        var spots: Bool
        var bandPlan: Bool
    }

    nonisolated static func chipState(for d: DisplaySnapshot) -> ChipState {
        ChipState(wheel: wheelLabel(hz: d.wheelStepHz), peak: peakLabel(d.peakHold), exact: d.exactTuning,
                  averaging: d.averaging, spots: d.spotsVisible, bandPlan: d.bandPlanVisible)
    }

    /// The command a toggle chip sends: the opposite of what the snapshot shows.
    nonisolated static func toggleCommand(_ toggle: Toggle, display d: DisplaySnapshot) -> RadioCommand {
        switch toggle {
        case .exact: .setExactTuning(!d.exactTuning)
        case .averaging: .setAveraging(!d.averaging)
        case .spots: .setSpotsVisible(!d.spotsVisible)
        case .bandPlan: .setBandPlanVisible(!d.bandPlanVisible)
        }
    }

    /// The peak-hold setting a menu option stands for.
    nonisolated static func peakSetting(option: String) -> PeakHoldSetting? {
        switch option {
        case "Off": .off
        case "Hold": .hold
        case "Live": .live
        case "0.5 s": .seconds(0.5)
        case "2 s": .seconds(2)
        case "5 s": .seconds(5)
        default: nil
        }
    }

    /// The dB scale's span menu, and how far one press of the shift chips moves the scale.
    nonisolated static let dbSpanOptions = ["40 dB", "60 dB", "80 dB", "100 dB", "120 dB"]
    nonisolated static let dbShiftStepDb = 5.0

    /// Moves the whole scale `by` dB (positive raises the top, so signals sit lower). At the
    /// engine's limits (floor -150, ceiling +30) it stops rather than squashing the span.
    nonisolated static func dbShift(_ d: DisplaySnapshot, by: Double) -> RadioCommand {
        let span = d.dbRange.ceiling - d.dbRange.floor
        let ceiling = min(30, max(-150 + span, d.dbRange.ceiling + by))
        let r = SpectrumGestureModel.clampedDbRange(floor: ceiling - span, ceiling: ceiling)
        return .setDbRange(floor: r.floor, ceiling: r.ceiling)
    }

    /// Sets the span, keeping the top of the scale where it is.
    nonisolated static func dbSpan(_ d: DisplaySnapshot, spanDb: Double) -> RadioCommand {
        let r = SpectrumGestureModel.clampedDbRange(floor: d.dbRange.ceiling - spanDb, ceiling: d.dbRange.ceiling)
        return .setDbRange(floor: r.floor, ceiling: r.ceiling)
    }

    /// "90 dB": the span chip's text for the manual range.
    nonisolated static func dbSpanLabel(_ d: DisplaySnapshot) -> String {
        "\(Int((d.dbRange.ceiling - d.dbRange.floor).rounded())) dB"
    }

    nonisolated static func dbSpanDb(option: String) -> Double? {
        dbSpanOptions.contains(option) ? Double(option.dropLast(3)) : nil
    }

    /// The shift and span chips act on the manual range, so they wait while auto-fit is on.
    nonisolated static func dbManualStatus(_ d: DisplaySnapshot, _ gate: CapabilityStatus) -> CapabilityStatus {
        d.dbRange.auto ? .unavailable("Auto-fit is on") : gate
    }

    /// Whether there is a held trace to clear: Off has none, and Live re-seeds every frame.
    nonisolated static func canClearPeaks(_ p: PeakHoldSetting) -> Bool {
        switch p {
        case .off, .live: false
        case .hold, .seconds: true
        }
    }

    /// The wheel step in Hz a menu option stands for.
    nonisolated static func wheelHz(option: String) -> Int? {
        switch option {
        case "50 Hz": 50
        case "100 Hz": 100
        case "500 Hz": 500
        case "1 kHz": 1000
        default: nil
        }
    }

    /// "500 Hz", "1 kHz", "2.5 kHz": the wheel step as the menu lists it.
    nonisolated static func wheelLabel(hz: Int) -> String {
        guard hz >= 1000 else { return "\(hz) Hz" }
        return String(format: "%g kHz", Double(hz) / 1000)
    }

    /// The Clear chip's availability: the display gate, and unavailable while there is nothing to clear.
    nonisolated static func clearPeaksStatus(_ p: PeakHoldSetting, _ gate: CapabilityStatus) -> CapabilityStatus {
        canClearPeaks(p) ? gate : .unavailable("Nothing to clear")
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted).lineLimit(1)
    }

    /// A menu's selection reads from the snapshot; choosing an option only sends a command.
    private func menuBinding(_ current: String, _ choose: @escaping (String) -> RadioCommand?) -> Binding<String> {
        Binding(get: { current }, set: { option in if let c = choose(option) { send(c) } })
    }

    private func toggleChip(_ title: String, _ help: String, _ toggle: Toggle, on: Bool,
                            status: CapabilityStatus) -> some View {
        ConsoleChip(title: title, help: help, kind: on ? .on : .plain, status: status) {
            send(Self.toggleCommand(toggle, display: display))
        }
    }

    private func controls(compact: Bool) -> some View {
        let status = capabilities.control(.displaySettings)
        let chips = Self.chipState(for: display)
        return HStack(spacing: 6) {
            if !compact { label("Zoom") }
            ForEach(Self.zoomSteps, id: \.self) { z in
                ConsoleChip(title: "\(z)\u{00D7}", help: "Zoom \(z) times",
                            kind: abs(display.zoom - Double(z)) < 0.01 ? .on : .plain, status: status) {
                    send(.setZoom(Double(z)))
                }
            }
            if !compact {
                ConsoleSlimSlider(value: Binding(get: { display.zoom }, set: { send(.setZoom($0)) }),
                                  range: 1...16, step: 0)
                    .frame(width: 90)
                    .accessibilityLabel("Fine zoom").accessibilityValue(String(format: "%.1f times", display.zoom))
                    .consoleAvailability(status, help: "Fine zoom")
            }
            Text(String(format: "%.1f\u{00D7}", display.zoom))
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(LyraDS.Palette.textPrimary)
                .frame(width: 34, alignment: .trailing)
            if !compact { label("Wheel") }
            ConsoleMenuChip(label: chips.wheel, help: "Wheel step", options: Self.wheelOptions,
                            selection: menuBinding(chips.wheel) { Self.wheelHz(option: $0).map { .setWheelStep($0) } },
                            status: status)
            toggleChip("Exact", "Exact tuning", .exact, on: chips.exact, status: status)
            if !compact { label("Peak") }
            ConsoleMenuChip(label: chips.peak, help: "Peak hold", options: Self.peakOptions,
                            selection: menuBinding(chips.peak) { Self.peakSetting(option: $0).map { .setPeakHold($0) } },
                            status: status)
            ConsoleChip(title: "Clear", help: "Clear held peaks", status: Self.clearPeaksStatus(display.peakHold, status),
                        action: clearPeaks)
            toggleChip("Avg", "Spectrum averaging", .averaging, on: chips.averaging, status: status)
            if !compact { label("dB") }
            ConsoleChip(title: "Auto", help: "Auto-fit the spectrum's dB scale",
                        kind: display.dbRange.auto ? .on : .plain, status: status) {
                send(.setDbAuto(!display.dbRange.auto))
            }
            let manual = Self.dbManualStatus(display, status)
            ConsoleChip(title: "\u{25B2}", help: "Raise the top of the scale \(Int(Self.dbShiftStepDb)) dB (signals sit lower). Remembered per band.",
                        status: manual) {
                send(Self.dbShift(display, by: Self.dbShiftStepDb))
            }
            ConsoleChip(title: "\u{25BC}", help: "Lower the scale \(Int(Self.dbShiftStepDb)) dB (signals and noise sit higher). Remembered per band.",
                        status: manual) {
                send(Self.dbShift(display, by: -Self.dbShiftStepDb))
            }
            ConsoleMenuChip(label: Self.dbSpanLabel(display), help: "dB span of the spectrum scale. Remembered per band.",
                            options: Self.dbSpanOptions,
                            selection: menuBinding(Self.dbSpanLabel(display)) {
                                Self.dbSpanDb(option: $0).map { Self.dbSpan(display, spanDb: $0) }
                            },
                            status: manual)
            // Spots follow the engine's setting; the feature gate says whether spots exist at all.
            toggleChip("Spots", "Show spots", .spots, on: chips.spots, status: capabilities.status(.spots))
            ConsoleMenuChip(label: Self.maxLabelsLabel(display.spotMaxLabels),
                            help: "Most spot labels shown at once", options: Self.maxLabelsOptions,
                            selection: menuBinding(Self.maxLabelsLabel(display.spotMaxLabels)) {
                                Self.maxLabels(option: $0).map { .setSpotMaxLabels($0) }
                            },
                            status: capabilities.status(.spots))
            toggleChip("Band plan", "Show band plan", .bandPlan, on: chips.bandPlan, status: status)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(compact: false)
            controls(compact: true)
            ScrollView(.horizontal, showsIndicators: false) { controls(compact: true) }
        }
        .frame(height: Self.height)
        .overlay(alignment: .bottom) { Rectangle().fill(LyraDS.Palette.border).frame(height: 1) }
    }
}
