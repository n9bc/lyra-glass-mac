import AppKit
import SwiftUI

/// The contest window: setting one up, then entry, score, multipliers and band map.
struct ContestPanelView: View {
    let model: ContestEntryModel
    /// Stations heard lately, from whatever sources are on.
    var spots: [ContestSpot] = []
    var knownCalls: KnownCallsCard? = nil
    @State private var showsSettings = false
    @Environment(\.openSettingsPage) private var openSettingsPage

    private var service: ContestService { model.service }

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            if let p = service.problem {
                LoggerCard("Check this", icon: "exclamationmark.triangle.fill", tint: LoggerStyle.orange) { LoggerNote(p, kind: .warning) }
            }
            if let session = service.session, let definition = service.definition {
                if service.isStale {
                    ContestStaleCard(model: model, session: session)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: LoggerStyle.gap) {
                            VStack(spacing: LoggerStyle.gap) { entry(session, definition) }
                                .frame(minWidth: 480, idealWidth: 480, maxWidth: .infinity)
                            VStack(spacing: LoggerStyle.gap) { side(session, definition) }.frame(width: 330)
                        }
                        VStack(spacing: LoggerStyle.gap) {
                            entry(session, definition)
                            side(session, definition)
                        }
                    }
                    .coordinateSpace(.named("contestPanel"))
                    // However the entry card goes: closed, floated, docked, or for the question of a stale session. Not
                    // on the card itself, as another width takes away one copy of it and shows the other.
                    .onDisappear { model.endMessage() }
                }
            } else {
                ContestSetupCard(service: service)
                if !service.sessions.isEmpty { ContestSessionsCard(service: service) }
                settings
            }
        }
        .task { await model.refreshSuggestions() }
        .onChange(of: model.band) { model.radioChanged() }
        .onChange(of: model.mode) { model.radioChanged() }
    }

    @ViewBuilder private func entry(_ session: ContestSession, _ definition: ContestDefinition) -> some View {
        ContestEntryCard(model: model, session: session, definition: definition, showsSettings: $showsSettings)
        ContestRecentCard(model: model)
        if showsSettings {
            ContestExchangeCard(service: service, session: session, definition: definition)
            settings
        }
    }

    /// On the card, or a button to the Settings window where there is one for everything.
    @ViewBuilder private var settings: some View {
        if openSettingsPage == nil {
            ContestSettingsCard(service: service)
            knownCalls
        } else {
            SettingsLink("Contest settings…", "contest")
        }
    }

    @ViewBuilder private func side(_ session: ContestSession, _ definition: ContestDefinition) -> some View {
        ContestScoreCard(service: service, session: session)
        ContestBandMapCard(model: model, spots: spots)
        ContestMultCard(service: service, session: session, definition: definition, band: model.band)
            .contestRateBelow(service, session, in: "contestPanel")
    }
}

// MARK: - Entry

private struct ContestEntryCard: View {
    let model: ContestEntryModel
    let session: ContestSession
    let definition: ContestDefinition
    @Binding var showsSettings: Bool
    /// The call, or an exchange field by its key.
    @FocusState private var focus: String?
    private static let callBox = "call"

