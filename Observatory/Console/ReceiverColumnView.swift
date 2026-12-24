import SwiftUI

/// Left console column: front end, audio, AGC, noise and DSP. Every engine-owned value renders
/// from the snapshot. The AGC mode, squelch and DSP toggles send commands; the rest has no action
/// yet and is gated on its `ConsoleControl`, so the live console disables it with the reason.
struct ReceiverColumnView: View {
    let snapshot: RadioSnapshot
    let capabilities: BackendCapabilities
    let send: (RadioCommand) -> Void

    init(snapshot: RadioSnapshot, capabilities: BackendCapabilities, send: @escaping (RadioCommand) -> Void) {
        self.snapshot = snapshot
        self.capabilities = capabilities
        self.send = send
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            ReceiverColumnContent(snapshot: snapshot, capabilities: capabilities, send: send)
        }
        // Both columns overflow at 1280x800: show the scroller and flash it once so the cut-off reads as scrollable.
        .scrollIndicatorsFlash(onAppear: true)
        .background(ConsoleScrollerInstaller())
        .frame(width: ConsoleLayout.sideColumnWidth)
    }
}

struct ReceiverColumnContent: View {
    let snapshot: RadioSnapshot
    let capabilities: BackendCapabilities
    let send: (RadioCommand) -> Void


    init(snapshot: RadioSnapshot, capabilities: BackendCapabilities, send: @escaping (RadioCommand) -> Void) {
        self.snapshot = snapshot
        self.capabilities = capabilities
        self.send = send
    }

    /// The AGC selection: read from the focused receiver, written by sending `.setAGC`.
    private var agcSelection: Binding<AGCMode> {
        Binding(get: { snapshot.focusedReceiver.agc }, set: { send(.setAGC($0)) })
    }

    nonisolated private static func signed(_ v: Double, _ unit: String) -> String {
        String(format: "%+.0f %@", v, unit).replacingOccurrences(of: "-", with: "\u{2212}")
    }

    /// One throttled level row for a value both receivers share: reads the engine value (a dash
    /// when it has not reported one) and names both receivers in its help (map H13).
    private func levelRow(
        _ label: String, help: String, value: Double?, range: ClosedRange<Double>, step: Double,
        tint: Color = LyraDS.Palette.cyan, dimmed: Bool = false, status: CapabilityStatus,
        readout: @escaping (Double) -> String, command: @escaping (Double) -> RadioCommand
    ) -> some View {
        ConsoleThrottledSliderRow(
            label: label, help: ConsoleFormat.sharedHelp(help), value: value ?? range.lowerBound,
            range: range, step: step,
            readout: { shown in value == nil ? "\u{2014}" : readout(shown) },
            tint: tint, dimmed: dimmed, status: status) { send(command($0)) }
    }

    private static func percent(_ v: Double) -> String { String(format: "%.0f%%", v * 100) }

    private var nbOn: Bool { snapshot.dsp.toggles.first { $0.id == "NB" }?.isOn ?? false }
    private var anfOn: Bool { snapshot.dsp.toggles.first { $0.id == "ANF" }?.isOn ?? false }
    private var nrOn: Bool { snapshot.dsp.toggles.first { $0.id == "NR" }?.isOn ?? false }
    private var nnrOn: Bool { snapshot.dsp.toggles.first { $0.id == "NNR" }?.isOn ?? false }
    /// The capture chip's title: its progress while a capture runs.
    nonisolated static func captureTitle(_ d: DSPSnapshot) -> String {
        guard d.noiseCapturing else { return "Capture noise" }
        return "Cancel \(Int((min(max(d.noiseCaptureProgress, 0), 1) * 100).rounded()))%"
    }

    nonisolated static func secondsText(_ s: Double) -> String { "\(Int(s.rounded())) s" }

    /// While keyed with MON TX on, the Vol slider sets the monitor level instead of the RX1
    /// volume (the RX is muted then, so Vol would do nothing you can hear). The master AF
    /// control doubling as the TX monitor level while MOX and MON are on is a common SDR console
    /// convention.
    nonisolated static func volumeRidesMonitor(_ state: TransmitState, monitorTx: Bool) -> Bool {
        monitorTx && state == .onAir
    }

    nonisolated static func balanceText(_ balance: Double) -> String {
        abs(balance) < 0.02 ? "C" : String(format: "%@%.0f", balance < 0 ? "L" : "R", abs(balance) * 100)
    }


