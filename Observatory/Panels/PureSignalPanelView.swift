import SwiftUI

// PureSignal (src/qml/PsPanel.qml) and Amp View (src/qml/AmpViewPanel.qml): the transmit-side bench
// panels, opened by the console only while console TX is on. Both read the radio stream's PS
// state ("stream"), polled while the window shows. The 2-tone test keys through the console's
// TxController (the same press as the deck's 2-Tone), never a raw MOX setter. The Qt dock's
// Voice (noise) test is not here: TxController has no press for it yet.

enum PsMath {
    /// Feedback level zones: teal below 129 (low), green 129…181, red above 181 (hot).
    enum FbZone: Equatable { case idle, low, ok, hot }

    static func fbZone(feedback: Int, transmitting: Bool, live: Bool) -> FbZone {
        guard transmitting && live else { return .idle }
        if feedback > 181 { return .hot }
        if feedback >= 129 { return .ok }
        return .low
    }

    /// PureSignal stays off in the digital, CW and FM modes (of the focused receiver).
    static func isLockedMode(_ mode: String) -> Bool {
        ["DIGU", "DIGL", "DRM", "CWL", "CWU", "FM"].contains(mode.uppercased())
    }

    /// The focused receiver's mode: RX2's while it is on and focused.
    static func focusedMode(rx1: String, rx2: String, subEnabled: Bool, focusedRx: Int) -> String {
        subEnabled && focusedRx == 2 ? rx2 : rx1
    }

    /// 2-tone is offered while PS is live, unless TUNE (not 2-tone) holds the key.
    static func twoToneAllowed(live: Bool, tune: Bool, twoTone: Bool) -> Bool {
        live && (!tune || twoTone)
    }

    /// GetPSInfo slot `i`, or 0.
    static func slot(_ info: [Double], _ i: Int) -> Double { info.indices.contains(i) ? info[i] : 0 }

    static func hex(_ v: Double) -> String { "0x" + String(Int(max(v, 0)), radix: 16) }

    /// A feedback receiver's level: "n/a" with no feed or no reading.
    static func ddcText(_ dbfs: Int, feedSpr: Int) -> String {
        feedSpr <= 0 || dbfs <= -999 ? "n/a" : "\(dbfs) dB"
    }

    /// The compression shelf's colour for |out − in| at one drive level.
    static func shelfColor(error e: Double) -> Color {
        e < 0.04 ? Color(hex: "#36d6ff") : e < 0.12 ? Color(hex: "#5dff9a")
            : e < 0.22 ? Color(hex: "#ff9a3c") : Color(hex: "#ff4d4d")
    }

    /// The plot's 0…1 axes leave 15 % headroom.
    static func axis(_ v: Double) -> Double { min(max(v, 0), 1) / 1.15 }

    /// The paired points of a curve, skipping any that are not ≥ 0.
    static func points(_ xs: [Double], _ ys: [Double]) -> [(x: Double, y: Double)] {
        zip(xs, ys).filter { $0 >= 0 && $1 >= 0 }.map { ($0, $1) }
    }

    static func doubles(_ v: SettingValue?) -> [Double] { (v?.listValue ?? []).map { $0.doubleValue ?? .nan } }
}

/// While a bench panel shows, its view re-reads the stream five times a second.
@MainActor @Observable
final class PanelPoll {
    var open = false
}

private struct Polled<Content: View>: View {
    let poll: PanelPoll
    @ViewBuilder let content: () -> Content

    var body: some View {
        if poll.open {
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in content() }
        } else {
            content()
        }
    }
}

private var psOrange: Color { LyraDS.Palette.schemed(Color(hex: "#ff9a3c")) }

private func fbColor(_ z: PsMath.FbZone) -> Color {
    switch z {
    case .idle: LyraDS.Palette.textMuted
    case .low: Color(hex: "#2ec4d4")
    case .ok: Color(hex: "#3ecf6a")
    case .hot: Color(hex: "#e23d3d")
    }
}

/// A bordered readout chip (ATT, FB), lit while transmitting with PS live.
private struct PsChip: View {
    let text: String
    let color: Color
    let lit: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: lit ? .bold : .regular))
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(lit ? LyraDS.Palette.schemed(Color(hex: "#30200c"), .white.opacity(0.1)) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(color, lineWidth: lit ? 2 : 1))
    }
}