    var body: some View {
        LoggerCard(session.label, icon: "flag.checkered", detail: session.callsign) {
            LoggerChip("Setup", isOn: showsSettings) { showsSettings.toggle() }
            ContestFinishMenu(service: model.service, session: session)
        } content: {
            whereAmI
            LoggerFieldBox(label: "Call", focused: focus == Self.callBox) {
                HStack {
                    TextField("Call", text: Binding(get: { model.call }, set: { model.type(call: $0) }), prompt: Text(verbatim: ""))
                        .textFieldStyle(.plain)
                        .textBoxFont(26, .heavy)
                        .autocorrectionDisabled()
                        .focused($focus, equals: Self.callBox)
                        .onKeyPress(.space) { toExchange() }
                    verdict
                }
            }
            HStack(spacing: 8) { ForEach(model.fields, id: \.key) { box($0) } }
            if !model.suggestions.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(model.suggestions) { s in
                        let dupe = model.isDupe(s.call)
                        LoggerChip(dupe ? "\(s.call) dupe" : s.call, isOn: s.worked || dupe, color: dupe ? LoggerStyle.red : LoggerStyle.green) { model.type(call: s.call) }
                            .help(dupe ? "Worked already in this contest" : s.worked ? "In your log" : "Known call")
                    }
                }
            }
            notes
            HStack(spacing: 8) {
                Button(model.correcting == nil ? "Log contact ⏎" : "Save correction ⏎") { submit() }
                    .buttonStyle(.loggerBold(fullWidth: true))
                    .disabled(model.call.isEmpty || model.isLogging)
                Button(model.correcting == nil ? "Clear" : "Cancel") { clear() }.buttonStyle(.loggerPlain)
            }
            ContestMessageKeys(model: model)
        }
        .onSubmit(submit)
        .onKeyPress(.escape) {
            // With a keyer, what is being sent stops first, and then the entry stays.
            if model.keyer == nil || !(model.stopSending() || NativePanels.shared.stopSending()) { clear() }
            return .handled
        }
        .onKeyPress(keys: Set(Self.functionKeys)) { press in
            guard let i = Self.functionKeys.firstIndex(of: press.key),
                  press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            return model.press(functionKey: i + 1, isRepeat: press.phase == .repeat, inBox: focus != nil) ? .handled : .ignored
        }
        .onAppear { focus = Self.callBox }
        .onChange(of: model.correcting?.id) { focus = Self.callBox }
    }

    private static let functionKeys = (0..<12).map { KeyEquivalent(Character(UnicodeScalar(UInt32(NSF1FunctionKey + $0))!)) }

    private func submit() {
        Task { if await model.submit() { focus = Self.callBox } }
    }

    private func clear() {
        model.clear()
        focus = Self.callBox
    }

    /// Space goes on to the first box still to be filled, past the report, which seldom changes.
    private func toExchange() -> KeyPress.Result {
        let open = model.fields.first { $0.type != .rst && model.received[$0.key].isBlank }
        focus = (open ?? model.fields.last)?.key
        return .handled
    }

    @ViewBuilder private var whereAmI: some View {
        @Bindable var model = model
        HStack(spacing: 8) {
            Picker("Way of working", selection: $model.isRunning) {
                Text("Run").tag(true)
                Text("Search").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 0)
            if model.radio.reading.connected {
                Text("\(LogFrequency.text(khz: LogFrequency.khz(hz: model.radio.reading.frequencyHz))) MHz  \(model.mode.submode ?? model.mode.mode)")
                    .font(LoggerStyle.text(15, .heavy)).monospacedDigit().lineLimit(1)
            } else {
                Picker("Band", selection: Binding(get: { model.band ?? "" }, set: { model.chosenBand = $0 })) {
                    ForEach(definition.bands.map { $0.lowercased() }, id: \.self) { Text($0) }
                }
                .fixedSize()
                Picker("Mode", selection: Binding(get: { model.mode.mode }, set: { model.chosenMode = $0 })) {
                    ForEach(definition.modes, id: \.self) { Text($0) }
                }
                .fixedSize()
            }
        }
    }

    @ViewBuilder private var verdict: some View {
        if let c = model.check {
            if c.evaluation.isDupe {
                LoggerPill("Duplicate", color: LoggerStyle.red)
            } else {
                if c.isNewMult { LoggerPill(c.evaluation.mults.count == 1 ? "New mult" : "\(c.evaluation.mults.count) new mults", color: LoggerStyle.green) }
                LoggerPill("\(c.evaluation.points) pt", color: LoggerStyle.blue)
            }
        }
    }

    private func box(_ f: ContestField) -> some View {
        LoggerFieldBox(label: f.label, focused: focus == f.key) {
            TextField(f.label, text: Binding(get: { model.received[f.key] ?? "" }, set: { model.type($0, in: f) }), prompt: Text(verbatim: ""))
                .textFieldStyle(.plain)
                .textBoxFont(20, .heavy)
                .autocorrectionDisabled()
                .focused($focus, equals: f.key)
        }
        .frame(maxWidth: f.type == .rst ? 84 : .infinity)
    }

    @ViewBuilder private var notes: some View {
        if let p = model.problem { LoggerNote(p, kind: .problem) }
        if let w = model.radioWarning { LoggerNote(w, kind: .warning) }
        if let w = model.sectionWarning { LoggerNote(w, kind: .warning) }
        if let c = model.check, !model.call.isEmpty {
            let worked = c.workedBands.isEmpty ? "Not worked yet" : "Worked on \(c.workedBands.joined(separator: ", "))"
            LoggerNote([c.country, worked].compactMap(\.self).joined(separator: "  ·  "))
        } else if model.call.isEmpty, let r = model.lastResult {
            LoggerNote(r, kind: .good)
        }
    }
}

