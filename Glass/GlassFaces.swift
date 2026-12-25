// Lyra Glass: what each card shows, full size and as a one-line strip.
// Everything reads the shared snapshot and changes it only through RadioBackend commands.
import SwiftUI

extension GlassDesk {
    /// Where the bottom of the spectrum may sit; Lyra's own lower limit is -150 dB.
    static let floors = -150.0 ... -70

    /// Slides the whole dB scale. A lower bottom lifts the noise and the signals up the card.
    func setSpectrumFloor(_ db: Double) {
        let r = backend.snapshot.display.dbRange, f = min(max(db, Self.floors.lowerBound), Self.floors.upperBound).rounded()
        if f != r.floor { backend.send(.setDbRange(floor: f, ceiling: f + r.ceiling - r.floor)) }
    }

    /// The snapshot's display, with the waterfall in the scheme's colours. The waterfall has its own range in
    /// the engine and no command to set it, so here it starts just above the spectrum's bottom and spans 60 dB.
    var display: DisplaySnapshot {
        var d = backend.snapshot.display
        d.waterfallColors = .lut(scheme.table)
        // The band plan in two greys, so it doesn't bring its own colours to the card.
        for i in d.bandPlan.indices { d.bandPlan[i].colorRGB = i.isMultiple(of: 2) ? 0xA4A7AC : 0x808388 }
        // Where the main receiver listens, while CTUN holds the spectrum and RIT is on.
        d = d.movedByRit(backend.snapshot.heldRitHz)
        if !d.dbRange.auto { d.waterfallRange = DbRange(floor: d.dbRange.floor + 8, ceiling: d.dbRange.floor + 68, auto: false) }
        return d
    }
}

private func face(_ size: CGFloat, _ weight: Font.Weight = .heavy) -> Font { glassFont(size, weight) }

struct CardFace: View {
    let id: CardID
    var body: some View {
        switch id {
        case .frequency: FrequencyFace()
        case .filter: FilterFace()
        case .meter: MeterFace()
        case .band: BandFace()
        case .spectrum: SpectrumFace()
        case .transmit: TransmitFace()
        case .levels: LevelsFace()
        case .dsp: DSPFace()
        case .receiver: ReceiverFace()
        case .keyer: KeyerFace()
        case .station: StationFace()
        case .log: LogFace()
        case .vfob: SubFace()
        case .subspectrum: SubSpectrumFace()
        case .txmeters: TransmitMetersFace()
        case .dsplevels: LevelsPlusFace()
        case .morebands: MoreBandsFace()
        case .bandchart: BandChartFace()
        case .bandrewind: BandRewindFace()
        case _ where id.tool != nil: ToolFace(id: id)
        default: PanelFace(id: id)
        }
    }
}

struct StripFace: View {
    @Environment(GlassDesk.self) private var desk
    let id: CardID
    var body: some View {
        let s = desk.backend.snapshot, rx = s.main
        switch id {
        case .frequency: reading(rx.mode.rawValue, FrequencyFace.digits(rx.frequencyHz), "", 23)
        case .filter: reading("", "\(rx.filterHz)", "Hz")
        case .meter where s.meterCard != nil: reading("", s.meterCard?.text ?? "", s.meterCard?.name ?? "")
        case .meter: reading("", SUnits.label(rx.signalDbm), rx.signalDbm.map { "\(Int($0)) dBm" } ?? "")
        case .band: reading("", s.band.selectedBand, "m \(s.focusedReceiver.mode.rawValue)")
        case .spectrum: NeonSpectrumView().modifier(LiveSpectrum()).frame(height: 30).clipShape(.rect(cornerRadius: 6)).allowsHitTesting(false)
        case .transmit: TransmitButtons()
        case .levels: reading("Vol", "\(Int((s.audio.volume * 100).rounded()))", "%")
        case .dsp:
            let on = s.dsp.toggles.filter(\.isOn).map(\.label)
            reading("DSP", on.isEmpty ? "Off" : on.joined(separator: " \u{00B7} "), "", 13)
        case .receiver: reading("LNA", String(format: "%+d", s.frontEnd.lnaDb), "AGC \(rx.agc.rawValue)", 15)
        case .keyer: reading("CW", "\(desk.keyer.wpm)", "wpm")
        case .log:
            let last = (try? desk.logbook?.get())?.logEntry.lastLogged
            reading("Log", last?.callsign ?? "\u{2014}", last?.band ?? "", 18)
        case .devices where (try? desk.logbook?.get())?.devices.settings.rotator.enabled == true:
            let heading = (try? desk.logbook?.get())?.devices.readings.rotator.heading
            reading("Rotor", heading.map(RotorDial.degrees) ?? "\u{2014}", heading.map(Heading.compassPoint) ?? "")
        case .vfob: reading("B", s.sub.frequencyHz > 0 ? FrequencyFace.digits(s.sub.frequencyHz) : "\u{2014}", "", 23)
        case .subspectrum where desk.showsSub: NeonSpectrumView().modifier(LiveSpectrum(receiver: .sub)).frame(height: 30).clipShape(.rect(cornerRadius: 6)).allowsHitTesting(false)
        case .recorder: RecordButton()
        case .bandrewind: if desk.band?.active == true { BandControl() } else { reading("Band", desk.band.map { BandTime.length($0.now.length) } ?? "\u{2014}", "") }
        case .station: reading("SFI", s.propagation.sfi < 0 ? "\u{2014}" : "\(s.propagation.sfi)", s.propagation.kIndex < 0 ? "" : "K \(s.propagation.kIndex)", 18)
        default:
            Text(id.title).font(face(13)).lineSpacing(-2).lineLimit(2).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true).allowsHitTesting(false)
        }
    }

    private func reading(_ lead: String, _ value: String, _ unit: String, _ size: CGFloat = 21) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if !lead.isEmpty { Text(lead).font(face(10)).opacity(0.65) }
            Text(value).font(face(size))
            if !unit.isEmpty { Text(unit).font(face(10)).opacity(0.65) }
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).allowsHitTesting(false)
    }
}

