import SwiftUI

/// The form a contact is logged from.
struct LogEntryPanelView: View {
    @Bindable var model: LogEntryModel
    /// What the typed call's entity still needs, by band and mode.
    var glanceFor: ((String) async -> DxccGlance?)?
    var glanceRule = ConfirmationRule.any
    @State private var glance: DxccGlance?
    @Environment(\.loggerHostTitle) private var host

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            LoggerCard("Log Entry", icon: "square.and.pencil", detail: host == nil ? radioText : nil) {
                // Not in Lyra Glass, which only logs general contacts.
                if host == nil {
                    Picker("Kind of contact", selection: $model.kind) {
                        Text("General").tag(LogEntryModel.Kind.general)
                        Text("POTA").tag(LogEntryModel.Kind.pota)
                        Text("SAT").tag(LogEntryModel.Kind.sat)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            } content: {
                callRow
                if !model.suggestions.isEmpty { suggestions }
                warnings
                if let glance { StationGlanceView(glance: glance, rule: glanceRule) }
                station
                details
                switch model.kind {
                case .general: EmptyView()
                case .pota: parks
                case .sat: satellite
                }
                HStack(spacing: 8) {
                    Button(model.isLogging ? "Logging…" : "Log contact ⏎") { Task { await model.log() } }
                        .buttonStyle(.loggerBold(fullWidth: true))
                        .disabled(model.call.isEmpty || model.isLogging)
                    Button("Clear") { model.clear() }
                        .buttonStyle(.loggerPlain)
                }
            }
            LoggerCard("When and where", icon: "clock.fill", tint: LoggerStyle.orange) { frequencyAndTime }
        }
        .onChange(of: model.radio.reading) { model.radioChanged() }
        .task(id: model.call) {
            guard let glanceFor else { return }
            // The last call's marks must not sit under the next one.
            glance = nil
            // Wait for a pause in typing, so each key does not count the log again.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let g = model.call.count >= 2 ? await glanceFor(model.call) : nil
            if !Task.isCancelled { glance = g }
        }
    }

    private var radioText: String {
        [LogFrequency.text(khz: model.frequencyKhz), model.band, model.mode.submode ?? model.mode.mode]
            .filter { !$0.isEmpty }.joined(separator: "  ")
    }

    // MARK: Call and reports

    @FocusState private var callFocused: Bool

    private var callRow: some View {
        HStack(spacing: 8) {
            LoggerFieldBox(label: "Call", focused: callFocused) {
                TextField("Call", text: Binding(get: { model.call }, set: { model.type(call: $0) }), prompt: Text(verbatim: ""))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .textBoxFont(24, .heavy)
                    .autocorrectionDisabled()
                    .focused($callFocused)
                    .onAppear { callFocused = true }
                    .onSubmit { Task { await model.submit() } }
                    .onKeyPress(.downArrow) { choose(1) }
                    .onKeyPress(.upArrow) { choose(-1) }
                    .onKeyPress(.escape) {
                        if !NativePanels.shared.stopSending() { model.clear() }
                        return .handled
                    }
            }
            .layoutPriority(1)
            report("Sent", text: Binding(get: { model.rstSent }, set: { model.setReport(sent: $0) }))
            report("Rcvd", text: Binding(get: { model.rstRcvd }, set: { model.setReport(received: $0) }))
        }
    }

    private func report(_ label: String, text: Binding<String>) -> some View {
        LoggerField(label, text: text, size: 24).frame(width: 96)
    }

    private func choose(_ step: Int) -> KeyPress.Result {
        guard !model.suggestions.isEmpty else { return .ignored }
        model.chooseSuggestion(step: step)
        return .handled
    }

    private var suggestions: some View {
        FlowLayout(spacing: 6) {
            ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { i, s in
                LoggerChip(s.call, isOn: i == model.chosenSuggestion, action: { model.accept(s) })
                    .overlay(alignment: .topTrailing) {
                        if s.worked { Circle().fill(LoggerStyle.green).frame(width: 7, height: 7) }
                    }
                    .help(s.worked ? "In your log" : "Known call")
            }
        }
    }

    @ViewBuilder private var warnings: some View {
        if let p = model.problem { LoggerNote(p, kind: .problem) }
        if let d = model.duplicateWarning { LoggerNote(d, kind: .warning) }
        if let o = model.outOfBand {
            LoggerNote("Outside \(o.band): \(mhz(o.lowHz)) to \(mhz(o.highHz)) MHz", kind: .warning)
        }
        if model.call.isEmpty, model.problem == nil, let q = model.lastLogged {
            LoggerNote("Logged \(q.callsign) on \(q.band) \(q.mode) at \(UtcTime.hhmm(q.qsoDate)) UTC", kind: .good)
        }
    }

