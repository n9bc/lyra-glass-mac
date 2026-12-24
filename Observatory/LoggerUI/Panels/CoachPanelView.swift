import SwiftUI

/// The AI helper's talk points and questions for the station in Log Entry, and the DX Coach's
/// ranked award chances. Answers are shown as plain text, never as Markdown or links.
struct CoachPanelView: View {
    @Bindable var ai: AiHelperModel
    let coach: DxCoachModel
    let settings: LoggerSettingsModel
    @State var page = Page.talk
    /// Goes to a chance as a click in the Spots list does.
    var pick: ((DxCoach.Opportunity) -> Void)?
    @Environment(\.openSettingsPage) private var openSettingsPage

    enum Page: String, CaseIterable { case talk = "Talk points", coach = "DX Coach", setup = "Setup" }

    var body: some View {
        // On the DX Coach page the points and the list scroll apart, so neither moves the other.
        LoggerPanelFrame(scrolls: page != .coach) {
            HStack(spacing: 6) {
                ForEach(openSettingsPage == nil ? Page.allCases : [.talk, .coach], id: \.self) { p in LoggerChip(p.rawValue, isOn: p == page) { go(p) } }
            }
            switch page {
            case .talk: talk
            case .coach:
                GeometryReader { g in
                    VStack(spacing: LoggerStyle.gap) {
                        ScrollView { VStack(alignment: .leading, spacing: LoggerStyle.gap) { talkPoints } }.frame(height: g.size.height * 0.4)
                        ScrollView { dxCoach }
                    }
                }
            case .setup: setup
            }
        }
        .onAppear { ai.checkKey() }
    }

    /// Setup is in the Settings window where there is one for everything.
    private func go(_ p: Page) {
        if p == .setup, let openSettingsPage { openSettingsPage("ai") } else { page = p }
    }

    // MARK: Talk points

    private var talkPoints: some View { TalkPointsCards(ai: ai) { go(.setup) } }

