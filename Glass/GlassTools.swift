// Lyra Glass: the rest of the radio as cards. Lyra Mac Edition's tool panels are shown as they are, on the same
// engine; the second receiver, meters, levels and band lists are drawn here.
import SwiftUI

/// A card that hosts one of Lyra Mac Edition's own views.
struct ToolCard {
    enum Group: String, CaseIterable { case receive = "Receive", cw = "CW", transmit = "Transmit", station = "Station" }
    let title: String, symbol: String, group: Group
    /// The panel's name in `NativePanels`; nil for a view made in `ToolFace`.
    var native: String?
    /// The least room the view needs, before it is drawn at a card's smaller scale.
    let minSize: CGSize
}

extension CardID {
    @MainActor var tool: ToolCard? { Self.tools[self] }

    @MainActor private static let tools: [CardID: ToolCard] = {
        func t(_ title: String, _ symbol: String, _ group: ToolCard.Group, _ native: String?, _ w: CGFloat, _ h: CGFloat) -> ToolCard {
            ToolCard(title: title, symbol: symbol, group: group, native: native, minSize: CGSize(width: w, height: h))
        }
        return [
            .cwdecoder: t("CW Decoder", "text.viewfinder", .cw, "CW Decoder", 580, 640),
            .cwconsole: t("CW Console", "keyboard.badge.ellipsis", .cw, "CW", 560, 520),
            .cwskim: t("CW Skim", "list.bullet.rectangle", .cw, "CW Skim", 560, 420),
            .qso: t("QSO Tracker", "person.2.wave.2", .cw, "QSO", 560, 340),
            .lp100a: t("LP-100A", "gauge.with.dots.needle.67percent", .transmit, nil, 380, 330),
            .sweep: t("Antenna Sweep", "chart.xyaxis.line", .transmit, "LP-100A Sweep", 1000, 600),
            .tuner: t("Tuner", "tuningfork", .transmit, "Tuner", 460, 330),
            .tunerpoints: t("Tuner Memory", "mappin.and.ellipse", .transmit, nil, 720, 480),
            .speech: t("Speech", "waveform.badge.mic", .transmit, "Speech", 520, 560),
            .txeq: t("TX EQ", "slider.horizontal.below.square.and.square.filled", .transmit, "EQ", 760, 440),
            .combinator: t("Combinator", "square.stack.3d.up", .transmit, "Combinator", 520, 640),
            .plating: t("Plating", "circle.hexagongrid", .transmit, "Plating", 520, 540),
            .voicekeyer: t("Voice Keyer", "mic", .transmit, "Voice Keyer", 470, 380),
            .puresignal: t("PureSignal", "checkmark.seal", .transmit, "PureSignal", 560, 130),
            .ampview: t("Amp View", "point.topleft.down.to.point.bottomright.curvepath", .transmit, "Amp", 520, 420),
            .rxeq: t("RX EQ", "slider.horizontal.3", .receive, "RX EQ", 760, 440),
            .recorder: t("Recorder", "record.circle", .receive, nil, 720, 480),
            .terrain: t("Audio Terrain", "mountain.2", .receive, nil, 520, 260),
            .qrv: t("QRV", "hand.raised", .station, "QRV", 440, 260),
            .profiles: t("Saved Radio Setups", "person.crop.square.filled.and.at.rectangle", .station, nil, 720, 480),
            .freqcal: t("Frequency Calibration", "scope", .station, "Freq cal", 460, 300),
        ]
    }()

    /// The radio cards made here, with the menu group each belongs to.
    @MainActor var extraGroup: ToolCard.Group? {
        switch self {
        case .vfob, .subspectrum, .dsplevels, .morebands: .receive
        case .txmeters: .transmit
        case .bandchart: .station
        default: tool?.group
        }
    }
    @MainActor static func tools(in group: ToolCard.Group) -> [CardID] { allCases.filter { $0.extraGroup == group } }
}

