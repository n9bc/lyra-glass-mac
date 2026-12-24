import SwiftUI

/// The logger's own settings, a page of cards per subject.
struct LoggerSettingsPanelView: View {
    let model: LoggerSettingsModel
    /// The upload services, for the QSL page's tests.
    var qsl: QslPanelModel? = nil
    var ai: AiHelperModel? = nil
    var knownCalls: KnownCallsModel? = nil
    /// Signs in to a callbook with the stored login; returns what went wrong.
    var testLogin: (LoggerSecret) async -> String?
    /// Lyra's own call and grid, shown where the logger's are blank.
    var lyra = StationIdentity()
    @State var page = Page.station

    enum Page: String, CaseIterable {
        case station = "Station", callbook = "Callbook", qsl = "QSL", wsjtx = "WSJT-X", spots = "Spots", devices = "Devices", backups = "Backups", ai = "AI"
    }

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            FlowLayout(spacing: 6) {
                ForEach(Page.allCases, id: \.self) { p in
                    LoggerChip(p.rawValue, isOn: p == page) { page = p }
                }
            }
            if let p = model.problem { LoggerNote(p, kind: .problem) }
            switch page {
            case .station: station
            case .callbook: callbook
            case .qsl: if let qsl { QslSettingsCards(model: model, qsl: qsl) }
            case .wsjtx: WsjtxSettingsCards(model: model)
            case .spots: SpotsSettingsCards(model: model)
            case .devices: DevicesSettingsCards(model: model)
            case .backups: BackupSettingsCards(model: model)
            case .ai: if let ai { AiSettingsCards(settings: model, ai: ai) }
            }
        }
        .onAppear { model.checkSecrets() }
    }

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T> & Sendable) -> Binding<T> {
        Binding(get: { model.value[keyPath: field] }, set: { new in model.change { $0[keyPath: field] = new } })
    }

    private var station: some View {
        LoggerCard("My station", icon: "antenna.radiowaves.left.and.right") {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    LoggerField("My call", text: bind(\.station.callsign), prompt: lyra.callsign)
                    LoggerField("My grid", text: bind(\.station.grid), prompt: lyra.grid)
                }
                GridRow {
                    LoggerField("Name", text: bind(\.station.operatorName))
                    LoggerField("Town", text: bind(\.station.city))
                }
            }
            LoggerNote("Leave call and grid empty to use the ones in Lyra's Hardware settings.")
            HStack {
                Picker("Region", selection: bind(\.station.ituRegion)) {
                    Text("1: Europe, Africa").tag(1)
                    Text("2: the Americas").tag(2)
                    Text("3: Asia, Pacific").tag(3)
                }
                .fixedSize()
                Toggle("Distances in miles", isOn: bind(\.station.useMiles))
            }
            Toggle("Fill the received report from the S-meter", isOn: bind(\.entry.autoReport))
        }
    }

    @ViewBuilder var callbook: some View {
        LoggerCard("QRZ.com", icon: "person.text.rectangle.fill") {
            Toggle("Look up calls on QRZ", isOn: bind(\.lookup.qrzEnabled))
            LoginFields(model: model, username: bind(\.lookup.qrzUsername), secret: .qrzPassword, test: testLogin)
            LoggerNote("A QRZ subscription is needed for the full address, grid and county.")
        }
        LoggerCard("HamQTH.com", icon: "person.2.fill", tint: LoggerStyle.green) {
            Toggle("Fill what QRZ does not know from HamQTH", isOn: bind(\.lookup.hamqthEnabled))
            LoginFields(model: model, username: bind(\.lookup.hamqthUsername), secret: .hamqthPassword, test: testLogin)
        }
        LoggerNote("Country, distance and heading work without either one.")
        if let knownCalls { KnownCallsCard(model: knownCalls, settings: model) }
    }
}

/// A user name and password, with a button that tries them.
struct LoginFields: View {
    let model: LoggerSettingsModel
    @Binding var username: String
    let secret: LoggerSecret
    let test: (LoggerSecret) async -> String?
    @State private var testing = false
    @State private var result: (text: String, good: Bool)?
    /// What is typed in the password box and not yet saved.
    @State private var typed = ""

    var body: some View {
        HStack(spacing: 8) {
            LoggerField("User name", text: $username)
            SecretField(label: "Password", secret: secret, model: model, typed: $typed)
            Button(testing ? "Trying…" : "Test") {
                // A click on Test does not take focus from the password box, so save what was typed first.
                if !typed.isEmpty { model.save(secret, typed); typed = "" }
                testing = true
                Task {
                    let problem = await test(secret)
                    result = (problem ?? "Signed in", problem == nil)
                    testing = false
                }
            }
            .buttonStyle(.loggerPlain)
            .disabled(testing)
        }
        if let result { LoggerNote(result.text, kind: result.good ? .good : .problem) }
    }
}

/// A password or key. What is stored is never shown; typing a new one and pressing Return replaces it.
struct SecretField: View {
    let label: String
    let secret: LoggerSecret
    let model: LoggerSettingsModel
    /// Given when a Test button beside the box must save what is typed; otherwise the box keeps it itself.
    var typed: Binding<String>? = nil
    @State private var own = ""
    @FocusState private var focused: Bool

    private var text: Binding<String> { typed ?? $own }

    private var isStored: Bool { model.stored.contains(secret) }

    var body: some View {
        LoggerFieldBox(label: label, focused: focused) {
            HStack(spacing: 4) {
                SecureField(label, text: text, prompt: LoggerStyle.prompt(isStored ? "Saved in the Keychain" : "Not set"))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .textBoxFont(14, .bold)
                    .focused($focused)
                    .onSubmit(save)
                    .onChange(of: focused) { _, on in if !on { save() } }
                if isStored {
                    Button("Remove", systemImage: "xmark.circle.fill") { model.save(secret, "") }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(LoggerStyle.secondary)
                        .help("Remove it from the Keychain")
                }
            }
        }
    }

    private func save() {
        guard !text.wrappedValue.isEmpty else { return }
        model.save(secret, text.wrappedValue)
        text.wrappedValue = ""
    }
}