// MARK: S-meter

/// HF S-units: S9 is -73 dBm and each unit is 6 dB.
enum SUnits {
    static func label(_ dbm: Double?) -> String {
        guard let dbm else { return "\u{2014}" }
        if dbm >= -73 { let over = Int((dbm + 73).rounded()); return over > 0 ? "S9+\(over)" : "S9" }
        return "S\(max(0, Int((9 + (dbm + 73) / 6).rounded())))"
    }
    /// 0...1 along the scale: S9 at 60%, +60 at the end.
    static func position(_ dbm: Double) -> Double {
        let p = dbm <= -73 ? (dbm + 127) / 54 * 0.6 : 0.6 + (dbm + 73) / 60 * 0.4
        return min(max(p, 0), 1)
    }
}

struct MeterFace: View {
    @Environment(GlassDesk.self) private var desk
    private let marks: [(String, Double)] = [("1", -121), ("3", -109), ("5", -97), ("7", -85), ("9", -73), ("+20", -53), ("+40", -33), ("+60", -13)]
    var body: some View {
        // The card's own look until a face is picked in Settings.
        if let meter = desk.backend.snapshot.meterCard { MeterCardFace(meter: meter) } else { signal }
    }
    @ViewBuilder private var signal: some View {
        let dbm = desk.backend.snapshot.main.signalDbm
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(SUnits.label(dbm)).font(face(38))
                Spacer()
                Text(dbm.map { "\(Int($0)) dBm" } ?? "").font(face(12, .bold)).opacity(0.7)
            }
            .monospacedDigit()
            GeometryReader { g in
                let bars = max(45, Int(g.size.width / 5.5)), w = g.size.width / CGFloat(bars)
                let level = dbm.map(SUnits.position) ?? 0
                ForEach(0..<bars, id: \.self) { i in
                    Capsule().fill(Double(i) / Double(bars) < level ? AnyShapeStyle(lit) : AnyShapeStyle(.white.opacity(0.13)))
                        .frame(width: w - 2, height: 18).offset(x: CGFloat(i) * w)
                }
                ForEach(marks, id: \.0) { m in
                    Text(m.0).font(face(8, .bold)).opacity(0.6).fixedSize()
                        .position(x: min(g.size.width * SUnits.position(m.1), g.size.width - 9), y: 28)
                }
            }
            .frame(height: 34)
        }
    }
}

// MARK: Band and mode

struct BandFace: View {
    @Environment(GlassDesk.self) private var desk
    @Environment(\.cardWidth) private var width
    private let modes: [RadioMode] = [.lsb, .usb, .cwl, .cwu, .am, .fm, .digl, .digu]
    var body: some View {
        let s = desk.backend.snapshot, bands = Self.inOrder(s.band.bands)
        VStack(spacing: 5) {
            grid(bands, width < 520 ? 6 : max(6, bands.count)) { b in
                Chip(title: b == Self.eleven ? "11" : b, on: s.band.selectedBand == b, fill: true) { desk.backend.send(.selectBand(b)) }
            }
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
            grid(modes, width < 520 ? 4 : 8) { m in Chip(title: m.rawValue, on: s.focusedReceiver.mode == m, fill: true) { desk.backend.send(.setMode(s.session.focused, m)) } }
        }
    }
    /// The engine's name for 11 m.
    static let eleven = "CB"
    /// The engine lists 11 m after the amateur bands; here it goes between 12 and 10.
    static func inOrder(_ bands: [String]) -> [String] {
        guard bands.contains(eleven), let ten = bands.firstIndex(of: "10") else { return bands }
        var all = bands.filter { $0 != eleven }
        all.insert(eleven, at: ten)
        return all
    }
    private func grid<T: Hashable, V: View>(_ items: [T], _ columns: Int, @ViewBuilder _ cell: @escaping (T) -> V) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
            ForEach(items, id: \.self, content: cell)
        }
    }
}

// MARK: Spectrum

/// Lyra's own live spectrum and waterfall for one receiver, with its overlays and mouse handling, in the scheme's colours.
struct LiveStack: View {
    @Environment(GlassDesk.self) private var desk
    let receiver: ReceiverID
    @State private var startSplit: Double?

    var body: some View {
        let s = desk.backend.snapshot, caps = desk.backend.capabilities
        GeometryReader { g in
            let panes = max(g.size.height - DisplayAreaLayout.scaleHeight, 0)
            let top = (panes * desk.split).rounded()
            ReceiverDisplayStack(
                display: desk.display.view(for: receiver), receiver: receiver == .sub ? s.sub : s.main, label: nil, labelHighlighted: false,
                spectrumHeight: top, waterfallHeight: panes - top,
                sampleSpectrum: DisplayAreaView.showsSampleMarker(caps),
                sampleWaterfall: DisplayAreaView.showsSampleMarker(caps, for: .waterfall),
                capabilities: caps, receiverID: receiver,
                gestures: SpectrumGestureInputs(
                    ctuneEnabled: s.session.ctunEnabled, subEnabled: s.sub.enabled, splitEnabled: s.main.splitTx,
                    // Each spectrum tunes its own VFO, whichever has the arrow keys.
                    focused: receiver, status: caps.control(.spectrumTuning),
                    send: { let now = desk.backend.snapshot; desk.backend.send(now.keepingTxWide($0.withoutRit(now.heldRitHz))) },
                    notches: s.dsp.notches, notchStatus: caps.control(.notches),
                    hover: desk.canHoverListen ? HoverListenInputs(accent: lit) : nil))
            divider(panes: panes).offset(y: top)
        }
        .clipShape(.rect(cornerRadius: 9))
        .modifier(LiveSpectrum(receiver: receiver))
    }

