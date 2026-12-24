import SwiftUI

/// Protection toggles (ATT on TX, SWR prot, PA, PS on) plus the PureSignal feedback readout.
/// Read straight from the snapshot; each toggle writes its engine setting (none keys).
/// MON TX is not here: it is the audio snapshot's `monitorTx`, shared with the receiver column.
struct TransmitProtectionState: Equatable {
    var attOnTx: Bool
    var swrProtect: Bool
    var paCap: Bool
    var psOn: Bool
    /// SWR protect cut TX ("SWR 3.4:1"), nil while not tripped. The SWR chip turns into a red
    /// PROT lamp until the next key-down clears the latch.
    var swrTrip: String?
    /// While tripped, why the last key-down was refused, or why CW is stopped, in the engine's words.
    var reason: String?

    /// The SWR chip's label, style and tooltip: a PROT lamp while tripped.
    var swrChip: (title: String, kind: ConsoleChipStyle, help: String) {
        if let trip = swrTrip {
            let more = reason.map { " " + $0 } ?? ""
            return ("PROT", .hot, "SWR protection cut TX (\(trip)). Clears on the next key-down." + more)
        }
        return ("SWR prot", swrProtect ? .armed : .plain, "SWR protection")
    }

    init(_ t: TransmitSnapshot) {
        attOnTx = t.attOnTx
        swrProtect = t.swrProtectArmed
        paCap = t.paCapture
        psOn = t.psEnabled
        swrTrip = t.swrTrip
        reason = t.swrTrip == nil ? nil : t.keyRefusedText ?? t.cwStopText
    }
}

struct TransmitProtectionGrid: View {
    let state: TransmitProtectionState
    /// From the snapshot (`audio.monitorTx`).
    let monitorTx: Bool
    let feedback: Int?
    /// The protection and PureSignal toggles (off until Milestone 5b and Phase 4).
    let status: CapabilityStatus
    /// MON TX is audio: it writes the same engine value as the receiver column's chip.
    var monitorStatus: CapabilityStatus = .available
    var toggleMonitor: () -> Void = {}
    var setProtection: (TxProtection, Bool) -> Void = { _, _ in }

    var body: some View {
        LazyVGrid(columns: consoleColumns(2), spacing: 5) {
            toggle("ATT on TX", "Attenuate on transmit", state.attOnTx, .on, status) {
                setProtection(.attOnTx, !state.attOnTx)
            }
            ConsoleChip(title: state.swrChip.title, help: state.swrChip.help, kind: state.swrChip.kind,
                        fullWidth: true, status: status) { setProtection(.swrProtect, !state.swrProtect) }
                .accessibilityValue(state.swrTrip.map { "Tripped, \($0)" } ?? (state.swrProtect ? "On" : "Off"))
            toggle("PA", "Onboard PA enable", state.paCap, .on, status) { setProtection(.pa, !state.paCap) }
            toggle("MON TX", "Monitor transmit audio, heard only while keyed", monitorTx, .on, monitorStatus,
                   action: toggleMonitor)
            toggle("PS on", "PureSignal", state.psOn, .on, status) { setProtection(.pureSignal, !state.psOn) }
            TransmitFeedbackReadout(feedback: feedback)
        }
        .frame(width: 170)
    }