/// One of Lyra's tool panels in a card. Its letters follow the card's size, but never get too small to read: a panel
/// that can't be squeezed into the card scrolls instead.
struct ToolFace: View {
    @Environment(GlassDesk.self) private var desk
    let id: CardID
    /// The width the panel turned out to need, when its stated minimum is too narrow for what it shows.
    @State private var measured: CGFloat = 0
    /// These wrap or crush their labels when squeezed, so they keep their full width and scroll.
    private static let stiff: Set<CardID> = [.cwconsole, .cwdecoder, .sweep, .txeq, .rxeq, .ampview]
    /// These rearrange themselves for any size, so they get the card's real size and never scroll sideways.
    private static let fluid: Set<CardID> = [.tuner]
    var body: some View {
        if let tool = id.tool, Self.fluid.contains(id) {
            GeometryReader { g in
                let scale = CardFit.letters(in: g.size, least: tool.minSize)
                content(tool).frame(width: g.size.width / scale, height: g.size.height / scale).scaleEffect(scale, anchor: .topLeading)
            }
            .clipped()
            .padding(.horizontal, -8).padding(.bottom, -6)
        } else if let tool = id.tool {
            GeometryReader { g in
                let needed = max(measured, Self.stiff.contains(id) ? tool.minSize.width : 0)
                let scale = CardFit.letters(in: g.size, least: CGSize(width: max(tool.minSize.width, needed), height: tool.minSize.height)), height = g.size.height / scale
                let short = height < tool.minSize.height
                let room = g.size.width / scale - (short ? scrollBarWidth : 0), wide = needed > room + 1
                ScrollView(wide ? [.horizontal, .vertical] : .vertical) {
                    let width = max(room, needed)
                    content(tool).modifier(Needs(width: width, needed: $measured)).frame(width: width, height: max(height, tool.minSize.height), alignment: .top)
                }
                .scrollDisabled(!short && !wide).scrollIndicators(short || wide ? .automatic : .never)
                .frame(width: g.size.width / scale, height: height)
                .scaleEffect(scale, anchor: .topLeading)
            }
            .clipped()
            // The panels are laid out for a window's edges, and the card has its own.
            .padding(.horizontal, -8).padding(.bottom, -6)
        }
    }

    @ViewBuilder private func content(_ tool: ToolCard) -> some View {
        if let name = tool.native {
            if let spec = NativePanels.shared.spec(name) { spec.makeView().environment(\.whyNotSending) { desk.notSending } } else { note("This card needs the real radio") }
        } else {
            switch id {
            case .lp100a: LP100ADockView(model: NativePanels.shared.lp100a, close: {}, openSweep: { desk.show(.sweep) }, inCard: true).padding(8)
            case .terrain: TerrainFace()
            case .recorder: page { RecordButton(); RecordingSettingsPane(store: $0) }
            case .profiles: page { ProfilesSettingsPane(store: $0) }
            case .tunerpoints: page { TunerSettingsPane(store: $0) }
            default: EmptyView()
            }
        }
    }

    /// A settings page, which is as tall as what it lists.
    @ViewBuilder private func page<V: View>(@ViewBuilder _ content: @escaping (SettingsStore) -> V) -> some View {
        if let store = desk.settings {
            GeometryReader { g in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { content(store) }.padding(8).modifier(Needs(width: g.size.width - scrollBarWidth, needed: $measured))
                        .frame(width: g.size.width - scrollBarWidth)
                }
            }
            // The page's own cards are then outlines, and this card's shade shows.
            .environment(\.loggerHostTitle, id.title)
            .onAppear { store.refreshAll() }
        }
    }
    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Notes when a view comes out wider than the `width` it was offered.
struct Needs: ViewModifier {
    let width: CGFloat
    @Binding var needed: CGFloat
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > width + 1, $0 > needed { needed = $0.rounded(.up) } }
    }
}

/// Starts and stops recording the received audio.
struct RecordButton: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let elapsed = desk.backend.snapshot.session.recordingElapsed
        HStack(spacing: 10) {
            Chip(title: elapsed == nil ? "Record" : "Stop", on: elapsed != nil) { desk.backend.send(.toggleRecording) }.fixedSize()
            Text(elapsed.map { "Recording \(TopBarView.hms($0))" } ?? "Records what you hear").font(glassFont(12, .bold)).monospacedDigit().opacity(0.75)
        }
    }
}

struct TerrainFace: View {
    @Environment(GlassDesk.self) private var desk
    /// Red, white and blue instead of the scheme's own colors.
    @AppStorage("terrainRedWhiteBlue") private var flag = false
    var body: some View {
        let s = desk.backend.snapshot
        // Tune and 2-Tone send a tone, not the mic.
        let tone = desk.stream?.bool("tuneEnabled") == true || desk.stream?.bool("twoToneEnabled") == true
        let hearing = TerrainFeed.Hearing.now(s.transmit.state, mode: s.main.mode, tone: tone)
        AudioTerrainView(store: desk.displayStore, focused: s.session.focused, sample: desk.terrain == nil, feed: desk.terrain,
                         folds: false, stops: flag ? LyraScheme.redWhiteBlue : desk.scheme.terrainStops, nextColors: { flag.toggle() })
            // The surface takes its colours when it is made.
            .id(flag ? "red, white and blue" : desk.scheme.rawValue)
            .clipShape(.rect(cornerRadius: 10))
            .onChange(of: s.connection.phase == .streaming, initial: true) { desk.terrain?.isStreaming = $1 }
            .onChange(of: hearing, initial: true) { desk.terrain?.hearing = $1 }
            .onChange(of: hearing == .voice ? TerrainAxis.forVoice(txBandwidthHz: s.filter.txBandwidthHz)
                                            : TerrainAxis.forReceiver(mode: s.main.mode, filterHz: s.display.mainFilterHz), initial: true) { desk.terrain?.axis = $1 }
    }
}

