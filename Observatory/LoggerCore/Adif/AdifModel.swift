import Foundation
import Observation

/// The ADIF window: importing a file, exporting the log, and what other programs' logs brought in.
@Observable @MainActor
final class AdifModel {
    var options = AdifImporter.Options()
    private(set) var progress: AdifImporter.Progress?
    private(set) var report: AdifImporter.Report?
    private(set) var message: (text: String, good: Bool)?
    private(set) var feedProblem: String?
    /// The latest imports from watched files and UDP, newest first.
    private(set) var feedResults: [AdifFeedResult] = []

    private let importer: AdifImporter
    private let exporter: AdifExporter
    @ObservationIgnored let feeds: AdifFeeds
    /// The call to state for contacts that do not carry their own.
    @ObservationIgnored var stationCallsign: @MainActor () -> String? = { nil }
    @ObservationIgnored private var work: Task<Void, Never>?

    var isImporting: Bool { progress != nil }

    init(importer: AdifImporter, settings: LoggerSettingsStore, feedState: URL?) {
        self.importer = importer
        exporter = AdifExporter(store: importer.store)
        feeds = AdifFeeds(settings: settings, importer: importer, state: feedState)
        feeds.imported = { [weak self] r in
            guard let self, r.imported > 0 else { return }
            feedResults = Array(([r] + feedResults).prefix(5))
        }
        feeds.problemChanged = { [weak self] in self?.feedProblem = $0 }
    }

    @discardableResult func importFile(_ url: URL) -> Task<Void, Never> {
        if let work, isImporting { return work }
        progress = .init()
        report = nil
        message = nil
        let options = options, importer = importer
        let tell: @Sendable (AdifImporter.Progress) -> Void = { p in
            Task { @MainActor in if self.isImporting { self.progress = p } }
        }
        let work = Task { [weak self] in
            do {
                let data = try await Task.detached { try Data(contentsOf: url, options: .mappedIfSafe) }.value
                let report = try await importer.run(data, options: options, progress: tell)
                self?.report = report
            } catch is CancellationError {
                self?.message = ("Import stopped. Nothing was changed.", true)
            } catch { self?.message = ("\(url.lastPathComponent) could not be read: \(error.localizedDescription)", false) }
            self?.progress = nil
            // Replacing the log is never what a second import should do by default.
            self?.options.replaceLog = false
        }
        self.work = work
        return work
    }

    func stopImport() { work?.cancel() }

    /// Exports the whole log, or only `ids`.
    func export(to url: URL, ids: Set<String>? = nil) async {
        do {
            let e = try await exporter.export(ids: ids, stationCallsign: stationCallsign(), to: url)
            message = (e.unreadable == 0 ? "Exported \(e.count) contacts to \(url.lastPathComponent)"
                : "Exported \(e.count) contacts. \(e.unreadable) damaged ones could not be read and are not in the file.", e.unreadable == 0)
        } catch { message = ("Not exported: \(error.localizedDescription)", false) }
    }

    /// "Lyra-W1AW-20261221.adi"
    func exportName(at date: Date = Date()) -> String {
        let call = (stationCallsign()?.nonBlank ?? "log").map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return "Lyra-\(String(call))-\(UtcTime.yyyyMMdd(date)).adi"
    }
}
