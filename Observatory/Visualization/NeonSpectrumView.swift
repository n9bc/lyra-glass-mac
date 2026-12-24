import SwiftUI

/// Live neon spectrum: the Metal renderer under a SwiftUI dB / division grid.
struct NeonSpectrumView: View {
    @Environment(SpectrumBridge.self) private var bridge
    @State private var renderer: NeonSpectrumRenderer?
    @State private var rendererFailed = false

    /// Vertical division lines drawn across the span.
    static let verticalDivisions = 8
    static let dbStep: Double = 10

    /// Label every k-th grid line, where k is the smallest integer that keeps labels
    /// at least `minSpacing` points apart. Degenerate input returns 1.
    nonisolated static func labelStride(height: CGFloat, range: Double, step: Double,
                                        minSpacing: CGFloat = 14) -> Int {
        guard height > 0, range > 0, step > 0, minSpacing > 0 else { return 1 }
        let perStep = CGFloat(step / range) * height
        guard perStep > 0, perStep.isFinite else { return 1 }
        return max(1, Int((minSpacing / perStep).rounded(.up)))
    }

    /// Grid-line opacity for Prefs.gridLevel (0-100): 35, the default, is the console's
    /// 8 % white border; 0 hides the grid.
    nonisolated static func gridOpacity(level: Int) -> Double {
        0.08 * Double(min(100, max(0, level))) / 35
    }

    /// Half the height of a 9 pt grid label, used to centre it beside its line.
    nonisolated static let labelHalfHeight: CGFloat = 7.5

    /// dB labels to draw, with `y` the vertical CENTRE of each label as finally drawn.
    /// Stride is counted from the top grid line down so the ceiling label is kept; a label
    /// near the top edge sits below its line, others sit above. Any label whose centre is
    /// within `minSpacing` of the previously kept one is dropped.
    nonisolated static func labelPositions(height: CGFloat, floor: Double, ceiling: Double,
                                           step: Double, minSpacing: CGFloat = 14)
        -> [(db: Double, y: CGFloat)] {
        guard height > 0, ceiling > floor, step > 0 else { return [] }
        let range = ceiling - floor
        let every = labelStride(height: height, range: range, step: step, minSpacing: minSpacing)
        var result: [(db: Double, y: CGFloat)] = []
        var db = (ceiling / step).rounded(.down) * step
        var index = 0
        while db >= floor {
            defer { db -= step; index += 1 }
            guard index % every == 0 else { continue }
            let line = ((1 - (db - floor) / range) * Double(height)).rounded() + 0.5
            let centre = line < 12 ? line + labelHalfHeight : line - labelHalfHeight
            if let last = result.last, abs(centre - last.y) < minSpacing { continue }
            result.append((db, centre))
        }
        return result
    }

    var body: some View {
        ZStack {
            LyraDS.Palette.void
            if let renderer {
                LyraMetalView(renderer: renderer, preferredFPS: bridge.targetFps)
            } else if rendererFailed {
                Text("Metal unavailable")
                    .foregroundStyle(LyraDS.Palette.textMuted)
            }
            grid
                .allowsHitTesting(false)
            NoiseFloorLine()
                .allowsHitTesting(false)
            PeakLabelsView()
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Spectrum")
        .onAppear(perform: makeRendererIfNeeded)
    }

    private func makeRendererIfNeeded() {
        guard renderer == nil, !rendererFailed else { return }
        guard let ctx = MetalContext.shared,
              let r = try? NeonSpectrumRenderer(bridge: bridge, context: ctx) else {
            rendererFailed = true
            return
        }
        renderer = r
    }

    private var grid: some View {
        let floor = bridge.dbFloor
        let ceiling = bridge.dbCeiling
        let lineOpacity = Self.gridOpacity(level: bridge.gridLevel)
        return Canvas { ctx, size in
            guard size.width > 0, size.height > 0, ceiling > floor else { return }
            let range = ceiling - floor
            let line = GraphicsContext.Shading.color(.white.opacity(lineOpacity))

            var db = (floor / Self.dbStep).rounded(.up) * Self.dbStep
            while db <= ceiling {
                let y = ((1 - (db - floor) / range) * size.height).rounded() + 0.5
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(path, with: line, lineWidth: 1)
                db += Self.dbStep
            }

            for label in Self.labelPositions(height: size.height, floor: floor, ceiling: ceiling,
                                             step: Self.dbStep) {
                let text = Text("\(Int(label.db))")
                    .font(LyraDS.Font.label(size: 9))
                    .foregroundStyle(LyraDS.Palette.textDim)
                ctx.draw(text, at: CGPoint(x: 4, y: label.y), anchor: .leading)
            }

            for i in 1...Self.verticalDivisions {
                let x = (size.width * CGFloat(i) / CGFloat(Self.verticalDivisions + 1)).rounded() + 0.5
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(path, with: line, lineWidth: 1)
            }
        }
    }
}

/// The Qt panadapter's noise-floor reference: a dashed line at the measured floor with an
/// "NF -98 dBFS" label at its right end, in the Prefs colour. Shown while the setting is on and
/// the floor lies inside the drawn dB range.
struct NoiseFloorLine: View {
    @Environment(SpectrumBridge.self) private var bridge

