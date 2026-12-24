import SwiftUI

/// One receiver's VFO panel: header chips, S-meter, mode/AGC, RIT/XIT, frequency, quick toggles.
/// Header, mode, AGC, RIT/XIT, split and the quick toggles send commands; the rest only report availability.
struct VFOPanelView: View {
    let receiver: ReceiverSnapshot
    let title: String
    /// Drives the TX tag: filled only while on air (spec §5.2).
    let transmitState: TransmitState
    /// True when this receiver has the session focus; drives the highlighted border and glow.
    let focused: Bool
    let capabilities: BackendCapabilities
    /// The zero-beat indicator; the estimator reads the main receiver only.
    let zeroBeat: ZeroBeatSnapshot
    let send: (RadioCommand) -> Void

    init(receiver: ReceiverSnapshot, title: String, transmitState: TransmitState, focused: Bool,
         capabilities: BackendCapabilities, zeroBeat: ZeroBeatSnapshot = ZeroBeatSnapshot(),
         send: @escaping (RadioCommand) -> Void) {
        self.capabilities = capabilities
        self.zeroBeat = zeroBeat
        self.send = send
        self.receiver = receiver
        self.title = title
        self.transmitState = transmitState
        self.focused = focused
    }

    @State private var wheelRemainder = 0.0
    @State private var offsetWheelRemainder = 0.0

    private var on: Bool { receiver.enabled }
    private var isMain: Bool { receiver.id == .main }

    struct SScaleMark: Equatable, Sendable {
        let label: String
        let fraction: Double
    }

    /// Scale labels placed where the (nonlinear) meter puts their S-value: S0 = −127 dBm,
    /// S1…S9 = −121…−73 dBm in 6 dB steps, then +20/+40/+60 dB over S9.
    nonisolated static let sScale: [SScaleMark] = {
        let s9 = -73.0
        var marks = [SScaleMark(label: "S", fraction: ConsoleFormat.meterFraction(dbm: s9 - 54))]
        for n in stride(from: 1, through: 9, by: 2) {
            marks.append(SScaleMark(label: "\(n)", fraction: ConsoleFormat.meterFraction(dbm: s9 - Double(9 - n) * 6)))
        }
        for over in [20, 40, 60] {
            marks.append(SScaleMark(label: "+\(over)", fraction: ConsoleFormat.meterFraction(dbm: s9 + Double(over))))
        }
        return marks
    }()
    /// Placeholder zero-beat marker position; the bar shows only while the zero-beat control is sample data.

    /// Why RIT and XIT are off on the Sub panel.
    nonisolated static let ritXitSubHelp = "RIT and XIT apply to the main receiver"

    /// The control a quick toggle id stands for. Nil for ids with no engine path of their own.
    nonisolated static func quickToggleControl(_ id: String) -> ConsoleControl? {
        switch id {
        case "ATT": .attenuator
        case "AUTO": .frontEnd
        case "NOTCH": .dsp(.nf)
        default: DSPFunction(rawValue: id).map { .dsp($0) }
        }
    }

    /// The command a quick toggle sends: DSP functions and AUTO (auto LNA) toggle. ATT has no
    /// engine path on the HL2, and the LNA chip only reports the gain (the Front end slider sets it).
    nonisolated static func quickToggleCommand(_ toggle: QuickToggle) -> RadioCommand? {
        if toggle.id == "AUTO" { return .setAutoLNA(!toggle.isOn) }
        let function = toggle.id == "NOTCH" ? DSPFunction.nf : DSPFunction(rawValue: toggle.id)
        return function.map { .setDSP($0, !toggle.isOn) }
    }

    /// The input after `current` in `inputs`, wrapping; nil with fewer than two inputs.
    nonisolated static func nextInput(after current: String, in inputs: [String]) -> String? {
        guard inputs.count > 1 else { return nil }
        let i = inputs.firstIndex(of: current) ?? -1
        return inputs[(i + 1) % inputs.count]
    }

    /// Each character of a readout ("7.128.500") with the place value, in Hz, of the digits
    /// (1 for the last digit, 10 for the one before ...); nil for the dots.
    nonisolated static func digitPlaces(_ text: String) -> [(char: Character, placeHz: Int64?)] {
        var remaining = text.filter(\.isNumber).count
        return text.map { c in
            guard c.isNumber else { return (c, nil) }
            remaining -= 1
            var unit: Int64 = 1
            for _ in 0..<remaining { unit *= 10 }
            return (c, unit)
        }
    }

