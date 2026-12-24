import AppKit
import SwiftUI

/// A parametric equaliser panel: the summed response with draggable band nodes over a live
/// analyzer, a tile per band, and an inspector for the selected band's exact values. Serves the RX
/// EQ (and later the TX EQ); the side only changes the title, the bypass modes and the analyzer
/// scale.
struct EqPanelView: View {
    let model: EqPanelModel

    /// One colour per band, the Qt panel's spread, readable on the dark graph.
    nonisolated static let bandColors: [Color] = [
        "#FF4D4D", "#FF8C3C", "#FFD23C", "#B6FF4D", "#4DFF7A",
        "#3CFFD2", "#3CC8FF", "#6C8CFF", "#A96CFF", "#FF6CF0",
    ].map { Color(hex: $0) }

    nonisolated static func color(_ band: Int) -> Color {
        LyraDS.Palette.schemed(bandColors[((band % bandColors.count) + bandColors.count) % bandColors.count])
    }

    var body: some View {
        if let state = model.state {
            VStack(alignment: .leading, spacing: 10) {
                EqPanelHeader(model: model, state: state)
                EqGraphView(model: model, state: state)
                    .frame(minHeight: 220)
                    .opacity(state.bypass ? 0.45 : 1)
                EqBandTiles(model: model, state: state)
                EqBandInspector(model: model, state: state)
            }
            .padding(14)
        } else {
            VStack(spacing: 6) {
                Text("\(model.side.title) is not available")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LyraDS.Palette.textPrimary)
                Text("The engine has not built this equaliser.")
                    .font(.system(size: 11))
                    .foregroundStyle(LyraDS.Palette.textMuted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Header

private struct EqPanelHeader: View {
    let model: EqPanelModel
    let state: EqState

    var body: some View {
        HStack(spacing: 10) {
            Text(model.side.title.uppercased())
                .font(.system(size: 12, weight: .semibold))
                .tracking(0.99)
                .foregroundStyle(LyraDS.Palette.cyan)
            Button(state.bypass ? "OFF" : "ON") { model.apply(.bypass(!state.bypass)) }
                .buttonStyle(ConsoleChipButtonStyle(state.bypass ? .plain : .on))
                .help(state.bypass ? "Switch the equaliser on" : "Bypass the equaliser")
            if model.bypassedByMode {
                Text("Bypassed in \(state.mode.uppercased())")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LyraDS.Palette.yellow)
                    .help("The engine runs \(state.mode.uppercased()) audio past the equaliser")
            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Text("Makeup")
                    .font(.system(size: 11))
                    .foregroundStyle(LyraDS.Palette.textMuted)
                SettingsNumberField("Makeup", value: Binding(
                    get: { state.makeupDb }, set: { model.apply(.makeup($0)) }),
                    range: EqLimits.makeupDb, step: 0.5, decimals: 1, suffix: "dB")
            }
            .help("Output trim after the bands")
            Divider().frame(height: 18)
            analyzerControls
            Divider().frame(height: 18)
            Button("Reset") {
                if SettingsDialogs.confirm("Reset all \(state.bands.count) bands?",
                                           "Every band goes back to its default, flat.",
                                           button: "Reset", destructive: true) {
                    model.apply(.resetAll)
                }
            }
            .buttonStyle(ConsoleChipButtonStyle(.plain))
            .help("Reset every band to its default (flat)")
        }
    }

    @ViewBuilder private var analyzerControls: some View {
        LyraSegmentedControl("Analyzer", selection: Binding(
            get: { state.analyzer }, set: { model.apply(.analyzer($0)) }),
            options: EqAnalyzerMode.allCases, title: { $0.title }, accent: LyraDS.Palette.cyan,
            help: "The analyzer behind the curve")
            .fixedSize()
        let analyzerOn = state.analyzer != .off
        Button("Acc") { model.apply(.accumulate(!state.accumulate)) }
            .buttonStyle(ConsoleChipButtonStyle(state.accumulate ? .on : .plain))
            .disabled(!analyzerOn)
            .help("Accumulate: a peak-hold line over the trace")
        Menu {
            ForEach(EqPeakDecay.menuOrder, id: \.self) { d in
                Button {
                    model.apply(.peakDecay(d))
                } label: {
                    if d == state.peakDecay { Label(d.title, systemImage: "checkmark") } else { Text(d.title) }
                }
            }
        } label: {
            Text(state.peakDecay == .hold ? "Hold" : state.peakDecay.title)
                .font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!analyzerOn || !state.accumulate)
        .help("How the peak-hold line falls back")
        Button("B/A") { model.apply(.beforeAfter(!state.beforeAfter)) }
            .buttonStyle(ConsoleChipButtonStyle(state.beforeAfter ? .on : .plain))
            .disabled(!analyzerOn)
            .help("Before/After: overlay the audio before the equaliser")
    }
}

// MARK: - Graph

private struct EqGraphView: View {
    let model: EqPanelModel
    let state: EqState

    @State private var dragBand: Int?
    @State private var hover: CGPoint?
    @State private var wheelRemainder = 0.0

    private static var grid: Color { LyraDS.Palette.schemed(Color(hex: "#2A3E4D"), .white.opacity(0.12)) }
    private static var gridMinor: Color { LyraDS.Palette.schemed(Color(hex: "#243A48"), .white.opacity(0.07)) }
    private static var gridZero: Color { LyraDS.Palette.schemed(Color(hex: "#36546A"), .white.opacity(0.25)) }
    private static var ground: Color { LyraDS.Palette.schemed(Color(hex: "#0E1924"), .black.opacity(0.3)) }
    private static var edge: Color { LyraDS.Palette.schemed(Color(hex: "#E0A030"), .white.opacity(0.6)) }
    /// How close a press must land to a node to grab it.
    private static let grabRadius: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let scale = model.scale
            ZStack(alignment: .topLeading) {
                Canvas { ctx, sz in
                    drawGrid(&ctx, sz, scale)
                    drawAnalyzer(&ctx, sz, scale)
                    drawCurve(&ctx, sz, scale)
                    drawNodes(&ctx, sz, scale)
                }
                if let hover {
                    readout(at: hover, size: size, scale: scale)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Self.ground))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Self.gridZero, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .gesture(dragGesture(size: size, scale: scale))
            .onContinuousHover { phase in
                if case .active(let p) = phase { hover = p } else { hover = nil }
            }
            .overlay(ScrollWheelCapture { dy in
                wheelRemainder += dy
                let notches = (wheelRemainder / 12).rounded(.towardZero)
                guard notches != 0 else { return }
                wheelRemainder -= notches * 12
                model.nudgeQ(band: state.selectedBand, notches: Int(notches))
            })
            .help("Drag a node to move its band; double-click a node to switch it off or on; "
                  + "scroll to change the selected band's width (Q)")
        }
    }

    // MARK: Interaction

    private func nodePoint(_ i: Int, _ size: CGSize, _ scale: EqGraphScale) -> CGPoint {
        let b = state.bands[i]
        let y = scale.y(forGain: model.nodeGain(i), height: size.height)
        return CGPoint(x: scale.x(forFreq: b.freqHz, width: size.width),
                       y: scale.clampNodeY(y, height: size.height))
    }

    private func nearestBand(to p: CGPoint, _ size: CGSize, _ scale: EqGraphScale) -> Int? {
        var best: (i: Int, d: CGFloat)?
        for i in state.bands.indices {
            let n = nodePoint(i, size, scale)
            let d = hypot(p.x - n.x, p.y - n.y)
            if d <= Self.grabRadius, d < (best?.d ?? .infinity) { best = (i, d) }
        }
        return best?.i
    }

    private func dragGesture(size: CGSize, scale: EqGraphScale) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if dragBand == nil {
                    guard let b = nearestBand(to: g.startLocation, size, scale) else { return }
                    dragBand = b
                    if state.selectedBand != b { model.apply(.select(b)) }
                    // A double-click on a node switches the band off or on.
                    if NSApp.currentEvent?.clickCount == 2 {
                        model.apply(.enabled(b, !state.bands[b].enabled))
                        dragBand = -1   // no drag from the second click
                    }
                    return
                }
                guard let b = dragBand, b >= 0, g.translation != .zero else { return }
                model.drag(band: b, toFreq: scale.freq(forX: g.location.x, width: size.width),
                           gain: scale.gain(forY: g.location.y, height: size.height))
            }
            .onEnded { _ in dragBand = nil }
    }

    private func readout(at p: CGPoint, size: CGSize, scale: EqGraphScale) -> some View {
        let f = scale.freq(forX: p.x, width: size.width)
        let g = scale.gain(forY: p.y, height: size.height)
        let text = "\(EqGraphScale.format(f)) Hz · \(g >= 0 ? "+" : "")\(String(format: "%.1f", g)) dB"
        return Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(LyraDS.Palette.textMuted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(LyraDS.Palette.void.opacity(0.7)))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(6)
            .allowsHitTesting(false)
    }

    // MARK: Drawing

    private func label(_ s: String, _ color: Color) -> Text {
        Text(s).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(color)
    }

    private func drawGrid(_ ctx: inout GraphicsContext, _ sz: CGSize, _ scale: EqGraphScale) {
        for f in scale.visibleGrid {
            let x = scale.x(forFreq: f, width: sz.width)
            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 14)); $0.addLine(to: CGPoint(x: x, y: sz.height)) },
                       with: .color(Self.grid), lineWidth: 1)
            ctx.draw(label(EqGraphScale.format(f), LyraDS.Palette.chipText),
                     at: CGPoint(x: x, y: 2), anchor: .top)
        }
        if scale.edgeHz > EqGraphScale.fMin, scale.edgeHz <= scale.fMax {
            let x = scale.x(forFreq: scale.edgeHz, width: sz.width)
            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 14)); $0.addLine(to: CGPoint(x: x, y: sz.height)) },
                       with: .color(Self.edge.opacity(0.8)),
                       style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            let tag = model.side == .rx ? "RX" : "TX"
            ctx.draw(label("\(tag) \(EqGraphScale.format(scale.edgeHz))", Self.edge),
                     // Under the grid's own labels, which it would run into near the edge.
                     at: CGPoint(x: x - 3, y: 15), anchor: .topTrailing)
        }
        for db in EqGraphScale.gainGrid {
            let y = scale.y(forGain: Double(db), height: sz.height)
            let color = db == 0 ? Self.gridZero : (db % 6 == 0 ? Self.grid : Self.gridMinor)
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: sz.width, y: y)) },
                       with: .color(color), lineWidth: 1)
            let text = db == 0 ? "0 dB" : "\(db > 0 ? "+" : "")\(db)"
            ctx.draw(label(text, db == 0 ? LyraDS.Palette.schemed(Color(hex: "#7FB8D4"), .white) : LyraDS.Palette.chipText),
                     at: CGPoint(x: 5, y: y - 2), anchor: .bottomLeading)
        }
    }

    /// A per-bin trace across the visible range (DC skipped).
    private func trace(_ bins: [Float], _ sz: CGSize, _ scale: EqGraphScale) -> (path: Path, lastX: CGFloat)? {
        let spec = model.spectrumScale
        let nyq = state.nyquistHz
        var path = Path()
        var started = false
        var lastX: CGFloat = 0
        for i in 1..<max(bins.count, 1) {
            let f = EqGraphScale.binFreq(i, count: bins.count, nyquist: nyq)
            if f < EqGraphScale.fMin { continue }
            if f > scale.fMax { break }
            let p = CGPoint(x: scale.x(forFreq: f, width: sz.width),
                            y: spec.y(forDb: Double(bins[i]), height: sz.height))
            if started { path.addLine(to: p) } else { path.move(to: p); started = true }
            lastX = p.x
        }
        return started ? (path, lastX) : nil
    }

    private func drawAnalyzer(_ ctx: inout GraphicsContext, _ sz: CGSize, _ scale: EqGraphScale) {
        let after = model.spectrumAfter
        guard state.analyzer != .off, after.count > 2 else { return }
        let before = model.spectrumBefore
        let held = state.accumulate ? model.peakAfter.levels : []
        let heldBefore = state.accumulate ? model.peakBefore.levels : []
        let cyan = LyraDS.Palette.schemed(Color(red: 60 / 255, green: 200 / 255, blue: 1))
        let spec = model.spectrumScale

        if state.analyzer == .spectrum {
            var pink = Path()
            var f = EqGraphScale.fMin
            var first = true
            while f <= scale.fMax {
                let p = CGPoint(x: scale.x(forFreq: f, width: sz.width),
                                y: spec.y(forDb: spec.pinkNoiseDb(at: f), height: sz.height))
                if first { pink.move(to: p); first = false } else { pink.addLine(to: p) }
                f *= 1.15
            }
            ctx.stroke(pink, with: .color(LyraDS.Palette.schemed(Color(red: 1, green: 120 / 255, blue: 200 / 255), .white).opacity(0.22)), lineWidth: 1)
            if let t = trace(after, sz, scale) {
                var fill = t.path
                // Close the fill down to the floor at both ends.
                fill.addLine(to: CGPoint(x: t.lastX, y: sz.height))
                let firstX = firstPointX(after, sz, scale)
                fill.addLine(to: CGPoint(x: firstX, y: sz.height))
                fill.closeSubpath()
                ctx.fill(fill, with: .color(cyan.opacity(0.16)))
                ctx.stroke(t.path, with: .color(LyraDS.Palette.schemed(Color(red: 90 / 255, green: 210 / 255, blue: 1)).opacity(0.85)), lineWidth: 1.5)
            }
            if !before.isEmpty, let t = trace(before, sz, scale) {
                ctx.stroke(t.path, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            }
            if !held.isEmpty, let t = trace(held, sz, scale) {
                ctx.stroke(t.path, with: .color(Color(red: 1, green: 70 / 255, blue: 70 / 255).opacity(0.95)), lineWidth: 1.5)
            }
            if !heldBefore.isEmpty, !before.isEmpty, let t = trace(heldBefore, sz, scale) {
                ctx.stroke(t.path, with: .color(.white.opacity(0.95)), lineWidth: 1.5)
            }
        } else {
            let nyq = state.nyquistHz
            for band in scale.rtaBands() {
                let x0 = scale.x(forFreq: band.lo, width: sz.width)
                let x1 = scale.x(forFreq: band.hi, width: sz.width)
                let gap = min(2, (x1 - x0) * 0.18)
                let bx = x0 + gap / 2
                let bw = max(1, x1 - x0 - gap)
                let level = { (bins: [Float]) in
                    spec.y(forDb: Double(EqGraphScale.bandMax(bins, lo: band.lo, hi: band.hi, nyquist: nyq)),
                           height: sz.height)
                }
                let ay = level(after)
                ctx.fill(Path(CGRect(x: bx, y: ay, width: bw, height: sz.height - ay)),
                         with: .color(cyan.opacity(0.5)))
                if !held.isEmpty {
                    ctx.fill(Path(CGRect(x: bx, y: level(held) - 1.5, width: bw, height: 1.5)),
                             with: .color(Color(red: 1, green: 70 / 255, blue: 70 / 255).opacity(0.95)))
                }
                if !before.isEmpty {
                    let py = level(before)
                    ctx.stroke(Path(CGRect(x: bx + 0.5, y: py + 0.5, width: max(1, bw - 1),
                                           height: max(0, sz.height - py - 1))),
                               with: .color(.white.opacity(0.9)), lineWidth: 1)
                    if !heldBefore.isEmpty {
                        ctx.fill(Path(CGRect(x: bx, y: level(heldBefore) - 1.5, width: bw, height: 1.5)),
                                 with: .color(.white.opacity(0.95)))
                    }
                }
            }
        }
    }

    private func firstPointX(_ bins: [Float], _ sz: CGSize, _ scale: EqGraphScale) -> CGFloat {
        for i in 1..<max(bins.count, 1) {
            let f = EqGraphScale.binFreq(i, count: bins.count, nyquist: state.nyquistHz)
            if f >= EqGraphScale.fMin { return scale.x(forFreq: f, width: sz.width) }
        }
        return 0
    }

    private func drawCurve(_ ctx: inout GraphicsContext, _ sz: CGSize, _ scale: EqGraphScale) {
        let freqs = model.responseFrequencies
        let gains = model.response
        guard freqs.count == gains.count, freqs.count > 1 else { return }
        var path = Path()
        for (i, f) in freqs.enumerated() {
            let p = CGPoint(x: scale.x(forFreq: f, width: sz.width),
                            y: scale.y(forGain: gains[i], height: sz.height))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        ctx.stroke(path, with: .color(LyraDS.Palette.schemed(Color(red: 120 / 255, green: 225 / 255, blue: 1)).opacity(0.30)), lineWidth: 6)
        ctx.stroke(path, with: .color(.white), lineWidth: 2)
    }

    private func drawNodes(_ ctx: inout GraphicsContext, _ sz: CGSize, _ scale: EqGraphScale) {
        for i in state.bands.indices {
            let p = nodePoint(i, sz, scale)
            if i == state.selectedBand {
                ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22)),
                           with: .color(.white), lineWidth: 2)
            }
            let fill = state.bands[i].enabled ? EqPanelView.color(i) : LyraDS.Palette.schemed(Color(hex: "#3A4350"), Color(white: 0.35))
            let dot = CGRect(x: p.x - 7.5, y: p.y - 7.5, width: 15, height: 15)
            ctx.fill(Path(ellipseIn: dot), with: .color(fill))
            ctx.stroke(Path(ellipseIn: dot), with: .color(Color(hex: "#0D141B")), lineWidth: 1)
            ctx.draw(Text("\(i + 1)").font(.system(size: 9, weight: .bold)).foregroundColor(Color(hex: "#0D141B")),
                     at: p, anchor: .center)
        }
    }
}

