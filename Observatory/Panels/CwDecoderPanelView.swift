import SwiftUI

/// The CW Decoder panel: decoded text and receive speed from the engine's decoders (fldigi's
/// Classic or the Deep CW neural engine), with fldigi's receiver knobs. Receive only.
struct CwDecoderPanelView: View {
    @Bindable var model: CwDecoderModel
    /// False where decoding simply follows the panel being open.
    var hasSwitch = true
    /// False keeps the saved font size and offers only the text's color.
    var hasFontSize = true

    /// The selected text in the window last selected in (the grab buttons' source).
    @State private var selection = ""

    private var engine: PanelObjectStore { model.engine }
    private var prefs: PanelObjectStore { model.prefs }

    var body: some View {
        let active = model.activeEngine
        VStack(alignment: .leading, spacing: 10) {
            header
            engineRow(active)
            if active.usesSensitivity { sensitivity }
            transcripts(active)
            grabRow
            // The knobs keep their height; the decoded text takes what the window has left.
            if active.usesClassicKnobs { decoderCard }
            if hasFontSize { displayCard } else { HStack(spacing: 10) { colorChoices; Spacer() }.padding(.horizontal, 12) }
            keyerCard
            Text("Tune the signal onto your CW pitch on the panadapter: the decoder copies at that pitch (fldigi-style, no AFC).")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
    }

    // MARK: Header

    private var header: some View {
        let on = engine.bool("cwDecodeEnabled")
        return PanelHeader("CW Decoder", subtitle: "receive only",
                           warning: on && !model.cwActive ? "Switch to CW to decode" : nil) {
            Text("\(model.rxWpm > 0 ? String(model.rxWpm) : "—") wpm")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(LyraDS.Palette.cyan)
            if hasSwitch {
                Button(on ? "Decoding" : "Decode off") { engine.set("cwDecodeEnabled", .bool(!on)) }
                    .buttonStyle(ConsoleChipButtonStyle(on ? .on : .plain, height: 22))
                    .help(on ? "Stop decoding" : "Start decoding")
            }
            Button("Clear") { model.clear() }
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                .help("Clear the decoded text")
        }
    }

    private func engineRow(_ active: CwEngine) -> some View {
        HStack(spacing: 6) {
            Text("Engine")
                .font(.system(size: 12))
                .foregroundStyle(LyraDS.Palette.chipText)
            ForEach(CwEngine.allCases, id: \.self) { e in
                Button(e.title) { model.selectEngine(e) }
                    .buttonStyle(ConsoleChipButtonStyle(e == active ? .on : .plain, height: 22))
            }
            let error = engine.string("cwModelError")
            if !error.isEmpty {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(LyraDS.Palette.yellow)
                    .lineLimit(2)
                    .help(error)
            }
            Spacer(minLength: 0)
        }
    }

    private var sensitivity: some View {
        PanelSliderRow("Sensitivity", value: Binding(
            get: { engine.double("cwBlankPenalty") },
            set: { model.setSensitivity(($0 * 2).rounded() / 2) }),
            in: -1...1, step: 0.5, decimals: 1,
            help: "Deep CW: 0 is neutral. Negative gives cleaner copy on strong signals; positive pulls weak code out of the noise, with more stray characters.")
    }

    // MARK: Decoded text

    private func transcripts(_ active: CwEngine) -> some View {
        let size = CGFloat(max(prefs.int("cwDecodeFontSize"), 8))
        return pane(model.transcript, color: prefs.string("cwDecodeColor"), size: size)
    }

    private func pane(_ text: String, color: String, size: CGFloat) -> some View {
        CwTranscriptView(text: model.attributed(text, color: color, size: size), fontSize: size,
                         onSelection: { selection = $0 },
                         onHisCall: { model.grab(hisCall: $0) },
                         onName: { model.grab(name: $0) })
            .frame(minHeight: 70, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(LyraDS.Palette.void))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(hex: color).opacity(0.25), lineWidth: 1))
    }

    private var grabRow: some View {
        let picked = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 6) {
            Text("Double-click a call for His Call, or right-click a word.")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
            Spacer(minLength: 6)
            Button("→ His Call") { model.grab(hisCall: picked) }
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                .disabled(picked.isEmpty)
                .help("Put the selected text in the CW console's His Call")
            Button("→ Name") { model.grab(name: picked) }
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                .disabled(picked.isEmpty)
                .help("Put the selected text in the CW console's Name")
        }
    }

    // MARK: Knobs

    private var decoderCard: some View {
        let matched = prefs.bool("cwDecodeMatchedFilter")
        let squelch = prefs.bool("cwDecodeSquelchOn")
        return VStack(alignment: .leading, spacing: 8) {
            cardTitle("Decoder")
            HStack(spacing: 8) {
                Text("Speed")
                    .font(.system(size: 12))
                    .foregroundStyle(LyraDS.Palette.chipText)
                    .frame(width: 84, alignment: .leading)
                SettingsNumberField("Speed", value: Binding(
                    get: { Double(prefs.int("cwDecodeSpeed")) },
                    set: { model.setSpeed(Int($0.rounded())) }),
                    range: 5...50, step: 1, decimals: 0, suffix: "wpm")
                    .help("The speed the decoder starts from; Tracking follows the sender")
                Spacer()
                Button("Tracking") { model.setTracking(!prefs.bool("cwDecodeTracking")) }
                    .buttonStyle(ConsoleChipButtonStyle(prefs.bool("cwDecodeTracking") ? .on : .plain, height: 22))
                    .help("Follow the sender's speed")
                Button("Matched filter") { model.setMatchedFilter(!matched) }
                    .buttonStyle(ConsoleChipButtonStyle(matched ? .on : .plain, height: 22))
                    .help("Set the bandwidth from the speed")
            }
            PanelSliderRow("Bandwidth", value: Binding(
                get: { Double(prefs.int("cwDecodeBandwidth")) },
                set: { model.setBandwidth(Int($0.rounded())) }),
                in: 50...1000, step: 10, unit: "Hz",
                help: matched ? "Set by the matched filter" : "The decoder's filter width")
                .disabled(matched)
            HStack(spacing: 10) {
                Button("Squelch") { model.setSquelch(on: !squelch) }
                    .buttonStyle(ConsoleChipButtonStyle(squelch ? .on : .plain, height: 22))
                    .frame(width: 84, alignment: .leading)
                PanelTrack(value: Binding(
                    get: { prefs.double("cwDecodeSquelchValue") },
                    set: { model.setSquelch(level: $0.rounded()) }),
                    range: 0...50, step: 1)
                    .frame(height: 22)
                    .disabled(!squelch)
                    .opacity(squelch ? 1 : 0.5)
                    .accessibilityLabel("Squelch level")
                Text(String(Int(prefs.double("cwDecodeSquelchValue").rounded())))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(LyraDS.Palette.textPrimary)
                    .frame(width: 40, alignment: .trailing)
            }
            signalMeter(squelch: squelch)
        }
        .consolePanel(padding: 12)
    }

    /// The decoder's signal metric (its own 0–50 scale), read ten times a second while it is
    /// decoding in CW; the yellow tick is the squelch level, to set just under the peaks.
    private func signalMeter(squelch: Bool) -> some View {
        let live = model.cwActive && engine.bool("cwDecodeEnabled")
        return HStack(spacing: 10) {
            Text("Signal")
                .font(.system(size: 12))
                .foregroundStyle(LyraDS.Palette.chipText)
                .frame(width: 84, alignment: .leading)
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let metric = live ? (engine.read("cwDecodeMetric")?.doubleValue ?? 0) : 0
                HStack(spacing: 10) {
                    GeometryReader { geo in
                        let w = geo.size.width
                        ZStack(alignment: .leading) {
                            Capsule().fill(LyraDS.Palette.meterTrack)
                            Capsule().fill(LyraDS.Palette.cyan)
                                .frame(width: w * min(max(metric, 0), 50) / 50)
                            if squelch {
                                Rectangle().fill(LyraDS.Palette.yellow)
                                    .frame(width: 2)
                                    .offset(x: w * min(max(prefs.double("cwDecodeSquelchValue"), 0), 50) / 50 - 1)
                            }
                        }
                    }
                    .frame(height: 8)
                    Text(String(Int(min(metric, 99).rounded())))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(LyraDS.Palette.textMuted)
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }
    }

    private var displayCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardTitle("Display")
            HStack(spacing: 10) {
                Text("Font")
                    .font(.system(size: 12))
                    .foregroundStyle(LyraDS.Palette.chipText)
                    .frame(width: 84, alignment: .leading)
                SettingsNumberField("Font size", value: Binding(
                    get: { Double(prefs.int("cwDecodeFontSize")) },
                    set: { prefs.set("cwDecodeFontSize", .int(Int($0.rounded()))) }),
                    range: 8...40, step: 1, decimals: 0, suffix: "px")
                Spacer()
                colorChoices
            }
        }
        .consolePanel(padding: 12)
    }

    @ViewBuilder private var colorChoices: some View {
        let current = prefs.string("cwDecodeColor").lowercased()
        Text("Colour")
            .font(.system(size: 12))
            .foregroundStyle(LyraDS.Palette.chipText)
        ForEach(CwDecoderModel.colorChoices, id: \.self) { hex in
            Button { prefs.set("cwDecodeColor", .string(hex)) } label: {
                Circle().fill(Color(hex: hex))
                    .frame(width: 16, height: 16)
                    .overlay(Circle().strokeBorder(hex == current ? LyraDS.Palette.cyan : LyraDS.Palette.chipBorder,
                                                   lineWidth: hex == current ? 2 : 1).padding(-3))
            }
            .buttonStyle(.plain)
            .help(hex)
        }
    }

    private var keyerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardTitle("Keyer")
            HStack(spacing: 10) {
                Button("Match TX speed to RX WPM") { model.matchTxSpeed.toggle() }
                    .buttonStyle(ConsoleChipButtonStyle(model.matchTxSpeed ? .on : .plain, height: 22))
                    .help("Set the keyer's speed to the speed being copied")
                Spacer()
                if model.matchTxSpeed {
                    Text("keyer → \(model.stream.int("cwKeyerSpeedWpm")) wpm")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(LyraDS.Palette.textMuted)
                }
            }
        }
        .consolePanel(padding: 12)
    }

    private func cardTitle(_ t: String) -> some View {
        Text(t.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(LyraDS.Palette.textMuted)
    }
}