    private func chip(_ label: String, _ help: String, _ kind: VFOChipStyle = .plain,
                      status: CapabilityStatus = .available, action: @escaping () -> Void = {}) -> some View {
        Button(label, action: action)
            .buttonStyle(VFOChipButtonStyle(kind))
            .disabled(ConsoleAvailability.isDisabled(status))
            .accessibilityLabel(help)
            .help(ConsoleAvailability.help(status, normal: help))
    }

    /// The tuning steps the STEP chip offers, in Hz.
    nonisolated static let stepOptions = [1, 10, 50, 100, 500, 1000, 5000]

    /// STEP menu: shows the engine's step for this receiver; a choice only sends the command.
    private var stepChip: some View {
        let status = capabilities.control(.tuningStep)
        return Menu {
            ForEach(Self.stepOptions, id: \.self) { hz in
                Button("\(hz) Hz") { send(.setTuningStep(receiver.id, hz)) }
            }
        } label: {
            Text("STEP \(receiver.stepHz)")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(VFOChipButtonStyle(.plain))
        .fixedSize()
        .disabled(ConsoleAvailability.isDisabled(status))
        .accessibilityLabel("Set tuning step")
        .accessibilityValue("\(receiver.stepHz) hertz")
        .help(ConsoleAvailability.help(status, normal: "Set tuning step"))
    }

    /// BW menu: the mode's filter presets; a choice only sends the command.
    private var bandwidthChip: some View {
        let status = capabilities.control(.vfoBandwidth)
        return Menu {
            ForEach(FilterPresets.entries(mode: receiver.mode, currentHz: receiver.filterHz), id: \.hz) { entry in
                Button(entry.chipTitle) { send(.setFilter(receiver.id, hz: entry.hz)) }
            }
        } label: {
            Text("BW \(filterText.uppercased())")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(VFOChipButtonStyle(.plain))
        .fixedSize()
        .disabled(ConsoleAvailability.isDisabled(status))
        .accessibilityLabel("Set filter bandwidth")
        .accessibilityValue(filterText)
        .help(ConsoleAvailability.help(status, normal: "Set filter bandwidth"))
    }

    private func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }

    private var filterText: String { String(format: "%.1fk", Double(receiver.filterHz) / 1000) }

    /// The line under the meter: dBm and SNR, or why there is no reading.
    nonisolated static func readoutText(signalDbm: Double?, snrDb: Double?, enabled: Bool) -> String {
        guard enabled else { return "Sub receiver off" }
        guard let dbm = signalDbm, dbm.isFinite else { return "S-meter not reported" }
        var s = String(format: "%.1f", dbm).replacingOccurrences(of: "-", with: "\u{2212}")
        s += " dBm"
        if let snr = ConsoleFormat.snr(snrDb) { s += " \u{00B7} " + snr }
        return s
    }

    /// The S-unit text's fixed width: five 15 pt mono characters, the widest reading ("S9+60").
    static let sUnitBoxTextWidth: CGFloat = 48

    /// The S-unit box: "S—" when the radio has not reported a reading.
    nonisolated static func sUnitText(signalDbm: Double?, enabled: Bool) -> String {
        guard enabled else { return "S0" }
        guard let dbm = signalDbm, dbm.isFinite else { return "S\u{2014}" }
        return ConsoleFormat.sUnits(dbm: dbm)
    }

    private var readout: String {
        Self.readoutText(signalDbm: receiver.signalDbm, snrDb: receiver.snrDb, enabled: on)
    }

    var body: some View {
        VStack(spacing: 8) {
            header
            GeometryReader { geo in
                let left = min(290, max(230, geo.size.width - 350))
                let digits = geo.size.width - left - 14 - Self.mhzReserve
                HStack(alignment: .top, spacing: 14) {
                    leftColumn.frame(width: left)
                    rightColumn(fontSize: Self.frequencyFontSize(width: digits))
                }
            }
            .frame(maxHeight: .infinity)
            // Anywhere in the panel that is not a digit: the wheel tunes by the tuning step, as
            // over the spectrum. The digits sit in front and tune by their own place.
            .background(ScrollWheelCapture { dy in
                guard on, !ConsoleAvailability.isDisabled(capabilities.control(.tuningStep)) else { return }
                wheelRemainder += dy
                let ticks = Int((wheelRemainder / Self.wheelPointsPerTick).rounded(.towardZero))
                guard ticks != 0 else { return }
                wheelRemainder -= Double(ticks) * Self.wheelPointsPerTick
                send(.wheelTune(receiver.id, ticks: ticks))
            })
            toggleRow
        }
        .vfoPanel(highlighted: focused)
    }

    /// One mouse-wheel notch is 8 points (`ScrollWheelNSView`).
    private static let wheelPointsPerTick = 8.0

    private var header: some View {
        HStack(spacing: 6) {
            VFOChipLabel(text: receiver.isTxVFO ? "TX" : "RX",
                         kind: VFOChipStyle.txTag(isTxVFO: receiver.isTxVFO, state: transmitState))
                .accessibilityLabel(receiver.isTxVFO ? "Transmit VFO" : "Receive-only VFO")
            chip(receiver.antenna, "Switch the receive input (RF1 / Alt)", status: capabilities.control(.frontEnd)) {
                if let next = Self.nextInput(after: receiver.antenna, in: ["RF1", "Alt"]) {
                    send(.selectInput(next))
                }
            }
            bandwidthChip
            stepChip
            Spacer(minLength: 0)
            Text(title)
                .font(mono(13)).tracking(1.82).lineLimit(1)
                .foregroundStyle(isMain ? LyraDS.Palette.textPrimary : LyraDS.Palette.textMuted)
        }
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            sScaleRow
            SegmentMeterView(dbm: receiver.signalDbm, enabled: on)
            Text(readout).font(mono(11)).lineLimit(1)
                .foregroundStyle(on ? LyraDS.Palette.textMuted : LyraDS.Palette.chipDimText)
            HStack(spacing: 7) {
                Text("VFO").font(mono(12)).tracking(0.96).foregroundStyle(LyraDS.Palette.textMuted)
                Text(isMain ? "A" : "B").font(mono(17))
                    .foregroundStyle(on ? LyraDS.Palette.textPrimary : LyraDS.Palette.chipText)
                chip(receiver.mode.rawValue, "Select mode", on ? .cyan : .plain,
                     status: capabilities.control(.mode)) { send(.setMode(receiver.id, receiver.mode.next)) }
                Text("FIL").font(mono(12)).tracking(0.96).foregroundStyle(LyraDS.Palette.textMuted)
                Text(filterText).font(mono(14))
                    .foregroundStyle(on ? LyraDS.Palette.textPrimary : LyraDS.Palette.chipText)
            }
            .padding(.top, 4)
            HStack(spacing: 7) {
                chip(Self.agcLabel(receiver.agc), "Select AGC mode", on ? .cyan : .plain,
                     status: capabilities.control(.agcMode)) { send(.setAGC(receiver.agc.next)) }
                    .fixedSize()
                if on && isMain {
                    let zb = zeroBeat
                    chip("ZERO BEAT", zb.on ? "Hide the zero-beat indicator" : "Show the zero-beat indicator",
                         zb.on ? .cyan : .plain, status: capabilities.control(.zeroBeat)) {
                        send(.setZeroBeat(!zb.on))
                    }
                    .fixedSize()
                    if zb.on { zeroBeatIndicator(zb) }
                }
            }
        }
    }