/// The room a scroll bar takes from what it scrolls, on a Mac set to always show them.
@MainActor var scrollBarWidth: CGFloat {
    NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
}

/// The cards' own letters, never too small to read.
func glassFont(_ size: CGFloat, _ weight: Font.Weight = .heavy) -> Font { .system(size: max(size, 10.5), weight: weight, design: .rounded) }

/// The engine's reason in small letters: all of it, on as many lines as it takes. Where that is too tall it is drawn as
/// small as may still be read, and then in the shorter words of `short`.
struct WholeText: View {
    let text: Text, short: Text
    init(_ text: () -> Text, short: (() -> Text)? = nil) {
        self.text = text()
        self.short = short?() ?? self.text
    }
    var body: some View {
        ViewThatFits(in: .vertical) {
            draw(text, 1)
            draw(text, CardFit.readable)
            draw(short, CardFit.readable)
        }
    }
    private func draw(_ text: Text, _ scale: CGFloat) -> some View {
        text.font(.system(size: 10.5 * scale, weight: .bold, design: .rounded)).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Second receiver

/// VFO B: listen on it as a second receiver, or transmit on it with Split.
struct SubFace: View {
    @Environment(GlassDesk.self) private var desk
    @Environment(\.cardWidth) private var width
    var body: some View {
        let s = desk.backend.snapshot, sub = s.sub, split = s.main.splitTx || sub.splitTx
        let live = sub.enabled || split
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Chip(title: "RX2", on: sub.enabled) {
                    // With Split on the engine would keep VFO B chosen, and it would have the arrow keys again as RX2 came back.
                    if sub.enabled { send(.focus(.main)) }
                    send(.setSubEnabled(!sub.enabled))
                }.help("Listen on VFO B too")
                Chip(title: "Split", on: split) { send(.setSplit(!split)) }.help("Transmit on VFO B")
                Menu(sub.mode.rawValue) { ForEach(RadioMode.allCases, id: \.self) { m in Button(m.rawValue) { send(.setMode(.sub, m)) } } }
                    .menuStyle(.button).controlSize(.small).font(glassFont(10, .bold)).fixedSize().disabled(!sub.enabled)
                Spacer()
                Text(sub.enabled ? SUnits.label(sub.signalDbm) : "").font(glassFont(11, .bold)).opacity(0.7)
                Chip(title: "Mute", on: s.audio.muted2) { send(.setMute(.sub, !s.audio.muted2)) }.disabled(!sub.enabled)
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(sub.frequencyHz > 0 ? FrequencyFace.digits(sub.frequencyHz) : "\u{2014}").font(glassFont(38)).contentTransition(.numericText())
                    .modifier(PicksVFO(id: .sub))
                Text(" MHz").font(glassFont(11, .bold)).opacity(0.65)
                Spacer()
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).opacity(live ? 1 : 0.55)
            HStack(spacing: 4) {
                ForEach([-1000, -100, -10, 10, 100, 1000], id: \.self) { step in
                    Chip(title: abs(step) == 1000 ? (step < 0 ? "\u{2212}1k" : "+1k") : (step < 0 ? "\u{2212}\(-step)" : "+\(step)"), on: false, fill: true) {
                        withAnimation(.snappy) { send(.tune(.sub, deltaHz: Int64(step))) }
                    }
                }
            }
            .disabled(!live).opacity(live ? 1 : 0.55)
            HStack(spacing: 4) {
                Chip(title: "A \u{2192} B", on: false, fill: true) { send(.copyAToB) }.help("Copy the main frequency to VFO B")
                Chip(title: "B \u{2192} A", on: false, fill: true) { send(.copyBToA) }.help("Copy VFO B to the main frequency")
                Chip(title: "A \u{21C4} B", on: false, fill: true) { send(.swapAB) }.help("Swap the two frequencies")
            }
            HStack(spacing: 10) {
                offset("RIT", s.main.ritEnabled, s.main.ritOffsetHz, { send(.setRIT($0)) }, { send(.nudgeRIT($0)) }, { send(.clearRIT) })
                offset("XIT", s.main.xitEnabled, s.main.xitOffsetHz, { send(.setXIT($0)) }, { send(.nudgeXIT($0)) }, { send(.clearXIT) })
            }
            HStack(spacing: 12) {
                // A filter is only for listening.
                if sub.enabled { SubFilter() }
                Bar(title: "Volume 2", text: "\(Int((s.audio.volume2 * 100).rounded()))%", value: s.audio.volume2) { send(.setVolume(.sub, $0)) }
                    .disabled(!sub.enabled).opacity(sub.enabled ? 1 : 0.55)
            }
        }
    }
    private func send(_ c: RadioCommand) { desk.backend.send(c) }