    /// The frequency scale doubles as the handle between the spectrum and the waterfall. Double-click puts it back to the usual split.
    private func divider(panes: CGFloat) -> some View {
        Capsule().fill(.white.opacity(0.45)).frame(width: 36, height: 3)
            .frame(maxWidth: .infinity, alignment: .center).frame(height: DisplayAreaLayout.scaleHeight, alignment: .bottom)
            .contentShape(.rect).pointerStyle(.rowResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    guard panes > 0 else { return }
                    let start = startSplit ?? desk.split
                    startSplit = start
                    setSplit(start + g.translation.height / panes)
                }
                .onEnded { _ in startSplit = nil })
            .onTapGesture(count: 2) { setSplit(0.55) }
            .help("Drag to resize the spectrum and waterfall")
            .accessibilityElement().accessibilityLabel("Waterfall height")
            .accessibilityValue("\(Int(((1 - desk.split) * 100).rounded()))%")
            .accessibilityAdjustableAction { setSplit(desk.split + ($0 == .increment ? -0.05 : 0.05)) }
    }
    private func setSplit(_ v: Double) { desk.split = min(max(v, GlassDesk.splits.lowerBound), GlassDesk.splits.upperBound) }
}

/// The main receiver's spectrum, with the controls both spectrum cards share.
struct SpectrumFace: View {
    @Environment(GlassDesk.self) private var desk

    var body: some View {
        let d = desk.display
        VStack(spacing: 6) {
            LiveStack(receiver: .main).overlay(alignment: .top) { RbnSpotsNote() }
            // On a narrow card the sliders have a row of their own.
            ViewThatFits(in: .horizontal) {
                ForEach([130.0, 105, 80], id: \.self) { w in row(d, w, .full) }
                // Not in a ForEach: ViewThatFits stops the app when two of its choices have the same id.
                row(d, 80, .less)
                row(d, 50, .less)
                VStack(spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        ForEach([130.0, 90, 50], id: \.self) { w in
                            HStack(spacing: 10) { noiseFloor(d.dbRange.floor, w); smooth(d.smoothing, w); Spacer(minLength: 0) }
                        }
                        HStack(spacing: 10) { noiseFloor(d.dbRange.floor, 50, buttons: false); smooth(d.smoothing, 50); Spacer(minLength: 0) }
                    }
                    ViewThatFits(in: .horizontal) {
                        ForEach(TuningControls.Room.allCases, id: \.self) { room in
                            HStack(spacing: 0) { Spacer(minLength: 0); TuningControls(room: room) }
                        }
                    }
                }
            }
        }
    }

    private func row(_ d: DisplaySnapshot, _ slide: CGFloat, _ room: TuningControls.Room) -> some View {
        HStack(spacing: 10) { noiseFloor(d.dbRange.floor, slide); smooth(d.smoothing, slide); Spacer(minLength: 0); TuningControls(room: room) }
    }

    /// Lyra's own averaging, which it remembers. All the way left is none.
    private func smooth(_ amount: Int, _ width: CGFloat) -> some View {
        HStack(spacing: 5) {
            Text("Smooth").font(face(10, .bold)).opacity(0.65).fixedSize()
            slider("Smooth", width, Double(amount) / 10, amount == 0 ? "Off" : "\(amount) of 10") { desk.backend.send(.setSmoothing(Int(($0 * 10).rounded()))) }
        }
        .help("Calms the spectrum's trace. All the way left is off")
    }

    /// The handle shows where it stands even at either end.
    private func slider(_ name: String, _ width: CGFloat, _ value: Double, _ text: String, _ set: @escaping (Double) -> Void) -> some View {
        let knob: CGFloat = 14, travel = width - knob, x = travel * min(max(value, 0), 1)
        return ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.22)).frame(height: 6)
            Capsule().fill(.white.opacity(0.6)).frame(width: x + knob / 2, height: 6)
            Circle().fill(.white).frame(width: knob, height: knob).offset(x: x)
        }
        .frame(width: width, height: 20).contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0).onChanged { set(min(max(($0.location.x - knob / 2) / travel, 0), 1)) })
        .accessibilityElement().accessibilityLabel(name).accessibilityValue(text)
        .accessibilityAdjustableAction { set(min(max(value + ($0 == .increment ? 0.1 : -0.1), 0), 1)) }
    }

    /// Right, or plus, lifts the noise up the card.
    private func noiseFloor(_ floor: Double, _ slide: CGFloat, buttons: Bool = true) -> some View {
        let r = GlassDesk.floors, width = r.upperBound - r.lowerBound, value = min(max((r.upperBound - floor) / width, 0), 1)
        return HStack(spacing: 5) {
            Text("Noise floor").font(face(10, .bold)).opacity(0.65).fixedSize()
            if buttons { Chip(title: "\u{2212}", on: false) { desk.setSpectrumFloor(floor + 3) }.fixedSize().accessibilityLabel("Lower the noise floor") }
            slider("Noise floor", slide, value, "\(Int(value * 100))%") { desk.setSpectrumFloor(r.upperBound - $0 * width) }
            if buttons { Chip(title: "+", on: false) { desk.setSpectrumFloor(floor - 3) }.fixedSize().accessibilityLabel("Raise the noise floor") }
        }
    }
}

/// Gives a spectrum view the shared bridge, and stops its pulls while the radio is off or its window is hidden.
struct LiveSpectrum: ViewModifier {
    @Environment(GlassDesk.self) private var desk
    var receiver = ReceiverID.main
    func body(content: Content) -> some View {
        let bridge = receiver == .sub ? desk.subSpectrum : desk.spectrum
        content
            .environment(bridge)
            .onChange(of: desk.showsSub, initial: true) { desk.watchWindows() }
            .onChange(of: desk.backend.snapshot.connection.phase == .streaming, initial: true) { _, on in
                bridge.setStreaming(on)
            }
            .onChange(of: desk.display.view(for: receiver), initial: true) { _, d in bridge.apply(d) }
    }
}

