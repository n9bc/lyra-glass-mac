import SwiftUI

/// Band-plan strip, band and licence-class edges, passband and VFO line laid over the
/// Metal spectrum. Display-only:
/// the clickable parts (spot and landmark labels, channel segments) are `SpectrumOverlayControls`,
/// which sits above the gesture surface. All positions come from `FrequencyAxis`.
struct SpectrumOverlays: View {
    let display: DisplaySnapshot
    let axis: FrequencyAxis
    /// The manual notches to draw (Main stack only; the caller passes none for Sub).
    var notches: [NotchInfo] = []
    /// Room kept clear at the right end of the band-plan strip (for the "Sample" marker).
    var bandPlanTrailingInset: CGFloat = 0

    /// Draws the grab handles on the passband edges (Main spectrum only).
    var showsPassbandHandles = false

    /// Pane height, for the full-height edge lines and the split cue.
    var height: CGFloat = .infinity

    static let bandPlanHeight: CGFloat = 14
    nonisolated static let subCueY: CGFloat = 80

    /// The Qt strip coloured a segment by its kind (CW blue, DIG magenta, SSB green, FM orange,
    /// MIX teal, BC olive); these are the nearest theme tokens. The operator's own colour for a
    /// kind wins when set.
    nonisolated static func color(for kind: BandPlanKind) -> Color {
        switch kind {
        case .cw: LyraDS.Palette.electricBlue
        case .digital: LyraDS.Palette.magenta
        case .cwDigital: LyraDS.Palette.pink
        case .phone: LyraDS.Palette.green
        case .fm: LyraDS.Palette.yellow
        case .mixed, .channel: LyraDS.Palette.cyan
        case .broadcast: LyraDS.Palette.textMuted
        }
    }

    nonisolated static func color(for segment: BandPlanSegment) -> Color {
        segment.colorRGB.map { NoiseFloorLine.color(rgb: $0) } ?? color(for: segment.kind)
    }

    /// Band edges: red dashed lines the full height, labelled "40m EDGE". Licence-class edges:
    /// thinner amber dashed lines labelled with the class, above the band-edge labels, so the two
    /// can't be mistaken for each other. Both as the Qt panadapter drew them.
    nonisolated static let bandEdgeColor = Color(hex: "#FF5050")
    nonisolated static let bandEdgeLabelColor = Color(hex: "#FF8080")
    nonisolated static let classEdgeColor = Color(hex: "#FFB000")
    nonisolated static let classEdgeLabelColor = Color(hex: "#FFC65A")
    nonisolated static func bandEdgeLabel(_ band: String) -> String { "\(band) EDGE" }
    /// Label baselines, up from the bottom of the spectrum.
    nonisolated static let bandEdgeLabelLift: CGFloat = 16
    nonisolated static let classEdgeLabelLift: CGFloat = 30

    /// Transmit markers (split VFO B, XIT): lime while armed, red while keyed. RIT's dial line is
    /// pale blue. As the Qt panadapter drew them.
    nonisolated static let txArmedColor = Color(hex: "#A6FF00")
    nonisolated static let txKeyedColor = Color(hex: "#FF4136")
    nonisolated static let ritDialColor = Color(hex: "#7FB0FF")
    nonisolated static func txColor(keyed: Bool) -> Color { keyed ? txKeyedColor : txArmedColor }
    /// The split passband's fill: stronger while keyed.
    nonisolated static func splitFillOpacity(keyed: Bool) -> Double { keyed ? 0.22 : 0.10 }

    /// The logbook's colours for a spot it needs, as its own lists use them.
    nonisolated static let newDxccColor = Color(hex: "#E9382D")
    nonisolated static let newBandColor = Color(hex: "#25B455")

    /// A spot the logbook needs wears that colour; otherwise its kind's.
    nonisolated static func color(for spot: Spot) -> Color {
        guard spot.kind == .dx, !spot.worked else { return color(for: spot.kind) }
        switch spot.need {
        case .newDxcc: return newDxccColor
        case .newBand: return newBandColor
        case nil: return color(for: spot.kind)
        }
    }

    nonisolated static func color(for kind: SpotKind) -> Color {
        switch kind {
        case .dx: LyraDS.Palette.cyan
        case .watering: LyraDS.Palette.yellow
        case .beacon: LyraDS.Palette.green
        case .own: LyraDS.Palette.magenta
        }
    }