    private func offset(_ title: String, _ on: Bool, _ hz: Int, _ set: @escaping (Bool) -> Void, _ nudge: @escaping (Int) -> Void,
                        _ clear: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Chip(title: title, on: on) { set(!on) }.fixedSize()
            Chip(title: "\u{2212}", on: false) { nudge(-10) }.accessibilityLabel("\(title) down 10 Hz")
            Text(String(format: "%+d", hz)).font(glassFont(11)).monospacedDigit().frame(maxWidth: .infinity).lineLimit(1).minimumScaleFactor(0.6)
                .onTapGesture(count: 2, perform: clear).help("Double-click to clear")
            Chip(title: "+", on: false) { nudge(10) }.accessibilityLabel("\(title) up 10 Hz")
        }
    }
}

struct SubSpectrumFace: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        if desk.showsSub {
            LiveStack(receiver: .sub)
        } else {
            VStack(spacing: 8) {
                let has = desk.backend.snapshot.display.subSpectrumAvailable
                Text(has ? "The second receiver is off" : "There is no second spectrum to show")
                    .font(glassFont(12, .bold)).multilineTextAlignment(.center).opacity(0.7)
                if has { Chip(title: "Turn on", on: false) { desk.backend.send(.setSubEnabled(true)) } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: Transmit meters

struct TransmitMetersFace: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let s = desk.backend.snapshot, t = s.transmit, live = MOXPresentation(state: t.state).metersLive
        VStack(spacing: 5) {
            meter("Power", live, TransmitMeters.powerFraction(watts: t.fwdPowerW, ratedW: t.ratedPowerW), t.fwdPowerW.map { String(format: "%.1f W", $0) })
            meter("SWR", live, ((t.swr ?? 1) - 1) / 2, t.swr.map { String(format: "%.2f", $0) })
            meter("ALC", live, ((t.alcDb ?? -30) + 30) / 30, t.alcDb.map(ConsoleFormat.signedDb))
            meter("Mic", live, ((t.micLevelDb ?? -60) + 60) / 60, t.micLevelDb.map(ConsoleFormat.signedDb))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                Chip(title: "SWR guard", on: t.swrProtectArmed, fill: true) { send(.setTxProtection(.swrProtect, !t.swrProtectArmed)) }.help("Stops transmitting when the SWR is too high")
                Chip(title: "Attenuator", on: t.attOnTx, fill: true) { send(.setTxProtection(.attOnTx, !t.attOnTx)) }.help("Attenuate the receiver while transmitting")
                Chip(title: "PA", on: t.paCapture, fill: true) { send(.setTxProtection(.pa, !t.paCapture)) }.help("The radio's own power amplifier")
                Chip(title: "PureSignal", on: t.psEnabled, fill: true) { send(.setTxProtection(.pureSignal, !t.psEnabled)) }
                Chip(title: "Monitor", on: s.audio.monitorTx, fill: true) { send(.setMonitor(!s.audio.monitorTx)) }.help("Hear your own signal while you transmit")
                Chip(title: "Waterfall ID", on: t.wfIdArmed, fill: true) { send(.setWaterfallIdArmed(!t.wfIdArmed)) }
                    .help("Sends your callsign as a picture on the waterfall, now and at every interval set in Settings. Needs TX on")
            }
            // A second line runs on into what is free under the card's last row, so that the buttons stay where they are.
            if let why = desk.notSending {
                Color.clear.frame(height: 13).overlay(alignment: .top) { WholeText { Text(why) }.foregroundStyle(P.txFill).frame(height: 26, alignment: .top) }
            } else {
                SupplyLine()
            }
        }
    }
    private func send(_ c: RadioCommand) { desk.backend.send(c) }

    /// Empty unless the radio is on the air, so nothing old looks like a reading.
    private func meter(_ title: String, _ live: Bool, _ fraction: Double, _ text: String?) -> some View {
        let r = TransmitMeters.reading(fraction: fraction, readout: text, live: live)
        return HStack(spacing: 8) {
            Text(title).opacity(0.65).frame(width: 38, alignment: .leading)
            Capsule().fill(.white.opacity(0.13)).frame(height: 8)
                .overlay { GeometryReader { g in Capsule().fill(lit).frame(width: g.size.width * r.fill) } }
            Text(r.text).monospacedDigit().frame(width: 56, alignment: .trailing)
        }
        .font(glassFont(10, .bold))
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(r.text)
    }
}

