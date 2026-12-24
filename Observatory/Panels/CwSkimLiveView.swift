import AppKit
import SwiftUI

// The CW Skim panel's Live tab (CONTEXT.md: CW Skim panel, Skim row).  Frequency runs vertically,
// high at the top: a narrow waterfall scrolling sideways (newest on the right), the frequency
// scale, leader lines to a callsign column, and one Skim row per signal with its text running
// live.  Scroll zooms; drag moves along the skim span; a row click tunes.  Layout maths is in
// `CwSkimLive`.

/// The waterfall alone: a new column redraws this and nothing else of the Live tab. The engine
/// makes columns only while one of these is on screen.
private struct CwSkimWaterfallView: View {
    let model: CwSkimModel
    let slice: CwSkimSlice
    @State private var painter = CwSkimWaterfallPainter()
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let image = painter.image(model.waterfall, slice: slice)
        Canvas { ctx, size in
            guard let image else { return }
            ctx.withCGContext { cg in
                cg.interpolationQuality = .medium
                cg.draw(image, in: CGRect(origin: .zero, size: size))
            }
        }
        .background(Color.black)
        .background {
            GeometryReader { geo in
                // A card scales its contents, which its frame on screen shows.
                let scale = geo.frame(in: .global).width / max(geo.size.width, 1)
                Color.clear.onChange(of: Double(displayScale * scale), initial: true) { _, p in
                    model.setWaterfallScale(pixelsPerPoint: (p * 100).rounded() / 100)
                }
            }
        }
        .background(CwSkimWaterfallWatch(model: model))
    }
}

/// Tells the model while it is in a window that is on screen. `onDisappear` is not enough: it does not
/// come when a window is closed or ordered out with its views kept.
private struct CwSkimWaterfallWatch: NSViewRepresentable {
    let model: CwSkimModel

    func makeNSView(context: Context) -> Watch { Watch(model) }
    func updateNSView(_ v: Watch, context: Context) {}
    static func dismantleNSView(_ v: Watch, coordinator: ()) { v.model.waterfallShown(false, in: v) }

    final class Watch: NSView {
        let model: CwSkimModel
        private var visible: NSKeyValueObservation?

        init(_ model: CwSkimModel) {
            self.model = model
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            visible = window?.observe(\.isVisible) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.tell() }
            }
            tell()
        }
        private func tell() { model.waterfallShown(window?.isVisible ?? false, in: self) }
    }
}

struct CwSkimLiveView: View {
    let model: CwSkimModel

    /// A point per column.
    private static let waterfallWidth = CGFloat(CwSkimModel.waterfallColumns)
    private static let scaleWidth: CGFloat = 58
    private static let leaderWidth: CGFloat = 34
    private static let callWidth: CGFloat = 78
    private static let rowHeight: CGFloat = 20
    /// Points of scroll per doubling of the slice width.
    private static let pointsPerDoubling = 80.0

    @State private var dragStartOffset: Double?