struct PureSignalPanelView: View {
    let stream: PanelObjectStore
    let prefs: PanelObjectStore
    let poll: PanelPoll
    /// A console transmit press ("2-Tone"), through TxController.
    let press: (String) -> Void

    var body: some View {
        Polled(poll: poll) { content }
    }

    private var content: some View {
        let mode = PsMath.focusedMode(rx1: prefs.string("mode"), rx2: prefs.string("modeRx2"),
                                      subEnabled: stream.bool("subEnabled"), focusedRx: stream.int("focusedRx"))
        let digital = PsMath.isLockedMode(mode)
        let locked = stream.bool("psDigitalLockout") || digital
        let live = stream.bool("psLiveArmed") && !digital
        let tx = stream.bool("moxActive")
        let twoTone = stream.bool("twoToneEnabled")
        let zone = PsMath.fbZone(feedback: stream.int("psFeedbackLevel"), transmitting: tx, live: live)
        return VStack(alignment: .leading, spacing: 10) {
            PanelHeader("PureSignal", subtitle: "Dummy load first",
                        warning: locked ? "Off in \(mode.uppercased())" : nil) {
                EmptyView()
            }
            .help(locked
                  ? "PureSignal stays off in DIGU / DIGL / DRM / CWL / CWU / FM. ON comes back when you leave those modes. Dummy load first."
                  : "ON arms PureSignal (first ON records the coupler). 2-tone keys a dummy-load test. Reset restarts cal without changing ATT.")
            HStack(spacing: 10) {
                Button(live ? "ON" : "OFF") { stream.set("psArmed", .bool(!stream.bool("psArmed"))) }
                    .buttonStyle(ConsoleChipButtonStyle(live ? .warn : .plain))
                    .disabled(locked)
                    .help("Arm PureSignal. The first ON records the coupler attestation.")
                Button("2-tone") { press("2-Tone") }
                    .buttonStyle(ConsoleChipButtonStyle(twoTone ? .sub : .plain))
                    .disabled(!PsMath.twoToneAllowed(live: live, tune: stream.bool("tuneEnabled"), twoTone: twoTone))
                    .help(twoTone ? "Unkey and stop the 2-tone test." : "Key a 2-tone test into the dummy load (through the console's TX switch).")
                Spacer()
                PsChip(text: "ATT \(stream.int("psAutoAttDb")) dB", color: tx && live ? psOrange : LyraDS.Palette.textMuted,
                       lit: tx && live)
                    .help("PS auto-att, remembered per TX band. Hunts from live FB. 0 dB is normal when FB is already in band. HL2: TX step-att −28…+31 dB.")
                PsChip(text: "FB \(stream.int("psFeedbackLevel"))", color: fbColor(zone), lit: false)
                    .help("Coupler FB. Teal below 129 (low), green 129–181, red above 181 (hot).")
                Button("Reset") { stream.call("resetPureSignal") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .disabled(!live)
                    .help("Restart calibration without changing ATT.")
            }
            WhyNotSending()
            Spacer(minLength: 0)
        }
        .padding(14)
    }
}

struct AmpViewPanelView: View {
    let stream: PanelObjectStore
    let poll: PanelPoll

    var body: some View {
        Polled(poll: poll) { content }
    }