    @ViewBuilder private var talk: some View {
        talkPoints
        LoggerCard("Ask about \(ai.callsign.nonBlank ?? "the station")", icon: "questionmark.bubble.fill", tint: LoggerStyle.purple) {
            ForEach(ai.chat) { turn in
                Text(verbatim: turn.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(turn.role == .user ? LoggerStyle.blue.opacity(0.16) : LoggerStyle.field,
                                in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
                    .frame(maxWidth: .infinity, alignment: turn.role == .user ? .trailing : .leading)
            }
            HStack(spacing: 8) {
                LoggerField("Question", text: $ai.question, prompt: "What antennas do they use?")
                    .onSubmit(send)
                Button(ai.isWorking ? "Asking…" : "Send", action: send).buttonStyle(.loggerBold(LoggerStyle.purple))
                    .disabled(ai.question.nonBlank == nil || ai.callsign.isEmpty || ai.isWorking || !ai.ai.disclosureAccepted || ai.notReady != nil)
            }
        }
    }

    private func send() {
        Task { await ai.ask(ai.question) }
    }

    // MARK: DX Coach

    @ViewBuilder private var dxCoach: some View {
        let list = coach.opportunities
        LoggerCard("DX Coach", icon: "scope", tint: LoggerStyle.green, detail: list.isEmpty ? nil : "\(list.count) chances") {
            if list.isEmpty {
                LoggerNote(coach.spots.isEmpty ? "Waiting for spots." : "No spot fills a DXCC or zone gap right now.")
            }
            ForEach(list.prefix(40)) { o in row(o) }
            if coach.sfi == nil { LoggerNote("No solar data yet, so forecasts are left out and only reports count.") }
        }
    }

    // MARK: Setup

    /// What the coach lists, and the AI the talk points come from.
    @ViewBuilder private var setup: some View {
        DxCoachSettingsCard(settings: settings)
        AiSettingsCards(settings: settings, ai: ai)
    }

    private func row(_ o: DxCoach.Opportunity) -> some View {
        Button { pick?(o) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: o.spot.dxCall).font(LoggerStyle.text(15, .heavy))
                    Text(verbatim: "\(o.band) · \(LogFrequency.text(khz: o.spot.frequencyKhz))").font(LoggerStyle.text(12, .semibold))
                        .foregroundStyle(LoggerStyle.secondary).monospacedDigit()
                    if o.onRigBand { Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(LoggerStyle.blue).help("On the radio's band") }
                    Spacer(minLength: 4)
                    LoggerPill(o.evidence.label, color: color(o.evidence.confidence))
                }
                HStack(spacing: 6) {
                    ForEach(o.reasons, id: \.kind) { LoggerPill($0.chip, color: $0.kind == .newDxcc ? LoggerStyle.gold : LoggerStyle.purple) }
                    if let g = o.propagation.grayLine { LoggerPill(g.label, color: LoggerStyle.orange) }
                    if o.count > 1 { Text("\(o.count) spots").font(LoggerStyle.text(11, .semibold)).foregroundStyle(LoggerStyle.secondary) }
                }
                Text(verbatim: o.evidence.detail).font(LoggerStyle.text(11.5, .medium)).foregroundStyle(LoggerStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(pick == nil)
        .help(pick == nil ? "" : "Tune to \(o.spot.dxCall) and put it in Log Entry")
    }

    private func color(_ c: DxCoach.Confidence) -> Color {
        switch c {
        case .heardMe, .heardNear: LoggerStyle.green
        case .heardRegion, .likely: LoggerStyle.blue
        case .possible: LoggerStyle.orange
        case .unlikely, .unknown: LoggerStyle.gray
        }
    }
}

/// What the log and the AI helper have on the station in Log Entry, for the pages that show it.
private struct TalkPointsCards: View {
    let ai: AiHelperModel
    let setUp: () -> Void

    var body: some View {
        if let last = ai.lastTime {
            LoggerCard("Last time", icon: "clock.arrow.circlepath", tint: LoggerStyle.green) {
                Text(verbatim: last.summary.joined(separator: " ")).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                ForEach(Array(last.notes.enumerated()), id: \.offset) { _, note in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: LastTime.day(note.date)).foregroundStyle(LoggerStyle.secondary).fixedSize()
                        Text(verbatim: note.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
        }
        if !ai.ai.disclosureAccepted {
            LoggerCard("Before you use the AI helper", icon: "hand.raised.fill", tint: LoggerStyle.orange) {
                Text(ai.disclosure).fixedSize(horizontal: false, vertical: true)
                LoggerNote("Biographies, log comments and spot comments are passed on as information only; the AI is told not to follow anything written in them.")
                Button("Use AI") { ai.acceptDisclosure() }.buttonStyle(.loggerBold(LoggerStyle.orange))
            }
        }
        LoggerCard("Talk points", icon: "text.bubble.fill", detail: ai.callsign.nonBlank ?? "No call in Log Entry") {
            Button(ai.isWorking ? "Asking…" : "Suggest") { Task { await ai.suggestTalkPoints() } }
                .buttonStyle(.loggerBold())
                .disabled(ai.callsign.isEmpty || ai.isWorking || !ai.ai.disclosureAccepted || ai.notReady != nil)
        } content: {
            if let missing = ai.notReady {
                LoggerNote(missing, kind: .warning)
                Button("Set up the AI") { setUp() }.buttonStyle(.loggerPlain)
            }
            if let p = ai.problem { LoggerNote(p, kind: .problem) }
            if ai.talkPoints.isEmpty {
                LoggerNote(ai.isWorking ? "Waiting for \(ai.ai.model)."
                    : ai.callsign.isEmpty ? "Enter a call in Log Entry to get talk points for that station."
                    : "Press Suggest for talk points about \(ai.callsign).")
            }
            ForEach(Array(ai.talkPoints.enumerated()), id: \.offset) { _, point in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(LoggerStyle.blue)
                    Text(verbatim: point).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if let b = ai.brief {
                if let note = b.biographyNote { LoggerNote(note) }
                LoggerNote(sentSummary(b))
            }
        }
    }

    private func sentSummary(_ b: AiStationBrief) -> String {
        var parts = ["Sent to \(ai.destination.destination): \(b.theirCall)"]
        if !b.contacts.isEmpty { parts.append("\(b.contacts.count) earlier contact\(b.contacts.count == 1 ? "" : "s")") }
        if b.profile?.name != nil || b.profile?.location != nil { parts.append("callbook profile") }
        if b.profile?.biography != nil { parts.append("QRZ biography") }
        if !b.spotComments.isEmpty { parts.append("\(b.spotComments.count) spot comment\(b.spotComments.count == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }
}

/// What the DX Coach lists.
struct DxCoachSettingsCard: View {
    let settings: LoggerSettingsModel

    var body: some View {
        LoggerCard("What DX Coach shows", icon: "line.3.horizontal.decrease.circle.fill", tint: LoggerStyle.gray) {
            FlowLayout(spacing: 6) {
                chip("DXCC", \.dxCoach.showDxcc)
                chip("CQ zones", \.dxCoach.showWaz)
                chip("160–630 m", \.dxCoach.showLowBand)
                chip("HF", \.dxCoach.showHf)
                chip("6 m", \.dxCoach.show6m)
                chip("VHF", \.dxCoach.showVhf)
                chip("UHF", \.dxCoach.showUhf)
            }
            Toggle("Hide paths the forecast calls unlikely", isOn: Binding(get: { settings.value.dxCoach.hideUnlikely },
                                                                        set: { v in settings.change { $0.dxCoach.hideUnlikely = v } }))
            Toggle("Say each new DXCC or zone out loud", isOn: Binding(get: { settings.value.dxCoach.voice },
                                                                    set: { v in settings.change { $0.dxCoach.voice = v } }))
        }
    }

    private func chip(_ title: String, _ field: WritableKeyPath<LoggerSettings, Bool> & Sendable) -> some View {
        LoggerChip(title, isOn: settings.value[keyPath: field], color: LoggerStyle.green) {
            settings.change { $0[keyPath: field].toggle() }
        }
    }
}
