import SwiftUI

// The LP-100A panel's four display styles. Each draws the same model; only the look changes.

// MARK: - Shared pieces

enum LP100ALook {
    static let panelFill = Color(hex: "#0A0E1A")
    static let panelStroke = Color(hex: "#1E2A44")
    static let amber = Color(hex: "#FFB547")
    static let segmentOff = Color(hex: "#151B2E")

    static func power(_ t: Double, brightness: Double = 1) -> Color {
        Color(hue: LP100AMeterMath.hue(t), saturation: 0.9, brightness: brightness)
    }

    static func swrColor(_ swr: Double?) -> Color {
        switch TunerMath.swrTier(swr) {
        case .none: LyraDS.Palette.textMuted
        case .good: LyraDS.Palette.green
        case .fair: LyraDS.Palette.yellow
        case .poor: LyraDS.Palette.pink
        }
    }

    /// The big numeric look: heavy, slanted, monospaced digits.
    static func digits(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy, design: .monospaced).italic()
    }
}

/// A rounded dark card.
struct LP100ACard<Content: View>: View {
    var accent: Color = LP100ALook.panelStroke
    var padding: CGFloat = 6
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10).fill(LP100ALook.panelFill))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accent.opacity(0.7), lineWidth: 1))
            .shadow(color: accent.opacity(0.18), radius: 6)
    }
}

/// A straight bar of lit segments coloured from blue to red along its length.
struct LP100ASegmentBar: View {
    let fraction: Double
    var segments = 30
    /// A held marker, 0…1, or nil.
    var hold: Double? = nil

    var body: some View {
        Canvas { ctx, size in
            let gap: CGFloat = 2
            let w = (size.width - gap * CGFloat(segments - 1)) / CGFloat(segments)
            let lit = Int((fraction * Double(segments)).rounded(.up))
            let holdIndex = hold.map { min(Int($0 * Double(segments)), segments - 1) }
            for i in 0..<segments {
                let t = (Double(i) + 0.5) / Double(segments)
                let rect = CGRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: size.height)
                let on = i < lit && fraction > 0
                let shape = Path(roundedRect: rect, cornerRadius: 2)
                if on {
                    ctx.fill(shape, with: .color(LP100ALook.power(t)))
                } else if i == holdIndex, (hold ?? 0) > 0 {
                    ctx.fill(shape, with: .color(LP100ALook.power(t).opacity(0.65)))
                } else {
                    ctx.fill(shape, with: .color(LP100ALook.segmentOff))
                }
            }
        }
        .drawingGroup()
    }
}

/// The power history line with its filled area.
struct LP100AHistoryChart: View {
    let samples: [LP100APowerSample]
    let full: Double
    let now: Date

    var body: some View {
        Canvas { ctx, size in
            // Grid: quarters of full scale, and every 10 s.
            for i in 0...4 {
                let y = size.height * CGFloat(i) / 4
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                           with: .color(Color.white.opacity(0.06)), lineWidth: 1)
            }
            for i in 0...6 {
                let x = size.width * CGFloat(i) / 6
                ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                           with: .color(Color.white.opacity(0.05)), lineWidth: 1)
            }
            guard samples.count > 1, full > 0 else { return }
            let span = LP100AModel.historySeconds
            let pts = samples.map { s -> CGPoint in
                let age = now.timeIntervalSince(s.time)
                return CGPoint(x: size.width * CGFloat(1 - age / span),
                               y: size.height * CGFloat(1 - LP100AMeterMath.fraction(s.watts, full: full)))
            }
            var line = Path()
            line.addLines(pts)
            var area = line
            area.addLine(to: CGPoint(x: pts.last!.x, y: size.height))
            area.addLine(to: CGPoint(x: pts.first!.x, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [LyraDS.Palette.cyan.opacity(0.45), LyraDS.Palette.cyan.opacity(0.03)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(LyraDS.Palette.cyan), lineWidth: 2)
        }
    }
}

/// The Avg / Peak / Tune choice: the meter's F steps through them, so a click steps to the one picked.
struct LP100APeakModeChips: View {
    let model: LP100AModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(["AVG", "PEAK", "TUNE"].enumerated()), id: \.offset) { i, name in
                Button(name) { model.selectPeakMode(i) }
                    .buttonStyle(ConsoleChipButtonStyle(model.reading?.mode == i ? .on : .plain, height: 22))
                    .help(["Average power", "Hold the peak", "Tune: fast response for tuning"][i])
            }
        }
    }
}