    /// Labels over the segment meter, each at its S-value's meter fraction. The first and last
    /// are edge-aligned so they stay inside the meter's width.
    private var sScaleRow: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let last = Self.sScale.count - 1
            ZStack(alignment: .leading) {
                ForEach(Array(Self.sScale.enumerated()), id: \.offset) { i, mark in
                    let anchor: CGFloat = i == 0 ? 0 : (i == last ? 1 : 0.5)
                    Text(mark.label)
                        .fixedSize()
                        .foregroundStyle(mark.fraction > 0.6 && on ? LyraDS.Palette.pink
                                         : (on ? LyraDS.Palette.textMuted : LyraDS.Palette.chipDimText))
                        .alignmentGuide(.leading) { d in d.width * anchor - w * mark.fraction }
                }
            }
            .frame(width: w, alignment: .leading)
        }
        .font(mono(10))
        .frame(maxWidth: 262)
        .frame(height: 13)
        .accessibilityHidden(true)
    }

    /// The needle's colour, as the Qt strip: green on beat, cyan close, yellow far, dim unlocked.
    nonisolated static func zeroBeatColor(_ c: ZeroBeatSnapshot.Closeness) -> Color {
        switch c {
        case .unlocked: LyraDS.Palette.chipDimText
        case .onBeat: LyraDS.Palette.green
        case .close: LyraDS.Palette.cyan
        case .far: LyraDS.Palette.yellow
        }
    }

    /// Text beside the zero-beat track: the offset while locked, else why there is no needle.
    nonisolated static func zeroBeatReadout(_ zb: ZeroBeatSnapshot) -> String {
        guard zb.active else { return "CW/AM/FM" }
        guard zb.valid else { return "no carrier" }
        return String(format: "%+.0f Hz", zb.offsetHz)
    }

    /// The AGC chip's label, padded to the longest mode so the chip keeps one width (mono font).
    nonisolated static func agcLabel(_ agc: AGCMode) -> String {
        let longest = AGCMode.allCases.map(\.rawValue.count).max() ?? 4
        return "AGC " + agc.rawValue.uppercased().padding(toLength: longest, withPad: " ", startingAt: 0)
    }

    /// The readout's fixed width: ten mono characters, the longest readout ("no carrier").
    static let zeroBeatReadoutWidth: CGFloat = 68

    /// The Qt strip, compact: a ±500 Hz track with a centre detent and a needle, plus the readout.
    /// Outside CW, AM, SAM and FM the engine has nothing to lock to, so it says so. Every part
    /// has a fixed width, so nothing in the row moves as the readout changes.
    private func zeroBeatIndicator(_ zb: ZeroBeatSnapshot) -> some View {
        let color = Self.zeroBeatColor(zb.closeness)
        let trackWidth: CGFloat = 64
        return HStack(spacing: 6) {
            Capsule().fill(LyraDS.Palette.zeroBeatTrack)
                .frame(width: trackWidth, height: 6)
                .overlay {
                    Rectangle().fill(LyraDS.Palette.textMuted).frame(width: 1, height: 10)
                }
                .overlay(alignment: .leading) {
                    if zb.active {
                        RoundedRectangle(cornerRadius: 2).fill(color)
                            .frame(width: 3, height: 13)
                            .shadow(color: color, radius: 3)
                            .offset(x: (trackWidth - 3) * zb.position())
                    }
                }
                .opacity(zb.active ? 1 : 0.5)
            Text(Self.zeroBeatReadout(zb))
                .font(mono(11))
                .foregroundStyle(zb.valid ? color : LyraDS.Palette.textMuted)
                .lineLimit(1)
                .frame(width: Self.zeroBeatReadoutWidth, alignment: .leading)
        }
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel(!zb.active ? "Zero beat works in CW, AM and FM"
                            : zb.valid ? String(format: "Zero beat offset %+.0f hertz", zb.offsetHz)
                                       : "Zero beat, no carrier locked")
    }

    /// RIT / XIT: click toggles, the wheel moves the offset, right-click clears it (Qt's "0" button).
    nonisolated static func offsetHelp(_ side: String) -> String {
        "Click to toggle \(side) incremental tuning. Scroll over it to change the offset "
            + "(10 Hz a step, Shift for 100 Hz). Right-click to set it back to 0."
    }

    /// Hz per wheel step over a RIT / XIT readout: Qt's 10 Hz, or 100 Hz with Shift.
    nonisolated static func offsetStepHz(shift: Bool) -> Int { shift ? 100 : 10 }

    private func ghost(_ label: String, _ value: String, lit: Bool, help: String,
                       status: CapabilityStatus = .available,
                       offset: (nudge: (Int) -> Void, clear: () -> Void)? = nil,
                       action: @escaping () -> Void) -> some View {
        let enabled = !ConsoleAvailability.isDisabled(status)
        return Button(action: action) {
            HStack(spacing: 6) {
                Text(label).frame(width: 70, alignment: .trailing)
                Text(value).frame(width: 92, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced)).tracking(0.72)
            .foregroundStyle(lit ? LyraDS.Palette.cyan : LyraDS.Palette.chipDimText)
            .shadow(color: lit ? LyraDS.Palette.cyan.opacity(0.5) : .clear, radius: 4)
            .padding(.vertical, 1)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .overlay {
            // In front of the panel's VFO wheel, so scrolling here moves the offset instead.
            if let offset, enabled {
                ScrollWheelCapture { dy in
                    offsetWheelRemainder += dy
                    let ticks = Int((offsetWheelRemainder / Self.wheelPointsPerTick).rounded(.towardZero))
                    guard ticks != 0 else { return }
                    offsetWheelRemainder -= Double(ticks) * Self.wheelPointsPerTick
                    offset.nudge(ticks * Self.offsetStepHz(shift: NSEvent.modifierFlags.contains(.shift)))
                }
            }
        }
        .contextMenu {
            if let offset, enabled { Button("Set \(label) offset to 0", action: offset.clear) }
        }
        .accessibilityLabel(help)
        .accessibilityAdjustableAction { direction in
            guard let offset, enabled else { return }
            offset.nudge(direction == .increment ? Self.offsetStepHz(shift: false)
                                                 : -Self.offsetStepHz(shift: false))
        }
        .help(ConsoleAvailability.help(status, normal: help))
    }

    private func rightColumn(fontSize: CGFloat) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 2) {
                    ghost("RIT", ConsoleFormat.offsetKHz(receiver.ritOffsetHz), lit: receiver.ritEnabled,
                          help: Self.offsetHelp("receive"),
                          status: isMain ? capabilities.control(.rit) : .unavailable(Self.ritXitSubHelp),
                          offset: (nudge: { send(.nudgeRIT($0)) }, clear: { send(.clearRIT) })) {
                        send(.setRIT(!receiver.ritEnabled))
                    }
                    ghost("XIT", ConsoleFormat.offsetKHz(receiver.xitOffsetHz), lit: receiver.xitEnabled,
                          help: Self.offsetHelp("transmit"),
                          status: isMain ? capabilities.control(.xit) : .unavailable(Self.ritXitSubHelp),
                          offset: (nudge: { send(.nudgeXIT($0)) }, clear: { send(.clearXIT) })) {
                        send(.setXIT(!receiver.xitEnabled))
                    }
                    ghost("SPLIT TX", receiver.splitTx ? "ON" : "\u{2014}", lit: receiver.splitTx,
                          help: "Toggle split transmit", status: capabilities.control(.split)) {
                        send(.setSplit(!receiver.splitTx))
                    }
                }
                // Fixed to the widest reading ("S9+60") so RIT/XIT/SPLIT TX beside it hold still.
                Text(Self.sUnitText(signalDbm: receiver.signalDbm, enabled: on))
                    .font(mono(15)).lineLimit(1)
                    .frame(width: Self.sUnitBoxTextWidth)
                    .foregroundStyle(on ? LyraDS.Palette.yellow : LyraDS.Palette.chipDimText)
                    .shadow(color: on ? LyraDS.Palette.yellow.opacity(0.45) : .clear, radius: 4)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(on ? LyraDS.Palette.sBoxBorder : LyraDS.Palette.sBoxBorderOff, lineWidth: 1))
                    .accessibilityLabel("S-unit reading")
            }
            Spacer(minLength: 0)
            HStack(alignment: .lastTextBaseline, spacing: 7) {
                frequency(fontSize: fontSize)
                Text("MHz").font(mono(12)).foregroundStyle(LyraDS.Palette.textMuted)
                    .fixedSize().layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    // MARK: Frequency sizing

    /// SF Mono digit (and dot) advance, in ems (measured: 0.618).
    nonisolated static let digitAdvanceEm: CGFloat = 0.618
    /// Tracking in ems (-1.24 pt at 62 pt).
    nonisolated static let trackingEm: CGFloat = -0.02
    /// The widest readout the panel must hold (up to 999.999.999, i.e. below 1 GHz).
    nonisolated static let frequencyTemplate = "000.000.000"
    nonisolated static let maxFrequencyFontSize: CGFloat = 62
    nonisolated static let minFrequencyFontSize: CGFloat = 31
    /// "MHz" label (12 pt mono, about 22 pt) plus the 7 pt gap before it.
    nonisolated static let mhzReserve: CGFloat = 30

    /// Width the 11-character template occupies at `fontSize`.
    nonisolated static func frequencyTemplateWidth(fontSize: CGFloat) -> CGFloat {
        CGFloat(frequencyTemplate.count) * fontSize * (digitAdvanceEm + trackingEm)
    }

    /// One font size per available width, sized for the 11-character template so every
    /// frequency (Main, Sub, any band) renders at the same digit size and never jumps when it
    /// crosses 10 or 100 MHz. Capped at 62 pt, floored at 31 pt.
    nonisolated static func frequencyFontSize(width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return minFrequencyFontSize }
        let fit = width / frequencyTemplateWidth(fontSize: 1)
        return min(max(fit, minFrequencyFontSize), maxFrequencyFontSize)
    }

    private func frequency(fontSize: CGFloat) -> some View {
        let text = ConsoleFormat.frequency(receiver.frequencyHz)
        let tunable = !ConsoleAvailability.isDisabled(capabilities.control(.tuningStep))
        // Size comes from the panel width alone (see `frequencyFontSize`), not from the digits,
        // so no scale factor: Main and Sub always match. Scrolling over a digit tunes by its place.
        return HStack(spacing: 0) {
            ForEach(Array(Self.digitPlaces(text).enumerated()), id: \.offset) { _, item in
                VFODigit(char: item.char, placeHz: tunable ? item.placeHz : nil, fontSize: fontSize, on: on) { delta in
                    send(.tune(receiver.id, deltaHz: delta))
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
        .shadow(color: on ? LyraDS.Palette.cyan.opacity(0.55) : LyraDS.Palette.purple.opacity(0.25),
                radius: on ? 9 : 6)
        .shadow(color: on ? LyraDS.Palette.freqGlow.opacity(0.8) : .clear, radius: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Frequency")
        .accessibilityValue("\(text) megahertz")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: send(.tune(receiver.id, deltaHz: Int64(receiver.stepHz)))
            case .decrement: send(.tune(receiver.id, deltaHz: -Int64(receiver.stepHz)))
            @unknown default: break
            }
        }
        .help(tunable ? "Scroll over a digit to tune by that digit" : "Frequency")
    }

    private var toggleRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(receiver.quickToggles) { t in
                    chip(t.label, "Toggle \(t.label)", t.isOn && on ? .active : .plain,
                         status: Self.quickToggleControl(t.id).map(capabilities.control)
                             ?? .unavailable(t.id == "LNA" ? "Set the LNA gain with the Front end slider"
                                                           : "No engine control for \(t.label)")) {
                        if let command = Self.quickToggleCommand(t) { send(command) }
                    }
                }
            }
        }
        .frame(height: 22)
    }
}

