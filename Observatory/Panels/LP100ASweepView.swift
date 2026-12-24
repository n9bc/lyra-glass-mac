import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The LP-100A antenna sweep window: the plan (band, start, stop, step, drive, power cap), Start and
// Stop, then SWR and R / X against frequency and a Smith chart, with CSV export.

struct LP100ASweepView: View {
    @Bindable var sweep: LP100ASweep

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader("Antenna sweep", subtitle: "Tune carrier at low power, read by the LP-100A") {
                Button("Export CSV") { export() }
                    .buttonStyle(ConsoleChipButtonStyle(.plain, height: 24))
                    .disabled(sweep.points.isEmpty || sweep.isRunning)
                    .help("Save the readings as a CSV file")
            }
            controls
            status
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 12) {
                    chartCard("SWR") { LP100ASwrChart(points: sweep.points, plan: sweep.plan) }
                    chartCard("Resistance and reactance") { LP100AImpedanceChart(points: sweep.points, plan: sweep.plan) }
                }
                chartCard("Smith chart") {
                    LP100ASmithChart(points: sweep.points)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: 330)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(14)
    }

    // MARK: Plan

    private var controls: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(LP100ASweepBand.all) { band in
                    Button(band.name) { sweep.plan = .covering(band).keeping(sweep.plan) }
                }
            } label: {
                Text(LP100ASweepBand.containing(sweep.plan.startHz)?.name ?? "Band")
                    .font(.system(size: 12, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Fill start and stop with a whole band")
            field("Start", kHz(\.startHz), width: 84, unit: "kHz")
            field("Stop", kHz(\.stopHz), width: 84, unit: "kHz")
            field("Step", kHz(\.stepHz), width: 56, unit: "kHz")
            Stepper(value: $sweep.plan.drivePct, in: LP100ASweepPlan.drivePctRange) {
                Text("Drive \(sweep.plan.drivePct) %").font(.system(size: 12, design: .monospaced))
            }
            .help("Drive and tune power while sweeping; both go back afterwards")
            Stepper(value: $sweep.plan.maxForwardW, in: LP100ASweepPlan.maxForwardRange, step: 1) {
                Text(String(format: "Cap %.0f W", sweep.plan.maxForwardW)).font(.system(size: 12, design: .monospaced))
            }
            .help("Unkey and stop if the meter reads more than this")
            Spacer(minLength: 8)
            Text("\(sweep.plan.frequencies.count) steps")
                .font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
            Button(sweep.isRunning ? "Stop" : "Start") {
                sweep.isRunning ? sweep.stop() : sweep.start()
            }
            .buttonStyle(ConsoleChipButtonStyle(sweep.isRunning ? .on : .plain, height: 28))
            .keyboardShortcut(sweep.isRunning ? .cancelAction : .defaultAction)
            .help(sweep.isRunning ? "Unkey now and put the radio back" : "Key a low-power Tune carrier at each step")
        }
        .font(.system(size: 12))
    }

    private func field(_ title: String, _ value: Binding<Double>, width: CGFloat, unit: String) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(LyraDS.Palette.textMuted)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...1)).grouping(.never), prompt: LoggerStyle.prompt(title))
                .textFieldStyle(.lyraBox)
                .frame(width: width)
                .disabled(sweep.isRunning)
            Text(unit).foregroundStyle(LyraDS.Palette.textDim)
        }
    }

    private func kHz(_ key: WritableKeyPath<LP100ASweepPlan, Int64>) -> Binding<Double> {
        Binding(get: { Double(sweep.plan[keyPath: key]) / 1000 },
                set: { sweep.plan[keyPath: key] = Int64(($0 * 1000).rounded()) })
    }

    private var status: some View {
        HStack(spacing: 8) {
            switch sweep.phase {
            case .idle:
                Text(sweep.refusal() ?? "Ready. The radio keys a Tune carrier at each step; Stop or Esc unkeys at once.")
                    .foregroundStyle(sweep.refusal() == nil ? LyraDS.Palette.textMuted : LyraDS.Palette.yellow)
            case .running(let i, let n):
                Circle().fill(LyraDS.Palette.pink).frame(width: 8, height: 8)
                Text("Keyed sweep: step \(i + 1) of \(n), \(LP100ASweep.mhz(sweep.plan.frequencies[safe: i] ?? 0))")
                    .foregroundStyle(LyraDS.Palette.pink)
            case .finished:
                Text(summary).foregroundStyle(LyraDS.Palette.green)
            case .stopped(let why):
                Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(LyraDS.Palette.yellow)
                if !sweep.points.isEmpty { Text("· \(summary)").foregroundStyle(LyraDS.Palette.textMuted) }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(2)
    }

    private var summary: String {
        guard let b = sweep.best, let swr = b.swr else { return "\(sweep.points.count) steps measured." }
        return String(format: "Lowest SWR %.2f at %@ (R %.1f Ω, X %+.1f Ω), %d steps.", swr,
                      LP100ASweep.mhz(b.hz), b.resistanceOhm, b.reactanceOhm, sweep.points.count)
    }

    private func chartCard<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold)).tracking(0.99)
                .foregroundStyle(LyraDS.Palette.textMuted)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .consolePanel()
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let first = sweep.points.first?.hz ?? 0
        panel.nameFieldStringValue = String(format: "lp100a-sweep-%.3f.csv", Double(first) / 1e6)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? LP100ASweep.csv(sweep.points).write(to: url, atomically: true, encoding: .utf8)
    }
}