// MARK: - 1 · Cross-needle

struct LP100ACrossNeedleView: View {
    @Bindable var model: LP100AModel

    var body: some View {
        let r = model.reading
        VStack(spacing: 8) {
            CrossNeedleMeter(forwardW: r?.forwardW ?? 0, reflectedW: r?.reflectedW ?? 0, full: model.fullScaleW)
                // Meter ballistics: a quick swing that settles with a touch of overshoot.
                .animation(.interpolatingSpring(stiffness: 120, damping: 15), value: r?.forwardW ?? 0)
                .animation(.interpolatingSpring(stiffness: 120, damping: 15), value: r?.reflectedW ?? 0)
                .aspectRatio(1.5, contentMode: .fit)
                .frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                CrossNeedleLCD(title: "FWD W", value: r.map { String(format: "%.1f", $0.forwardW) })
                CrossNeedleLCD(title: "REF W", value: r?.reflectedW.map { String(format: "%.2f", $0) })
                CrossNeedleLCD(title: "SWR", value: r?.swr.map { String(format: "%.2f", $0) })
            }
        }
    }
}

/// A recessed amber LCD readout for the cross-needle style.
struct CrossNeedleLCD: View {
    let title: String
    let value: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 9, weight: .semibold)).tracking(1.1)
                .foregroundStyle(LyraDS.Palette.textMuted)
            Text(value ?? "––.–")
                .font(.system(size: 17, weight: .medium, design: .monospaced))
                .foregroundStyle(Color(hex: "#FFB547"))
                .shadow(color: Color(hex: "#FF9A1F").opacity(0.55), radius: 4)
                .lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(
                    LinearGradient(colors: [Color(hex: "#090603"), Color(hex: "#150D05")], startPoint: .top, endPoint: .bottom)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(
                    LinearGradient(colors: [Color.black.opacity(0.9), Color.white.opacity(0.12)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1.5))
        }
        .frame(maxWidth: .infinity)
    }
}