    /// Sub drawn on the Main spectrum (no RX2 spectrum): a green carrier line and passband box,
    /// or an edge cue when the carrier is outside the span.
    @ViewBuilder
    private func subOverlay(_ sub: SubOverlay, width w: CGFloat) -> some View {
        let green = LyraDS.Palette.green
        if let cue = sub.offSpan {
            Text(cue == .left ? "\u{25C0} SUB" : "SUB \u{25B6}")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(green).lineLimit(1).fixedSize()
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(LyraDS.Palette.void.opacity(0.85)))
                .frame(width: w, alignment: cue == .left ? .leading : .trailing)
                .offset(y: Self.subCueY)
                .accessibilityLabel(cue == .left ? "Sub receiver is below the span" : "Sub receiver is above the span")
        } else {
            let x0 = max(axis.x(for: sub.passband.lowerBound), 0)
            let x1 = min(axis.x(for: sub.passband.upperBound), w)
            if x1 > x0 {
                Rectangle().fill(green.opacity(0.12))
                    .frame(width: x1 - x0).offset(x: x0, y: Self.bandPlanHeight)
            }
            Rectangle().fill(green)
                .frame(width: 1.5).offset(x: axis.x(for: sub.carrierHz) - 0.75, y: Self.bandPlanHeight)
        }
    }

    /// Each notch as a translucent band centred on its offset from the display centre (H17: no
    /// CTUN dial offset), brighter while active.
    @ViewBuilder
    private func notchOverlay(width w: CGFloat) -> some View {
        let span = Double(display.spanHighHz - display.spanLowHz)
        ForEach(span > 0 ? Array(notches.enumerated()) : [], id: \.offset) { i, n in
            let bandWidth = NotchModel.drawWidth(widthHz: n.widthHz, width: Double(w), spanHz: span)
            let cx = NotchModel.x(offsetHz: n.offsetHz, width: Double(w), spanHz: span)
            Rectangle().fill(LyraDS.Palette.magenta.opacity(n.active ? 0.16 : 0.08))
                .frame(width: bandWidth).offset(x: cx - bandWidth / 2, y: Self.bandPlanHeight)
                .accessibilityLabel("Notch \(i + 1), \(Int(n.widthHz.rounded())) hertz wide, \(Int(n.offsetHz.rounded())) hertz from the centre")
        }
    }

    /// A full-height marker line below the band-plan strip, with an optional label at its top.
    @ViewBuilder
    private func markerLine(at hz: Int64, color: Color, width lineWidth: CGFloat, opacity: Double,
                            label: String?, paneWidth w: CGFloat) -> some View {
        let x = axis.x(for: hz)
        if x >= 0, x <= w {
            Rectangle().fill(color.opacity(opacity))
                .frame(width: lineWidth).offset(x: x - lineWidth / 2, y: Self.bandPlanHeight)
                .accessibilityHidden(true)
            if let label {
                Text(label)
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(color)
                    .fixedSize()
                    .offset(x: x + 3, y: Self.bandPlanHeight + 2)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Split's VFO B (passband, carrier and "TX", or an edge cue when off the span), RIT's dial
    /// line and XIT's transmit line.
    @ViewBuilder
    private func txMarkers(width w: CGFloat) -> some View {
        let ink = Self.txColor(keyed: display.txKeyed)
        if let dial = display.ritDialHz {
            markerLine(at: dial, color: Self.ritDialColor, width: 1, opacity: 0.7, label: "DIAL", paneWidth: w)
        }
        if let xit = display.xitTxHz {
            markerLine(at: xit, color: ink, width: 2, opacity: 0.85, label: nil, paneWidth: w)
        }
        if let split = display.splitTx {
            if let cue = split.offSpan {
                Text(cue == .left ? "\u{25C0} TX" : "TX \u{25B6}")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ink).lineLimit(1).fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 4).fill(LyraDS.Palette.void.opacity(0.88)))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ink, lineWidth: 1))
                    .padding(.horizontal, 6)
                    .frame(width: w, height: height.isFinite ? height : nil,
                           alignment: cue == .left ? .leading : .trailing)
                    .accessibilityLabel(cue == .left ? "Split transmit frequency is below the span"
                                                     : "Split transmit frequency is above the span")
            } else {
                let x0 = max(axis.x(for: split.passband.lowerBound), 0)
                let x1 = min(axis.x(for: split.passband.upperBound), w)
                if x1 > x0 {
                    Rectangle().fill(ink.opacity(Self.splitFillOpacity(keyed: display.txKeyed)))
                        .frame(width: max(x1 - x0, 2)).offset(x: x0, y: Self.bandPlanHeight)
                        .accessibilityHidden(true)
                }
                markerLine(at: split.carrierHz, color: ink, width: 2, opacity: 0.9, label: "TX", paneWidth: w)
            }
        }
    }

    /// One dashed line per edge from below the band-plan strip to the bottom, and its label
    /// near the bottom, kept inside the pane.
    private func edgeLines(width w: CGFloat) -> some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            func draw(_ marks: [BandEdgeMarker], color: Color, labelColor: Color, lineWidth: CGFloat,
                      dash: [CGFloat], lift: CGFloat, label: (String) -> String) {
                for m in marks {
                    let x = axis.x(for: m.hz)
                    guard x >= 0, x <= size.width else { continue }
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: Self.bandPlanHeight))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(line, with: .color(color.opacity(0.85)),
                               style: StrokeStyle(lineWidth: lineWidth, dash: dash))
                    let text = ctx.resolve(Text(label(m.label))
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(labelColor))
                    let ts = text.measure(in: size)
                    let tx = min(max(x + 2, 0), max(size.width - ts.width, 0))
                    ctx.draw(text, at: CGPoint(x: tx, y: size.height - lift), anchor: .bottomLeading)
                }
            }
            draw(display.bandEdges, color: Self.bandEdgeColor, labelColor: Self.bandEdgeLabelColor,
                 lineWidth: 2, dash: [5, 5], lift: Self.bandEdgeLabelLift, label: Self.bandEdgeLabel)
            draw(display.classEdges, color: Self.classEdgeColor, labelColor: Self.classEdgeLabelColor,
                 lineWidth: 1, dash: [4, 6], lift: Self.classEdgeLabelLift, label: { $0 })
        }
        .frame(width: w, height: height.isFinite ? height : nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    var body: some View {
        let w = axis.width
        let pb = display.mainPassband
        let pbX = max(axis.x(for: pb.lowerBound), 0)
        let pbEnd = min(axis.x(for: pb.upperBound), w)
        let vfoX = axis.x(for: display.mainCarrierHz)
        ZStack(alignment: .topLeading) {
            if pbEnd > pbX {
                Rectangle().fill(LyraDS.Palette.cyan.opacity(0.10))
                    .frame(width: pbEnd - pbX).offset(x: pbX, y: Self.bandPlanHeight)
            }
            if showsPassbandHandles {
                ForEach(Array([pb.lowerBound, pb.upperBound].enumerated()), id: \.offset) { _, hz in
                    let x = axis.x(for: hz)
                    if x >= 0, x <= w {
                        Rectangle().fill(LyraDS.Palette.cyan.opacity(0.55))
                            .frame(width: 2).offset(x: x - 1, y: Self.bandPlanHeight)
                            .accessibilityHidden(true)
                    }
                }
            }
            if let sub = display.subOverlay { subOverlay(sub, width: w) }
            notchOverlay(width: w)
            if !display.bandEdges.isEmpty || !display.classEdges.isEmpty { edgeLines(width: w) }
            txMarkers(width: w)
            if display.bandPlanVisible {
                ForEach(Array(display.bandPlan.enumerated()), id: \.offset) { _, seg in
                    let x0 = max(axis.x(for: seg.lowHz), 0)
                    let x1 = min(axis.x(for: seg.highHz), w - bandPlanTrailingInset)
                    if x1 > x0 {
                        Text(seg.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LyraDS.Palette.void)
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .padding(.horizontal, 4)
                            .frame(width: x1 - x0, height: Self.bandPlanHeight, alignment: .leading)
                            .background(Self.color(for: seg))
                            .clipped()
                            .offset(x: x0)
                            .accessibilityHidden(true)
                    }
                }
            }
            Rectangle().fill(LyraDS.Palette.yellow)
                .frame(width: 1.5).offset(x: vfoX - 0.75, y: Self.bandPlanHeight)
        }
        .frame(width: w, alignment: .topLeading)
        .clipped()
    }
}

