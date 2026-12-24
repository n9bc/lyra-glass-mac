import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension AdifModel {
    /// Asks where to save, then exports the whole log or only `ids`.
    func exportAsking(ids: Set<String>? = nil) {
        let p = NSSavePanel()
        p.allowedContentTypes = Array(AdifPanelView.types.prefix(1))
        p.nameFieldStringValue = exportName()
        if p.runModal() == .OK, let url = p.url { Task { await export(to: url, ids: ids) } }
    }
}

/// Import, export, and the logs of other programs that Lyra follows.
struct AdifPanelView: View {
    @Bindable var model: AdifModel
    let settings: LoggerSettingsModel
    @State private var confirmsReplace = false

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            LoggerCard("Import", icon: "square.and.arrow.down.fill") { importing }
            if let r = model.report { LoggerCard("Import result", icon: "checklist", tint: LoggerStyle.green) { result(r) } }
            if let m = model.message { LoggerNote(m.text, kind: m.good ? .good : .problem) }
            LoggerCard("Export", icon: "square.and.arrow.up.fill", tint: LoggerStyle.orange) {
                Button("Export the whole log…") { export() }.buttonStyle(.loggerBold(LoggerStyle.orange))
                LoggerNote("Every field is written, including ones Lyra does not use itself.")
            }
            LoggerCard("Follow other programs", icon: "arrow.triangle.2.circlepath", tint: LoggerStyle.purple) { feeds }
        }
        .confirmationDialog("Replace the whole log with this file?", isPresented: $confirmsReplace) {
            Button("Choose file and replace", role: .destructive) { chooseImport() }
        } message: {
            Text("A copy of the log as it is now is saved first.")
        }
    }

    // MARK: Import

    @ViewBuilder private var importing: some View {
        if let p = model.progress {
            ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
            HStack {
                LoggerNote(p.total == 0 ? "Reading the file…" : "\(p.done) of \(p.total)")
                Spacer()
                Button("Stop") { model.stopImport() }.buttonStyle(.loggerPlain)
            }
        } else {
            Toggle("Skip contacts already in the log", isOn: $model.options.skipDuplicates)
            Toggle("These contacts are already in my QRZ logbook", isOn: $model.options.alreadyOnQrz)
            Toggle("Replace the whole log with this file", isOn: $model.options.replaceLog)
            Button("Choose a file…") { if model.options.replaceLog { confirmsReplace = true } else { chooseImport() } }
                .buttonStyle(.loggerBold(model.options.replaceLog ? LoggerStyle.red : LoggerStyle.blue))
        }
    }

    @ViewBuilder private func result(_ r: AdifImporter.Report) -> some View {
        HStack(spacing: 20) {
            LoggerStat("Added", "\(r.imported)")
            LoggerStat("Already there", "\(r.duplicates)")
            LoggerStat("Problems", "\(r.failed)")
            if r.stopped { LoggerStat("Not reached", "\(r.notReached)") }
        }
        if let b = r.backup { LoggerNote("The old log is saved as \(b.lastPathComponent)", kind: .good) }
        ForEach(r.errors.prefix(5), id: \.self) { LoggerNote($0, kind: .problem) }
        if r.failed > 5 { LoggerNote("and \(r.failed - 5) more") }
        ForEach(r.issues.prefix(8)) { i in
            LoggerNote("\(i.count) × \(i.issue.note)", kind: i.issue.action == .flagged ? .warning : .quiet)
        }
    }

    fileprivate static let types = ["adi", "adif"].compactMap { UTType(filenameExtension: $0) }

    private func chooseImport() {
        let p = NSOpenPanel()
        p.allowedContentTypes = Self.types + [.plainText]
        p.message = "Choose an ADIF file"
        if p.runModal() == .OK, let url = p.url { model.importFile(url) } else { model.options.replaceLog = false }
    }

    private func export() { model.exportAsking() }

    // MARK: Feeds

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T> & Sendable) -> Binding<T> {
        Binding(get: { settings.value[keyPath: field] }, set: { new in settings.change { $0[keyPath: field] = new } })
    }

    @ViewBuilder private var feeds: some View {
        Toggle("Watch log files and add new contacts", isOn: bind(\.adif.monitorEnabled))
        watched("First file", bind(\.adif.monitorFile1))
        watched("Second file", bind(\.adif.monitorFile2))
        HStack {
            Toggle("Take ADIF contacts by UDP on port", isOn: bind(\.adif.udpEnabled))
            TextField("Port", value: bind(\.adif.udpPort), format: .number.grouping(.never), prompt: LoggerStyle.prompt("Port")).textFieldStyle(.lyraBox).frame(width: 70).labelsHidden()
        }
        Toggle("Also from other computers on my network", isOn: bind(\.adif.udpFromNetwork)).disabled(!settings.value.adif.udpEnabled)
        if settings.value.adif.udpFromNetwork {
            LoggerNote("Anyone on your network can then add contacts to your log.", kind: .warning)
        }
        if let p = model.feedProblem { LoggerNote(p, kind: .problem) }
        ForEach(Array(model.feedResults.enumerated()), id: \.offset) { _, r in
            LoggerNote("\(r.imported) added from \(r.source)", kind: .good)
        }
    }

    private func watched(_ label: String, _ path: Binding<String>) -> some View {
        HStack(spacing: 8) {
            LoggerField(label, text: path, prompt: "None")
            Button("Choose…") {
                let p = NSOpenPanel()
                p.allowedContentTypes = Self.types + [.plainText]
                if p.runModal() == .OK, let url = p.url { path.wrappedValue = url.path }
            }
            .buttonStyle(.loggerPlain)
        }
    }
}