/// A backlit analog cross-needle meter: a warm printed face behind glass in a dark bezel, the
/// forward and reflected scales, the red equal-SWR curves, and two slim needles that rise from
/// under the movement cover. Animatable, so the needles swing with the spring the view is given.
struct CrossNeedleMeter: View, Animatable {
    var forwardW: Double
    var reflectedW: Double
    let full: Double

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(forwardW, reflectedW) }
        set { forwardW = newValue.first; reflectedW = newValue.second }
    }

    private static let ink = Color(hex: "#1B1510")
    private static let red = Color(hex: "#B0251B")

    var body: some View {
        Canvas { ctx, size in
            let outer = CGRect(origin: .zero, size: size)
            let bezel: CGFloat = max(10, size.width * 0.022)
            let face = outer.insetBy(dx: bezel, dy: bezel)
            drawBezel(&ctx, outer, face)

            var f = ctx
            f.clip(to: Path(roundedRect: face, cornerRadius: 8))
            drawFace(&f, face)
            // The scales live in the face's upper part; the pivots sit below its bottom edge.
            // The geometry is laid out for a 1.6:1 field; centre one in the face.
            let gh = min(face.height * 0.80, face.width / 1.7)
            let g = CrossNeedleGeometry(w: gh * 1.6, h: gh)
            var s = f
            s.translateBy(x: face.minX + (face.width - gh * 1.6) / 2, y: face.minY + face.height * 0.83 - gh)
            drawScales(&s, g)
            drawNeedles(&s, g)
            drawCover(&f, face)
            drawGlass(&f, face)
        }
        .accessibilityElement()
        .accessibilityLabel("Cross-needle meter")
        .accessibilityValue(String(format: "%.1f watts forward, %.2f watts reflected", forwardW, reflectedW))
    }

    // MARK: Case

    private func drawBezel(_ ctx: inout GraphicsContext, _ outer: CGRect, _ face: CGRect) {
        let body = Path(roundedRect: outer, cornerRadius: 16)
        ctx.fill(body, with: .linearGradient(
            Gradient(colors: [Color(hex: "#3A3D44"), Color(hex: "#16181C"), Color(hex: "#0B0C0E"), Color(hex: "#24262B")]),
            startPoint: CGPoint(x: 0, y: outer.minY), endPoint: CGPoint(x: 0, y: outer.maxY)))
        ctx.stroke(Path(roundedRect: outer.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 16),
                   with: .color(.white.opacity(0.18)), lineWidth: 1)
        // A chamfer into the window.
        let lip = face.insetBy(dx: -4, dy: -4)
        ctx.fill(Path(roundedRect: lip, cornerRadius: 11), with: .linearGradient(
            Gradient(colors: [Color.black, Color(hex: "#2B2D32")]),
            startPoint: CGPoint(x: 0, y: lip.minY), endPoint: CGPoint(x: 0, y: lip.maxY)))
        // Corner screws.
        for p in [CGPoint(x: outer.minX + 9, y: outer.minY + 9), CGPoint(x: outer.maxX - 9, y: outer.minY + 9),
                  CGPoint(x: outer.minX + 9, y: outer.maxY - 9), CGPoint(x: outer.maxX - 9, y: outer.maxY - 9)] {
            let head = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
            ctx.fill(head, with: .radialGradient(Gradient(colors: [Color(hex: "#8A8F99"), Color(hex: "#2A2C31")]),
                                                 center: CGPoint(x: p.x - 1, y: p.y - 1), startRadius: 0, endRadius: 4))
            ctx.stroke(Path { $0.move(to: CGPoint(x: p.x - 2.5, y: p.y + 1)); $0.addLine(to: CGPoint(x: p.x + 2.5, y: p.y - 1)) },
                       with: .color(.black.opacity(0.7)), lineWidth: 1)
        }
    }

    private func drawFace(_ ctx: inout GraphicsContext, _ face: CGRect) {
        // Warm backlight, brightest low in the middle where the lamps sit.
        ctx.fill(Path(face), with: .radialGradient(
            Gradient(stops: [.init(color: Color(hex: "#FFF6DF"), location: 0),
                             .init(color: Color(hex: "#F7E2B4"), location: 0.45),
                             .init(color: Color(hex: "#D9B676"), location: 1)]),
            center: CGPoint(x: face.midX, y: face.maxY - face.height * 0.18),
            startRadius: 0, endRadius: face.width * 0.75))
        // Vignette at the window's edge.
        ctx.stroke(Path(roundedRect: face.insetBy(dx: 3, dy: 3), cornerRadius: 8),
                   with: .color(Color(hex: "#7A5A2A").opacity(0.35)), lineWidth: 6)
    }

    private func drawScales(_ ctx: inout GraphicsContext, _ g: CrossNeedleGeometry) {
        let refFull = full * CrossNeedleGeometry.reflectedRatio
        // Tick lengths and label offsets are laid out for a scale 340 pt tall and shrink with it.
        let u = g.h / 340
        let labelFont = Font.system(size: max(7.5, g.h * 0.045), weight: .semibold).width(.condensed)
        let titleFont = Font.system(size: max(6.5, g.h * 0.036), weight: .bold).width(.expanded)

        // Forward: the arc, a red zone in its top tenth, ticks every 1/50 of full scale.
        func arc(_ tip: (Double) -> CGPoint, from a: Double = 0, to b: Double = 1) -> Path {
            var p = Path()
            p.addLines(stride(from: a, through: b, by: 0.005).map(tip))
            return p
        }
        ctx.stroke(arc(g.forwardTip), with: .color(Self.ink), lineWidth: 1.6)
        ctx.stroke(arc({ g.point(from: g.forwardPivot, angle: CrossNeedleGeometry.forwardAngle($0), radius: g.forwardRadius + 4 * u) },
                       from: sqrt(0.8)), with: .color(Self.red), lineWidth: max(2, 3.5 * u))
        for k in 0...50 {
            let t = sqrt(Double(k) / 50)
            let a = CrossNeedleGeometry.forwardAngle(t)
            let len = (k % 10 == 0 ? 13 : (k % 5 == 0 ? 9 : 5)) * u
            let p0 = g.point(from: g.forwardPivot, angle: a, radius: g.forwardRadius)
            let p1 = g.point(from: g.forwardPivot, angle: a, radius: g.forwardRadius + len)
            ctx.stroke(Path { $0.move(to: p0); $0.addLine(to: p1) }, with: .color(Self.ink), lineWidth: k % 5 == 0 ? 1.4 : 0.8)
            if k % 10 == 0 && k > 0 || k == 5 {
                let at = g.point(from: g.forwardPivot, angle: a, radius: g.forwardRadius + 24 * u)
                ctx.draw(Text(Self.watts(full * Double(k) / 50)).font(labelFont).foregroundStyle(Self.ink), at: at)
            }
        }
        ctx.draw(Text("FORWARD POWER").font(titleFont).foregroundStyle(Self.ink.opacity(0.85)),
                 at: g.point(from: g.forwardPivot, angle: CrossNeedleGeometry.forwardAngle(0.22), radius: g.forwardRadius + 44 * u))

        // Reflected: the inner arc, ticks every 1/25.
        ctx.stroke(arc(g.reflectedTip), with: .color(Self.ink), lineWidth: 1.4)
        for k in 0...25 {
            let t = sqrt(Double(k) / 25)
            let a = CrossNeedleGeometry.reflectedAngle(t)
            let len = (k % 5 == 0 ? 11 : 5) * u
            let p0 = g.point(from: g.reflectedPivot, angle: a, radius: g.reflectedRadius)
            let p1 = g.point(from: g.reflectedPivot, angle: a, radius: g.reflectedRadius + len)
            ctx.stroke(Path { $0.move(to: p0); $0.addLine(to: p1) }, with: .color(Self.ink), lineWidth: k % 5 == 0 ? 1.3 : 0.8)
            if k % 5 == 0 && k > 0 {
                let at = g.point(from: g.reflectedPivot, angle: a, radius: g.reflectedRadius + 21 * u)
                ctx.draw(Text(Self.watts(refFull * Double(k) / 25)).font(labelFont).foregroundStyle(Self.ink), at: at)
            }
        }
        ctx.draw(Text("REFLECTED").font(titleFont).foregroundStyle(Self.ink.opacity(0.85)),
                 at: g.point(from: g.reflectedPivot, angle: CrossNeedleGeometry.reflectedAngle(0.62), radius: g.reflectedRadius + 40 * u))

        // Equal-SWR curves in red, labelled where they leave the reflected arc's side.
        for swr in [1.1, 1.2, 1.3, 1.5, 1.7, 2, 2.5, 3, 5] {
            let pts = g.swrLine(swr, steps: 40)
            guard pts.count > 1 else { continue }
            var p = Path()
            p.addLines(pts)
            let major = [1.5, 2, 3].contains(swr)
            ctx.stroke(p, with: .color(Self.red.opacity(major ? 0.9 : 0.6)), lineWidth: major ? 1.2 : 0.7)
            let at = pts[pts.count / 2]
            ctx.draw(Text(swr == swr.rounded() ? String(format: "%.0f", swr) : String(format: "%.1f", swr))
                .font(Font.system(size: max(6.5, g.h * 0.04), weight: .bold).width(.condensed))
                .foregroundStyle(Self.red), at: CGPoint(x: at.x + 8 * u, y: at.y - 2 * u))
        }
    }

    private func drawNeedles(_ ctx: inout GraphicsContext, _ g: CrossNeedleGeometry) {
        let tf = CrossNeedleGeometry.travel(forwardW, full: full)
        let tr = CrossNeedleGeometry.travel(reflectedW, full: full * CrossNeedleGeometry.reflectedRatio)
        for (pivot, angle, radius) in [
            (g.forwardPivot, CrossNeedleGeometry.forwardAngle(tf), g.forwardRadius + 8),
            (g.reflectedPivot, CrossNeedleGeometry.reflectedAngle(tr), g.reflectedRadius + 8),
        ] {
            let needle = Self.needle(pivot: pivot, angleDeg: angle, length: radius, base: 3.2, tip: 0.7)
            var shadow = ctx
            shadow.translateBy(x: 3, y: 4)
            shadow.addFilter(.blur(radius: 2.5))
            shadow.fill(needle, with: .color(.black.opacity(0.28)))
            ctx.fill(needle, with: .color(Color(hex: "#111111")))
        }
    }

    /// A tapered needle from `pivot`: `base` wide at the pivot, `tip` wide at `length`.
    static func needle(pivot: CGPoint, angleDeg: Double, length: Double, base: Double, tip: Double) -> Path {
        let a = angleDeg * .pi / 180
        let dir = CGPoint(x: cos(a), y: -sin(a)), n = CGPoint(x: sin(a), y: cos(a))
        let end = CGPoint(x: pivot.x + dir.x * length, y: pivot.y + dir.y * length)
        var p = Path()
        p.move(to: CGPoint(x: pivot.x + n.x * base / 2, y: pivot.y + n.y * base / 2))
        p.addLine(to: CGPoint(x: end.x + n.x * tip / 2, y: end.y + n.y * tip / 2))
        p.addLine(to: CGPoint(x: end.x - n.x * tip / 2, y: end.y - n.y * tip / 2))
        p.addLine(to: CGPoint(x: pivot.x - n.x * base / 2, y: pivot.y - n.y * base / 2))
        p.closeSubpath()
        return p
    }

    private func drawCover(_ ctx: inout GraphicsContext, _ face: CGRect) {
        // The movement cover: a dark arched plate over the pivots, with the meter's legend.
        let top = face.maxY - face.height * 0.15
        var plate = Path()
        plate.move(to: CGPoint(x: face.minX, y: face.maxY))
        plate.addLine(to: CGPoint(x: face.minX, y: top + face.height * 0.05))
        plate.addQuadCurve(to: CGPoint(x: face.maxX, y: top + face.height * 0.05),
                           control: CGPoint(x: face.midX, y: top - face.height * 0.06))
        plate.addLine(to: CGPoint(x: face.maxX, y: face.maxY))
        plate.closeSubpath()
        var sh = ctx
        sh.addFilter(.shadow(color: .black.opacity(0.45), radius: 5, y: -2))
        sh.fill(plate, with: .linearGradient(Gradient(colors: [Color(hex: "#2A2622"), Color(hex: "#0E0C0A")]),
                                             startPoint: CGPoint(x: 0, y: top - face.height * 0.06), endPoint: CGPoint(x: 0, y: face.maxY)))
        ctx.draw(Text("SWR · POWER").font(.system(size: max(9, face.height * 0.04), weight: .semibold).width(.expanded))
            .foregroundStyle(Color(hex: "#D8C9A8")),
                 at: CGPoint(x: face.midX, y: face.maxY - face.height * 0.075))
        ctx.draw(Text("LP-100A").font(.system(size: max(7, face.height * 0.028), weight: .medium).width(.expanded))
            .foregroundStyle(Color(hex: "#8F836C")),
                 at: CGPoint(x: face.midX, y: face.maxY - face.height * 0.03))
    }

    private func drawGlass(_ ctx: inout GraphicsContext, _ face: CGRect) {
        // A soft diagonal reflection across the upper glass, and depth at the top edge.
        var glare = Path()
        glare.move(to: CGPoint(x: face.minX, y: face.minY))
        glare.addLine(to: CGPoint(x: face.minX + face.width * 0.62, y: face.minY))
        glare.addLine(to: CGPoint(x: face.minX + face.width * 0.30, y: face.minY + face.height * 0.55))
        glare.addLine(to: CGPoint(x: face.minX, y: face.minY + face.height * 0.55))
        glare.closeSubpath()
        ctx.fill(glare, with: .linearGradient(Gradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0)]),
                                              startPoint: CGPoint(x: face.minX, y: face.minY),
                                              endPoint: CGPoint(x: face.minX + face.width * 0.35, y: face.minY + face.height * 0.45)))
        ctx.fill(Path(CGRect(x: face.minX, y: face.minY, width: face.width, height: 10)), with: .linearGradient(
            Gradient(colors: [Color.black.opacity(0.35), Color.black.opacity(0)]),
            startPoint: CGPoint(x: 0, y: face.minY), endPoint: CGPoint(x: 0, y: face.minY + 10)))
    }

    static func watts(_ w: Double) -> String {
        if w == 0 { return "0" }
        if w >= 1000 { return w.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(w / 1000))k" : String(format: "%.1fk", w / 1000) }
        return w >= 10 || w == w.rounded() ? String(format: "%.0f", w) : String(format: "%.1f", w)
    }
}