    private var content: some View {
        let live = stream.bool("psLiveArmed")
        let tx = stream.bool("moxActive")
        let info = PsMath.doubles(stream.value("psInfo"))
        let feedSpr = stream.int("psFeedSpr")
        let zone = PsMath.fbZone(feedback: stream.int("psFeedbackLevel"), transmitting: tx, live: live)
        let mono = Font.system(size: 11, design: .monospaced)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("AMP VIEW").font(.system(size: 13, weight: .bold)).foregroundStyle(psOrange)
                PsChip(text: "FB \(stream.int("psFeedbackLevel"))", color: fbColor(zone), lit: false)
                    .help("Coupler FB. Teal below 129 (low), green 129–181, red above 181 (hot).")
                Text("ATT \(stream.int("psAutoAttDb")) dB  st \(stream.int("psFsmState"))  cal \(stream.int("psCalCount"))  \(stream.bool("psCorrecting") ? "correcting" : "idle")    D0 \(PsMath.ddcText(stream.int("psDdc0Dbfs"), feedSpr: feedSpr))  D1 \(PsMath.ddcText(stream.int("psDdc1Dbfs"), feedSpr: feedSpr))")
                    .font(.system(size: 12))
                    .foregroundStyle(tx && live ? LyraDS.Palette.textPrimary : LyraDS.Palette.textMuted)
                    .lineLimit(1)
            }
            FlowLayout(spacing: 14) {
                Text("txrx \(Int(PsMath.slot(info, 0)))")
                Text("mag \(Int(PsMath.slot(info, 1)))")
                Text("phc \(Int(PsMath.slot(info, 2)))")
                Text("phs \(Int(PsMath.slot(info, 3)))")
                Text("sln.chk " + PsMath.hex(PsMath.slot(info, 6)))
                    .foregroundStyle(PsMath.slot(info, 6) != 0 ? psOrange : LyraDS.Palette.textMuted)
                Text("rxs \(Int(PsMath.slot(info, 7)))")
                Text("dg.cnt \(Int(PsMath.slot(info, 13)))")
                    .foregroundStyle(PsMath.slot(info, 13) != 0 ? psOrange : LyraDS.Palette.textMuted)
            }
            .font(mono)
            .foregroundStyle(LyraDS.Palette.textMuted)
            AmpTransferPlot(magX: PsMath.doubles(stream.value("psAmpMagX")), magY: PsMath.doubles(stream.value("psAmpMagY")),
                            corrX: PsMath.doubles(stream.value("psAmpCorrX")), corrY: PsMath.doubles(stream.value("psAmpCorrY")))
                .frame(minHeight: 220)
            Text("Locked: green measured rides the white diagonal; cyan is the inverse bow (shelf cyan/green). Snap copies live GetPk. Hold freezes the plot.")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text("GetPk").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                Text(String(format: "%.3f", stream.double("psMaxTx"))).font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(LyraDS.Palette.textPrimary)
                Button("Snap") { stream.call("capturePsGetPk") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .help("Copy the live TX peak into the held GetPk value. Plot keeps updating.")
                Text(String(format: "%.3f", stream.double("psGetPk"))).font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(psOrange)
                Button("Hold") { stream.set("psAmpPlotHeld", .bool(!stream.bool("psAmpPlotHeld"))) }
                    .buttonStyle(ConsoleChipButtonStyle(stream.bool("psAmpPlotHeld") ? .warn : .plain))
                    .help("Freeze the transfer plot. Turn off to live-follow. Does not change GetPk.")
                Spacer()
                Text("SetPk").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                SettingsNumberField("SetPk", value: Binding(get: { stream.double("psHwPeak") },
                                                            set: { stream.set("psHwPeak", .double(($0 * 1000).rounded() / 1000)) }),
                                    range: 0.05...1.0, step: 0.001, decimals: 3)
            }
        }
        .padding(14)
    }
}

/// The PS transfer plot: drive (x) against output (y), 0…1 with headroom. The measured envelope
/// fills from the floor with a glow line, the correction curve glows cyan, the white diagonal is
/// linear, and the shelf below shows |out − in| along drive.
struct AmpTransferPlot: View {
    let magX: [Double]
    let magY: [Double]
    let corrX: [Double]
    let corrY: [Double]