/// One character of the VFO readout. A digit highlights under the pointer, and scrolling over it
/// tunes by its place value (scroll up raises the frequency). Dots and disabled digits only draw.
private struct VFODigit: View {
    let char: Character
    let placeHz: Int64?
    let fontSize: CGFloat
    let on: Bool
    let tune: (Int64) -> Void

    @State private var hovered = false
    @State private var remainder = 0.0
    /// Points of scroll per tuning step; one mouse-wheel notch is 8 points (`ScrollWheelNSView`).
    private static let pointsPerStep = 8.0

    var body: some View {
        Text(String(char))
            .font(.system(size: fontSize, weight: .light, design: .monospaced))
            .tracking(fontSize * VFOPanelView.trackingEm)
            .foregroundStyle(on ? LyraDS.Palette.freqGlow : LyraDS.Palette.freqSub)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(LyraDS.Palette.cyan.opacity(hovered && placeHz != nil ? 0.16 : 0))
            )
            .onHover { hovered = $0 }
            .overlay {
                if let placeHz {
                    ScrollWheelCapture { dy in
                        remainder += dy
                        let steps = Int((remainder / Self.pointsPerStep).rounded(.towardZero))
                        guard steps != 0 else { return }
                        remainder -= Double(steps) * Self.pointsPerStep
                        tune(Int64(steps) * placeHz)
                    }
                }
            }
    }
}