// MARK: Transmit

/// Red only while the radio reports it is on air, as in the console.
struct TransmitButtons: View {
    @Environment(GlassDesk.self) private var desk
    /// The strip has room for MOX and Tune only.
    var showsTwoTone = false
    /// A press on the strip, which has no room for words, was refused: they come up beside it.
    @State private var refused = false
    var body: some View {
        let mox = MOXPresentation(state: desk.backend.snapshot.transmit.state)
        let why = showsTwoTone ? nil : desk.notSending
        HStack(spacing: 5) {
            // Read with the snapshot, which changes whenever the radio is keyed.
            let twoTone = mox.isLit && desk.stream?.bool("twoToneEnabled") == true
            let tune = mox.isLit && desk.stream?.bool("tuneEnabled") == true
            // The strip has no room for the frequency, so an amber edge says that it is out of the band.
            let s = desk.backend.snapshot, outside = s.repeater.warnsOutside(split: s.main.splitTx)
            big(mox.label, onAir: mox.isLit) { press(.mox) }
                .overlay { if outside { RoundedRectangle(cornerRadius: 9).strokeBorder(OverloadLamp.amber, lineWidth: 2).allowsHitTesting(false) } }
                // And a red one, that a click or the pointer has more to say.
                .overlay { if why != nil { RoundedRectangle(cornerRadius: 7).strokeBorder(P.txFill, lineWidth: 2).padding(outside ? 2 : 0).allowsHitTesting(false) } }
                .help([why, outside ? "This would transmit out of the band" : nil].compactMap(\.self).joined(separator: "\n"))
                .accessibilityHint(why ?? "")
                .popover(isPresented: Binding(get: { refused && why != nil }, set: { if !$0 { refused = false } }), arrowEdge: .bottom) {
                    Text(why ?? "").font(glassFont(12, .bold)).fixedSize(horizontal: false, vertical: true).frame(width: 230, alignment: .leading).padding(12)
                }
                // Or it would come up by itself with the next reason.
                .onChange(of: why) { if $1 == nil { refused = false } }
            big("TUNE", onAir: tune) { press(.tune) }
            if showsTwoTone {
                big("2-TONE", onAir: twoTone) { desk.backend.send(.transmitPress(.twoTone)) }
                    .help(twoTone ? "Stop the 2-tone test" : "Transmit a 2-tone test (needs TX on)")
            }
        }
    }
    /// The engine answers before this returns.
    private func press(_ key: TransmitPress) {
        desk.backend.send(.transmitPress(key))
        refused = !showsTwoTone && desk.notSending != nil
    }
    private func big(_ title: String, onAir: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(face(12)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity).frame(height: 26)
                .background(onAir ? AnyShapeStyle(P.txFill) : AnyShapeStyle(.white.opacity(0.14)), in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.2)))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct TransmitFace: View {
    @Environment(GlassDesk.self) private var desk
    @Environment(\.cardWidth) private var width
    var body: some View {
        let t = desk.backend.snapshot.transmit, repeater = desk.backend.snapshot.repeater, fm = repeater.offered || repeater.on
        let split = desk.backend.snapshot.main.splitTx, why = desk.notSending ?? t.inhibited
        VStack(spacing: fm ? 5 : 6) {
            HStack(spacing: 5) {
                TransmitButtons(showsTwoTone: true)
                Chip(title: t.txLive ? "TX on" : "TX off", on: t.txLive) { desk.backend.send(.setConsoleTxLive(!t.txLive)) }
                    .help("TX off blocks everything Lyra controls, including the foot switch and KEY jack")
            }
            VoiceSwitch()
            if fm { RepeaterRow() }
            if why == nil {
                TransmitLine(repeater: repeater, fm: fm, split: split,
                             power: t.state == .onAir ? (t.fwdPowerW.map { String(format: "%.1f W", $0) } ?? "On air") + (t.swr.map { String(format: "   SWR %.1f", $0) } ?? "") : nil)
            }
            // Why it won't transmit comes and goes as a button is pressed, so the buttons must not move for it. It gets
            // the line's place where there is one without it, else half the bars' on a narrow card, and what is free
            // under them on a wide one.
            let line = why.map { TransmitProblem(why: $0, repeater: repeater, fm: fm, split: split) }
            let inLine = fm || repeater.note != nil || repeater.warnsOutside(split: split)
            if inLine, let line { Color.clear.frame(height: 13).overlay { line.frame(height: 23) } }
            if fm || width >= 480 {
                HStack(spacing: 14) { drive; tune }
                    .overlay(alignment: .top) { if !inLine, let line { line.frame(height: 24, alignment: .top).offset(y: 31) } }
            } else {
                let bars = VStack(spacing: 6) { drive; tune }
                if !inLine, let line {
                    bars.hidden().overlay { VStack(spacing: 4) { line.frame(maxHeight: .infinity); HStack(spacing: 14) { drive; tune } } }
                } else {
                    bars
                }
            }
        }
    }
    private var drive: some View {
        let pct = desk.backend.snapshot.transmit.drivePct
        return Bar(title: "Drive", text: "\(pct)%", value: Double(pct) / 100) { desk.backend.send(.setDrive(Int(($0 * 100).rounded()))) }
    }
    private var tune: some View {
        let pct = desk.backend.snapshot.transmit.tunePct
        return Bar(title: "Tune", text: "\(pct)%", value: Double(pct) / 100) { desk.backend.send(.setTunePower(Int(($0 * 100).rounded()))) }
    }
}