/// The clickable overlay items: spot and landmark labels, and 60 m channel segments. It is laid
/// ABOVE the gesture surface in the stack's ZStack, so its items win the hit test where they are;
/// everywhere else it is empty (every child is individually positioned and the container has no
/// background or content shape), so clicks, drags and scrolls fall through to the surface below.
/// Clicks send commands through `send`; when `status` is unavailable the items are disabled and
/// carry the reason as their tooltip.
struct SpectrumOverlayControls: View {
    let display: DisplaySnapshot
    let axis: FrequencyAxis
    /// The `.spots` capability.
    let status: CapabilityStatus
    var bandPlanTrailingInset: CGFloat = 0
    /// The most spot labels shown at once until the operator sets their own.
    nonisolated static let defaultMaxLabels = 30
    /// Pane height: how many staircase steps there is room for.
    var height: CGFloat = .infinity
    /// The most spot labels shown at once (landmarks not counted); 0 = no limit.
    var maxLabels: Int = 0
    let send: (RadioCommand) -> Void

    /// The command a spot or landmark label sends: a landmark tunes (guarded), a spot activates.
    nonisolated static func command(for spot: Spot) -> RadioCommand {
        switch spot.kind {
        case .watering, .beacon: .tuneLandmark(hz: spot.frequencyHz, mode: spot.mode ?? "")
        case .dx, .own: .activateSpot(call: spot.call)
        }
    }