// MARK: - 2 · Bar meter

struct LP100ABarMeterView: View {
    @Bindable var model: LP100AModel

    var body: some View {
        let r = model.reading
        let full = model.fullScaleW
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline, spacing: 0) {
                Text("FWD · \(CrossNeedleMeter.watts(full)) W").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LyraDS.Palette.green)
                Spacer()
                readout("MAX", model.peakW ?? 0)
                readout("FWD", r?.forwardW ?? 0)
            }
            LinearPowerScale(fraction: LP100AMeterMath.fraction(r?.forwardW ?? 0, full: full),
                             hold: model.peakW.map { LP100AMeterMath.fraction($0, full: full) },
                             labels: (0...5).map { CrossNeedleMeter.watts(full * Double($0) / 5) })
            HStack(alignment: .lastTextBaseline) {
                Text("SWR").font(.system(size: 12, weight: .semibold)).foregroundStyle(LyraDS.Palette.green)
                Spacer()
                Text(LP100AFormat.swr(r?.swr))
                    .font(LP100ALook.digits(24))
                    .foregroundStyle(LP100ALook.swrColor(r?.swr))
                    .contentTransition(.numericText())
            }
            SwrScale(swr: r?.swr)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(hex: "#05080D")))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(LP100ALook.panelStroke))
    }

    private func readout(_ title: String, _ w: Double) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(title).font(.system(size: 8, weight: .semibold)).foregroundStyle(LyraDS.Palette.textMuted)
            Text(String(format: "%06.1f", min(w, 9999.9)))
                .font(LP100ALook.digits(17))
                .foregroundStyle(LyraDS.Palette.green)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .padding(.leading, 8)
    }
}