/// The voices to transmit with, the one in use lit. Each sets the mic, EQ, compression and TX width.
struct VoiceSwitch: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let s = desk.backend.snapshot.session
        if !s.voices.isEmpty {
            let onAir = MOXPresentation(state: desk.backend.snapshot.transmit.state).isLit
            HStack(spacing: 5) {
                Text("Voice").font(face(10, .bold)).opacity(0.65)
                ForEach(s.voices, id: \.self) { name in
                    let on = name == s.profileName
                    Chip(title: on && s.profileModified ? name + " (changed)" : name, on: on, fill: true) { desk.backend.send(.loadProfile(name)) }
                        .help(on && s.profileModified ? "You've changed the sound since picking \(name). Click to put it back" : "Transmit with the \(name) voice")
                        .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .disabled(onAir).opacity(onAir ? 0.5 : 1)
        }
    }
}

/// A labelled slider.
struct Bar: View {
    let title: String, text: String, value: Double
    let set: (Double) -> Void
    var body: some View {
        VStack(spacing: 3) {
            HStack { Text(title).opacity(0.65); Spacer(); Text(text).monospacedDigit() }.font(face(10, .bold))
            GeometryReader { g in
                Capsule().fill(.white.opacity(0.13))
                    .overlay(alignment: .leading) { Capsule().fill(.white.opacity(0.6)).frame(width: max(8, g.size.width * min(max(value, 0), 1))) }
                    .frame(height: 8).frame(maxHeight: .infinity).contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { set(min(max($0.location.x / g.size.width, 0), 1)) })
            }
            .frame(height: 12)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(text)
        .accessibilityAdjustableAction { set(min(max(value + ($0 == .increment ? 0.05 : -0.05), 0), 1)) }
    }
}

// MARK: Levels

struct LevelsFace: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let s = desk.backend.snapshot, a = s.audio
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                fader("Vol", "\(Int((a.volume * 100).rounded()))", a.volume) { desk.backend.send(.setVolume(.main, $0)) }
                fader("AF", "\(Int(a.afGainDb.rounded()))", a.afGainDb / 40) { desk.backend.send(.setAFGain(($0 * 40).rounded())) }
                fader("Mic", "\(Int(s.transmit.micGainDb.rounded()))", (s.transmit.micGainDb + 40) / 50) { desk.backend.send(.setMicGain(($0 * 50 - 40).rounded())) }
                fader("Mon", "\(Int((a.monLevel * 100).rounded()))", a.monLevel) { desk.backend.send(.setMonitorLevel($0)) }
            }
            Chip(title: "Mute", on: a.muted, fill: true) { desk.backend.send(.setMute(.main, !a.muted)) }
        }
    }
    private func fader(_ title: String, _ text: String, _ value: Double, _ set: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 3) {
            Text(text).font(face(10)).monospacedDigit()
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.1))
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(desk.scheme.levelFill).frame(height: g.size.height * min(max(value, 0), 1))
                    }
                    .clipShape(.rect(cornerRadius: 8)).contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).onChanged { set(min(max(1 - $0.location.y / g.size.height, 0), 1)) })
            }
            if title == "Mic", let settings = desk.settings {
                Menu { MicMenuItems(store: settings) } label: {
                    HStack(spacing: 2) { Text("Mic"); Image(systemName: "chevron.down").imageScale(.small) }
                        .font(face(9, .bold)).opacity(0.65).contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Choose the microphone")
            } else {
                Text(title).font(face(9, .bold)).opacity(0.65)
            }
        }
        .accessibilityElement(children: title == "Mic" ? .contain : .ignore).accessibilityLabel(title).accessibilityValue(text)
        .accessibilityAdjustableAction { set(min(max(value + ($0 == .increment ? 0.05 : -0.05), 0), 1)) }
    }
}

// MARK: DSP and receiver

struct DSPFace: View {
    @Environment(GlassDesk.self) private var desk
    /// The button whose settings are open.
    @State private var settings: String?
    @Environment(\.cardWidth) private var width
    var body: some View {
        let toggles = desk.backend.snapshot.dsp.toggles
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: width < 540 ? 5 : max(5, toggles.count)), spacing: 5) {
            ForEach(toggles) { t in
                Button { if let f = DSPFunction(rawValue: t.id) { desk.backend.send(.setDSP(f, !t.isOn)) } } label: {
                    Text(t.label).font(face(12)).frame(maxWidth: .infinity).frame(height: 48)
                        .foregroundStyle(t.isOn ? .black : .white)
                        .background(t.isOn ? AnyShapeStyle(lit) : AnyShapeStyle(.white.opacity(0.1)), in: .rect(cornerRadius: 11))
                        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.14)))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .overlay { RightClickCapture { settings = t.id } }
                .popover(isPresented: Binding(get: { settings == t.id }, set: { if !$0, settings == t.id { settings = nil } }), arrowEdge: .bottom) {
                    if let f = DSPFunction(rawValue: t.id) { DSPSettings(function: f).environment(desk) }
                }
                .accessibilityAction(named: "Settings") { settings = t.id }
                .help("Right-click for settings")
            }
        }
    }
}

struct ReceiverFace: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let s = desk.backend.snapshot, r = s.frontEnd.lnaRange, width = Double(r.upperBound - r.lowerBound)
        let agc = s.dsp.agcThresholdDbfs ?? -160
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Bar(title: "LNA gain", text: String(format: "%+d dB", s.frontEnd.lnaDb), value: Double(s.frontEnd.lnaDb - r.lowerBound) / width) {
                    desk.backend.send(.setLNA(r.lowerBound + Int(($0 * width).rounded())))
                }
                Bar(title: "AGC level", text: "\(Int(agc)) dB", value: (agc + 160) / 162) { desk.backend.send(.setAGCThreshold(($0 * 162 - 160).rounded())) }
            }
            row("AGC") { ForEach(AGCMode.allCases, id: \.self) { m in Chip(title: m.rawValue, on: s.main.agc == m, fill: true) { desk.backend.send(.setAGC(m)) } } }
        }
    }
    private func row<V: View>(_ title: String, @ViewBuilder _ chips: () -> V) -> some View {
        HStack(spacing: 4) { Text(title).font(face(10, .bold)).opacity(0.65).frame(width: 32, alignment: .leading); chips() }
    }
}