    var body: some View {
        VStack(spacing: ConsoleLayout.gap) {
            frontEnd
            audio
            agcSection
            dsp
        }
        .frame(width: ConsoleLayout.sideColumnWidth)
    }

    // MARK: Front end

    /// What the overload lamp shows: the ladder's rung, or the A-ATT cue while Auto is engaged.
    enum OverloadTone: Equatable, Sendable { case unknown, quiet, recent, sustained, autoAttenuator }

    /// Header detail, lamp text, tone and tooltip for the ADC overload ladder (the Qt panel's
    /// lamp). While Auto owns the front end the alarm is replaced by "A-ATT": a red alarm for
    /// something being handled is noise, so the cue says the automation is engaged instead.
    /// `tier` nil is "not reported"; `p2` picks the step-attenuator wording.
    nonisolated static func overloadText(_ tier: OverloadTier?, autoOn: Bool, p2: Bool)
        -> (detail: String, lamp: String, tone: OverloadTone, help: String) {
        if autoOn {
            return ("Auto attenuator on", "A-ATT", .autoAttenuator, p2
                    ? "A-ATT: Auto Step is walking the 0\u{2026}31 dB ADC pad. The overload alarm is hidden while it is engaged."
                    : "A-ATT: Auto-LNA is managing the HL2 PGA. The overload alarm is hidden while it is engaged.")
        }
        let help = p2
            ? "ADC overload: amber, clipped recently; red, sustained clipping"
            : "ADC overload: amber, clipped recently; red, sustained. Reduce LNA or enable Auto."
        switch tier {
        case .sustained?: return ("Overload", "ADC overload", .sustained, help)
        case .recent?: return ("Overload seen recently", "ADC clipped", .recent, help)
        case .quiet?: return ("No overload", "ADC ok", .quiet, help)
        case nil: return ("Overload not reported", "ADC \u{2014}", .unknown, help)
        }
    }

    private static func overloadColor(_ tone: OverloadTone) -> Color {
        switch tone {
        case .unknown, .quiet: LyraDS.Palette.textDim
        case .recent: LyraDS.Palette.yellow
        case .sustained: LyraDS.Palette.pink
        case .autoAttenuator: LyraDS.Palette.cyan
        }
    }