/// Export and ending, out of the way of the keys used all day.
private struct ContestFinishMenu: View {
    let service: ContestService
    let session: ContestSession
    @State private var problem: String?

    var body: some View {
        Menu {
            Button("Export Cabrillo log…") { ContestExport.save(session, service) { problem = $0 } }
            Button("End this contest") {
                Task { do { try await service.stop() } catch { problem = error.localizedDescription } }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill").font(.system(size: 18, weight: .bold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Contest actions")
        .contestProblem($problem)
    }
}

@MainActor
private enum ContestExport {
    static func save(_ session: ContestSession, _ service: ContestService, failed: @escaping @MainActor (String) -> Void) {
        Task {
            do {
                let file = try await service.cabrillo(session)
                let panel = NSSavePanel()
                panel.nameFieldStringValue = file.name
                guard await panel.begin() == .OK, let url = panel.url else { return }
                try Data(file.text.utf8).write(to: url, options: .atomic)
            } catch {
                failed("The Cabrillo log was not saved: \(error.localizedDescription)")
            }
        }
    }
}

private extension View {
    func contestProblem(_ problem: Binding<String?>) -> some View {
        alert("That did not work", isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem.wrappedValue ?? "")
        }
    }
}

// MARK: - Recent contacts

private struct ContestRecentCard: View {
    let model: ContestEntryModel
    @State private var deleting: Qso?

    var body: some View {
        let recent = model.service.contacts.suffix(8).reversed()
        LoggerCard("Last contacts", icon: "list.bullet", tint: LoggerStyle.purple, detail: "\(model.service.contacts.count) logged") {
            if recent.isEmpty { LoggerNote("Nothing logged yet.") }
            VStack(spacing: 4) { ForEach(recent) { row($0) } }
        }
        .confirmationDialog("Delete the contact with \(deleting?.callsign ?? "")?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { q in
            Button("Delete", role: .destructive) { Task { await model.remove(q) } }
        } message: { _ in
            Text("It leaves the log for good. Its serial number is not used again.")
        }
    }

    private func row(_ q: Qso) -> some View {
        HStack(spacing: 8) {
            Text(UtcTime.hhmm(q.qsoDate)).foregroundStyle(LoggerStyle.secondary).monospacedDigit().frame(width: 36, alignment: .leading)
            Text(q.callsign).font(LoggerStyle.text(14, .heavy)).frame(width: 96, alignment: .leading)
            Text(q.band).foregroundStyle(LoggerStyle.secondary).frame(width: 40, alignment: .leading)
            Text(q.contest?.exchange ?? "").frame(maxWidth: .infinity, alignment: .leading)
            if q.contest?.isDupe == true {
                LoggerPill("Dupe", color: LoggerStyle.red)
            } else {
                if let n = q.contest?.mults?.count, n > 0 { LoggerPill("+\(n)", color: LoggerStyle.green).help("New multipliers") }
                Text("\(q.contest?.qsoPoints ?? 0) pt").monospacedDigit()
            }
            action("pencil", "Correct \(q.callsign)") { model.correct(q) }
            action("trash", "Delete \(q.callsign)") { deleting = q }
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(model.correcting?.id == q.id ? LoggerStyle.gold.opacity(0.25) : LoggerStyle.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func action(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: icon).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .foregroundStyle(LoggerStyle.secondary)
            .help(label)
            .accessibilityLabel(label)
    }
}

// MARK: - Score

struct ContestScoreCard: View {
    let service: ContestService
    let session: ContestSession
    var title = "Score"

    var body: some View {
        // Read here, so that it is gone through again when the log changes and not every second.
        let log = ContestRateLog(service.contacts, startedAt: session.startedAt)
        // Rates and the clock move on by themselves.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let t = service.totals, now = service.now
            let r = log.rates(qsos: t.qsos, now: now)
            LoggerCard(title, icon: "trophy.fill", detail: r.elapsed, fill: LoggerStyle.blue) {
                HStack(spacing: 12) {
                    Text(t.score.formatted()).font(LoggerStyle.text(38, .heavy)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                        .accessibilityLabel("Claimed score \(t.score)")
                    Spacer(minLength: 0)
                    ContestRateNow(perMinute: log.perMinute(now: now))
                }
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        LoggerStat("Contacts", t.qsos.formatted())
                        LoggerStat("Points", t.points.formatted())
                        LoggerStat("Mults", t.multipliers.formatted())
                    }
                    GridRow {
                        LoggerStat("Last hour", String(r.lastHour))
                        LoggerStat("Last 10 QSOs / h", r.lastTen.formatted(.number.precision(.fractionLength(0))))
                        LoggerStat("Average / h", String(r.average))
                    }
                }
                let extra = [t.dupes > 0 ? "\(t.dupes) duplicate\(t.dupes == 1 ? "" : "s")" : nil,
                             t.bonusPoints > 0 ? "\(t.bonusPoints.formatted()) bonus points" : nil].compactMap(\.self)
                if !extra.isEmpty { Text(extra.joined(separator: "  ·  ")).font(LoggerStyle.text(12, .semibold)) }
            }
        }
    }
}