// MARK: Noise and levels

/// Every strength and level behind the DSP buttons, plus noise capture and the audio balance.
struct LevelsPlusFace: View, RadioLevels {
    @Environment(GlassDesk.self) var desk
    var body: some View {
        let s = desk.backend.snapshot, d = s.dsp
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                grid {
                    pick("Noise reduction mode", d.nrMode, [(1, "1"), (2, "2"), (3, "3"), (4, "4")]) { .setNRMode($0) }
                    pick("Neural model", d.nnrModel, [(0, "Standard"), (1, "Premium")]) { .setNNRModel($0) }
                    level("Neural floor", d.nnrMaskFloorDb, -50 ... -10, 1, db) { .setDSPLevel(.nnrMaskFloorDb, $0) }
                    level("Noise blanker", d.nbLevel, 0...1, 0.01, percent) { .setDSPLevel(.nb, $0) }
                    level("Auto notch", d.anfLevel, 0...1, 0.01, percent) { .setDSPLevel(.anf, $0) }
                    level("LMS", d.lmsLevel, 0...1, 0.01, percent) { .setDSPLevel(.lms, $0) }
                    level("Squelch", d.squelchLevel, 0...1, 0.01, percent) { .setDSPLevel(.squelch, $0) }
                    level("CW peak filter", d.apfGainDb, 0...24, 1, db) { .setDSPLevel(.apfGainDb, $0) }
                    level("Binaural", d.binDepth, 0...1, 0.01, percent) { .setDSPLevel(.binDepth, $0) }
                    level("Balance", s.audio.balance, -1...1, 0.02, ReceiverColumnContent.balanceText) { .setBalance($0) }
                    level("Auto AGC margin", d.autoAgcMarginDb, -30...30, 1, db) { .setAutoAGCMargin($0) }
                }
                FlowLayout(spacing: 4) {
                    Chip(title: "Squelch", on: d.squelchOn) { send(.setDSP(.sq, !d.squelchOn)) }
                    Chip(title: "Auto AGC", on: d.autoAgc) { send(.setAutoAGC(!d.autoAgc)) }
                    Chip(title: "Auto gain", on: s.frontEnd.autoLna) { send(.setAutoLNA(!s.frontEnd.autoLna)) }.help("Sets the LNA gain by itself")
                    Chip(title: "Smooth noise", on: d.aepf) { send(.setAEPF(!d.aepf)) }.help("Removes the watery sound noise reduction can leave")
                    Chip(title: "MCRA", on: d.npeMethod == 1) { send(.setNPEMethod(d.npeMethod == 1 ? 0 : 1)) }.help("How noise reduction estimates the noise: MCRA, or OSMS when off")
                }
                Text("Captured noise").font(glassFont(11)).opacity(0.75)
                HStack(spacing: 4) {
                    Chip(title: d.noiseCapturing ? ReceiverColumnContent.captureTitle(d) : "Capture", on: d.noiseCapturing) { send(.toggleNoiseCapture) }
                        .help("Records the band's noise on a quiet frequency, so it can be taken out")
                    menu(ReceiverColumnContent.secondsText(d.noiseCaptureSeconds)) {
                        ForEach(LiveCommandPlanner.noiseCaptureLengths, id: \.self) { n in Button(ReceiverColumnContent.secondsText(n)) { send(.setNoiseCaptureSeconds(n)) } }
                    }
                    Chip(title: "Use it", on: d.noiseApply) { send(.setNoiseApply(!d.noiseApply)) }.disabled(!d.noiseProfileValid)
                }
                HStack(spacing: 4) {
                    menu(d.noiseActiveProfile.isEmpty ? "Saved" : d.noiseActiveProfile) {
                        if d.noiseProfiles.isEmpty { Text("Nothing saved yet") }
                        ForEach(d.noiseProfiles) { p in Button(ReceiverColumnContent.profileRowTitle(p)) { send(.loadNoiseProfile(p.name)) }.disabled(!p.rateMatches) }
                    }
                    menu(ReceiverColumnContent.fftText(d.noiseFftSize)) {
                        ForEach(LiveCommandPlanner.noiseFftSizes, id: \.self) { n in Button(ReceiverColumnContent.fftText(n)) { send(.setNoiseFFTSize(n)) } }
                    }
                    Chip(title: "Save\u{2026}", on: false) { save(d) }.disabled(!d.noiseProfileValid)
                }
                grid {
                    level("Strength", d.noiseStrength, LiveCommandPlanner.noiseStrengthRange, 0.1, ReceiverColumnContent.strengthText) { .setDSPLevel(.noiseStrength, $0) }
                    level("Deepest cut", d.noiseFloorDb, LiveCommandPlanner.noiseFloorRange, 1, db) { .setDSPLevel(.noiseFloorDb, $0) }
                    level("Smoothing", d.noiseSmoothing, LiveCommandPlanner.noiseSmoothingRange, 0.05, percent) { .setDSPLevel(.noiseSmoothing, $0) }
                }
            }
        }
        .scrollIndicators(.automatic)
    }

    private func grid<V: View>(@ViewBuilder _ items: () -> V) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 14)], alignment: .leading, spacing: 10, content: items)
    }
    private func menu<V: View>(_ title: String, @ViewBuilder _ items: () -> V) -> some View {
        Menu(content: items) { Text(title).lineLimit(1) }.menuStyle(.button).controlSize(.small).font(glassFont(10, .bold)).fixedSize()
    }
    private func save(_ d: DSPSnapshot) {
        guard let name = SettingsDialogs.prompt("Save noise profile", "Name it for the band and conditions.", text: d.noiseActiveProfile,
                                                placeholder: "40m-night", button: "Save") else { return }
        if let question = ReceiverColumnContent.replacePrompt(name, d),
           !SettingsDialogs.confirm(question, "Saving replaces its file with this capture.", button: "Replace", destructive: true) { return }
        send(.saveNoiseProfile(name))
    }
}