    private var frontEnd: some View {
        let fe = snapshot.frontEnd
        let status = capabilities.control(.frontEnd)
        let overload = Self.overloadText(fe.overloadTier, autoOn: fe.autoLna,
                                         p2: snapshot.connection.protocolVersion == 2)
        return ConsoleCollapsibleSection("Front end", detail: overload.detail) {
            ConsoleThrottledSliderRow(
                label: "LNA", help: "LNA gain", value: Double(fe.lnaDb),
                range: Double(fe.lnaRange.lowerBound)...Double(fe.lnaRange.upperBound), step: 1,
                readout: { Self.signed($0, "dB") }, status: status) { send(.setLNA(Int($0.rounded()))) }
            HStack(spacing: 5) {
                ConsoleChip(title: "Auto", help: "Automatic LNA gain: rides the overload edge",
                            kind: fe.autoLna ? .on : .plain, status: status) { send(.setAutoLNA(!fe.autoLna)) }
                HStack(spacing: 5) {
                    if overload.tone == .autoAttenuator {
                        Text(overload.lamp)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Self.overloadColor(overload.tone))
                    } else {
                        ConsoleLamp(color: Self.overloadColor(overload.tone))
                        Text(overload.lamp).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                    }
                }
                .lineLimit(1)
                .help(overload.help)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(overload.detail)
                Spacer(minLength: 0)
                Text("Input").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                ForEach(fe.inputs, id: \.self) { name in
                    ConsoleChip(title: name, help: "Receive input \(name) (HL2 IO board)",
                                kind: fe.selectedInput == name ? .on : .plain,
                                status: status) { send(.selectInput(name)) }
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel()
    }

    // MARK: Audio

    private var audio: some View {
        let a = snapshot.audio
        let subOff = !snapshot.sub.enabled
        let status = capabilities.control(.audio)
        let volIsMonitor = Self.volumeRidesMonitor(snapshot.transmit.state, monitorTx: a.monitorTx)
        return ConsoleCollapsibleSection("Audio", detail: a.outputDevice) {
            ConsoleThrottledSliderRow(
                label: "AF", help: "AF gain, both receivers (receive audio only)", value: a.afGainDb,
                range: 0...40, step: 1,
                readout: { Self.signed($0, "dB") }, status: status) { send(.setAFGain($0)) }
            HStack(spacing: 6) {
                ConsoleThrottledSliderRow(
                    label: "Vol",
                    help: volIsMonitor ? "Monitor level while keyed with MON TX on" : "RX1 volume",
                    value: volIsMonitor ? a.monLevel : a.volume, range: 0...1, step: 0.01,
                    readout: { String(format: "%.2f", $0) }, status: status) {
                    send(volIsMonitor ? .setMonitorLevel($0) : .setVolume(.main, $0))
                }
                // A new identity on key-up/down drops a drag in progress, so a value dragged
                // for one target is never released into the other.
                .id(volIsMonitor)
                ConsoleChip(title: "Mute", help: "Mute RX1", kind: a.muted ? .hot : .plain, status: status) {
                    send(.setMute(.main, !a.muted))
                }
            }
            HStack(spacing: 6) {
                ConsoleThrottledSliderRow(
                    label: "Vol 2", help: "RX2 volume", value: a.volume2, range: 0...1, step: 0.01,
                    readout: { String(format: "%.2f", $0) }, dimmed: subOff, status: status) {
                    send(.setVolume(.sub, $0))
                }
                ConsoleChip(title: "Mute 2", help: "Mute RX2", kind: subOff ? .dim : (a.muted2 ? .hot : .plain),
                            status: status) { send(.setMute(.sub, !a.muted2)) }
            }
            ConsoleThrottledSliderRow(
                label: "Balance", help: "Balance, left to right", value: a.balance, range: -1...1, step: 0.01,
                readout: { Self.balanceText($0) }, tint: LyraDS.Palette.magenta, status: status) {
                send(.setBalance($0))
            }
            HStack(spacing: 5) {
                ConsoleMenuChip(label: "Output", help: "Audio output device",
                                options: a.outputDevices.isEmpty ? [a.outputDevice] : a.outputDevices,
                                selection: .constant(a.outputDevice), status: status,
                                onSelectIndex: { send(.setOutputDevice($0)) })
                ConsoleChip(title: "Binaural", help: "Binaural audio (the BIN toggle)", kind: a.binaural ? .on : .plain,
                            status: capabilities.control(.dsp(.bin))) { send(.setDSP(.bin, !a.binaural)) }
                Spacer(minLength: 0)
                ConsoleChip(title: "MON TX", help: "Monitor transmit audio, heard only while keyed",
                            kind: a.monitorTx ? .on : .plain, status: status) { send(.setMonitor(!a.monitorTx)) }
            }
            .padding(.top, 4)
            ConsoleThrottledSliderRow(
                label: "MON", help: "Monitor level, heard only while keyed", value: a.monLevel, range: 0...1,
                step: 0.01, readout: { String(format: "%.2f", $0) }, dimmed: !a.monitorTx, status: status) {
                send(.setMonitorLevel($0))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel()
    }

    // MARK: AGC

    private var agcSection: some View {
        let levels = capabilities.control(.agcLevels)
        return ConsoleCollapsibleSection("AGC", detail: ConsoleFormat.agcGainDetail(snapshot.dsp.agcGainDb)) {
            let agcStatus = capabilities.control(.agcMode)
            LyraSegmentedControl("AGC mode", selection: agcSelection, options: AGCMode.allCases,
                                 title: { $0.rawValue }, accent: LyraDS.Palette.cyan,
                                 help: ConsoleAvailability.help(agcStatus, normal: "AGC mode: \(snapshot.focusedReceiver.agc.rawValue)"))
                .disabled(ConsoleAvailability.isDisabled(agcStatus))
            levelRow("Thresh", help: "AGC threshold", value: snapshot.dsp.agcThresholdDbfs, range: -160...2,
                     step: 1, status: levels, readout: { Self.signed($0, "dBFS") },
                     command: { .setAGCThreshold($0) })
                .padding(.top, 6)
            HStack(spacing: 5) {
                ConsoleChip(title: "Auto threshold",
                            help: ConsoleFormat.sharedHelp("Set AGC threshold automatically"),
                            kind: snapshot.dsp.autoAgc ? .on : .plain, status: levels) {
                    send(.setAutoAGC(!snapshot.dsp.autoAgc))
                }
                Spacer(minLength: 0)
                Text("Squelch").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                ConsoleChip(title: "SQ", help: "Squelch", kind: snapshot.dsp.squelchOn ? .on : .plain,
                            status: capabilities.control(.dsp(.sq))) { send(.setDSP(.sq, !snapshot.dsp.squelchOn)) }
            }
            levelRow("Margin", help: "Auto AGC threshold margin", value: snapshot.dsp.autoAgcMarginDb,
                     range: -30...30, step: 1, dimmed: !snapshot.dsp.autoAgc, status: levels,
                     readout: { Self.signed($0, "dB") }, command: { .setAutoAGCMargin($0) })
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel()
    }

    // MARK: Noise profiles

    /// The profile chip's title: the loaded profile, else "Profile".
    nonisolated static func profileTitle(_ d: DSPSnapshot) -> String {
        d.noiseActiveProfile.isEmpty ? "Profile" : d.noiseActiveProfile
    }

    /// A menu row: the name and its rate, FFT size and date, and why it cannot load.
    nonisolated static func profileRowTitle(_ p: NoiseProfileChoice) -> String {
        var title = p.info.isEmpty ? p.name : "\(p.name)  \u{00B7}  \(p.info)"
        if !p.rateMatches { title += "  (other sample rate)" }
        return title
    }

    /// Save is open only once a capture has finished: the engine has nothing to save before then.
    nonisolated static func saveStatus(_ d: DSPSnapshot, _ capture: CapabilityStatus) -> CapabilityStatus {
        guard capture == .available || capture == .mocked else { return capture }
        return d.noiseProfileValid ? capture : .unavailable("Capture noise first, then save it by name")
    }

    /// The question asked before a save replaces a profile of the same name, or nil when the name is new.
    nonisolated static func replacePrompt(_ name: String, _ d: DSPSnapshot) -> String? {
        d.noiseProfiles.contains { $0.name == name } ? "Replace the profile \u{201C}\(name)\u{201D}?" : nil
    }

    private func noiseProfileMenu(_ d: DSPSnapshot, status: CapabilityStatus) -> some View {
        Menu {
            if d.noiseProfiles.isEmpty {
                Text("No saved profiles")
            }
            ForEach(d.noiseProfiles) { p in
                Button {
                    send(.loadNoiseProfile(p.name))
                } label: {
                    if p.name == d.noiseActiveProfile {
                        Label(Self.profileRowTitle(p), systemImage: "checkmark")
                    } else {
                        Text(Self.profileRowTitle(p))
                    }
                }
                .disabled(!p.rateMatches)
            }
        } label: {
            HStack(spacing: 5) {
                Text(Self.profileTitle(d)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ConsoleChipButtonStyle(.plain))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Noise profile")
        .accessibilityValue(d.noiseActiveProfile.isEmpty ? "None loaded" : d.noiseActiveProfile)
        .disabled(ConsoleAvailability.isDisabled(status))
        .help(ConsoleAvailability.help(status, normal:
            "Load a saved noise profile. Profiles captured at another sample rate need a recapture."))
    }

    /// Asks for a name (the loaded profile's by default), confirms a replace, then saves.
    private func saveNoiseProfile(_ d: DSPSnapshot) {
        guard let name = SettingsDialogs.prompt("Save noise profile", "Name it for the band and conditions.",
                                                text: d.noiseActiveProfile,
                                                placeholder: "40m-night, 20m-ESSB", button: "Save")
        else { return }
        if let question = Self.replacePrompt(name, d),
           !SettingsDialogs.confirm(question, "Saving replaces its file with this capture.",
                                    button: "Replace", destructive: true) { return }
        send(.saveNoiseProfile(name))
    }

    // MARK: EMNR and NR-C tuning

    /// The NPE menu's rows, by the engine's index (0 OSMS, 1 MCRA).
    nonisolated static let npeNames = ["OSMS", "MCRA"]
    nonisolated static func npeText(_ method: Int) -> String { npeNames[min(max(method, 0), npeNames.count - 1)] }

    /// AEPF and NPE tune EMNR; with NNR on the EMNR stage is off, so the panel hides them there.
    nonisolated static func emnrTuningStatus(_ levels: CapabilityStatus, nnrOn: Bool) -> CapabilityStatus {
        guard levels == .available || levels == .mocked else { return levels }
        return nnrOn ? .unavailable("AEPF and NPE tune EMNR; NNR is on instead") : levels
    }

    /// The NPE menu lights while EMNR is running (NR on, NNR off), since only then is the method in use.
    nonisolated static func npeLit(nrOn: Bool, nnrOn: Bool) -> Bool { nrOn && !nnrOn }

    nonisolated static func fftText(_ size: Int?) -> String { size.map { "FFT \($0)" } ?? "FFT \u{2014}" }
    nonisolated static func strengthText(_ v: Double) -> String { String(format: "%.1f\u{00D7}", v) }
    nonisolated static func floorText(_ v: Double) -> String { signed(v.rounded(), "dB") }

    // MARK: Noise and DSP

    private var dsp: some View {
        let d = snapshot.dsp
        return ConsoleCollapsibleSection("Noise and DSP", detail: "\(d.notchCount) notches") {
            LazyVGrid(columns: consoleColumns(5), spacing: 5) {
                ForEach(d.toggles) { t in
                    let function = DSPFunction(rawValue: t.id)
                    ConsoleChip(title: t.label, help: t.label, kind: t.isOn ? .on : .plain, fullWidth: true,
                                status: function.map { capabilities.control(.dsp($0)) }
                                    ?? .unavailable("No engine control for \(t.label)")) {
                        if let function { send(.setDSP(function, !t.isOn)) }
                    }
                }
            }
            let levels = capabilities.control(.dspLevels)
            let capture = capabilities.control(.noiseCapture)
            let nnrStatus = levels == .available ? capabilities.control(.dsp(.nnr)) : levels
            levelRow("NR mode", help: "NR mode", value: Double(d.nrMode), range: 1...4, step: 1,
                     status: levels, readout: { "\(Int($0)) of 4" }, command: { .setNRMode(Int($0)) })
                .padding(.top, 8)
            let emnr = Self.emnrTuningStatus(levels, nnrOn: nnrOn)
            HStack(spacing: 5) {
                ConsoleChip(title: "AEPF", help: ConsoleFormat.sharedHelp("Anti-musical-noise post-filter on EMNR"),
                            kind: d.aepf ? .on : .plain, status: emnr) { send(.setAEPF(!d.aepf)) }
                Text("NPE").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                ConsoleMenuChip(label: Self.npeText(d.npeMethod),
                                help: ConsoleFormat.sharedHelp("EMNR noise-power estimator: OSMS or MCRA"),
                                options: Self.npeNames, selection: .constant(Self.npeText(d.npeMethod)),
                                status: emnr, onSelectIndex: { send(.setNPEMethod($0)) },
                                kind: Self.npeLit(nrOn: nrOn, nnrOn: nnrOn) ? .on : .plain)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            levelRow("NNR", help: "NNR model, 0 Standard or 1 Premium", value: Double(d.nnrModel), range: 0...1,
                     step: 1, status: nnrStatus, readout: { $0 >= 0.5 ? "Premium" : "Standard" },
                     command: { .setNNRModel(Int($0)) })
            levelRow("NNR floor", help: "NNR mask floor", value: d.nnrMaskFloorDb, range: -50 ... -10, step: 1,
                     status: nnrStatus, readout: { Self.signed($0, "dB") },
                     command: { .setDSPLevel(.nnrMaskFloorDb, $0) })
            levelRow("ANF", help: "ANF strength: notch taps and adapt rate", value: d.anfLevel, range: 0...1,
                     step: 0.01, dimmed: !anfOn, status: levels, readout: Self.percent,
                     command: { .setDSPLevel(.anf, $0) })
            levelRow("NB", help: "Noise blanker level", value: d.nbLevel, range: 0...1, step: 0.01,
                     dimmed: !nbOn, status: levels, readout: Self.percent, command: { .setDSPLevel(.nb, $0) })
            levelRow("LMS", help: "LMS strength", value: d.lmsLevel, range: 0...1, step: 0.01,
                     status: levels, readout: Self.percent, command: { .setDSPLevel(.lms, $0) })
            levelRow("SQ", help: "Squelch threshold", value: d.squelchLevel, range: 0...1, step: 0.01,
                     dimmed: !d.squelchOn, status: levels, readout: Self.percent,
                     command: { .setDSPLevel(.squelch, $0) })
            levelRow("APF", help: "Audio peak filter gain, CW only", value: d.apfGainDb, range: 0...24, step: 1,
                     status: levels, readout: { Self.signed($0, "dB") }, command: { .setDSPLevel(.apfGainDb, $0) })
            levelRow("BIN", help: "Binaural depth", value: d.binDepth, range: 0...1, step: 0.01,
                     status: levels, readout: Self.percent, command: { .setDSPLevel(.binDepth, $0) })
            HStack(spacing: 5) {
                ConsoleChip(title: Self.captureTitle(d), help: d.noiseCapturing
                                ? "Cancel the noise capture"
                                : "Capture band noise on a quiet frequency. Click again to cancel.",
                            kind: d.noiseCapturing ? .hot : .plain, status: capture) { send(.toggleNoiseCapture) }
                ConsoleMenuChip(label: Self.secondsText(d.noiseCaptureSeconds), help: "Capture length",
                                options: LiveCommandPlanner.noiseCaptureLengths.map(Self.secondsText),
                                selection: .constant(Self.secondsText(d.noiseCaptureSeconds)), status: capture,
                                onSelectIndex: { send(.setNoiseCaptureSeconds(LiveCommandPlanner.noiseCaptureLengths[$0])) })
                ConsoleChip(title: "NR-C", help: d.noiseProfileValid
                                ? "Apply the captured noise profile to receive audio"
                                : "Apply the captured noise profile (capture or load one first)",
                            kind: d.noiseApply ? .on : .plain, status: capture) { send(.setNoiseApply(!d.noiseApply)) }
                NoiseTuneButton(dsp: d, status: capture, send: send)
            }
            .padding(.top, 6)
            HStack(spacing: 5) {
                noiseProfileMenu(d, status: capture)
                ConsoleMenuChip(label: Self.fftText(d.noiseFftSize),
                                help: "NR-C FFT size. A new size drops the capture and the loaded profile: re-capture after it",
                                options: LiveCommandPlanner.noiseFftSizes.map { Self.fftText($0) },
                                selection: .constant(Self.fftText(d.noiseFftSize)), status: capture,
                                onSelectIndex: { send(.setNoiseFFTSize(LiveCommandPlanner.noiseFftSizes[$0])) })
                ConsoleChip(title: "Save\u{2026}", help: "Save the capture as a named noise profile",
                            status: Self.saveStatus(d, capture)) { saveNoiseProfile(d) }
            }
            .padding(.top, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel()
    }
}

/// The NR-C gear: Strength, Floor and Smoothing in a popover (the panel's tune popup).
private struct NoiseTuneButton: View {
    let dsp: DSPSnapshot
    let status: CapabilityStatus
    let send: (RadioCommand) -> Void

    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { Image(systemName: "gearshape") }
            .buttonStyle(ConsoleChipButtonStyle(open ? .on : .plain))
            .disabled(ConsoleAvailability.isDisabled(status))
            .accessibilityLabel("NR-C tuning")
            .help(ConsoleAvailability.help(status, normal: "NR-C strength, floor and smoothing"))
            .popover(isPresented: $open, arrowEdge: .bottom) { tuning }
    }

    private func row(_ label: String, help: String, value: Double?, range: ClosedRange<Double>, step: Double,
                     readout: @escaping (Double) -> String, level: DSPLevel) -> some View {
        ConsoleThrottledSliderRow(
            label: label, help: help, value: value ?? range.lowerBound, range: range, step: step,
            readout: { shown in value == nil ? "\u{2014}" : readout(shown) }, status: status) {
                send(.setDSPLevel(level, $0))
            }
    }

    private var tuning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Captured-profile NR")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LyraDS.Palette.cyan)
            row("Strength", help: "NR-C strength (over-subtraction)", value: dsp.noiseStrength,
                range: LiveCommandPlanner.noiseStrengthRange, step: 0.1,
                readout: ReceiverColumnContent.strengthText, level: .noiseStrength)
            row("Floor", help: "Deepest any bin may drop, before AGC. More negative cuts more hiss. Default \u{2212}24 dB",
                value: dsp.noiseFloorDb, range: LiveCommandPlanner.noiseFloorRange, step: 1,
                readout: ReceiverColumnContent.floorText, level: .noiseFloorDb)
            row("Smooth", help: "NR-C mask smoothing", value: dsp.noiseSmoothing,
                range: LiveCommandPlanner.noiseSmoothingRange, step: 0.05,
                readout: { String(format: "%.0f%%", $0 * 100) }, level: .noiseSmoothing)
            Text("Deeper Floor and higher Strength cut more (watch for \u{201C}twinkle\u{201D}); raise Smoothing to tame it.")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 300)
    }
}

#Preview("Receiver column, full height") {
    ReceiverColumnView(snapshot: .sample, capabilities: .allMocked, send: { _ in })
        .frame(height: 760)
        .background(LyraDS.Palette.void)
}

#Preview("Receiver column, 330 pt") {
    ReceiverColumnView(snapshot: .sample, capabilities: .allMocked, send: { _ in })
        .frame(height: 330)
        .background(LyraDS.Palette.void)
}
