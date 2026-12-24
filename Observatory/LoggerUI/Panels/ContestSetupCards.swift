import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Chooses a contest and what to send in it.
struct ContestSetupCard: View {
    let service: ContestService
    @State private var contestId: String
    @State private var callsign: String
    @State private var exchange: ContestMyExchange
    @State private var problem: String?

    /// The form starts with what was sent last time.
    init(service: ContestService) {
        self.service = service
        let shown = service.contests, last = service.sessions.first { s in shown.contains { $0.id == s.definitionId } }
        _contestId = State(initialValue: last?.definitionId ?? shown.first?.id ?? "")
        _callsign = State(initialValue: service.station().callsign)
        _exchange = State(initialValue: service.lastExchange())
    }

    var body: some View {
        LoggerCard("Start a contest", icon: "flag.checkered") {
            HStack(spacing: 8) {
                LoggerFieldBox(label: "Contest") {
                    Picker("Contest", selection: $contestId) {
                        ForEach(service.contests) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
                LoggerField("Callsign used", text: $callsign).frame(width: 150)
            }
            if !callsign.trimmed.isEmpty, !callsign.trimmed.equalsIgnoringCase(service.station().callsign.trimmed) {
                LoggerNote("Contacts made as \(callsign.trimmed.uppercased()) stay out of your own uploads and awards.")
            }
            if let d = service.catalog[contestId] {
                ContestExchangeFields(definition: d, callsign: callsign, reference: service.reference, exchange: $exchange)
            }
            if let problem { LoggerNote(problem, kind: .problem) }
            Button("Start") {
                Task {
                    do { try await service.start(contestId, callsign: callsign, exchange: exchange) } catch { problem = error.localizedDescription }
                }
            }
            .buttonStyle(.loggerBold(LoggerStyle.green, fullWidth: true))
            .disabled(callsign.trimmed.isEmpty || contestId.isEmpty)
        }
    }
}

/// Changes what the operator sends while the contest runs.
struct ContestExchangeCard: View {
    let service: ContestService
    let session: ContestSession
    let definition: ContestDefinition
    @State private var exchange: ContestMyExchange
    @State private var problem: String?

    init(service: ContestService, session: ContestSession, definition: ContestDefinition) {
        (self.service, self.session, self.definition) = (service, session, definition)
        _exchange = State(initialValue: session.myExchange)
    }

    var body: some View {
        LoggerCard("What I send", icon: "arrow.up.message.fill", tint: LoggerStyle.gold) {
            ContestExchangeFields(definition: definition, callsign: session.callsign, reference: service.reference, exchange: $exchange)
            if let problem { LoggerNote(problem, kind: .problem) }
            Button("Save") {
                Task { do { try await service.setExchange(exchange) } catch { problem = error.localizedDescription } }
            }
            .buttonStyle(.loggerBold())
            .disabled(exchange == session.myExchange)
        }
    }
}

/// The fields this station sends, and its power and bonus points.
private struct ContestExchangeFields: View {
    let definition: ContestDefinition
    let callsign: String
    let reference: ReferenceData
    @Binding var exchange: ContestMyExchange

    var body: some View {
        let located = located
        let fields = definition.sentFields(as: ContestTally.role(in: definition, of: located)).filter { $0.type != .rst && $0.type != .serial }
        HStack(spacing: 8) {
            ForEach(fields, id: \.key) { f in
                LoggerField("My \(f.label)", text: Binding(get: { exchange[f] }, set: { exchange[f] = $0 }), prompt: located[f])
            }
            if definition.homeArea?.kind == .stateCounty, !fields.contains(where: { $0.type == .state }) {
                LoggerField("My state", text: Binding(get: { exchange.state ?? "" }, set: { exchange.state = $0.uppercased().nonBlank }))
            }
            if !fields.contains(where: { $0.type == .power }) {
                LoggerFieldBox(label: "Power") {
                    Picker("Power", selection: Binding(get: { exchange.power ?? "HIGH" }, set: { exchange.power = $0 })) {
                        Text("QRP").tag("QRP")
                        Text("Low").tag("LOW")
                        Text("High").tag("HIGH")
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            }
        }
        if let hint = definition.bonusPointsHint {
            LoggerField("Bonus points", text: Binding(get: { exchange.bonusPoints.map(String.init) ?? "" }, set: { exchange.bonusPoints = Int($0) }),
                        prompt: hint)
        }
        if let zone = fields.first(where: { $0.type == .zone }), exchange.cqZone == nil, !located[zone].isEmpty {
            // The country file has one zone for a whole country, and the USA has three.
            LoggerNote("Zone \(located[zone]) is a guess from the callsign. Type yours if it is another.", kind: .warning)
        }
    }

    /// With the country and zones the call implies, where the operator gave none.
    private var located: ContestMyExchange {
        var e = exchange
        e.locate(reference.cty.lookup(callsign.trimmed.uppercased()))
        return e
    }
}

/// Broadcasts, call history and which contests are offered.
struct ContestSettingsCard: View {
    let service: ContestService
    @State private var settings: LoggerSettings.Contest
    @State private var note: (text: String, kind: LoggerNote.Kind)?

    init(service: ContestService) {
        self.service = service
        _settings = State(initialValue: service.settings.current.contest)
    }

    var body: some View {
        LoggerCard("Contest settings", icon: "gearshape.fill", tint: LoggerStyle.gray) {
            row {
                Toggle("Send contacts to other programs (N1MM format)", isOn: $settings.n1mmUdpEnabled)
            }
            if settings.n1mmUdpEnabled {
                HStack(spacing: 8) {
                    LoggerField("Host", text: $settings.n1mmUdpHost)
                    LoggerField("UDP port", text: Binding(get: { String(settings.n1mmUdpPort) },
                                                          set: { if let n = Int($0), (1...65535).contains(n) { settings.n1mmUdpPort = n } })).frame(width: 110)
                }
            }
            row {
                Toggle("Post my score online after each contact", isOn: $settings.onlineScoreEnabled)
            }
            if settings.onlineScoreEnabled {
                LoggerField("Score address", text: $settings.onlineScoreUrl)
                LoggerNote("Your callsign and score become public on that site.", kind: .warning)
            }
            HStack(spacing: 8) {
                Button("Import call history…") { importHistory() }
                Menu("Contests shown") {
                    ForEach(service.catalog.all) { d in
                        Toggle(d.name, isOn: Binding(get: { !settings.hiddenContestIds.contains(d.id) }, set: { shown in
                            settings.hiddenContestIds.removeAll { $0 == d.id }
                            if !shown { settings.hiddenContestIds.append(d.id) }
                        }))
                    }
                }
                .fixedSize()
            }
            .buttonStyle(.loggerPlain)
            if service.callHistory.count > 0 { LoggerNote("Call history: \(service.callHistory.count.formatted()) stations.") }
            if !service.catalog.unreadable.isEmpty {
                LoggerNote("Not usable as contests: \(service.catalog.unreadable.joined(separator: ", "))", kind: .warning)
            }
            if let note { LoggerNote(note.text, kind: note.kind) }
        }
        .onChange(of: settings) { _, new in
            do { try service.settings.update { $0.contest = new } } catch { note = ("Settings not saved: \(error.localizedDescription)", .problem) }
        }
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        content().toggleStyle(.switch).controlSize(.small).font(LoggerStyle.text(13, .semibold))
    }

    private func importHistory() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText]
        panel.begin { answer in
            guard answer == .OK, let url = panel.url else { return }
            do { note = ("Read \(try service.importCallHistory(Data(contentsOf: url)).formatted()) stations.", .good) }
            catch { note = (error.localizedDescription, .problem) }
        }
    }
}

/// The Super Check Partial list: what is in use, and how it is kept fresh.
struct KnownCallsCard: View {
    let model: KnownCallsModel
    let settings: LoggerSettingsModel

    var body: some View {
        LoggerCard("Super Check Partial", icon: "text.magnifyingglass", tint: LoggerStyle.green, detail: model.summary) {
            Button(model.isUpdating ? "Updating…" : "Update now") { Task { await model.update() } }
                .buttonStyle(.loggerPlain).disabled(model.isUpdating)
        } content: {
            Toggle("Update the list by itself once a month", isOn: Binding(get: { settings.value.knownCalls.updates },
                                                                         set: { on in settings.change { $0.knownCalls.updates = on } }))
            if let r = model.result { LoggerNote(r.text, kind: r.good ? .good : .problem) }
            LoggerNote("As you type a call, stations known from contests are offered. One that is missing can still be right.")
        }
    }
}
