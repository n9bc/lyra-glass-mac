// Lyra Glass: how the spectrum is tuned and shown (step, exact tuning, peaks, CTUN, listening and zoom), which VFO the arrow
// keys tune, VFO B's filter and the RX/TX width lock. The rules are in Observatory/Console/TuningAids.swift.
import SwiftUI

// MARK: Spectrum controls

/// The Spectrum card's own controls. The zoom buttons fold into a menu, and then the menus into one, as the card narrows.
struct TuningControls: View {
    enum Room: CaseIterable { case full, less, least }
    @Environment(GlassDesk.self) private var desk
    let room: Room

    var body: some View {
        let d = desk.display
        HStack(spacing: 4) {
            if room == .least {
                menu("Tuning") {
                    Menu("Step") { steps(d) }
                    Menu("Peak Hold") { peaks(d) }
                    Menu("Zoom") { zooms(d) }
                    Toggle("Listen Under the Pointer", isOn: Binding(get: { desk.hoverListen }, set: { desk.hoverListen = $0 }))
                }
            } else {
                menu("Step \(step(d)) Hz") { steps(d) }
                    .help(d.exactTuning ? "How far the wheel tunes. Clicks land on whole 100 Hz" : "How far the wheel tunes, and where a click lands")
                menu("Peak \(DisplayToolbarView.peakLabel(d.peakHold))") { peaks(d) }.help("Keep the highest level seen on the spectrum")
            }
            ctun
            if room != .least { listen }
            if room == .less { menu("Zoom \(Self.zoom(d.zoom))") { zooms(d) } }
            if room == .full {
                Text("Zoom").font(glassFont(10, .bold)).opacity(0.7).fixedSize()
                ForEach(DisplayToolbarView.zoomSteps, id: \.self) { z in
                    Chip(title: z == 1 ? "Full" : "\(z)\u{00D7}", on: d.zoom == Double(z)) { send(.setZoom(Double(z))) }.fixedSize()
                }
            }
        }
    }

    /// While the band replays its spectrum is always held, and the radio's own can't be changed.
    private var ctun: some View {
        let s = desk.backend.snapshot.session, replaying = s.live != nil
        return Chip(title: "CTUN", on: s.ctunEnabled && !replaying) { send(.setCTUN(!s.ctunEnabled)) }.fixedSize()
            .disabled(replaying).opacity(replaying ? 0.45 : 1)
            .help(replaying ? "Go back to Live to change this"
                  : "Hold the spectrum still while you tune. Drag to move the VFO, or drag along the top edge to move the spectrum")
            .accessibilityLabel("Hold the spectrum still while tuning")
    }

    private var listen: some View {
        Chip(title: "Listen", on: desk.hoverListen) { desk.hoverListen.toggle() }.fixedSize()
            .help("Rest the pointer on a signal to hear it without tuning there. What you were listening to turns low meanwhile")
            .accessibilityLabel("Hover to listen").accessibilityAddTraits(desk.hoverListen ? .isSelected : [])
    }

    /// What the wheel really does: exact tuning keeps it from going finer than 100 Hz.
    private func step(_ d: DisplaySnapshot) -> Int { SpectrumGestureModel.effectiveStep(stepHz: d.wheelStepHz, round100: d.exactTuning) }

    @ViewBuilder private func steps(_ d: DisplaySnapshot) -> some View {
        ForEach([1, 10, 50, 100, 500, 1000], id: \.self) { hz in
            pick("\(hz) Hz", step(d) == hz, .setWheelStep(hz)).disabled(d.exactTuning && hz < 100)
        }
        Divider()
        pick("Exact Tuning (Whole 100 Hz)", d.exactTuning, .setExactTuning(!d.exactTuning))
    }

    @ViewBuilder private func peaks(_ d: DisplaySnapshot) -> some View {
        ForEach(DisplayToolbarView.peakOptions, id: \.self) { name in
            if let setting = DisplayToolbarView.peakSetting(option: name) { pick(name, d.peakHold == setting, .setPeakHold(setting)) }
        }
        Divider()
        // The spectrums keep the peaks themselves, so this isn't a radio command.
        Button("Clear") { desk.spectrum.clearPeaks(); desk.subSpectrum.clearPeaks() }.disabled(!DisplayToolbarView.canClearPeaks(d.peakHold))
    }

    private func zooms(_ d: DisplaySnapshot) -> some View {
        ForEach(DisplayToolbarView.zoomSteps, id: \.self) { z in pick(Self.zoom(Double(z)), d.zoom == Double(z), .setZoom(Double(z))) }
    }

    private static func zoom(_ z: Double) -> String { z == 1 ? "Full" : String(format: z == z.rounded() ? "%.0f\u{00D7}" : "%.1f\u{00D7}", z) }