/// Bars and choices that send the radio a command, for the cards and the DSP buttons' settings alike.
@MainActor
protocol RadioLevels { var desk: GlassDesk { get } }

extension RadioLevels {
    func send(_ c: RadioCommand) { desk.backend.send(c) }
    func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    func db(_ v: Double) -> String { String(format: "%+.0f dB", v) }

    func level(_ title: String, _ value: Double?, _ range: ClosedRange<Double>, _ step: Double, _ text: (Double) -> String,
               _ command: @escaping (Double) -> RadioCommand) -> some View {
        let width = range.upperBound - range.lowerBound
        return Bar(title: title, text: value.map(text) ?? "\u{2014}", value: ((value ?? range.lowerBound) - range.lowerBound) / width) {
            let v = ((range.lowerBound + $0 * width) / step).rounded() * step
            send(command(min(max(v, range.lowerBound), range.upperBound)))
        }
    }
    func pick(_ title: String, _ value: Int, _ options: [(Int, String)], _ command: @escaping (Int) -> RadioCommand) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(glassFont(10, .bold)).opacity(0.65)
            HStack(spacing: 3) { ForEach(options, id: \.0) { o in Chip(title: o.1, on: value == o.0, fill: true) { send(command(o.0)) } } }
        }
    }
}

/// What a right-click on a DSP button opens: that button's own settings.
struct DSPSettings: View, RadioLevels {
    @Environment(GlassDesk.self) var desk
    let function: DSPFunction

