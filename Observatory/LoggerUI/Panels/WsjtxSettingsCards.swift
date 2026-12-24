import SwiftUI

/// The WSJT-X page of the logger's settings: the two sources, then the alert rules.
struct WsjtxSettingsCards: View {
    let model: LoggerSettingsModel

    var body: some View {
        sourceCard("Source 1", \.wsjtx.source1)
        sourceCard("Source 2", \.wsjtx.source2)
        LoggerNote("In WSJT-X open Settings, Reporting. Set UDP Server to 127.0.0.1 and the port to the one above, and tick Accept UDP requests. JTDX and MSHV have the same boxes.")
        DecodeAlertCards(model: model)
    }

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T>) -> Binding<T> {
        Binding(get: { model.value[keyPath: field] }, set: { new in model.change { $0[keyPath: field] = new } })
    }

    private func sourceCard(_ title: String, _ source: WritableKeyPath<LoggerSettings, LoggerSettings.Wsjtx.Source>) -> some View {
        LoggerCard(title, icon: "dot.radiowaves.left.and.right", tint: LoggerStyle.green) {
            Toggle("On", isOn: bind(source.appending(path: \.enabled))).toggleStyle(.switch)
        } content: {
            HStack(spacing: 8) {
                WholeNumberField(label: "UDP port", value: bind(source.appending(path: \.port)), range: 1...65_535).frame(width: 110)
                SettledField(label: "Multicast group", text: bind(source.appending(path: \.multicastGroup)), prompt: "Empty for none")
            }
            Toggle("Log its contacts", isOn: bind(source.appending(path: \.autoLog)))
            Toggle("Colour its decode list by what I need", isOn: bind(source.appending(path: \.highlight)))
            Toggle("Accept other computers", isOn: bind(source.appending(path: \.allowOtherComputers)))
            if model.value[keyPath: source].allowOtherComputers {
                LoggerNote("Any computer on your network can now add contacts to your log. The programs send no password. Turn this off unless WSJT-X runs on another computer.", kind: .warning)
            } else if model.value[keyPath: source].multicastGroup.nonBlank != nil {
                LoggerNote("Only programs on this Mac are heard, over the loopback interface. In WSJT-X, set the outgoing interface to lo0, or turn on Accept other computers.")
            } else {
                LoggerNote("Only programs on this Mac are heard.")
            }
        }
    }
}

/// The alert rules, one card each.
struct DecodeAlertCards: View {
    let model: LoggerSettingsModel
    typealias Rule = LoggerSettings.DecodeAlerts.Rule

    var body: some View {
        LoggerCard("Decode alerts", icon: "bell.fill", tint: LoggerStyle.orange) {
            Toggle("On", isOn: Binding(get: { model.value.decodeAlerts.enabled }, set: { on in model.change { $0.decodeAlerts.enabled = on } }))
                .toggleStyle(.switch)
        } content: {
            LoggerNote("An alert fires when a decode fills a need you picked and matches every list you set.")
            FlowLayout(spacing: 6) {
                add("New DXCC") { $0.newDxcc = true }
                add("Needed grid, North America") { ($0.newGrid, $0.continents) = (true, ["NA"]) }
                add("Needed grid, US") { ($0.newGrid, $0.dxccEntities) = (true, ["United States"]) }
                add("New zone") { $0.newZone = true }
                add("Empty rule") { $0.name = "New rule" }
            }
        }
        ForEach(model.value.decodeAlerts.rules) { rule in
            AlertRuleCard(rule: rule, change: { edit in
                model.change { s in if let i = s.decodeAlerts.rules.firstIndex(where: { $0.id == rule.id }) { edit(&s.decodeAlerts.rules[i]) } }
            }, remove: { model.change { $0.decodeAlerts.rules.removeAll { $0.id == rule.id } } })
        }
    }

    private func add(_ name: String, _ setUp: @escaping (inout Rule) -> Void) -> some View {
        Button("+ \(name)") {
            var rule = Rule()
            rule.name = name
            setUp(&rule)
            model.change { $0.decodeAlerts.rules.append(rule) }
        }
        .buttonStyle(.loggerPlain)
    }
}

private struct AlertRuleCard: View {
    let rule: LoggerSettings.DecodeAlerts.Rule
    let change: ((inout LoggerSettings.DecodeAlerts.Rule) -> Void) -> Void
    let remove: () -> Void

    private static let bands = ["160m", "80m", "60m", "40m", "30m", "20m", "17m", "15m", "12m", "10m", "6m", "2m", "70cm"]