/// A ruled scale with an indicator bar under it and a held-maximum tick.
struct LinearPowerScale: View {
    let fraction: Double
    let hold: Double?
    let labels: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .topLeading) {
                    ForEach(Array(labels.enumerated()), id: \.offset) { i, s in
                        Text(s).font(.system(size: 10, weight: .medium)).foregroundStyle(LyraDS.Palette.green)
                            .position(x: w * CGFloat(i) / CGFloat(labels.count - 1), y: 7)
                    }
                    Canvas { ctx, size in
                        let n = (labels.count - 1) * 5
                        for i in 0...n {
                            let x = size.width * CGFloat(i) / CGFloat(n)
                            let major = i % 5 == 0
                            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: size.height)); $0.addLine(to: CGPoint(x: x, y: size.height - (major ? 12 : 6))) },
                                       with: .color(LyraDS.Palette.green), lineWidth: major ? 2 : 1)
                        }
                        ctx.fill(Path(CGRect(x: 0, y: size.height - 2, width: size.width, height: 2)),
                                 with: .color(LyraDS.Palette.green))
                    }
                    .frame(height: 14)
                    .offset(y: 16)
                }
            }
            .frame(height: 30)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(hex: "#0D141E"))
                    Rectangle().fill(LinearGradient(colors: [LyraDS.Palette.green.opacity(0.5), LyraDS.Palette.green],
                                                    startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * fraction)
                        .animation(.easeOut(duration: 0.12), value: fraction)
                    if let hold, hold > 0 {
                        Rectangle().fill(LyraDS.Palette.pink).frame(width: 3)
                            .offset(x: max(geo.size.width * hold - 1.5, 0))
                    }
                }
            }
            .frame(height: 12)
        }
    }
}