    var body: some View {
        let d = desk.backend.snapshot.dsp
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(glassFont(13, .heavy))
            switch function {
            case .nb: level("Level", d.nbLevel, 0...1, 0.01, percent) { .setDSPLevel(.nb, $0) }
            case .bin: level("Depth", d.binDepth, 0...1, 0.01, percent) { .setDSPLevel(.binDepth, $0) }
            case .anf: level("Strength", d.anfLevel, 0...1, 0.01, percent) { .setDSPLevel(.anf, $0) }
            case .lms: level("Strength", d.lmsLevel, 0...1, 0.01, percent) { .setDSPLevel(.lms, $0) }
            case .sq: level("Threshold", d.squelchLevel, 0...1, 0.01, percent) { .setDSPLevel(.squelch, $0) }
            case .apf: level("Gain", d.apfGainDb, 0...24, 1, db) { .setDSPLevel(.apfGainDb, $0) }; note("Works in CW only.")
            case .nnr:
                pick("Model", d.nnrModel, [(0, "Standard"), (1, "Premium")]) { .setNNRModel($0) }
                level("Deepest cut", d.nnrMaskFloorDb, -50 ... -10, 1, db) { .setDSPLevel(.nnrMaskFloorDb, $0) }
            case .nr:
                pick("Mode", d.nrMode, [(1, "1"), (2, "2"), (3, "3"), (4, "4")]) { .setNRMode($0) }
                pick("Noise estimate", d.npeMethod, [(0, "OSMS"), (1, "MCRA")]) { .setNPEMethod($0) }
                Chip(title: "Smooth noise", on: d.aepf) { send(.setAEPF(!d.aepf)) }.help("Removes the watery sound noise reduction can leave")
                Chip(title: "Captured noise\u{2026}", on: false) { desk.show(.dsplevels) }.help("Opens the Noise and Levels card")
            case .nf: notches(d.notches)
            case .snb: note("This one is only on or off. It has no settings.")
            }
        }
        .padding(14).frame(width: 250, alignment: .leading)
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
    }

    private var name: String {
        switch function {
        case .nb: "Noise blanker"
        case .bin: "Binaural"
        case .nr: "Noise reduction"
        case .nnr: "Neural noise reduction"
        case .anf: "Automatic notch"
        case .lms: "LMS noise reduction"
        case .sq: "Squelch"
        case .apf: "CW peak filter"
        case .nf: "Manual notches"
        case .snb: "Spectral noise blanker"
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(glassFont(11)).opacity(0.75).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private func notches(_ all: [NotchInfo]) -> some View {
        if all.isEmpty { note("There are no notches yet. Right-click an empty spot on the spectrum to add one.") }
        ForEach(Array(all.enumerated()), id: \.offset) { i, n in
            HStack {
                level(String(format: "%+.0f Hz from center", n.offsetHz), n.widthHz, 20...2000, 10, { "\(Int($0)) Hz wide" }) { .setNotchWidth(index: i, widthHz: $0) }
                Chip(title: "Remove", on: false) { send(.removeNotch(index: i)) }
            }
        }
    }
}

/// Takes right-clicks, and Control-clicks, and lets every other event through to what is under it.
struct RightClickCapture: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> Catcher { let v = Catcher(); v.action = action; return v }
    func updateNSView(_ v: Catcher, context: Context) { v.action = action }

    final class Catcher: NSView {
        var action: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent, e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func rightMouseDown(with event: NSEvent) { action?() }
        override func mouseDown(with event: NSEvent) { action?() }
    }
}

// MARK: Bands

/// Broadcast bands, the three general-coverage memories and the time stations.
struct MoreBandsFace: View {
    @Environment(GlassDesk.self) private var desk
    @Environment(\.cardWidth) private var width
    var body: some View {
        let b = desk.backend.snapshot.band
        VStack(spacing: b.transverters.isEmpty ? 7 : 5) {
            TransverterChips()
            grid(width < 520 ? 7 : max(7, b.broadcastBands.count)) {
                ForEach(b.broadcastBands, id: \.self) { n in Chip(title: n, on: b.selectedBroadcastBand == n, fill: true) { send(.selectBand(n)) } }
            }
            HStack(spacing: 4) {
                ForEach(b.genSlots, id: \.slot) { g in
                    VStack(spacing: 1) {
                        Chip(title: g.title, on: b.activeGenSlot == g.slot, fill: true) { send(.recallGenSlot(g.slot)) }
                            .contextMenu { Button("Reset to default") { send(.resetGenSlot(g.slot)) } }
                            .help(BandModeColumnContent.genHelp(g))
                        Text(BandModeColumnContent.genCaption(g)).font(glassFont(8, .bold)).opacity(0.65).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 4)], spacing: 4) {
                Chip(title: "Next", on: false, fill: true) { send(.cycleTimeStation) }.help("Tune the next time station")
                ForEach(Array(b.timeStations.enumerated()), id: \.element.id) { i, st in
                    Menu {
                        ForEach(Array(st.frequenciesHz.enumerated()), id: \.offset) { j, hz in
                            Button("\(BandModeColumnContent.megahertz(hz)) \(st.mode)") { send(.tuneTimeStation(station: i, frequency: j)) }
                        }
                    } label: { Text(st.id).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity) }
                    .menuStyle(.button).menuIndicator(.hidden).controlSize(.small).font(glassFont(9, .bold))
                    .tint(b.tunedTimeStation == st.id ? lit : nil).help(st.name)
                }
            }
        }
    }
    private func send(_ c: RadioCommand) { desk.backend.send(c) }
    private func grid<V: View>(_ columns: Int, @ViewBuilder _ items: () -> V) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4, content: items)
    }
}