    var body: some View {
        LoggerCard(rule.name.nonBlank ?? "Rule", icon: "bell.badge.fill", tint: rule.enabled ? LoggerStyle.orange : LoggerStyle.gray) {
            Toggle("On", isOn: Binding(get: { rule.enabled }, set: { on in change { $0.enabled = on } })).toggleStyle(.switch)
            Button("Delete", systemImage: "trash", action: remove).labelStyle(.iconOnly).buttonStyle(.plain)
                .foregroundStyle(LoggerStyle.red).help("Delete this rule")
        } content: {
            LoggerField("Name", text: Binding(get: { rule.name }, set: { new in change { $0.name = new } }))
            row("Alert on") {
                flag("New DXCC", \.newDxcc)
                flag("New band", \.newBand)
                flag("New zone", \.newZone)
                flag("New grid", \.newGrid)
            }
            if !(rule.newDxcc || rule.newBand || rule.newZone || rule.newGrid) { LoggerNote("Pick at least one, or this rule never fires.", kind: .warning) }
            row("Continents") { ForEach(["NA", "SA", "EU", "AF", "AS", "OC"], id: \.self) { choice($0, $0, \.continents) } }
            row("US call areas") { ForEach(0..<10, id: \.self) { choice("\($0)", $0, \.callAreas) } }
            row("Bands") { ForEach(Self.bands, id: \.self) { choice($0, $0, \.bands) } }
            row("Modes") { ForEach(["FT8", "FT4", "JT65", "JT9", "MSK144"], id: \.self) { choice($0, $0, \.modes) } }
            HStack(spacing: 8) {
                words("Countries", \.dxccEntities, prompt: "Japan, Bouvet") { $0 }
                words("Prefixes", \.prefixes, prompt: "W, VE3") { $0.uppercased() }
                words("Grid fields", \.gridFields, prompt: "EM, DM") { String($0.uppercased().prefix(4)) }
            }
            HStack(alignment: .bottom, spacing: 8) {
                row("Then") {
                    flag("Sound", \.sound)
                    flag("Voice", \.voice)
                    flag("Message", \.popup)
                }
                WholeNumberField(label: "Repeat after, min",
                                 value: Binding(get: { rule.cooldownMinutes }, set: { new in change { $0.cooldownMinutes = new } }), range: 0...240)
                    .frame(width: 140)
            }
        }
    }

    private func row(_ label: String, @ViewBuilder _ chips: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(LoggerStyle.text(11, .bold)).foregroundStyle(LoggerStyle.secondary)
            FlowLayout(spacing: 6) { chips() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func flag(_ title: String, _ field: WritableKeyPath<LoggerSettings.DecodeAlerts.Rule, Bool>) -> some View {
        LoggerChip(title, isOn: rule[keyPath: field]) { change { $0[keyPath: field].toggle() } }
    }

    private func choice<T: Equatable>(_ title: String, _ value: T, _ field: WritableKeyPath<LoggerSettings.DecodeAlerts.Rule, [T]>) -> some View {
        LoggerChip(title, isOn: rule[keyPath: field].contains(value)) {
            change { r in
                if let i = r[keyPath: field].firstIndex(of: value) { r[keyPath: field].remove(at: i) } else { r[keyPath: field].append(value) }
            }
        }
    }

    private func words(_ label: String, _ field: WritableKeyPath<LoggerSettings.DecodeAlerts.Rule, [String]>, prompt: String,
                       _ tidy: @escaping (String) -> String) -> some View {
        SettledField(label: label, text: Binding(
            get: { rule[keyPath: field].joined(separator: ", ") },
            set: { new in change { $0[keyPath: field] = new.split(separator: ",").compactMap { String($0).nonBlank.map(tidy) } } }), prompt: prompt)
    }
}

/// A text field that takes effect on Return or when it is left, not at every key: a half-typed
/// address must not open a socket.
struct SettledField: View {
    let label: String
    @Binding var text: String
    var prompt = ""
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        LoggerFieldBox(label: label, focused: focused) {
            TextField(label, text: $typed, prompt: Text(prompt).font(LoggerStyle.text(12)).foregroundStyle(LoggerStyle.placeholder))
                .textFieldStyle(.plain)
                .labelsHidden()
                .textBoxFont(14, .bold)
                .focused($focused)
                .onSubmit(settle)
        }
        .onAppear { typed = text }
        .onChange(of: text) { _, new in if !focused { typed = new } }
        .onChange(of: focused) { _, on in if !on { settle() } }
    }

    private func settle() {
        if typed != text { text = typed.trimmed }
        typed = text
    }
}

/// A whole number; anything else typed goes back to what it was.
struct WholeNumberField: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        SettledField(label: label, text: Binding(get: { String(value) }, set: { new in
            if let n = Int(new), range.contains(n) { value = n }
        }))
    }
}