    nonisolated static func color(rgb: UInt32) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
              blue: Double(rgb & 0xFF) / 255)
    }

    var body: some View {
        let floor = bridge.dbFloor, ceiling = bridge.dbCeiling
        if bridge.noiseFloorVisible, let nf = bridge.noiseFloorDb {
            let color = Self.color(rgb: bridge.noiseFloorRGB)
            GeometryReader { geo in
                if let y = NoiseFloorTracker.lineY(floorDb: nf, dbFloor: floor, dbCeiling: ceiling,
                                                   height: geo.size.height) {
                    let lineY = y.rounded() + 0.5
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: lineY))
                        p.addLine(to: CGPoint(x: geo.size.width, y: lineY))
                    }
                    .stroke(color.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                    Text(NoiseFloorTracker.label(floorDb: nf))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(color)
                        .shadow(color: .black.opacity(0.8), radius: 1)
                        .lineLimit(1).fixedSize()
                        // Right end, just above the line; below it when the line is near the top.
                        .frame(width: max(geo.size.width - 8, 0), alignment: .trailing)
                        .offset(y: lineY >= 16 ? lineY - 15 : lineY + 2)
                }
            }
        }
    }
}

/// The Qt panadapter's peak flags: each labelled peak gets its audio frequency over its dB (each
/// line on its own setting) near the top, alternating between two rows so neighbours don't
/// collide, with a thin line down to a dot on the signal. In the Prefs peak colour.
///
/// Two departures from the QML, which overlapped: rows alternate left to right (Qt alternated by
/// strength, so two neighbours could share a row), and the second row clears a two-line label
/// (Qt's fixed 38 pt only cleared one line, where this still lands).
struct PeakLabelsView: View {
    @Environment(SpectrumBridge.self) private var bridge

    nonisolated static let lineHeight: CGFloat = 13

    /// Label top, in points from the top, for the peak `rank`th from the left: even ranks on the
    /// first row, odd ranks on a second row just below a `lines`-line label.
    nonisolated static func flagTop(rank: Int, lines: Int) -> CGFloat {
        rank % 2 == 0 ? 20 : 20 + CGFloat(lines) * lineHeight + 5
    }

    /// Each peak's place counting from the left, for `marks` in any order.
    nonisolated static func leftToRightRanks(_ marks: [SpectrumPeak]) -> [Int] {
        var ranks = [Int](repeating: 0, count: marks.count)
        for (rank, i) in marks.indices.sorted(by: { marks[$0].frac < marks[$1].frac }).enumerated() {
            ranks[i] = rank
        }
        return ranks
    }

    /// Where the peak's signal sits, kept below its label.
    nonisolated static func signalY(db: Float, dbFloor: Double, dbCeiling: Double, height: CGFloat,
                                    labelBottom: CGFloat) -> CGFloat {
        guard dbCeiling > dbFloor else { return labelBottom + 4 }
        let norm = min(max((Double(db) - dbFloor) / (dbCeiling - dbFloor), 0), 1)
        return max(labelBottom + 4, (1 - CGFloat(norm)) * height)
    }

    var body: some View {
        let settings = bridge.peakLabels, marks = bridge.peakMarks
        if settings.any, !marks.isEmpty {
            let color = NoiseFloorLine.color(rgb: settings.rgb)
            let lines = (settings.showAudioHz ? 1 : 0) + (settings.showDb ? 1 : 0)
            let floor = bridge.dbFloor, ceiling = bridge.dbCeiling
            let ranks = Self.leftToRightRanks(marks)
            GeometryReader { geo in
                ForEach(Array(marks.enumerated()), id: \.offset) { i, mark in
                    let x = CGFloat(mark.frac) * geo.size.width
                    let top = Self.flagTop(rank: ranks[i], lines: lines)
                    let bottom = top + CGFloat(lines) * Self.lineHeight
                    let y = Self.signalY(db: mark.db, dbFloor: floor, dbCeiling: ceiling,
                                         height: geo.size.height, labelBottom: bottom)
                    Path { p in
                        p.move(to: CGPoint(x: x, y: bottom))
                        p.addLine(to: CGPoint(x: x, y: y))
                    }
                    .stroke(color.opacity(0.6), lineWidth: 1)
                    Circle().fill(color).frame(width: 5, height: 5).position(x: x, y: y)
                    VStack(spacing: 0) {
                        if settings.showAudioHz { Text(SpectrumTraceProcessor.peakHzText(mark.audioHz)) }
                        if settings.showDb { Text(SpectrumTraceProcessor.peakDbText(mark.db)) }
                    }
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(color)
                    .shadow(color: .black.opacity(0.8), radius: 1)
                    .lineLimit(1).fixedSize()
                    .frame(height: CGFloat(lines) * Self.lineHeight)
                    .position(x: min(max(x, 24), max(geo.size.width - 24, 24)),
                              y: top + CGFloat(lines) * Self.lineHeight / 2)
                }
            }
        }
    }
}

#Preview {
    NeonSpectrumView()
        .environment(SpectrumBridge.mock())
        .frame(width: 900, height: 320)
}