/// How each band is doing. Where receivers near the station are reporting signals, the rating is what they hear, nearby
/// and distant apart; elsewhere it is the solar forecast, and says so. Click a band to go there; the radio's has a white edge.
struct BandChartFace: View {
    @Environment(GlassDesk.self) private var desk
    @State private var over: String?
    @Environment(\.cardWidth) private var width
    var body: some View {
        let s = desk.backend.snapshot, p = s.propagation, live = desk.bandActivity
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                if let day = p.daylight { Image(systemName: day ? "sun.max.fill" : "moon.fill"); Text(day ? "Day" : "Night") }
                Spacer(minLength: 2)
                if let at = live?.heardAt {
                    Label("Nearby", systemImage: Self.nearIcon).help("Signals from within 500 miles")
                    Label("Distant", systemImage: Self.farIcon).help("Signals from more than 500 miles away")
                    Spacer(minLength: 2)
                    Text("Heard \(at.formatted(date: .omitted, time: .shortened))").opacity(0.65)
                } else {
                    Text("Forecast only").opacity(0.65)
                }
                Chip(title: "Refresh", on: false) {
                    desk.backend.send(.refreshPropagation)
                    Task { await live?.poll() }
                }
                .fixedSize()
            }
            .labelStyle(TightLabel()).lineLimit(1).minimumScaleFactor(0.7).font(glassFont(10, .bold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: width < 520 ? 5 : max(5, p.bands.count)), spacing: 4) {
                ForEach(p.bands, id: \.band) { c in
                    let target = BandModeColumnView.bandToSelect(c.band), heard = live?.hearing[c.band + "m"]
                    let tints = heard.map { [color($0.near), color($0.far)] } ?? [color(c.quality), color(c.quality)]
                    let plain = heard == nil && c.quality == .unknown
                    Button { desk.backend.send(.selectBand(target)) } label: {
                        VStack(spacing: 1) {
                            Text(c.band).font(glassFont(12))
                            if let heard {
                                row(Self.nearIcon, heard.near)
                                row(Self.farIcon, heard.far)
                            } else {
                                Text(c.quality.rawValue).font(glassFont(9.5, .heavy)).foregroundStyle(color(c.quality))
                                Text(plain ? " " : "Forecast").font(glassFont(8, .bold)).opacity(0.7).lineLimit(1).minimumScaleFactor(0.6)
                            }
                        }
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(LinearGradient(colors: tints.map { $0.opacity((heard != nil ? 0.22 : 0.09) + (over == c.band ? 0.2 : 0)) },
                                                   startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 9))
                        .overlay {
                            let here = s.band.selectedBand == target
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(here ? .white : tints[1].opacity(plain ? 0.1 : heard == nil ? 0.3 : 0.55), lineWidth: here ? 2 : 1)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(!s.band.bands.contains(target))
                    .pointerStyle(.link)
                    .onHover { over = $0 ? c.band : over == c.band ? nil : over }
                    .help("Go to \(c.band) m. \(why(c, heard))")
                    .accessibilityAddTraits(s.band.selectedBand == target ? .isSelected : [])
                    .accessibilityLabel("\(c.band) meters, \(heard.map { "nearby \($0.near.rawValue), distant \($0.far.rawValue)" } ?? "\(c.quality.rawValue), forecast")")
                }
            }
        }
        // Only while the card is on screen. The client keeps to one question in five minutes.
        .task {
            while !Task.isCancelled {
                await live?.poll()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private static let nearIcon = "house.fill", farIcon = "globe"
    private func row(_ icon: String, _ level: BandHearing.Level) -> some View {
        HStack(spacing: 2) {
            Image(systemName: icon).font(glassFont(7, .bold)).opacity(0.75)
            Text(level.rawValue).font(glassFont(9.5, .heavy)).foregroundStyle(color(level))
        }
        .lineLimit(1).minimumScaleFactor(0.6)
    }
    private func why(_ c: BandCondition, _ heard: BandHearing?) -> String {
        guard let heard else {
            return c.quality == .unknown ? "Too few signals are being reported near you, and there is no forecast for this band."
                : "Too few signals are being reported near you, so this is the solar forecast."
        }
        func n(_ v: Double) -> String { v == 0 ? "no" : v < 1 ? "under 1" : "\(Int(v.rounded()))" }
        return "Receivers within 500 miles of you hear \(n(heard.nearby)) nearby and \(n(heard.distant)) distant stations a minute. Most are digital, which gets through when voice does not."
    }
    /// The one card with a traffic light: the colours say what the words do.
    private func color(_ q: PropagationQuality) -> Color {
        switch q { case .good: color(BandHearing.Level.good); case .fair: color(BandHearing.Level.fair); case .poor: color(BandHearing.Level.poor); case .unknown: .white }
    }
    private func color(_ l: BandHearing.Level) -> Color {
        switch l { case .good: Color(hex: "#3DDC76"); case .fair: Color(hex: "#FFC53D"); case .poor: Color(hex: "#FF6257"); case .none: .white.opacity(0.75) }
    }

    private struct TightLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View { HStack(spacing: 2) { configuration.icon; configuration.title } }
    }
}
