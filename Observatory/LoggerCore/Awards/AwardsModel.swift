import Foundation
import Observation

/// The Awards panel: which award, which contacts, and its numbers.
@Observable @MainActor
final class AwardsModel {
    /// Which rows to list. The totals above them stay the same.
    enum Show: String, CaseIterable, Sendable {
        case all, needed, worked, unconfirmed, confirmed

        func includes(_ status: AwardStatus) -> Bool {
            switch self {
            case .all: true
            case .needed: status == .needed
            case .worked: status != .needed
            case .unconfirmed: status == .worked
            case .confirmed: status == .confirmed
            }
        }
    }

    enum Sort: Sendable { case award, prefix, continent, contacts, latest }

    var award = Award.dxcc { didSet { if award != oldValue { ask() } } }
    var filter = AwardFilter() { didSet { if filter != oldValue { ask() } } }
    var show = Show.all
    var sort = Sort.award
    /// Which confirmations count. Kept across launches.
    var rule: ConfirmationRule {
        didSet {
            guard rule != oldValue else { return }
            try? settings.update { [rule] in $0.awards.confirmations = rule.rawValue }
        }
    }
    /// A call or prefix to look at by band and mode.
    var glanceCall = "" { didSet { if glanceCall != oldValue { ask() } } }

    /// The latest answer. It names its own award, which may be the one before while a new one is counted.
    private(set) var result: AwardResult?
    private(set) var glance: DxccGlance?
    private(set) var bands: [String] = []
    private(set) var modes: [String] = []
    private(set) var problem: String?

    private let book: AwardBook
    private let settings: LoggerSettingsStore
    /// A run of new contacts is counted once, this long after the last.
    private let pause: Duration
    @ObservationIgnored private var asking: Task<Void, Never>?

    init(book: AwardBook, settings: LoggerSettingsStore, pause: Duration = .milliseconds(750)) {
        self.book = book
        self.settings = settings
        self.pause = pause
        rule = ConfirmationRule(rawValue: settings.current.awards.confirmations) ?? .awardRules
    }

    /// The rows to list. Parks are hunted or activated, never confirmed, so `show` leaves them alone.
    var rows: [AwardRow] {
        guard let result else { return [] }
        let rows = result.award == .pota ? result.table.rows : result.table.rows.filter { show.includes($0.total.status(by: rule)) }
        // Equal rows stay in the award's order: Swift's sort is stable.
        return switch sort {
        case .award: rows
        // A deleted entity has no prefix and goes last.
        case .prefix: rows.sorted { ($0.detail.isEmpty ? 1 : 0, $0.detail) < ($1.detail.isEmpty ? 1 : 0, $1.detail) }
        case .continent: rows.sorted { $0.group < $1.group }
        case .contacts: rows.sorted { $0.total.qsos > $1.total.qsos }
        case .latest: rows.sorted { ($0.total.last ?? .distantPast) > ($1.total.last ?? .distantPast) }
        }
    }

    /// Keeps the numbers in step with the log until cancelled: run it while the panel is showing.
    func follow() async {
        let changes = book.changes.stream()
        await refresh()
        for await _ in changes { ask(after: pause) }
    }

    /// Reads everything the panel shows. Quick when nothing has changed.
    func refresh() async {
        let (award, filter, call) = (award, filter, glanceCall)
        do {
            let result = try await book.result(for: award, filter)
            let choices = try await book.choices()
            let glance = try await book.glance(typing: call)
            guard !Task.isCancelled else { return }
            (self.result, bands, modes, self.glance, problem) = (result, choices.bands, choices.modes, glance, nil)
        } catch {
            guard !Task.isCancelled else { return }
            problem = "The log could not be read: \(error.localizedDescription)"
        }
    }

    private func ask(after pause: Duration = .zero) {
        asking?.cancel()
        asking = Task {
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }
}