    nonisolated static func help(for spot: Spot) -> String {
        switch spot.kind {
        case .watering, .beacon:
            "Tune to \(spot.label) at \(ConsoleFormat.frequency(spot.frequencyHz))\(spot.mode.map { " " + $0 } ?? "")"
                + (spot.detail.map { "\nNow: \($0)" } ?? "")
        case .dx, .own: "Tune to \(spot.call) at \(ConsoleFormat.frequency(spot.frequencyHz))"
            + (spot.worked ? "\nWorked" : spot.need == .newDxcc ? "\nNew DXCC" : spot.need == .newBand ? "\nNew band" : "")
        }
    }

    /// A CB channel tick tunes to the channel in its region's mode, guarded like a landmark.
    nonisolated static func command(for channel: CbChannelMarker) -> RadioCommand {
        .tuneLandmark(hz: channel.hz, mode: channel.mode)
    }

    nonisolated static func help(for channel: CbChannelMarker) -> String {
        "Tune to CB \(channel.label) at \(ConsoleFormat.frequency(channel.hz)) \(channel.mode)"
            + (channel.note.isEmpty ? "" : "\n\(channel.note)")
    }

    nonisolated static func isLandmark(_ spot: Spot) -> Bool { spot.kind == .watering || spot.kind == .beacon }

    /// The staircase for `spots`, with the overflow count's corner of the top step kept clear
    /// whenever there is an overflow. `width` measures a label (injected for tests).
    nonisolated static func layout(_ spots: [Spot], axis: FrequencyAxis, height: CGFloat, maxLabels: Int,
                                   width: (Spot) -> CGFloat) -> SpotLabelPlacement {
        let items = spots.map {
            SpotLabelItem(id: $0.id, x: axis.x(for: $0.frequencyHz), width: width($0),
                          isLandmark: isLandmark($0), worked: $0.worked, addedMs: $0.addedMs)
        }
        let steps = SpotStaircase.stepCount(paneHeight: height)
        let open = SpotStaircase.place(items, steps: steps, maxLabels: maxLabels)
        guard !open.overflow.isEmpty else { return open }
        // Room for the widest count it could need.
        let corner = SpotLabelMetrics.width(label: overflowText(items.count), flag: nil) + overflowInset
        return SpotStaircase.place(items, steps: steps, maxLabels: maxLabels, topStepEndsAt: axis.width - corner)
    }

    /// A worked spot's label is dimmed; it stays clickable.
    nonisolated static func labelOpacity(worked: Bool) -> Double { worked ? 0.45 : 1 }

    nonisolated static func overflowText(_ count: Int) -> String { "+\(count)" }
    /// The overflow count's gap from the pane's right edge.
    nonisolated static let overflowInset: CGFloat = 4

    /// The overflow count's tooltip: the labels it stands for, by frequency.
    nonisolated static func overflowHelp(_ hidden: [Spot]) -> String {
        hidden.sorted { $0.frequencyHz < $1.frequencyHz }
            .map { "\(SpotLabelMetrics.text(label: $0.label, flag: $0.flag))  \(ConsoleFormat.frequency($0.frequencyHz))" }
            .joined(separator: "\n")
    }

    /// Where a channel label sits: just under the band-plan strip, above the staircase.
    nonisolated static let cbChannelY: CGFloat = 21

    private func tooltip(_ normal: String) -> String { ConsoleAvailability.help(status, normal: normal) }