    var body: some View {
        Canvas { ctx, size in
            let mL: CGFloat = 52, mR: CGFloat = 12, mT: CGFloat = 22, mB: CGFloat = 28
            let shelfH = max(22, size.height * 0.12)
            let x0 = mL, y0 = mT
            let pw = max(8, size.width - mL - mR)
            let ph = max(8, size.height - mT - mB - shelfH - 22)
            let shelfY = y0 + ph + 4
            let mapX = { (v: Double) in x0 + CGFloat(PsMath.axis(v)) * pw }
            let mapY = { (v: Double) in y0 + ph - CGFloat(PsMath.axis(v)) * ph }
            let plot = CGRect(x: x0, y: y0, width: pw, height: ph)

            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(LyraDS.Palette.schemed(Color(hex: "#0c161d"), .black.opacity(0.2))))
            ctx.fill(Path(plot), with: .color(LyraDS.Palette.schemed(Color(hex: "#081218"), .black.opacity(0.2))))
            ctx.stroke(Path(plot.insetBy(dx: 0.5, dy: 0.5)), with: .color(LyraDS.Palette.schemed(Color(hex: "#243843"), .white.opacity(0.15))), lineWidth: 1)
            let labelFont = Font.system(size: 12, design: .monospaced)
            for t in [0, 0.25, 0.5, 0.75, 1.0] {
                var g = Path()
                g.move(to: CGPoint(x: mapX(t), y: y0)); g.addLine(to: CGPoint(x: mapX(t), y: y0 + ph))
                g.move(to: CGPoint(x: x0, y: mapY(t))); g.addLine(to: CGPoint(x: x0 + pw, y: mapY(t)))
                ctx.stroke(g, with: .color(LyraDS.Palette.schemed(Color(hex: "#1b2c38"), .white.opacity(0.08))), lineWidth: 1)
                let label = Text(String(format: "%.2f", t)).font(labelFont).foregroundStyle(Color(hex: "#d8e4ef"))
                ctx.draw(label, at: CGPoint(x: mapX(t), y: shelfY + shelfH + 5), anchor: .top)
                ctx.draw(label, at: CGPoint(x: x0 - 8, y: mapY(t)), anchor: .trailing)
            }

            let measured = PsMath.points(magX, magY)
            if measured.count >= 2 {
                var line = Path()
                for (i, p) in measured.enumerated() {
                    let pt = CGPoint(x: mapX(p.x), y: mapY(p.y))
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                var fill = line
                fill.addLine(to: CGPoint(x: mapX(measured[measured.count - 1].x), y: y0 + ph))
                fill.addLine(to: CGPoint(x: mapX(measured[0].x), y: y0 + ph))
                fill.closeSubpath()
                ctx.fill(fill, with: .linearGradient(
                    Gradient(stops: [.init(color: Color(hex: "#36d6ff").opacity(0.08), location: 0),
                                     .init(color: Color(hex: "#5dff9a").opacity(0.28), location: 0.45),
                                     .init(color: Color(hex: "#ff9a3c").opacity(0.38), location: 0.78),
                                     .init(color: Color(hex: "#ff4d4d").opacity(0.22), location: 1)]),
                    startPoint: CGPoint(x: x0, y: y0 + ph), endPoint: CGPoint(x: x0, y: y0)))
                let round = StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)
                ctx.stroke(line, with: .color(Color(hex: "#5dff9a").opacity(0.22)), style: round)
                ctx.stroke(line, with: .color(Color(hex: "#5dff9a")), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            let correction = PsMath.points(corrX, corrY)
            if correction.count >= 2 {
                var line = Path()
                for (i, p) in correction.enumerated() {
                    let pt = CGPoint(x: mapX(p.x), y: mapY(p.y))
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                for (w, c) in [(10.0, Color(hex: "#36d6ff").opacity(0.16)), (4.0, Color(hex: "#36d6ff").opacity(0.55)),
                               (1.6, Color(hex: "#c8f6ff"))] {
                    ctx.stroke(line, with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
                }
            }
            var diagonal = Path()
            diagonal.move(to: CGPoint(x: mapX(0), y: mapY(0)))
            diagonal.addLine(to: CGPoint(x: mapX(1), y: mapY(1)))
            ctx.stroke(diagonal, with: .color(.white.opacity(0.85)), lineWidth: 1.4)

            let shelf = CGRect(x: x0, y: shelfY, width: pw, height: shelfH)
            ctx.fill(Path(shelf), with: .color(LyraDS.Palette.schemed(Color(hex: "#081218"), .black.opacity(0.2))))
            ctx.stroke(Path(shelf.insetBy(dx: 0.5, dy: 0.5)), with: .color(LyraDS.Palette.schemed(Color(hex: "#243843"), .white.opacity(0.15))), lineWidth: 1)
            let n = min(magX.count, magY.count)
            let barW = pw / CGFloat(max(n, 1))
            for i in 0..<n where magX[i] > 0 && magY[i] >= 0 {
                let err = abs(magY[i] - magX[i])
                let eh = CGFloat(min(1, err * 4)) * (shelfH - 4)
                let bar = CGRect(x: mapX(magX[i]) - barW * 0.4, y: shelfY + shelfH - 2 - eh,
                                 width: max(1.5, barW * 0.8), height: eh)
                ctx.fill(Path(bar), with: .color(PsMath.shelfColor(error: err).opacity(0.72)))
            }
            ctx.draw(Text("drive").font(.system(size: 11)).foregroundStyle(Color(hex: "#9eb0c0")),
                     at: CGPoint(x: x0 + pw / 2, y: size.height - 4), anchor: .bottom)
        }
        .accessibilityElement()
        .accessibilityLabel("PureSignal transfer plot")
    }
}