// MARK: CW keyer and station

struct KeyerFace: View {
    @Environment(GlassDesk.self) private var desk
    @Environment(\.cardWidth) private var width
    var body: some View {
        let k = desk.keyer
        let clips = Array(k.clips.prefix(width < 640 ? 6 : 12))
        VStack(spacing: 6) {
            if clips.isEmpty {
                Text(k.kind == .cw ? "No CW macros yet" : "No voice clips yet").font(face(11, .bold)).opacity(0.65)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: width < 640 ? 3 : 6), spacing: 5) {
                ForEach(clips) { clip in
                    Button { k.press(clip) } label: {
                        HStack(spacing: 5) {
                            Text(clip.key).opacity(0.55); Text(clip.name).lineLimit(2).minimumScaleFactor(0.9); Spacer(minLength: 0)
                        }
                        .font(face(11)).padding(.horizontal, 8).frame(height: 32)
                        .foregroundStyle(clip.active ? .black : .white)
                        .background(clip.active ? AnyShapeStyle(lit) : AnyShapeStyle(.white.opacity(0.1)), in: .rect(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.14)))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).help(clip.detail)
                }
            }
            HStack(spacing: 5) {
                // For a few seconds, in the speed's place, so that nothing else moves.
                if let why = k.problem {
                    WholeText { Text(why) }.foregroundStyle(P.txFill).help(why)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 26).padding(.vertical, -2.5)
                } else {
                    Text("Speed").font(face(10, .bold)).opacity(0.65)
                    Chip(title: "\u{2212}", on: false) { k.nudgeWpm(-1) }
                    Text("\(k.wpm) wpm").font(face(12)).monospacedDigit()
                    Chip(title: "+", on: false) { k.nudgeWpm(1) }
                }
                if k.problem == nil { Spacer() }
                Chip(title: "Edit", on: false) { desk.show(k.kind == .cw ? .cwconsole : .voicekeyer) }.fixedSize()
                    .help(k.kind == .cw ? "Open the CW Console, to edit the macros" : "Open the Voice Keyer, to record and name clips")
                Chip(title: "Stop", on: false) { k.stop() }.fixedSize()
            }
        }
        .background { KeyerStopWatch() }
    }
}

/// Has the keyer say so when the engine stops it in the middle of what is being sent. It is a view of its own, so that
/// the card isn't drawn again with every reading of the radio.
private struct KeyerStopWatch: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        Color.clear.onChange(of: desk.backend.snapshot.transmit.cwStopText) { if $1 != nil { desk.keyer.tell() } }
    }
}

struct StationFace: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let s = desk.backend.snapshot, p = s.propagation, open = p.bands.filter { $0.quality == .good }.map(\.band)
        VStack(spacing: 6) {
            HStack(spacing: 5) { tile("SFI", p.sfi); tile("A", p.aIndex); tile("K", p.kIndex) }
            line("Radio", desk.connectionLabel)
            line("Temperature", s.telemetry.temperatureC.map { String(format: "%.1f \u{00B0}C", $0) } ?? "\u{2014}")
            line("Bands open", open.isEmpty ? "\u{2014}" : open.joined(separator: " "))
        }
    }
    /// Negative until the solar report has loaded.
    private func tile(_ title: String, _ value: Int) -> some View {
        VStack(spacing: 0) { Text(value < 0 ? "\u{2014}" : "\(value)").font(face(17)).monospacedDigit(); Text(title).font(face(9, .bold)).opacity(0.65) }
            .frame(maxWidth: .infinity).frame(height: 40).background(.white.opacity(0.09), in: .rect(cornerRadius: 9))
    }
    private func line(_ title: String, _ value: String) -> some View {
        HStack { Text(title).opacity(0.65); Spacer(); Text(value).monospacedDigit() }.font(face(10, .bold)).lineLimit(1)
    }
}

// MARK: Frequency and filter

/// The Split button. VFO B may still be on another band, so it is always put near what is heard.
@MainActor enum SplitSetup {
    /// The same distances as a spot that only says "UP" (src/SpotSplit.h). Digital modes start on the same frequency.
    static func transmitHz(from hz: Int64, mode: RadioMode) -> Int64 {
        let up: Int64 = switch mode {
        case .cwu, .cwl: 1000
        case .digu, .digl: 0
        default: 5000
        }
        let band = { (hz: Int64) in BandHelper.band(khz: LogFrequency.khz(hz: hz)) }
        return band(hz + up) == band(hz) ? hz + up : hz
    }

    static func toggle(_ backend: any RadioBackend) {
        let s = backend.snapshot
        guard s.transmit.state == .idle else { return }
        if s.main.splitTx { backend.send(.setSplit(false)); return }
        backend.send(.startSplit(txHz: transmitHz(from: s.main.frequencyHz, mode: s.main.mode)))
    }
}

