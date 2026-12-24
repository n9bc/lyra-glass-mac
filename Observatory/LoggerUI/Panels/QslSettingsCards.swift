import AppKit
import SwiftUI

/// The QSL services' settings: switches, logins, TQSL, and the confirmation timer.
struct QslSettingsCards: View {
    let model: LoggerSettingsModel
    let qsl: QslPanelModel
    @State private var tqslResult: (text: String, good: Bool)?
    @State private var testingTqsl = false

    var body: some View {
        qrz
        lotw
        eqsl
        clubLog
        hrdLog
        confirmations
        LoggerNote("Only contacts made under your own call are sent. Club and special-event calls stay out.")
    }

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T> & Sendable) -> Binding<T> {
        Binding(get: { model.value[keyPath: field] }, set: { new in model.change { $0[keyPath: field] = new } })
    }

    private var qrz: some View {
        LoggerCard("QRZ Logbook", icon: QslService.qrz.icon, tint: QslService.qrz.tint) {
            Toggle("Send each contact as it is logged", isOn: bind(\.qrz.autoUpload))
            SecretTest(model: model, label: "API key", secret: .qrzApiKey, test: qsl.testLogin)
            LoggerNote("The key is on QRZ under My Logbook → Settings. It also fetches QRZ confirmations.")
        }
    }

    private var lotw: some View {
        LoggerCard("LoTW", icon: QslService.lotw.icon, tint: QslService.lotw.tint) {
            Toggle("Send contacts to LoTW through TQSL", isOn: bind(\.lotw.enabled))
            HStack(spacing: 8) {
                LoggerField("TQSL program", text: bind(\.lotw.tqslPath))
                Button("Choose…") { chooseTqsl() }.buttonStyle(.loggerPlain)
                Button(testingTqsl ? "Trying…" : "Test") {
                    testingTqsl = true
                    Task {
                        let r = await qsl.testTqsl()
                        tqslResult = (r.text, r.ok)
                        testingTqsl = false
                    }
                }
                .buttonStyle(.loggerPlain).disabled(testingTqsl)
            }
            if let r = tqslResult { LoggerNote(r.text, kind: r.good ? .good : .problem) }
            LoggerField("Station location in TQSL", text: bind(\.lotw.stationLocation), prompt: "TQSL's default")
            LoggerNote("If your certificate has a password, unlock it in TQSL. Lyra never passes one, because other users of the Mac could read it.")
            Divider()
            Text("Website login, for confirmations").font(LoggerStyle.text(12, .bold)).foregroundStyle(LoggerStyle.secondary)
            LoginFields(model: model, username: bind(\.lotw.username), secret: .lotwPassword, test: qsl.testLogin)
        }
    }

    private var eqsl: some View {
        LoggerCard("eQSL", icon: QslService.eqsl.icon, tint: QslService.eqsl.tint) {
            Toggle("Send each contact as it is logged", isOn: bind(\.eqsl.enabled))
            LoginFields(model: model, username: bind(\.eqsl.username), secret: .eqslPassword, test: qsl.testLogin)
            LoggerField("QTH nickname", text: bind(\.eqsl.qthNickname), prompt: "Only with several QTHs on the account")
        }
    }

    private var clubLog: some View {
        LoggerCard("Club Log", icon: QslService.clubLog.icon, tint: QslService.clubLog.tint) {
            Toggle("Send each contact as it is logged", isOn: bind(\.clubLog.enabled))
            LoggerField("Call on Club Log", text: bind(\.clubLog.callsign), prompt: "My call")
            SecretTest(model: model, label: "Token", secret: .clubLogToken, test: qsl.testLogin)
            LoggerNote("Make a token in Club Log under Settings → API. If Club Log refuses it, uploads stop until a new token or call is saved.")
        }
    }

    private var hrdLog: some View {
        LoggerCard("HRDLog", icon: QslService.hrdLog.icon, tint: QslService.hrdLog.tint) {
            Toggle("Send each contact as it is logged", isOn: bind(\.hrdLog.enabled))
            HStack(spacing: 8) {
                LoggerField("Call on HRDLog", text: bind(\.hrdLog.callsign), prompt: "My call")
                SecretField(label: "Upload code", secret: .hrdLogUploadCode, model: model)
            }
            LoggerNote("The upload code is on HRDLog.net under My Account → Online Log.")
        }
    }

    private var confirmations: some View {
        LoggerCard("Fetch confirmations", icon: "checkmark.seal.fill", tint: LoggerStyle.green) {
            Toggle("Fetch them on their own", isOn: bind(\.confirmationSync.auto))
            HStack(spacing: 16) {
                Stepper("Every \(model.value.confirmationSync.intervalHours) h", value: bind(\.confirmationSync.intervalHours), in: 1...48)
                    .fixedSize()
                Toggle("Also when Lyra starts", isOn: bind(\.confirmationSync.onStartup))
            }
            .disabled(!model.value.confirmationSync.auto)
            HStack(spacing: 16) {
                Toggle("LoTW", isOn: bind(\.confirmationSync.lotw))
                Toggle("eQSL", isOn: bind(\.confirmationSync.eqsl))
                Toggle("QRZ", isOn: bind(\.confirmationSync.qrz))
            }
            .disabled(!model.value.confirmationSync.auto)
        }
    }

    private func chooseTqsl() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.directoryURL = URL(filePath: "/Applications/TrustedQSL")
        panel.message = "Choose the tqsl program (inside tqsl.app, under Contents/MacOS)"
        guard panel.runModal() == .OK, var url = panel.url else { return }
        // Choosing the app itself means the program inside it.
        if url.pathExtension == "app" { url = url.appending(path: "Contents/MacOS/tqsl") }
        model.change { $0.lotw.tqslPath = url.path }
    }
}

/// A key or token with a button that tries it.
private struct SecretTest: View {
    let model: LoggerSettingsModel
    let label: String
    let secret: LoggerSecret
    let test: (LoggerSecret) async -> String?
    @State private var testing = false
    @State private var result: (text: String, good: Bool)?

    var body: some View {
        HStack(spacing: 8) {
            SecretField(label: label, secret: secret, model: model)
            Button(testing ? "Trying…" : "Test") {
                testing = true
                Task {
                    let problem = await test(secret)
                    result = (problem ?? "Accepted", problem == nil)
                    testing = false
                }
            }
            .buttonStyle(.loggerPlain)
            .disabled(testing)
        }
        if let result { LoggerNote(result.text, kind: result.good ? .good : .problem) }
    }
}