extension LP100ASweepPlan {
    /// A band's start, stop and step with this plan's drive, cap and timing.
    func keeping(_ other: LP100ASweepPlan) -> LP100ASweepPlan {
        var p = self
        p.drivePct = other.drivePct
        p.maxForwardW = other.maxForwardW
        p.dwell = other.dwell
        p.settle = other.settle
        p.gap = other.gap
        return p
    }
}

extension Array {
    fileprivate subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Charts

/// The x position of a frequency across the plan's span.
private func xPos(_ hz: Int64, _ plan: LP100ASweepPlan, _ width: CGFloat) -> CGFloat {
    let span = Double(max(plan.stopHz - plan.startHz, 1))
    return width * CGFloat(Double(hz - plan.startHz) / span)
}

private func drawFrequencyAxis(_ ctx: inout GraphicsContext, _ plan: LP100ASweepPlan, _ size: CGSize) {
    for k in 0...4 {
        let hz = plan.startHz + (plan.stopHz - plan.startHz) * Int64(k) / 4
        let x = xPos(hz, plan, size.width)
        ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height - 14)) },
                   with: .color(.white.opacity(0.05)), lineWidth: 1)
        ctx.draw(Text(String(format: "%.3f", Double(hz) / 1e6)).font(.system(size: 9, design: .monospaced))
            .foregroundStyle(LyraDS.Palette.textDim),
                 at: CGPoint(x: min(max(x, 20), size.width - 20), y: size.height - 6))
    }
}

struct LP100ASwrChart: View {
    let points: [LP100ASweepPoint]
    let plan: LP100ASweepPlan

    /// SWR on a log scale from 1:1 to the larger of 3:1 and the worst reading (at most 10:1).
    nonisolated static func top(_ points: [LP100ASweepPoint]) -> Double {
        min(max(3, points.compactMap(\.swr).max() ?? 1), 10)
    }

    var body: some View {
        Canvas { ctx, size in
            let plotH = size.height - 14
            let top = Self.top(points)
            func y(_ swr: Double) -> CGFloat { plotH * CGFloat(1 - log10(max(swr, 1)) / log10(top)) }
            drawFrequencyAxis(&ctx, plan, size)
            for m in [1.0, 1.5, 2, 3, 5, 10] where m <= top {
                let yy = y(m)
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: yy)); $0.addLine(to: CGPoint(x: size.width, y: yy)) },
                           with: .color(LP100ALook.swrColor(m).opacity(m == 1 ? 0.15 : 0.25)), lineWidth: 1)
                ctx.draw(Text(m == m.rounded() ? String(format: "%.0f", m) : String(format: "%.1f", m))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(LP100ALook.swrColor(m)),
                         at: CGPoint(x: 8, y: yy - 6))
            }
            let pts = points.compactMap { p in p.swr.map { CGPoint(x: xPos(p.hz, plan, size.width), y: y($0)) } }
            guard !pts.isEmpty else { return }
            var line = Path()
            line.addLines(pts)
            ctx.stroke(line, with: .color(LyraDS.Palette.cyan), lineWidth: 2)
            for (p, pt) in zip(points.filter { $0.swr != nil }, pts) {
                ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 2.5, y: pt.y - 2.5, width: 5, height: 5)),
                         with: .color(LP100ALook.swrColor(p.swr)))
            }
        }
        .frame(minHeight: 150)
        .accessibilityLabel("SWR against frequency")
    }
}

struct LP100AImpedanceChart: View {
    let points: [LP100ASweepPoint]
    let plan: LP100ASweepPlan

    /// The y range: always 0 and 50 Ω, widened to every R and X, rounded out to 25 Ω.
    nonisolated static func range(_ points: [LP100ASweepPoint]) -> (low: Double, high: Double) {
        let values: [Double] = points.flatMap { [$0.resistanceOhm, $0.reactanceOhm] } + [0, 50]
        let lo = ((values.min() ?? 0) / 25).rounded(.down) * 25
        let hi = ((values.max() ?? 50) / 25).rounded(.up) * 25
        return (lo, max(hi, lo + 25))
    }