// MARK: - Multipliers

struct ContestMultCard: View {
    let service: ContestService
    let session: ContestSession
    let definition: ContestDefinition
    /// The radio's band, shown until another is picked.
    let band: String?
    @State private var chosen: String?

    var body: some View {
        let rules = definition.roles?[session.role]?.multiplierRules ?? definition.multiplierRules
        let countries = Dictionary(service.contacts.compactMap { q in
            q.dxcc.flatMap { n in q.country.map { (String(n), $0) } }
        }, uniquingKeysWith: { first, _ in first })
        let tables = rules.map { rule in
            let isCountry = [.dxcc, .dxccExceptHome, .naCountryExceptHome].contains(rule.source)
            return ContestMultTable(rule, definition: definition, totals: service.totals, countries: isCountry ? countries : [:])
        }
        let columns = tables.map(\.columns).max { $0.count < $1.count } ?? []
        LoggerCard("Multipliers", icon: "square.grid.3x3.fill", tint: LoggerStyle.green, detail: "\(service.totals.multipliers) worked") {
            if tables.isEmpty { LoggerNote("This contest has no multipliers.") }
            if columns.count > 1 {
                FlowLayout(spacing: 5) {
                    ForEach(columns, id: \.self) { c in LoggerChip(c, isOn: c == column(columns), color: LoggerStyle.green) { chosen = c } }
                }
            }
            ForEach(tables) { table($0, column: $0.columns.count > 1 ? column(columns) : "") }
        }
    }

    private func column(_ all: [String]) -> String {
        if let chosen, all.contains(chosen) { return chosen }
        return all.first { $0 == band || $0.hasPrefix("\(band ?? "-") ") } ?? all.first ?? ""
    }

    private func table(_ t: ContestMultTable, column: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(t.title).font(LoggerStyle.text(12, .bold))
                Spacer()
                Text(t.count(in: column)).font(LoggerStyle.text(12, .semibold)).foregroundStyle(LoggerStyle.secondary)
            }
            let values = t.values(in: column)
            if t.worked[column, default: []].isEmpty, values.isEmpty {
                LoggerNote("None worked yet.")
            } else if !values.isEmpty {
                FlowLayout(spacing: 3) { ForEach(values, id: \.name) { cell($0.name, worked: $0.worked) } }
            }
        }
    }

    /// Worked ones are filled and checked off; needed ones stand out as plain text in a box.
    private func cell(_ name: String, worked: Bool) -> some View {
        HStack(spacing: 2) {
            if worked { Image(systemName: "checkmark").font(.system(size: 7, weight: .black)) }
            Text(name)
        }
        .font(LoggerStyle.text(11, .bold))
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .frame(minWidth: 24)
        .foregroundStyle(LoggerStyle.ink)
        .background(worked ? LoggerStyle.green.opacity(0.32) : LoggerStyle.field, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("\(name), \(worked ? "worked" : "needed")")
    }
}

// MARK: - Band map