    var body: some View {
        if let slice = model.liveSlice {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                GeometryReader { geo in
                    content(slice: slice, height: geo.size.height,
                            nowMs: Int64(ctx.date.timeIntervalSince1970 * 1000))
                }
            }
        } else {
            Text(model.state.enabled ? CwSkimMath.statusText(model.state.status) : "CW Skim is off.")
                .font(.system(size: 13))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(slice: CwSkimSlice, height: CGFloat, nowMs: Int64) -> some View {
        let capacity = Int(height / Self.rowHeight)
        let rows = CwSkimLive.shownRows(model.state.rows, slice: slice, nowMs: nowMs, capacity: capacity)
        let ideal = rows.map { CwSkimLive.y(hz: $0.freqHz, slice: slice, height: height) }
        let labels = CwSkimLive.labelYs(ideal: ideal, rowHeight: Self.rowHeight, height: height)
        let skim = Color(hex: model.state.skimColor)
        return HStack(spacing: 0) {
            CwSkimWaterfallView(model: model, slice: slice)
                .frame(width: Self.waterfallWidth, height: height)
                .contentShape(Rectangle())
                .gesture(drag(slice: slice, height: height))
                .overlay(ScrollWheelCapture { dy in
                    model.zoomLive(by: pow(2, -dy / Self.pointsPerDoubling))
                })
                .help("Drag to move along the skim span; scroll to zoom")
            scale(slice: slice, height: height)
                .frame(width: Self.scaleWidth)
            leaders(ideal: ideal, labels: labels)
                .frame(width: Self.leaderWidth)
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(rows, labels)), id: \.0.id) { row, y in
                    rowView(row, nowMs: nowMs, skim: skim)
                        .frame(height: Self.rowHeight)
                        .offset(y: y - Self.rowHeight / 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
        .background(LyraDS.Palette.border.opacity(0.15))
    }

    // MARK: Drag

    private func drag(slice: CwSkimSlice, height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                let start = dragStartOffset ?? model.liveOffsetHz
                dragStartOffset = start
                model.setLiveOffset(CwSkimLive.dragOffsetHz(from: start, dragY: v.translation.height,
                                                            widthHz: slice.widthHz, height: height))
            }
            .onEnded { _ in dragStartOffset = nil }
    }

    // MARK: Scale and leader lines

    /// Tick spacing giving about five labels over the slice.
    private static func tickHz(_ widthHz: Double) -> Double {
        let raw = widthHz / 5
        for step in [200.0, 500, 1_000, 2_000, 5_000] where step >= raw { return step }
        return 5_000
    }

    private func scale(slice: CwSkimSlice, height: CGFloat) -> some View {
        Canvas { ctx, size in
            let step = Self.tickHz(slice.widthHz)
            let minor = step / 5
            var hz = (slice.lowHz / minor).rounded(.up) * minor
            while hz <= slice.highHz {
                let y = CwSkimLive.y(hz: hz, slice: slice, height: size.height)
                let major = abs((hz / step).rounded() * step - hz) < 0.5
                var tick = Path()
                tick.move(to: CGPoint(x: 0, y: y))
                tick.addLine(to: CGPoint(x: major ? 8 : 4, y: y))
                ctx.stroke(tick, with: .color(LyraDS.Palette.textMuted.opacity(major ? 0.9 : 0.5)), lineWidth: 1)
                if major {
                    let label = Text(String(format: step < 1_000 ? "%.1f" : "%.0f", hz / 1000))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.textMuted)
                    ctx.draw(label, at: CGPoint(x: 12, y: y), anchor: .leading)
                }
                hz += minor
            }
            let vfoY = CwSkimLive.y(hz: model.state.vfoHz, slice: slice, height: size.height)
            var vfo = Path()
            vfo.move(to: CGPoint(x: 0, y: vfoY))
            vfo.addLine(to: CGPoint(x: size.width, y: vfoY))
            ctx.stroke(vfo, with: .color(LyraDS.Palette.yellow), lineWidth: 1)
        }
        .frame(height: height)
    }

    private func leaders(ideal: [CGFloat], labels: [CGFloat]) -> some View {
        Canvas { ctx, size in
            for (from, to) in zip(ideal, labels) {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: from))
                p.addLine(to: CGPoint(x: size.width * 0.35, y: from))
                p.addLine(to: CGPoint(x: size.width, y: to))
                ctx.stroke(p, with: .color(LyraDS.Palette.textMuted.opacity(0.6)), lineWidth: 1)
            }
        }
    }

    // MARK: Rows

    /// The spotted call heard on this row, if any.
    private func call(for row: CwSkimRow) -> String? {
        model.state.spots.min { abs($0.freqHz - row.freqHz) < abs($1.freqHz - row.freqHz) }
            .flatMap { abs($0.freqHz - row.freqHz) < 150 ? $0.call : nil }
    }

    private func rowView(_ row: CwSkimRow, nowMs: Int64, skim: Color) -> some View {
        let runs = CwSkimLive.textRuns(row.text, calls: model.spottedCalls)
        let text = runs.reduce(Text("")) { acc, r in
            acc + Text(r.text).foregroundStyle(r.isCall ? skim : LyraDS.Palette.chipText)
        }
        return Button { model.tune(row) } label: {
            HStack(spacing: 8) {
                Group {
                    if let c = call(for: row) {
                        Text(c).foregroundStyle(skim)
                    } else {
                        Text(CwSkimMath.freqText(row.freqHz)).foregroundStyle(LyraDS.Palette.textMuted)
                    }
                }
                .frame(width: Self.callWidth, alignment: .leading)
                text.lineLimit(1).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12, design: .monospaced))
            .padding(.trailing, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(CwSkimLive.opacity(nowMs: nowMs, lastHeardMs: row.lastHeardMs))
        .help("Click to tune to \(CwSkimMath.freqText(row.freqHz)) kHz (CWU unless already in CW)")
    }
}