struct FrequencyFace: View {
    @Environment(GlassDesk.self) private var desk
    /// The step buttons move the transmit frequency while split is on.
    @State private var tunesTx = false
    private var canSplit: Bool {
        let s = desk.backend.snapshot
        return s.transmit.state == .idle && (s.main.splitTx || !s.session.vfoLocked)
    }
    var body: some View {
        let rx = desk.backend.snapshot.main
        let hz = rx.frequencyHz
        let shown = Self.digits(hz)
        HStack(alignment: .bottom, spacing: 5) {
            VStack(alignment: .leading, spacing: 5) {
                // Split must be seen: the radio transmits somewhere else than it listens.
                if rx.splitTx {
                    let tx = Self.digits(desk.backend.snapshot.sub.frequencyHz)
                    Chip(title: "TX \(tx)", on: tunesTx) { tunesTx.toggle() }
                        .help("Where you transmit. Click it, and the buttons below move it instead of what you hear")
                        .accessibilityLabel("Transmitting on \(tx). Buttons move \(tunesTx ? "transmit" : "receive")")
                }
                // One line of text, so every digit shrinks alike when a frequency is long.
                Text("\(Text(shown.dropLast(3)).font(big(rx.splitTx ? 52 : 68)))\(Text(shown.suffix(3)).font(big(rx.splitTx ? 38 : 50)).foregroundStyle(.primary.opacity(0.85)))")
                    .monospacedDigit().contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("\(shown) megahertz")
                    .modifier(PicksVFO(id: .main))
                HStack(spacing: 4) {
                    ForEach([-1000, -100, -10, 10, 100, 1000], id: \.self) { step in
                        Chip(title: abs(step) == 1000 ? (step < 0 ? "\u{2212}1k" : "+1k")
                                   : (step < 0 ? "\u{2212}\(-step)" : "+\(step)"), on: false, fill: true) {
                            withAnimation(.snappy) { desk.backend.send(.tune(tunesTx && rx.splitTx ? .sub : .main, deltaHz: Int64(step))) }
                        }
                    }
                }
            }
            .onChange(of: rx.splitTx) { tunesTx = false }
            VStack(spacing: 5) {
                Chip(title: "Lock", on: desk.backend.snapshot.session.vfoLocked, fill: true) {
                    desk.backend.send(.setVFOLock(!desk.backend.snapshot.session.vfoLocked))
                }
                Chip(title: "Split", on: rx.splitTx, fill: true) { SplitSetup.toggle(desk.backend) }
                    .disabled(!canSplit).opacity(canSplit ? 1 : 0.45)
                    .help(rx.splitTx ? "Transmit where you listen again" : "Transmit on another frequency: 1 kHz up on CW, 5 kHz up on voice")
                Chip(title: "RIT", on: rx.ritEnabled, fill: true) { desk.backend.send(.setRIT(!rx.ritEnabled)) }
            }
            .frame(width: 42)
        }
    }
    static func digits(_ hz: Int64) -> String {
        String(format: "%lld.%03lld.%03lld", hz / 1_000_000, hz / 1000 % 1000, hz % 1000)
    }
    private func big(_ s: CGFloat) -> Font { .system(size: s, weight: .heavy, design: .rounded) }
}

struct FilterFace: View {
    @Environment(GlassDesk.self) private var desk
    @State private var startHz: Int?
    /// Which filter the bar and buttons set.
    @State private var setsTx = false
    var body: some View {
        let rx = desk.backend.snapshot.main
        let cw = rx.mode == .cwu || rx.mode == .cwl
        // A sideband signal is as wide as its audio. On CW and FM something else sets it.
        let tx = setsTx && !cw && rx.mode != .fm, hz = tx ? desk.backend.snapshot.filter.txBandwidthHz : rx.filterHz
        let scale = FilterScale(mode: tx ? .usb : rx.mode), widest = scale.widest, step = scale.step
        // Locked, the receive width is the transmit width too.
        let locked = desk.backend.snapshot.filter.bwLocked && !cw && rx.mode != .fm, least = tx || locked ? RadioSnapshot.leastTxWidthHz : 50
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(hz)").font(.system(size: 25, weight: .heavy, design: .rounded))
                    .monospacedDigit().contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.55)
                Text("Hz").font(.system(size: 11, weight: .heavy, design: .rounded))
                Spacer(minLength: 2)
                if !cw && rx.mode != .fm {
                    Chip(title: "RX", on: !tx) { setsTx = false }.help("Set how wide you hear")
                    WidthLock()
                    Chip(title: "TX", on: tx) { setsTx = true }.help("Set how wide you transmit")
                }
            }
            GeometryReader { g in
                let width = max(10, g.size.width * min(CGFloat(hz) / CGFloat(widest), 1))
                ZStack {
                    RoundedRectangle(cornerRadius: 7).fill(.black.opacity(0.4))
                    RoundedRectangle(cornerRadius: 5).fill(desk.scheme.levelFill).frame(width: width)
                        .overlay { HStack { handle; Spacer(minLength: 0); handle } }
                    Rectangle().fill(.white.opacity(0.9)).frame(width: 2)
                }
                .contentShape(.rect)
                .pointerStyle(.columnResize)
                // Pull either side outward to widen the filter, inward to narrow it.
                .gesture(DragGesture(minimumDistance: 1).onChanged { v in
                    let start = startHz ?? hz
                    startHz = start
                    let out = v.startLocation.x >= g.size.width / 2 ? v.translation.width : -v.translation.width
                    set(scale.width(from: start, out: out, span: g.size.width, least: least), tx: tx)
                }.onEnded { _ in startHz = nil })
                .accessibilityElement().accessibilityLabel(tx ? "Transmit width" : "Filter width").accessibilityValue("\(hz) Hz")
                .accessibilityAdjustableAction { set(min(max(hz + ($0 == .increment ? step : -step), least), widest), tx: tx) }
            }
            .frame(height: 34)
            HStack(spacing: 4) {
                ForEach(scale.widths, id: \.self) { w in
                    Chip(title: FilterScale.label(w), on: w == hz, fill: true) {
                        withAnimation(.snappy) { set(w, tx: tx) }
                    }
                }
            }
        }
    }
    private func set(_ hz: Int, tx: Bool) { desk.backend.send(tx ? .setTxBandwidth(hz) : .setFilter(.main, hz: hz)) }
    private var handle: some View { Capsule().fill(.white.opacity(0.8)).frame(width: 3, height: 18).padding(.horizontal, 2) }
}