// MARK: - Band tiles

private struct EqBandTiles: View {
    let model: EqPanelModel
    let state: EqState

    var body: some View {
        HStack(spacing: 4) {
            ForEach(state.bands.indices, id: \.self) { i in
                tile(i, state.bands[i])
            }
        }
    }

    private func tile(_ i: Int, _ b: EqBand) -> some View {
        let selected = i == state.selectedBand
        let color = EqPanelView.color(i)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button {
            model.apply(.select(i))
        } label: {
            VStack(spacing: 2) {
                Text("#\(i + 1)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color)
                Text(b.type.shortTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LyraDS.Palette.cyan)
                Text(EqGraphScale.format(b.freqHz))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(LyraDS.Palette.textMuted)
                Text(b.type.usesGain ? String(format: "%+.1f", b.gainDb) : String(format: "Q %.2f", b.q))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(LyraDS.Palette.chipText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(shape.fill(selected ? LyraDS.Palette.schemed(Color(hex: "#13222C"), .white.opacity(0.12)) : LyraDS.Palette.schemed(Color(hex: "#0B141B"), .white.opacity(0.05))))
            .overlay(shape.strokeBorder(selected ? color : LyraDS.Palette.schemed(Color(hex: "#1C2A36"), .white.opacity(0.12)), lineWidth: selected ? 2 : 1))
            .opacity(b.enabled ? 1 : 0.5)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(b.enabled ? "Switch Band \(i + 1) Off" : "Switch Band \(i + 1) On") {
                model.apply(.enabled(i, !b.enabled))
            }
            Menu("Type") {
                ForEach(EqFilterType.allCases) { t in
                    Button {
                        model.apply(.type(i, t))
                    } label: {
                        if t == b.type { Label(t.title, systemImage: "checkmark") } else { Text(t.title) }
                    }
                }
            }
            Divider()
            Button("Reset Band \(i + 1)") { model.apply(.resetBand(i)) }
        }
        .help("Band \(i + 1): click to select; right-click for its type, on/off and reset")
    }
}

// MARK: - Inspector

/// The selected band's exact values, editable by typing, stepping or the scroll wheel.
private struct EqBandInspector: View {
    let model: EqPanelModel
    let state: EqState

    var body: some View {
        let i = state.selectedBand
        if let b = model.band(i) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Circle().fill(EqPanelView.color(i)).frame(width: 9, height: 9)
                    Text("BAND \(i + 1)")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(LyraDS.Palette.chipSubText)
                }
                LyraToggle(b.enabled ? "On" : "Off", isOn: Binding(
                    get: { b.enabled }, set: { model.apply(.enabled(i, $0)) }),
                    accent: LyraDS.Palette.cyan)
                SettingsMenuPicker("Type", selection: Binding(
                    get: { b.type }, set: { model.apply(.type(i, $0)) }),
                    options: EqFilterType.allCases.map { ($0, $0.title) })
                    .frame(width: 130)
                field("Freq") {
                    SettingsNumberField("Frequency", value: Binding(
                        get: { b.freqHz }, set: { model.apply(.freq(i, $0)) }),
                        range: EqLimits.freqHz, step: Self.freqStep(b.freqHz), suffix: "Hz")
                }
                field("Gain") {
                    SettingsNumberField("Gain", value: Binding(
                        get: { b.gainDb }, set: { model.apply(.gain(i, $0)) }),
                        range: EqLimits.gainDb, step: 0.5, decimals: 1, suffix: "dB")
                        .disabled(!b.type.usesGain)
                }
                field("Q") {
                    SettingsNumberField("Q", value: Binding(
                        get: { b.q }, set: { model.apply(.q(i, $0)) }),
                        range: EqLimits.q, step: 0.05, decimals: 2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .consolePanel(padding: 0)
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
            content()
        }
    }

    /// Frequency steps that feel even on a log axis: 1 Hz under 100, 10 under 1 k, 50 above.
    nonisolated static func freqStep(_ hz: Double) -> Double {
        hz < 100 ? 1 : (hz < 1000 ? 10 : 50)
    }
}
