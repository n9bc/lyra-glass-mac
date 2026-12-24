import Foundation
import Observation

/// Keeps the Super Check Partial list fresh: by itself about once a month, or when asked.
@MainActor @Observable
final class KnownCallsModel {
    /// The site makes a new list twice a week and asks not to be polled; calls change slowly.
    nonisolated static let interval: TimeInterval = 30 * 86_400
    /// After a failure, and between looks at the clock.
    nonisolated static let retry: TimeInterval = 86_400

    private(set) var count = 0
    private(set) var isFull = false
    private(set) var published: Date?
    private(set) var isUpdating = false
    private(set) var result: (text: String, good: Bool)?
    /// Called with a new list in use.
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private let reference: ReferenceData
    @ObservationIgnored private let http: any HttpTransport
    @ObservationIgnored private let settings: LoggerSettingsStore
    @ObservationIgnored private let now: @Sendable () -> Date

    init(reference: ReferenceData, http: any HttpTransport, settings: LoggerSettingsStore, now: @escaping @Sendable () -> Date = { Date() }) {
        (self.reference, self.http, self.settings, self.now) = (reference, http, settings, now)
        read()
    }

    private func read() {
        (count, isFull, published) = (reference.masterCalls.count, reference.hasOwnMasterCalls, reference.masterCallsStatus.published)
    }

    /// The list in a few words.
    var summary: String {
        guard isFull else { return "Only a short stand-in list so far" }
        let made = published.map { " \u{00B7} list of \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
        return "\(count.formatted()) calls\(made)"
    }

    var isDue: Bool {
        guard settings.current.knownCalls.updates else { return false }
        let s = reference.masterCallsStatus
        if let tried = s.tried, now().timeIntervalSince(tried) < Self.retry { return false }
        guard reference.hasOwnMasterCalls, let checked = s.checked else { return true }
        return now().timeIntervalSince(checked) >= Self.interval
    }

    func update() async {
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        let before = reference.masterCallsStatus.etag, had = reference.hasOwnMasterCalls
        do {
            _ = try await reference.updateMasterCalls(using: http, now: now)
            read()
            let new = !had || before != reference.masterCallsStatus.etag
            result = (new ? "The new list is in use" : "You already have the newest list", true)
            if new { onChange() }
        } catch {
            result = ("The list was not updated: \(error.localizedDescription)", false)
        }
    }

    /// Looks at the clock now and once an hour, and asks the site only when an update is due.
    func runSchedule() async {
        while !Task.isCancelled {
            if isDue { await update() }
            try? await Task.sleep(for: .seconds(3600))
        }
    }
}