    /// "+N" at the right end of the top step. Hovering names the labels it stands for; clicking
    /// lists them to tune.
    private func overflowCount(_ hidden: [Spot], paneWidth w: CGFloat) -> some View {
        let c = LyraDS.Palette.textMuted
        return Menu {
            ForEach(hidden.sorted { $0.frequencyHz < $1.frequencyHz }, id: \.id) { spot in
                Button("\(SpotLabelMetrics.text(label: spot.label, flag: spot.flag))  \(ConsoleFormat.frequency(spot.frequencyHz))") { send(Self.command(for: spot)) }
            }
        } label: {
            Text(Self.overflowText(hidden.count))
                .font(.system(size: SpotLabelMetrics.fontSize, weight: .semibold, design: .monospaced))
                .foregroundStyle(c).lineLimit(1).fixedSize()
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(LyraDS.Palette.void.opacity(0.85)))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(c, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: max(w - Self.overflowInset, 0), alignment: .trailing)
        .offset(y: SpotStaircase.firstStepY)
        .disabled(ConsoleAvailability.isDisabled(status))
        .help(tooltip(Self.overflowHelp(hidden)))
        .accessibilityLabel("\(hidden.count) more spots")
    }

    var body: some View {
        let w = axis.width
        // Live, the mapper already applied the flags; in sample mode the Spots chip hides spots
        // but not landmarks.
        let shown = display.spots.filter {
            axis.contains($0.frequencyHz) && (display.spotsVisible || $0.kind == .watering || $0.kind == .beacon)
        }
        let placement = Self.layout(shown, axis: axis, height: height, maxLabels: maxLabels) {
            SpotLabelMetrics.width(label: $0.label, flag: $0.flag)
        }
        let placed = shown.filter { placement.steps[$0.id] != nil }
        let hidden = shown.filter { placement.steps[$0.id] == nil }
        ZStack(alignment: .topLeading) {
            if display.bandPlanVisible {
                ForEach(Array(display.bandPlan.enumerated()), id: \.offset) { _, seg in
                    if seg.kind == .channel, let qsy = seg.channelQsyHz {
                        let x0 = max(axis.x(for: seg.lowHz), 0)
                        let x1 = min(axis.x(for: seg.highHz), w - bandPlanTrailingInset)
                        if x1 > x0 {
                            Button { send(.tuneChannel(qsyHz: qsy)) } label: {
                                Color.clear.frame(width: x1 - x0, height: SpectrumOverlays.bandPlanHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: x0)
                            .disabled(ConsoleAvailability.isDisabled(status))
                            .help(tooltip("Tune to \(seg.label) at \(ConsoleFormat.frequency(qsy)) USB"))
                            .accessibilityLabel("Channel \(seg.label), \(ConsoleFormat.frequency(qsy))")
                        }
                    }
                }
            }
            ForEach(display.cbChannels.filter { axis.contains($0.hz) }, id: \.hz) { ch in
                Button { send(Self.command(for: ch)) } label: {
                    Text(ch.label)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.textMuted).lineLimit(1).fixedSize()
                        .padding(.horizontal, 2)
                        .background(LyraDS.Palette.void.opacity(0.6))
                }
                .buttonStyle(.plain)
                .position(x: axis.x(for: ch.hz), y: Self.cbChannelY)
                .disabled(ConsoleAvailability.isDisabled(status))
                .help(tooltip(Self.help(for: ch)))
                .accessibilityLabel("CB \(ch.label)\(ch.note.isEmpty ? "" : ", " + ch.note)")
            }
            ForEach(placed, id: \.id) { spot in
                let c = SpectrumOverlays.color(for: spot)
                Button { send(Self.command(for: spot)) } label: {
                    Text(SpotLabelMetrics.text(label: spot.label, flag: spot.flag))
                        .font(.system(size: SpotLabelMetrics.fontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(c).lineLimit(1).fixedSize()
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(LyraDS.Palette.void.opacity(0.85)))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(c, lineWidth: 1))
                        .opacity(Self.labelOpacity(worked: spot.worked))
                }
                .buttonStyle(.plain)
                .position(x: axis.x(for: spot.frequencyHz),
                          y: SpotStaircase.stepY(placement.steps[spot.id] ?? 0) + SpotStaircase.stepHeight / 2)
                .disabled(ConsoleAvailability.isDisabled(status))
                .help(tooltip(Self.help(for: spot)))
                .accessibilityLabel(Self.isLandmark(spot) ? "Landmark \(spot.label)"
                                    : "Spot \(spot.call)\(spot.worked ? ", worked" : "")")
            }
            if !hidden.isEmpty { overflowCount(hidden, paneWidth: w) }
        }
        .frame(width: w, alignment: .topLeading)
        .clipped()
    }
}