#Preview("Main VFO") {
    VFOPanelView(receiver: RadioSnapshot.sample.main, title: "MAIN \u{00B7} 40M", transmitState: .idle, focused: true, capabilities: .allMocked, zeroBeat: RadioSnapshot.sample.session.zeroBeat, send: { _ in })
        .frame(width: 640, height: ConsoleLayout.vfoRowHeight)
        .padding(8).background(LyraDS.Palette.void)
}

#Preview("Sub VFO (disabled)") {
    VFOPanelView(receiver: RadioSnapshot.sample.sub, title: "SUB \u{00B7} 20M", transmitState: .idle, focused: false, capabilities: .allMocked, send: { _ in })
        .frame(width: 640, height: ConsoleLayout.vfoRowHeight)
        .padding(8).background(LyraDS.Palette.void)
}

#Preview("Main VFO on air") {
    VFOPanelView(receiver: RadioSnapshot.sample.main, title: "MAIN \u{00B7} 40M", transmitState: .onAir, focused: true, capabilities: .allMocked, send: { _ in })
        .frame(width: 640, height: ConsoleLayout.vfoRowHeight)
        .padding(8).background(LyraDS.Palette.void)
}

#Preview("Main VFO at minimum window") {
    VFOPanelView(receiver: RadioSnapshot.sample.main, title: "MAIN \u{00B7} 40M", transmitState: .idle, focused: true, capabilities: .allMocked, send: { _ in })
        .frame(width: 529, height: 212)
        .background(LyraDS.Palette.void)
}