    private func toggle(_ title: String, _ help: String, _ isOn: Bool, _ onKind: ConsoleChipStyle,
                        _ status: CapabilityStatus, action: @escaping () -> Void = {}) -> some View {
        ConsoleChip(title: title, help: help, kind: isOn ? onKind : .plain, fullWidth: true, status: status,
                    action: action)
            .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct TransmitFeedbackReadout: View {
    let feedback: Int?

    var body: some View {
        HStack(spacing: 5) {
            Text("FB").foregroundStyle(LyraDS.Palette.textMuted)
            Text(feedback.map(String.init) ?? "\u{2014}")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(feedback == nil ? LyraDS.Palette.chipDimText : LyraDS.Palette.green)
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(LyraDS.Palette.chipFill))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(LyraDS.Palette.chipBorder, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("PureSignal feedback level")
        .accessibilityValue(feedback.map(String.init) ?? "not reported")
        .help("PureSignal feedback level")
    }
}

/// Fallback when the deck is too narrow for the protection grid: the same toggles in a menu.
struct TransmitProtectionMenu: View {
    let state: TransmitProtectionState
    /// From the snapshot (`audio.monitorTx`).
    let monitorTx: Bool
    let feedback: Int?
    let status: CapabilityStatus
    var monitorStatus: CapabilityStatus = .available
    var toggleMonitor: () -> Void = {}
    var setProtection: (TxProtection, Bool) -> Void = { _, _ in }

    var body: some View {
        let protectionOff = ConsoleAvailability.isDisabled(status)
        Menu {
            Toggle("ATT on TX", isOn: Binding(get: { state.attOnTx }, set: { setProtection(.attOnTx, $0) }))
                .disabled(protectionOff)
            Toggle("SWR prot", isOn: Binding(get: { state.swrProtect }, set: { setProtection(.swrProtect, $0) }))
                .disabled(protectionOff)
            Toggle("PA", isOn: Binding(get: { state.paCap }, set: { setProtection(.pa, $0) }))
                .disabled(protectionOff)
            Toggle("MON TX", isOn: Binding(get: { monitorTx }, set: { _ in toggleMonitor() }))
                .disabled(ConsoleAvailability.isDisabled(monitorStatus))
            Toggle("PS on", isOn: Binding(get: { state.psOn }, set: { setProtection(.pureSignal, $0) }))
                .disabled(protectionOff)
            Text("PS feedback \(feedback.map(String.init) ?? "\u{2014}")")
            if let trip = state.swrTrip { Text("PROT: \(trip)") }
            if let why = state.reason { Text(why) }
        } label: {
            HStack(spacing: 5) {
                Text(state.swrTrip == nil ? "Protection" : "PROT").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ConsoleChipButtonStyle(.plain))
        .fixedSize()
        .accessibilityLabel("Transmit protection")
        .consoleAvailability(protectionOff ? monitorStatus : status,
                             help: "Transmit protection, MON TX and PureSignal toggles")
    }
}

/// PWR / SWR / ALC / Mic bars. When `live` is false the bars are empty and the readouts are "\u{2014}":
/// sample numbers must never look like measurements from a keyed transmitter.
struct TransmitMeters: View {
    let transmit: TransmitSnapshot
    let live: Bool
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ConsoleSectionHeader("Transmit", detail: detail).padding(.bottom, 0)
            row("PWR", fraction: Self.powerFraction(watts: transmit.fwdPowerW, ratedW: transmit.ratedPowerW),
                readout: transmit.fwdPowerW.map { String(format: "%.1f W", $0) },
                fill: AnyShapeStyle(LyraDS.Palette.pink))
            row("SWR", fraction: ((transmit.swr ?? 1) - 1) / 2,
                readout: transmit.swr.map { String(format: "%.2f", $0) },
                fill: AnyShapeStyle(LyraDS.Palette.green))
            row("ALC", fraction: ((transmit.alcDb ?? -30) + 30) / 30, readout: transmit.alcDb.map(ConsoleFormat.signedDb),
                fill: AnyShapeStyle(LyraDS.Palette.yellow))
            row("Mic", fraction: ((transmit.micLevelDb ?? -60) + 60) / 60, readout: transmit.micLevelDb.map(ConsoleFormat.signedDb),
                fill: AnyShapeStyle(LinearGradient(
                    colors: [LyraDS.Palette.electricBlue, LyraDS.Palette.cyan],
                    startPoint: .leading, endPoint: .trailing)))
        }
        .frame(width: 210)
    }

    /// The PWR bar: full at the radio's rated power.
    nonisolated static func powerFraction(watts: Double?, ratedW: Double) -> Double {
        guard let watts, ratedW > 0 else { return 0 }
        return watts / ratedW
    }

    /// Bar fill and text for one meter: empty and "\u{2014}" unless the transmitter is live and the
    /// engine reported a value (nil = not measured).
    nonisolated static func reading(fraction: Double, readout: String?, live: Bool) -> (fill: Double, text: String) {
        guard live, let readout else { return (0, "\u{2014}") }
        return (min(max(fraction.isFinite ? fraction : 0, 0), 1), readout)
    }

    private func row(_ label: String, fraction: Double, readout: String?, fill: AnyShapeStyle) -> some View {
        let (shown, text) = Self.reading(fraction: fraction, readout: readout, live: live)
        return HStack(spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                .frame(width: 36, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(LyraDS.Palette.meterTrack)
                    Capsule().fill(fill).frame(width: geo.size.width * shown)
                }
            }
            .frame(height: 6)
            Text(text).font(.system(size: 12, design: .monospaced))
                .foregroundStyle(LyraDS.Palette.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 52, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(text)
    }
}

/// Mode strip: the operator's voice clips in voice modes, their CW macros in CW, as buttons that
/// send. Voice has Rec, Stop and TX enabled; CW has the keyer speed and Stop. The Edit chip opens
/// the panel that edits what is shown.
struct KeyerStrip: View {
    let model: KeyerStripModel
    /// Narrow windows: "VOICE" / "CW" for the title, tighter chips.
    var compact = false
    let status: CapabilityStatus
    /// True while the console runs on sample data.
    let sample: Bool
    /// The keyer panels that are open (`session.openTools`).
    var openPanels: [String] = []
    /// Whether a keyer panel may open now (the top bar's tool rule).
    var panelStatus: (String) -> CapabilityStatus = { _ in .available }
    var togglePanel: (String) -> Void = { _ in }

    private static let rowHeight: CGFloat = 30
    /// Two rows show; the rest of the bank scrolls.
    private static let gridHeight: CGFloat = rowHeight * 2 + 5
    /// Fixed, so the clip names never decide which layout the deck picks: they truncate.
    private static let gridIdealWidth: CGFloat = 330

    var body: some View {
        let clips = model.clips
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: compact ? 4 : 6) {
                Text((compact ? model.shortTitle : model.title).uppercased())
                    .font(.system(size: 11, weight: .semibold)).tracking(0.99)
                    .foregroundStyle(LyraDS.Palette.textMuted).lineLimit(1)
                if sample {
                    Text("Sample")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LyraDS.Palette.yellow)
                        .help("The keyer clips are sample data")
                }
                Spacer(minLength: 0)
                switch model.kind {
                case .voice: voiceControls
                case .cw: cwControls
                }
                panelChip
            }
            if clips.isEmpty {
                Text(model.kind == .cw ? "No macros yet. Add one in the CW panel."
                                       : "No clips yet. Press REC, or import a WAV in the Voice Keyer panel.")
                    .font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                    .frame(idealWidth: Self.gridIdealWidth, maxWidth: .infinity,
                           minHeight: Self.gridHeight, maxHeight: Self.gridHeight)
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: consoleColumns(3), spacing: 5) {
                        ForEach(clips) { clipButton($0) }
                    }
                }
                .frame(minWidth: 0, idealWidth: Self.gridIdealWidth, maxWidth: .infinity)
                .frame(height: Self.gridHeight)
            }
        }
        .frame(minWidth: 330, maxWidth: .infinity)
    }

    @ViewBuilder private var voiceControls: some View {
        ConsoleChip(title: model.recordTitle, help: "Record the mic into a new clip. Click again to stop and save.",
                    kind: model.recording ? .hot : (model.counting ? .warn : .plain), status: model.recordStatus) {
            model.toggleRecord()
        }
        ConsoleChip(title: "Stop", help: "Stop the clip playing now") { model.stop() }
        ConsoleChip(title: "TX enabled", help: "Allow the voice keyer to transmit",
                    kind: model.txEnabled ? .armed : .plain, status: status) { model.toggleTxEnabled() }
            .accessibilityValue(model.txEnabled ? "On" : "Off")
    }

    @ViewBuilder private var cwControls: some View {
        ConsoleChip(title: "\u{2212}", help: "Slower CW") { model.nudgeWpm(-1) }
        Text("\(model.wpm) wpm")
            .font(.system(size: 12, design: .monospaced)).foregroundStyle(LyraDS.Palette.textPrimary)
            .lineLimit(1).fixedSize()
        ConsoleChip(title: "+", help: "Faster CW") { model.nudgeWpm(1) }
        ConsoleChip(title: "Stop", help: "Stop sending now and turn Repeat off") { model.stop() }
    }

    private var panelChip: some View {
        let name = model.panelName
        let open = openPanels.contains(name)
        return ConsoleChip(title: "Edit", help: "\(open ? "Close" : "Open") the \(TopBarLayout.title(name)) panel to edit these",
                           kind: open ? .on : .plain, status: panelStatus(name)) { togglePanel(name) }
            .accessibilityValue(open ? "Open" : "Closed")
    }

    private func clipButton(_ clip: KeyerClip) -> some View {
        Button { model.press(clip) } label: {
            HStack(spacing: 5) {
                if !clip.key.isEmpty {
                    Text(clip.key)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.cyan)
                        .fixedSize()
                        .padding(.horizontal, 4)
                        .overlay(RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(LyraDS.Palette.cyan.opacity(0.4), lineWidth: 1))
                }
                Text(clip.name).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(ConsoleChipButtonStyle(clip.active ? .hot : .plain, height: Self.rowHeight, fullWidth: true))
        .accessibilityLabel("\(clip.key) \(clip.name)")
        .accessibilityValue(clip.active ? "Playing" : "")
        .consoleAvailability(ConsoleAvailability.isDisabled(status) ? status : model.sendStatus,
                             help: "Send \(clip.name) (\(clip.detail))")
    }
}