private struct ContestBandMapCard: View {
    let model: ContestEntryModel
    let spots: [ContestSpot]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let band = model.band ?? model.radio.reading.band ?? ""
            let rows = ContestBandRow.rows(spots, band: band, now: model.service.now) { s in
                model.service.check(.init(callsign: s.callsign, band: band, mode: model.contestMode(spotted: s.mode)))
            }
            LoggerCard("Band map", icon: "list.bullet.indent", tint: LoggerStyle.orange, detail: band) {
                if rows.isEmpty { LoggerNote("No stations heard on \(band.isEmpty ? "this band" : band) in the last 15 minutes.") }
                ScrollView {
                    LazyVStack(spacing: 3) { ForEach(rows) { row($0) } }
                }
                .frame(height: min(CGFloat(rows.count) * 28, 224))
            }
        }
    }

    private func row(_ r: ContestBandRow) -> some View {
        Button { model.take(r.spot) } label: {
            HStack(spacing: 8) {
                Text(String(format: "%.1f", LogFrequency.khz(hz: r.spot.frequencyHz)))
                    .foregroundStyle(LoggerStyle.secondary).monospacedDigit().frame(width: 62, alignment: .trailing)
                Text(r.spot.callsign).font(LoggerStyle.text(13, .heavy)).strikethrough(r.isDupe)
                Spacer(minLength: 0)
                if r.isDupe { LoggerPill("Dupe", color: LoggerStyle.red) }
                if r.isNewMult { LoggerPill("Mult", color: LoggerStyle.green) }
                Text("\(Int(r.age / 60))m").font(LoggerStyle.text(11)).foregroundStyle(LoggerStyle.secondary).frame(width: 26, alignment: .trailing)
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 25)
            .opacity(r.freshness)
            .background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Tune to \(r.spot.callsign) and enter the call")
    }
}

// MARK: - Sessions

/// A session left over from long ago is not gone back to without asking.
private struct ContestStaleCard: View {
    let model: ContestEntryModel
    let session: ContestSession

    private var service: ContestService { model.service }

    private var idle: String {
        guard let hours = service.definition?.sessionHours else { return "three days" }
        return hours == 1 ? "an hour" : "\(hours) hours"
    }

    var body: some View {
        LoggerCard("Go on with \(session.label)?", icon: "clock.badge.questionmark.fill", tint: LoggerStyle.orange) {
            LoggerNote("It was started on \(UtcTime.isoDay(session.startedAt)) and has \(service.totals.qsos) contacts. Nothing was logged in it for more than \(idle).")
            if !model.call.isEmpty, model.correcting == nil {
                LoggerNote("\(model.call) is not logged. What you typed is kept.", kind: .warning)
            }
            ContestStaleAnswers(model: model)
        }
    }
}

struct ContestStaleAnswers: View {
    let model: ContestEntryModel
    @State private var problem: String?

    var body: some View {
        HStack(spacing: 8) {
            Button("Go on") { model.goOn() }.buttonStyle(.loggerBold())
            Button("End it") {
                Task { do { try await model.endContest() } catch { problem = error.localizedDescription } }
            }
            .buttonStyle(.loggerPlain)
        }
        .contestProblem($problem)
    }
}

private struct ContestSessionsCard: View {
    let service: ContestService
    @State private var deleting: ContestSession?
    @State private var problem: String?

    var body: some View {
        LoggerCard("Earlier contests", icon: "clock.arrow.circlepath", tint: LoggerStyle.purple) {
            VStack(spacing: 6) {
                ForEach(service.sessions) { s in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(s.label).font(LoggerStyle.text(13, .bold))
                            Text("\(s.callsign)  ·  \(UtcTime.isoDay(s.startedAt))").font(LoggerStyle.text(11)).foregroundStyle(LoggerStyle.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Open") { run { try await service.activate(s) } }.buttonStyle(.loggerPlain)
                        Button("Cabrillo…") { ContestExport.save(s, service) { problem = $0 } }.buttonStyle(.loggerPlain)
                        Button("Remove") { deleting = s }.buttonStyle(.loggerPlain)
                    }
                }
            }
        }
        .confirmationDialog("Remove “\(deleting?.label ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { s in
            Button("Remove", role: .destructive) { run { try await service.delete(s) } }
        } message: { _ in
            Text("Its contacts stay in your log, but it can no longer be exported or scored.")
        }
        .contestProblem($problem)
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task { do { try await work() } catch { problem = error.localizedDescription } }
    }
}