    /// Who it is, how far, which way and how they confirm.
    @ViewBuilder private var station: some View {
        if let i = model.info {
            HStack(spacing: 10) {
                if let url = i.imageUrl {
                    AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { LoggerStyle.field }
                        .id(url)
                        .frame(width: 52, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    if let path = model.pathText { Text(path).font(LoggerStyle.text(16, .heavy)).monospacedDigit() }
                    Text([i.compoundNote, i.cqZone.map { "CQ \($0)" }, i.ituZone.map { "ITU \($0)" }, i.source]
                        .compactMap(\.self).joined(separator: "  ·  "))
                        .font(LoggerStyle.text(11, .semibold)).foregroundStyle(LoggerStyle.secondary)
                }
                Spacer(minLength: 0)
                if i.acceptsLotw == true { LoggerPill("LoTW", color: LoggerStyle.green) }
                if i.acceptsEqsl == true { LoggerPill("eQSL", color: LoggerStyle.blue) }
                if i.acceptsCard == true { LoggerPill("Card", color: LoggerStyle.orange) }
            }
        } else if model.isLookingUp {
            LoggerNote("Looking up \(model.call)…")
        }
    }

    private func mhz(_ hz: Int64) -> String { LogFrequency.text(khz: LogFrequency.khz(hz: hz)) }

    // MARK: Details

    private var details: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                LoggerField("Name", text: $model.fields.name).gridCellColumns(2)
                LoggerField("QTH", text: $model.fields.qth).gridCellColumns(2)
            }
            GridRow {
                LoggerField("Grid", text: $model.fields.grid)
                LoggerField("State", text: $model.fields.state)
                LoggerField("County", text: $model.fields.county)
                LoggerField("Country", text: $model.fields.country)
            }
            GridRow {
                LoggerField("Contest or event", text: $model.fields.contest).gridCellColumns(2)
                LoggerField("Remarks", text: $model.fields.remarks).gridCellColumns(2)
            }
        }
    }

    private var parks: some View {
        HStack(spacing: 8) {
            LoggerField("Park I am activating", text: $model.activatingPark, prompt: "US-0001")
            LoggerField("Their park", text: $model.fields.park, prompt: "Park to park or hunted")
        }
    }

    private var satellite: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                LoggerField("Satellite", text: text(\.name), prompt: "RS-44")
                MhzField(label: "Uplink MHz", value: $model.satellite.uplinkMhz)
                LoggerField("Up mode", text: text(\.upMode), prompt: "LSB")
            }
            GridRow {
                Color.clear.frame(height: 1)
                MhzField(label: "Downlink MHz", value: $model.satellite.downlinkMhz)
                LoggerField("Down mode", text: text(\.downMode), prompt: "USB")
            }
        }
    }

    private func text(_ key: WritableKeyPath<QsoDraft.Satellite, String?>) -> Binding<String> {
        Binding(get: { model.satellite[keyPath: key] ?? "" }, set: { model.satellite[keyPath: key] = $0.nonBlank })
    }

    // MARK: Frequency and time

    private static let modes = ["SSB", "CW", "AM", "FM", "FT8", "FT4", "JS8", "Q65", "MSK144", "RTTY", "PSK31", "JT65", "JT9", "MFSK", "SSTV"]

    private var frequencyAndTime: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                LoggerChip("Follow radio", isOn: model.followsRadio, color: LoggerStyle.green) {
                    model.setFollowsRadio(!model.followsRadio)
                }
                if model.kind == .sat {
                    LoggerNote("Logs the uplink above")
                } else if model.usesRadio {
                    Text(LogFrequency.text(khz: model.frequencyKhz) + " MHz").font(LoggerStyle.text(16, .heavy)).monospacedDigit()
                    if ["DIGU", "DIGL"].contains(model.radio.reading.mode) {
                        Picker("Digital mode", selection: $model.digitalMode) {
                            ForEach(["DATA"] + Self.modes.dropFirst(4), id: \.self) { Text($0) }
                        }
                        .fixedSize()
                    }
                } else {
                    LoggerField("MHz", text: $model.typedMhz).frame(width: 130)
                    Picker("Mode", selection: $model.typedMode) {
                        ForEach(Self.modes.contains(model.typedMode) ? Self.modes : [model.typedMode] + Self.modes, id: \.self) { Text($0) }
                    }
                    .fixedSize()
                    if model.followsRadio { LoggerNote("No radio connected") }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                LoggerChip("Now", isOn: model.manualDate == nil, color: LoggerStyle.green) {
                    model.manualDate = model.manualDate == nil ? Date() : nil
                }
                if let manual = Binding($model.manualDate) {
                    DatePicker("Contact time, UTC", selection: manual)
                        .labelsHidden()
                        .environment(\.timeZone, .gmt)
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        Text("\(UtcTime.isoDay(t.date))  \(clock(t.date))").font(LoggerStyle.text(16, .heavy)).monospacedDigit()
                    }
                }
                Text("UTC").font(LoggerStyle.text(12, .semibold)).foregroundStyle(LoggerStyle.secondary)
                Spacer(minLength: 0)
            }
        }
    }

    private func clock(_ d: Date) -> String {
        let c = UtcTime.components(d)
        return String(format: "%02d:%02d:%02d", c.hour, c.minute, c.second)
    }
}

/// A megahertz box that keeps what is being typed until it is a number.
private struct MhzField: View {
    let label: String
    @Binding var value: Double?
    @State private var typed = ""

    var body: some View {
        LoggerField(label, text: $typed)
            .onAppear { show(value) }
            .onChange(of: typed) { _, new in value = LogFrequency.parseMhz(new) }
            .onChange(of: value) { _, new in if LogFrequency.parseMhz(typed) != new { show(new) } }
    }

    private func show(_ mhz: Double?) { typed = LogFrequency.text(khz: mhz.map(LogFrequency.khz(mhz:))) }
}