/// The 1:1 to 10:1 SWR scale, green to red.
struct SwrScale: View {
    let swr: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .topLeading) {
                    ForEach(LP100AMeterMath.swrMarks, id: \.self) { m in
                        Text(m < 2 && m != 1 ? String(format: "%.1f", m) : (m == 1 ? "1.0" : String(format: m < 10 ? "%.1f" : "%.0f", m)))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(LP100ALook.swrColor(m))
                            .position(x: w * CGFloat(LP100AMeterMath.swrFraction(m)), y: 7)
                    }
                    Canvas { ctx, size in
                        for i in 0...40 {
                            let swr = pow(10, Double(i) / 40)
                            let x = size.width * CGFloat(Double(i) / 40)
                            let major = LP100AMeterMath.swrMarks.contains { abs(LP100AMeterMath.swrFraction($0) - Double(i) / 40) < 0.012 }
                            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: size.height)); $0.addLine(to: CGPoint(x: x, y: size.height - (major ? 12 : 6))) },
                                       with: .color(LP100ALook.swrColor(swr)), lineWidth: major ? 2 : 1)
                        }
                    }
                    .frame(height: 14)
                    .offset(y: 16)
                }
            }
            .frame(height: 30)
            GeometryReader { geo in
                let f = LP100AMeterMath.swrFraction(swr)
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(hex: "#0D141E"))
                    Rectangle().fill(LP100ALook.swrColor(swr)).frame(width: max(geo.size.width * f, swr == nil ? 0 : 3))
                        .animation(.easeOut(duration: 0.12), value: f)
                }
            }
            .frame(height: 12)
        }
    }
}

// MARK: - 3 · Dashboard

struct LP100ADashboardView: View {
    @Bindable var model: LP100AModel

