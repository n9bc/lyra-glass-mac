import SwiftUI

/// The AI helper's settings: provider, key, model and what goes with each request.
struct AiSettingsCards: View {
    let settings: LoggerSettingsModel
    let ai: AiHelperModel

    private var provider: AiProvider { AiProvider(setting: settings.value.ai.provider) }

    var body: some View {
        LoggerCard("AI provider", icon: "sparkles", tint: LoggerStyle.purple) {
            Picker("Provider", selection: Binding(get: { provider }, set: { p in
                settings.change { $0.ai.provider = p.rawValue; $0.ai.model = "" }
                ai.forgetSetup()
            })) {
                ForEach(AiProvider.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
            HStack(spacing: 8) {
                SecretField(label: provider.needsKey ? "API key" : "API key (if the server wants one)", secret: provider.secret, model: settings)
                if provider != .anthropic {
                    LoggerField("API base URL", text: bind(\.ai.baseUrl), prompt: provider.defaultBaseUrl)
                }
            }
            HStack(spacing: 8) {
                LoggerField("Model", text: bind(\.ai.model), prompt: "Load the list, then choose")
                if !ai.models.isEmpty {
                    Menu("Choose") {
                        ForEach(ai.models) { m in
                            Button((m.free ? "Free · " : "") + (m.name ?? m.id)) { settings.change { $0.ai.model = m.id } }
                        }
                    }
                    .fixedSize()
                }
                Button(ai.isCheckingSetup ? "Asking…" : "Load models") { Task { await ai.loadModels() } }
                    .buttonStyle(.loggerPlain).disabled(ai.isCheckingSetup)
                Button("Test") { Task { await ai.testSetup() } }
                    .buttonStyle(.loggerPlain).disabled(ai.isCheckingSetup || ai.notReady != nil)
            }
            if let r = ai.setupResult { LoggerNote(r.text, kind: r.good ? .good : .problem) }
            LoggerNote("Load models and Test send your key to \(provider.title). Models change often, so none is built in.")
        }
        LoggerCard("What the AI helper sends", icon: "lock.shield.fill", tint: LoggerStyle.blue) {
            Toggle("Suggest talk points by itself for each new call", isOn: bind(\.ai.autoTalkPoints))
            Toggle("Include their callbook profile and QRZ biography", isOn: bind(\.ai.includeQrzProfile))
            Toggle("Include my earlier contacts with them", isOn: bind(\.ai.includeQsoHistory))
            Toggle("Include comments from their DX spots", isOn: bind(\.ai.includeSpotComments))
            Text(ai.disclosure).font(LoggerStyle.text(12, .semibold)).foregroundStyle(LoggerStyle.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if settings.value.ai.disclosureAccepted {
                Button("Ask again before the next use") { settings.change { $0.ai.disclosureAccepted = false } }.buttonStyle(.loggerPlain)
            }
        }
        .onAppear {
            settings.checkSecrets()
            ai.checkKey()
        }
        .onChange(of: settings.stored) { ai.checkKey() }
        .onChange(of: settings.value.ai.provider) { ai.checkKey() }
    }

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T> & Sendable) -> Binding<T> {
        Binding(get: { settings.value[keyPath: field] }, set: { new in settings.change { $0[keyPath: field] = new } })
    }
}
