import SwiftUI

extension WorkedBadge {
    var color: Color { Color(hex: String(format: "#%06X", rgb)) }
}

/// What WSJT-X, JTDX and MSHV are decoding, and what each station would add to the log.
struct WsjtxPanelView: View {
    @Bindable var model: WsjtxModel
    @State private var freeText = ""
    /// The program the free text goes to: source and name.
    @State private var chosen: String?
    @State private var selected: Int?

    var body: some View {
        LoggerPanelFrame {
            LoggerCard("Digital Decodes", icon: "waveform", detail: counts) {
                if !connected.isEmpty {
                    Button("Halt Tx") { model.haltTx() }
                        .buttonStyle(.loggerBold(LoggerStyle.red))
                        .help("Stops the transmitter in every connected program at once")
                }
            } content: {
                TimelineView(.periodic(from: .now, by: 5)) { t in sources(at: t.date) }
                if let p = model.contactProblem { dismissable(LoggerNote(p, kind: .problem)) { model.dismissContactProblem() } }
                ForEach(model.alerts) { a in
                    dismissable(HStack(spacing: 6) {
                        Image(systemName: "bell.fill").foregroundStyle(LoggerStyle.orange).accessibilityHidden(true)
                        Text(a.text).font(LoggerStyle.text(12, .bold)).lineLimit(1)
                    }) { model.dismiss(a) }
                }
                if let n = model.notice { LoggerNote(n.text, kind: n.good ? .good : .problem) }
                if !connected.isEmpty { messageRow }
            }
            LoggerCard("Heard", icon: "ear.fill", tint: LoggerStyle.purple) {
                Button("Clear") { model.clearDecodes() }.buttonStyle(.loggerPlain).disabled(model.decodes.isEmpty)
            } content: {
                filters
                list
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var counts: String {
        let needed = model.decodes.count { $0.verdict.isNeeded }
        return "\(model.decodes.count) heard" + (needed > 0 ? ", \(needed) needed" : "")
    }

    private func dismissable(_ content: some View, _ dismiss: @escaping () -> Void) -> some View {
        HStack {
            content
            Spacer(minLength: 4)
            Button("Dismiss", systemImage: "xmark.circle.fill", action: dismiss)
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(LoggerStyle.secondary)
        }
    }

    // MARK: Programs

    private struct Connected: Identifiable {
        var link: WsjtxModel.Link
        var program: WsjtxModel.Program
        var id: String { "\(link.id) \(program.id)" }
    }
    private var connected: [Connected] { model.links.flatMap { l in l.programs.map { Connected(link: l, program: $0) } } }

    @ViewBuilder private func sources(at now: Date) -> some View {
        let shown = model.links.filter { $0.settings.enabled }
        if shown.isEmpty { LoggerNote(SettingsCatalog.isOne ? "Off. Turn on a source in Settings." : "Off. Turn on a source in Log Settings, WSJT-X."); SettingsLink("Set it up", "wsjtx") }
        ForEach(shown) { link in
            let health = model.health(of: link, at: now)
            HStack(spacing: 7) {
                Circle().fill(color(health.state)).frame(width: 9, height: 9).accessibilityHidden(true)
                Text(health.text).font(LoggerStyle.text(12, .bold)).lineLimit(1)
                Spacer(minLength: 4)
                if let q = link.lastLogged {
                    Text("Last logged \(q.callsign) \(UtcTime.hhmm(q.qsoDate)) UTC").font(LoggerStyle.text(11, .semibold))
                        .foregroundStyle(LoggerStyle.secondary).lineLimit(1)
                }
            }
        }
    }

    private func color(_ h: WsjtxModel.Health) -> Color {
        switch h {
        case .off: LoggerStyle.secondary
        case .listening: LoggerStyle.blue
        case .connected: LoggerStyle.green
        case .quiet: LoggerStyle.orange
        case .failed: LoggerStyle.red
        }
    }

    private var messageRow: some View {
        HStack(spacing: 8) {
            LoggerField("Free text", text: $freeText, prompt: "TNX 73 GL")
            if connected.count > 1 {
                Picker("Program", selection: Binding(get: { target?.id }, set: { chosen = $0 })) {
                    ForEach(connected) { Text($0.program.id).tag(Optional($0.id)) }
                }
                .labelsHidden().fixedSize()
            }
            Button("Set") { sendText(false) }.buttonStyle(.loggerPlain)
                .help("Puts the text in the program without sending it")
            Button("Send next") { sendText(true) }.buttonStyle(.loggerBold())
                .help("The program transmits it next")
        }
    }

    private var target: Connected? { connected.first { $0.id == chosen } ?? connected.first }

    private func sendText(_ transmit: Bool) {
        guard let target else { return }
        model.freeText(freeText.trimmed.uppercased(), transmit: transmit, to: target.program, link: target.link)
    }

    // MARK: Decodes

    private var filters: some View {
        HStack(spacing: 6) {
            LoggerChip("Needed", isOn: model.neededOnly, color: LoggerStyle.green) { model.neededOnly.toggle() }
            LoggerChip("CQ", isOn: model.cqOnly) { model.cqOnly.toggle() }
            LoggerChip("Alerts", isOn: model.matchesAlertsOnly, color: LoggerStyle.orange) { model.matchesAlertsOnly.toggle() }
                .disabled(model.activeRules.isEmpty)
                .help(model.activeRules.isEmpty ? "Add an alert rule in \(SettingsCatalog.log("wsjtx")) first" : "Only what matches your alert rules")
            LoggerField("CQ type", text: $model.cqText, prompt: "POTA, DX").frame(width: 130)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var list: some View {
        let shown = model.visibleDecodes
        if shown.isEmpty {
            LoggerNote(model.decodes.isEmpty ? "Nothing decoded yet. Decodes appear here as the program hears them." : "Nothing heard passes the filters.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 4) {
                DecodeColumns.header
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shown) { h in
                            DecodeRow(heard: h, isSelected: h.id == selected, call: { model.call(h) })
                                .onTapGesture(count: 2) { if h.isCq { model.call(h) } }
                                .simultaneousGesture(TapGesture().onEnded { selected = h.id })
                        }
                    }
                }
                // A bar beside the rows would push them out of line with the header.
                .scrollIndicators(.never)
            }
        }
    }
}

/// The column widths the header and the rows share.
private enum DecodeColumns {
    static let time: CGFloat = 58, call: CGFloat = 96, snr: CGFloat = 30, band: CGFloat = 42, status: CGFloat = 88, button: CGFloat = 58

    static var header: some View {
        HStack(spacing: 8) {
            Text("UTC").frame(width: time, alignment: .leading)
            Text("Call").frame(width: call, alignment: .leading)
            Text("dB").frame(width: snr, alignment: .trailing)
            Text("Band").frame(width: band, alignment: .leading)
            Text("Country, grid").frame(maxWidth: .infinity, alignment: .leading)
            Text("Status").frame(width: status, alignment: .leading)
            Color.clear.frame(width: button, height: 1)
        }
        .font(LoggerStyle.text(10.5, .bold))
        .foregroundStyle(LoggerStyle.secondary)
        .lineLimit(1)
        .padding(.horizontal, 8)
    }
}

private struct DecodeRow: View {
    let heard: WsjtxHeard
    let isSelected: Bool
    let call: () -> Void

    var body: some View {
        let badge = heard.verdict.badge
        HStack(spacing: 8) {
            Text(time).foregroundStyle(LoggerStyle.secondary).frame(width: DecodeColumns.time, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(heard.callsign).font(LoggerStyle.text(13.5, .heavy)).minimumScaleFactor(0.7)
                if let under = heard.cq ?? heard.dxCall.map({ "to \($0)" }) {
                    Text(under).font(LoggerStyle.text(9.5, .bold)).foregroundStyle(heard.isCq ? LoggerStyle.ink : LoggerStyle.secondary)
                }
            }
            .frame(width: DecodeColumns.call, alignment: .leading)
            Text(heard.decode.snr > 0 ? "+\(heard.decode.snr)" : "\(heard.decode.snr)").frame(width: DecodeColumns.snr, alignment: .trailing)
            Text(heard.band ?? "").frame(width: DecodeColumns.band, alignment: .leading)
                .help(heard.frequencyHz.map { LogFrequency.text(khz: LogFrequency.khz(hz: $0)) + " MHz" } ?? "")
            VStack(alignment: .leading, spacing: 0) {
                Text(heard.country ?? "")
                if let grid = heard.grid { Text(grid).font(LoggerStyle.text(9.5, .bold)).foregroundStyle(LoggerStyle.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A stack keeps its column when there is nothing in it.
            HStack(spacing: 0) { if let badge { LoggerPill(badge.label, color: badge.color) } }
                .frame(width: DecodeColumns.status, alignment: .leading)
            HStack(spacing: 0) {
                if heard.isCq { Button("Call", action: call).buttonStyle(.loggerPlain).fixedSize().help("Has the program answer \(heard.callsign)'s CQ") }
            }
            .frame(width: DecodeColumns.button)
        }
        .lineLimit(1)
        .font(LoggerStyle.text(12, .semibold).monospacedDigit())
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(minHeight: 34)
        .background {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            shape.fill(badge?.isNeeded == true ? AnyShapeStyle(badge!.color.opacity(0.14)) : AnyShapeStyle(LoggerStyle.field.opacity(0.6)))
                .overlay(shape.strokeBorder(isSelected ? LoggerStyle.blue : .clear, lineWidth: 1.5))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var time: String {
        let t = UtcTime.hhmmss(heard.heardAt)
        return "\(t.prefix(2)):\(t.dropFirst(2).prefix(2)):\(t.suffix(2))"
    }
}