// MARK: Logbook panels

/// One of the logbook's panels as a card. Its letters follow the card's size, but never get too small to read.
struct PanelFace: View {
    @Environment(GlassDesk.self) private var desk
    let id: CardID
    /// The least width the panel can be squeezed to, once it has been.
    @State private var needed: CGFloat = 0
    var body: some View {
        switch (desk.logbook, id.panel) {
        case (.success(let services), let panel?):
            GeometryReader { g in
                // The rotor's dial fits any card, so its letters stay the same size.
                let fluid = id == .devices && services.devices.showsOnlyRotor
                let scale = fluid ? CardFit.panelScale : CardFit.letters(in: g.size, least: panel.minSize)
                let height = g.size.height / scale, need = fluid ? 0 : id == .awards ? panel.minSize.height - 34 : 200
                // The panels scroll what does not fit by themselves, all but Awards. A very short card scrolls the whole panel.
                let room = g.size.width / scale - (height < need ? scrollBarWidth : 0), wide = needed > room + 1
                ScrollView(wide ? [.horizontal, .vertical] : .vertical) {
                    panel.view(services)
                        .environment(\.loggerHostTitle, id.title)
                        .environment(\.openSettingsPage) { desk.openSettings?($0) }
                        .modifier(Needs(width: room, needed: $needed))
                        .frame(width: max(room, needed), height: max(height, need))
                }
                .scrollDisabled(height >= need && !wide).scrollIndicators(height >= need && !wide ? .never : .automatic)
                    .frame(width: g.size.width / scale, height: height)
                    .scaleEffect(scale, anchor: .topLeading)
            }
            .clipped()
        case (.failure(let error), _):
            Text(error.localizedDescription).font(face(11, .bold)).opacity(0.7).multilineTextAlignment(.center)
        default: EmptyView()
        }
    }
}

// MARK: Log

/// A quick contact: call, reports, Log. The View menu has the full form and everything else.
struct LogFace: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        switch desk.logbook {
        case .success(let services): QuickLog(model: services.logEntry) { desk.show(.logentry) }
        case .failure(let error): message(error.localizedDescription)
        case nil: message("The logbook needs the real radio")
        }
    }
    private func message(_ text: String) -> some View {
        Text(text).font(face(11, .bold)).opacity(0.7).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct QuickLog: View {
    @Bindable var model: LogEntryModel
    let openForm: () -> Void
    /// The box being typed in, by its label.
    @FocusState private var typing: String?

    var body: some View {
        GeometryReader { g in
            // The letters stay the same size: a small card drops the note and stacks what is left.
            let wide = g.size.width >= 270, room = g.size.height
            Group {
                if wide {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) { call; sent.frame(width: 72); received.frame(width: 72) }
                        if room >= 96 { status }
                        if room >= 72 { HStack(spacing: 6) { logChip; clearChip; formChip } }
                    }
                } else if room >= 120 {
                    VStack(alignment: .leading, spacing: 6) {
                        call
                        HStack(spacing: 6) { sent; received }
                        if room >= 144 { status }
                        HStack(spacing: 6) { logChip; clearChip }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        call
                        if room >= 72 { HStack(spacing: 6) { logChip; clearChip } }
                    }
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .onChange(of: model.radio.reading) { model.radioChanged() }
        // From any of the boxes. What is being sent stops first, and then the entry stays.
        .onKeyPress(.escape) {
            if !NativePanels.shared.stopSending() { model.clear() }
            return .handled
        }
    }

    private var call: some View { box("Call", 20, Binding(get: { model.call }, set: { model.type(call: $0) })) }
    private var sent: some View { box("Sent", 15, Binding(get: { model.rstSent }, set: { model.setReport(sent: $0) })) }
    private var received: some View { box("Rcvd", 15, Binding(get: { model.rstRcvd }, set: { model.setReport(received: $0) })) }
    private var status: some View { Text(note).font(face(10, .bold)).opacity(0.75).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
    private var logChip: some View {
        Chip(title: model.isLogging ? "Logging" : "Log contact", on: canLog, fill: true) { Task { await model.log() } }.disabled(!canLog)
    }
    private var clearChip: some View { Chip(title: "Clear", on: false) { model.clear() } }
    private var formChip: some View { Chip(title: "Full form", on: false, action: openForm) }

    private var canLog: Bool { !model.call.isEmpty && !model.isLogging }

    /// The one thing worth knowing now: trouble, a repeat, who it is, or the last contact.
    private var note: String {
        if let p = model.problem ?? model.duplicateWarning { return p }
        if model.isLookingUp, model.info == nil { return "Looking up \(model.call)\u{2026}" }
        if !model.call.isEmpty {
            return [model.fields.name, model.fields.country, model.pathText ?? ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        }
        guard let q = model.lastLogged else { return "On \(model.band) \(model.mode.submode ?? model.mode.mode)" }
        return "Logged \(q.callsign) on \(q.band) at \(UtcTime.hhmm(q.qsoDate)) UTC"
    }

    private func box(_ label: String, _ size: CGFloat, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(face(8, .bold)).opacity(0.6).accessibilityHidden(true)
            TextField(label, text: text, prompt: Text(verbatim: "")).textFieldStyle(.plain).labelsHidden()
                .textBoxFont(size, .heavy).autocorrectionDisabled()
                .focused($typing, equals: label)
                .onSubmit { Task { await model.submit() } }
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(LoggerStyle.textBox, in: .rect(cornerRadius: 8))
        .overlay(TextBoxOutline(focused: typing == label, radius: 8))
    }
}