    var body: some View {
        let r = model.reading
        let full = model.fullScaleW
        VStack(spacing: 6) {
            ZStack {
                LP100ASegmentArc(fraction: LP100AMeterMath.fraction(r?.forwardW ?? 0, full: full),
                                 hold: model.peakW.map { LP100AMeterMath.fraction($0, full: full) }, full: full)
                VStack(spacing: 0) {
                    Spacer()
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text(r.map { Self.bigWatts($0.forwardW) } ?? "—")
                            .font(LP100ALook.digits(34))
                            .foregroundStyle(LinearGradient(colors: [.white, LyraDS.Palette.cyan], startPoint: .top, endPoint: .bottom))
                            .shadow(color: LyraDS.Palette.cyan.opacity(0.6), radius: 8)
                            .contentTransition(.numericText())
                        Text("W").font(LP100ALook.digits(16)).foregroundStyle(LyraDS.Palette.textPrimary)
                    }
                    .padding(.bottom, 2)
                }
            }
            .frame(height: 112)

            HStack(spacing: 5) {
                tile("Reflected", r?.reflectedW.map { LP100AFormat.watts($0) } ?? "—", LP100ALook.amber)
                tile("SWR", LP100AFormat.swr(r?.swr), LP100ALook.swrColor(r?.swr), caption: LP100AMeterMath.swrWord(r?.swr))
                tile("Return loss", r?.returnLossDb.map { String(format: "%.1f dB", $0) } ?? "—", LyraDS.Palette.purple)
            }
            .frame(height: 58)

            HStack(spacing: 5) {
                LP100ACard(accent: LyraDS.Palette.electricBlue) {
                    TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                        LP100AHistoryChart(samples: model.history, full: full, now: tl.date)
                    }
                }
                .help("Forward power over the last 60 s")
                LP100ACard(accent: LyraDS.Palette.green) {
                    VStack(alignment: .leading, spacing: 1) {
                        stat("Peak", model.peakW, LyraDS.Palette.yellow)
                        stat("Avg", model.averageW, LyraDS.Palette.green)
                    }
                }
                .frame(width: 96)
            }
            .frame(height: 62)