    private func menu<V: View>(_ title: String, @ViewBuilder _ items: () -> V) -> some View {
        Menu(title, content: items).menuStyle(.button).controlSize(.small).font(glassFont(10, .bold)).fixedSize()
    }
    /// A menu line with a tick, which only ever shows what the radio reports.
    private func pick(_ title: String, _ on: Bool, _ command: RadioCommand) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: { _ in send(command) }))
    }
    private func send(_ c: RadioCommand) { desk.backend.send(c) }
}

// MARK: The VFO the keys tune

/// A click on a VFO's frequency gives it the arrow keys. It wears the accent while there are two to choose from.
struct PicksVFO: ViewModifier {
    @Environment(GlassDesk.self) private var desk
    let id: ReceiverID
    func body(content: Content) -> some View {
        let s = desk.backend.snapshot, choice = s.sub.enabled, chosen = choice && s.session.focused == id
        content
            .foregroundStyle(chosen ? AnyShapeStyle(lit) : AnyShapeStyle(.white))
            .contentShape(.rect)
            .onTapGesture(perform: pick)
            .help(!choice ? "" : !chosen ? "Click to use the arrow keys, band buttons and mode buttons on this one"
                  : id == .sub && s.main.splitTx ? "Split is on: the arrow keys and band buttons move the transmit frequency"
                  : "The arrow keys, band buttons and mode buttons work on this one")
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityAction(named: "Tune with the arrow keys", pick)
    }
    private func pick() {
        let s = desk.backend.snapshot
        guard s.sub.enabled, s.session.focused != id, let command = VFOCenterColumn.focusCommand(id, sub: s.sub) else { return }
        desk.backend.send(command)
    }
}

// MARK: Filters

/// VFO B's filter: the Filter card's picture on one line, with the usual widths in a menu.
struct SubFilter: View {
    @Environment(GlassDesk.self) private var desk
    @State private var startHz: Int?
    var body: some View {
        let sub = desk.backend.snapshot.sub, hz = sub.filterHz, scale = FilterScale(mode: sub.mode)
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Text("Filter 2").opacity(0.65)
                Spacer(minLength: 0)
                Menu { ForEach(scale.widths, id: \.self) { w in Button("\(w) Hz") { set(w) } } } label: {
                    HStack(spacing: 2) { Text("\(hz) Hz").monospacedDigit(); Image(systemName: "chevron.down").imageScale(.small) }.contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            .font(glassFont(10, .bold)).lineLimit(1)
            GeometryReader { g in
                ZStack {
                    RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.4))
                    RoundedRectangle(cornerRadius: 3).fill(desk.scheme.levelFill)
                        .frame(width: max(8, g.size.width * min(CGFloat(hz) / CGFloat(scale.widest), 1)))
                    Rectangle().fill(.white.opacity(0.9)).frame(width: 1.5)
                }
                .contentShape(.rect).pointerStyle(.columnResize)
                .gesture(DragGesture(minimumDistance: 1).onChanged { v in
                    let start = startHz ?? hz
                    startHz = start
                    let out = v.startLocation.x >= g.size.width / 2 ? v.translation.width : -v.translation.width
                    set(scale.width(from: start, out: out, span: g.size.width, least: 50))
                }.onEnded { _ in startHz = nil })
            }
            .frame(height: 12)
            .help("Pull either side to set how wide you hear VFO B")
            .accessibilityElement().accessibilityLabel("VFO B filter width").accessibilityValue("\(hz) Hz")
            .accessibilityAdjustableAction { set(min(max(hz + ($0 == .increment ? scale.step : -scale.step), 50), scale.widest)) }
        }
    }
    private func set(_ hz: Int) { desk.backend.send(.setFilter(.sub, hz: hz)) }
}

/// Keeps the transmit width the same as the receive width. Turning it on sets the transmit one.
struct WidthLock: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let s = desk.backend.snapshot, on = s.widthsLocked, replaying = s.session.live != nil
        Button { desk.backend.snapshot.widthLockPress.forEach(desk.backend.send) } label: {
            // Text, so that it lines up with the buttons beside it.
            Text(Image(systemName: "link")).font(glassFont(10.5)).lineLimit(1).fixedSize().padding(.horizontal, 4).padding(.vertical, 4)
                .foregroundStyle(on ? AnyShapeStyle(.black) : AnyShapeStyle(.foreground))
                .background(on ? AnyShapeStyle(lit) : AnyShapeStyle(.foreground.opacity(0.1)), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(on ? 0.4 : 0.12)))
                .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        // The filter shown then is the replay's, and the lock would copy the radio's own.
        .disabled(replaying).opacity(replaying ? 0.45 : 1)
        .help(replaying ? "Go back to Live to change this" : on ? "Set the two widths apart again"
              : s.filter.bwLocked ? "The widths differ in this mode. Click to make the transmit width match" : "Lock the transmit width to the receive width")
        .accessibilityLabel("Lock TX bandwidth to RX").accessibilityAddTraits(on ? .isSelected : [])
    }
}