    var body: some View {
        Canvas { ctx, size in
            let plotH = size.height - 14
            let (lo, hi) = Self.range(points)
            func y(_ v: Double) -> CGFloat { plotH * CGFloat(1 - (v - lo) / (hi - lo)) }
            drawFrequencyAxis(&ctx, plan, size)
            for v in stride(from: lo, through: hi, by: hi - lo > 200 ? 100 : 25) {
                let yy = y(v)
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: yy)); $0.addLine(to: CGPoint(x: size.width, y: yy)) },
                           with: .color(.white.opacity(v == 0 || v == 50 ? 0.14 : 0.05)), lineWidth: 1)
                ctx.draw(Text(String(format: "%.0f", v)).font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(LyraDS.Palette.textDim), at: CGPoint(x: 12, y: yy - 6))
            }
            func trace(_ value: (LP100ASweepPoint) -> Double, _ color: Color) {
                let pts = points.map { CGPoint(x: xPos($0.hz, plan, size.width), y: y(value($0))) }
                guard pts.count > 0 else { return }
                var line = Path()
                line.addLines(pts)
                ctx.stroke(line, with: .color(color), lineWidth: 2)
            }
            trace(\.resistanceOhm, LyraDS.Palette.green)
            trace(\.reactanceOhm, LP100ALook.amber)
            ctx.draw(Text("R").font(.system(size: 11, weight: .bold)).foregroundStyle(LyraDS.Palette.green),
                     at: CGPoint(x: size.width - 26, y: 8))
            ctx.draw(Text("X").font(.system(size: 11, weight: .bold)).foregroundStyle(LP100ALook.amber),
                     at: CGPoint(x: size.width - 12, y: 8))
        }
        .frame(minHeight: 150)
        .accessibilityLabel("Resistance and reactance against frequency")
    }
}

/// The reflection coefficient of each step on a Smith chart: resistance circles and reactance
/// arcs, the trace from the first step (hollow) to the last (filled).
struct LP100ASmithChart: View {
    let points: [LP100ASweepPoint]

    var body: some View {
        Canvas { ctx, size in
            let r0 = min(size.width, size.height) / 2 - 6
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            func at(_ re: Double, _ im: Double) -> CGPoint { CGPoint(x: c.x + r0 * re, y: c.y - r0 * im) }
            let outline = Path(ellipseIn: CGRect(x: c.x - r0, y: c.y - r0, width: 2 * r0, height: 2 * r0))
            ctx.stroke(outline, with: .color(.white.opacity(0.25)), lineWidth: 1.2)
            var inside = ctx
            inside.clip(to: outline)
            let grid = GraphicsContext.Shading.color(.white.opacity(0.08))
            // Constant resistance: centre (r/(1+r), 0), radius 1/(1+r).
            for r in [0.2, 0.5, 1, 2, 5] {
                let cx = r / (1 + r), rr = 1 / (1 + r)
                inside.stroke(Path(ellipseIn: CGRect(x: c.x + r0 * (cx - rr), y: c.y - r0 * rr,
                                                     width: 2 * r0 * rr, height: 2 * r0 * rr)),
                              with: r == 1 ? .color(LyraDS.Palette.green.opacity(0.25)) : grid, lineWidth: 1)
            }
            // Constant reactance: centre (1, 1/x), radius 1/|x|.
            for x in [0.2, 0.5, 1, 2, 5] {
                for sign in [1.0, -1.0] {
                    let cy = sign / x, rr = 1 / x
                    let centre = at(1, cy)
                    inside.stroke(Path(ellipseIn: CGRect(x: centre.x - r0 * rr, y: centre.y - r0 * rr,
                                                         width: 2 * r0 * rr, height: 2 * r0 * rr)),
                                  with: grid, lineWidth: 1)
                }
            }
            inside.stroke(Path { $0.move(to: at(-1, 0)); $0.addLine(to: at(1, 0)) }, with: grid, lineWidth: 1)
            // SWR 2:1 circle around the centre.
            let g2 = 1.0 / 3
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r0 * g2, y: c.y - r0 * g2, width: 2 * r0 * g2, height: 2 * r0 * g2)),
                       with: .color(LyraDS.Palette.yellow.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.white.opacity(0.4)))
            let pts = points.map { at($0.gamma.re, $0.gamma.im) }
            guard let first = pts.first, let last = pts.last else { return }
            var line = Path()
            line.addLines(pts)
            ctx.stroke(line, with: .color(LyraDS.Palette.cyan), lineWidth: 2)
            ctx.stroke(Path(ellipseIn: CGRect(x: first.x - 4, y: first.y - 4, width: 8, height: 8)),
                       with: .color(LyraDS.Palette.cyan), lineWidth: 1.5)
            ctx.fill(Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)),
                     with: .color(LyraDS.Palette.cyan))
        }
        .accessibilityLabel("Smith chart of the sweep")
    }
}