            HStack(spacing: 5) {
                LP100APeakModeChips(model: model)
                Spacer(minLength: 0)
                Button("Alarm \(r?.alarmText ?? "—")") { model.stepAlarm() }
                    .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                    .help("Step the meter's SWR alarm: Off, 1.5, 2.0, 2.5, 3.0")
            }
        }
    }

    static func bigWatts(_ w: Double) -> String {
        w >= 100 ? String(format: "%.0f", w) : (w >= 10 ? String(format: "%.1f", w) : String(format: "%.2f", w))
    }

    private func tile(_ title: String, _ value: String, _ color: Color, caption: String? = nil) -> some View {
        LP100ACard(accent: color, padding: 5) {
            VStack(spacing: 1) {
                Text(title).font(.system(size: 10, weight: .medium).italic()).foregroundStyle(LyraDS.Palette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(value).font(LP100ALook.digits(15)).foregroundStyle(color)
                    .minimumScaleFactor(0.5).lineLimit(1)
                    .contentTransition(.numericText())
                if let caption {
                    Text(caption).font(.system(size: 9, weight: .medium).italic()).foregroundStyle(color)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func stat(_ name: String, _ w: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.system(size: 9, weight: .semibold)).foregroundStyle(color)
            Text(w.map(LP100AFormat.watts) ?? "—").font(LP100ALook.digits(13)).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}

/// The dashboard's curved bar: segments growing taller toward full scale, blue through red.
struct LP100ASegmentArc: View {
    let fraction: Double
    let hold: Double?
    let full: Double
    var segments = 34

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10),
                     with: .linearGradient(Gradient(colors: [Color(hex: "#0D1428"), Color(hex: "#070A14")]),
                                           startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            // A shallow arc: centre well below the panel.
            let radius = w * 0.9
            let centre = CGPoint(x: w / 2, y: h * 0.42 + radius)
            let half = asin(min((w * 0.44) / radius, 1))
            let start = -Double.pi / 2 - half, end = -Double.pi / 2 + half
            let lit = Int((fraction * Double(segments)).rounded(.up))
            let holdIndex = hold.map { min(Int($0 * Double(segments)), segments - 1) }
            let step = (end - start) / Double(segments)
            for i in 0..<segments {
                let t = (Double(i) + 0.5) / Double(segments)
                let a0 = start + Double(i) * step + step * 0.12, a1 = start + Double(i + 1) * step - step * 0.12
                let inner = radius - 6
                let outer = inner + h * (0.08 + 0.16 * t)
                var seg = Path()
                seg.addArc(center: centre, radius: inner, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                seg.addArc(center: centre, radius: outer, startAngle: .radians(a1), endAngle: .radians(a0), clockwise: true)
                seg.closeSubpath()
                let on = i < lit && fraction > 0
                if on {
                    var glow = ctx
                    glow.addFilter(.shadow(color: LP100ALook.power(t), radius: 6))
                    glow.fill(seg, with: .color(LP100ALook.power(t)))
                } else if i == holdIndex, (hold ?? 0) > 0 {
                    ctx.fill(seg, with: .color(LP100ALook.power(t).opacity(0.55)))
                } else {
                    ctx.fill(seg, with: .color(LP100ALook.power(t, brightness: 0.22).opacity(0.7)))
                }
            }
            // Scale labels at 0, ¼, ½, ¾ and full, outside the arc.
            for k in 0...4 {
                let a = start + (end - start) * Double(k) / 4
                let r = radius - 6 + h * (0.08 + 0.16 * Double(k) / 4) + 9
                let p = CGPoint(x: min(max(centre.x + r * cos(a), 14), w - 16), y: centre.y + r * sin(a))
                ctx.draw(Text(CrossNeedleMeter.watts(full * Double(k) / 4)).font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LyraDS.Palette.textPrimary), at: p)
            }
            ctx.draw(Text("Forward power").font(.system(size: 10, weight: .medium).italic())
                .foregroundStyle(LyraDS.Palette.textMuted), at: CGPoint(x: w / 2, y: 9))
        }
        .accessibilityElement()
        .accessibilityLabel("Forward power")
        .accessibilityValue(String(format: "%.0f percent of %.0f watts", fraction * 100, full))
    }
}

// MARK: - 4 · LP-100A fields

struct LP100AMeterFieldsView: View {
    @Bindable var model: LP100AModel

    var body: some View {
        let r = model.reading
        let full = model.fullScaleW
        VStack(alignment: .leading, spacing: 8) {
            field("FWD", LP100AMeterMath.fraction(r?.forwardW ?? 0, full: full),
                  r.map { String(format: "%.2f", $0.forwardW) }, unit: "W",
                  hold: model.peakW.map { LP100AMeterMath.fraction($0, full: full) })
            field("REF", LP100AMeterMath.fraction(r?.reflectedW ?? 0, full: full * CrossNeedleGeometry.reflectedRatio),
                  r?.reflectedW.map { String(format: "%.2f", $0) }, unit: "W")
            field("SWR", LP100AMeterMath.swrFraction(r?.swr), r?.swr.map { String(format: "%.2f", $0) }, unit: "")
            HStack(spacing: 10) {
                small("Z", r.map { String(format: "%.1f", $0.impedanceOhm) })
                small("Ph", r.map { String(format: "%.1f", $0.phaseDeg) })
                small("dBm", r?.dBm.map { String(format: "%.1f", $0) })
            }
            HStack(spacing: 10) {
                small("R", r.map { String(format: "%.1f", $0.resistanceOhm) })
                small("X", r.map { String(format: "%+.1f", $0.reactanceOhm) })
                if let range = r?.rangeText { small("Rng", range) }
            }
            HStack(spacing: 5) {
                button("Pk/Avg/Tune", r?.modeText ?? "—") { model.stepPeakMode() }
                button("Mode", nil) { model.stepMode() }
                button("Alarm", r?.alarmText ?? "—") { model.stepAlarm() }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: "#03060C")))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(LP100ALook.panelStroke))
    }

    private func field(_ name: String, _ fraction: Double, _ value: String?, unit: String, hold: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .lastTextBaseline) {
                Text(name).font(.system(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(LyraDS.Palette.cyan)
                Spacer()
                Text(value ?? "—").font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LyraDS.Palette.cyan).contentTransition(.numericText())
                Text(unit).font(.system(size: 12, design: .monospaced)).foregroundStyle(LyraDS.Palette.cyan)
                    .frame(width: 14, alignment: .leading)
            }
            LP100ASegmentBar(fraction: fraction, segments: 30, hold: hold).frame(height: 9)
        }
    }

    private func small(_ k: String, _ v: String?) -> some View {
        HStack(spacing: 5) {
            Text(k).foregroundStyle(LyraDS.Palette.textMuted)
            Text(v ?? "—").foregroundStyle(LyraDS.Palette.cyan)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .fixedSize()
    }

    private func button(_ title: String, _ state: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .lineLimit(1)
            Button(state ?? "Step", action: action)
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 24, fullWidth: true))
        }
        .disabled(!(model.state == .live || model.state == .silent))
    }
}
