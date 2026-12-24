import Foundation
import Observation

/// The Statistics panel: the log's totals and how far along each award is.
@Observable @MainActor
final class StatisticsModel {
    private(set) var totals: LogTotals?
    private(set) var progress: [AwardProgress] = []
    private(set) var problem: String?

    private let book: AwardBook
    private let awards: AwardsModel
    private let now: @Sendable () -> Date
    private let pause: Duration

    init(book: AwardBook, awards: AwardsModel, now: @escaping @Sendable () -> Date = { Date() }, pause: Duration = .milliseconds(750)) {
        (self.book, self.awards, self.now, self.pause) = (book, awards, now, pause)
    }

    /// Which confirmations count: the Awards panel's choice.
    var rule: ConfirmationRule { awards.rule }

    /// Keeps the numbers in step with the log until cancelled: run it while the panel is showing.
    func follow() async {
        let changes = book.changes.stream()
        await refresh()
        for await _ in changes {
            // A run of new contacts is counted every so often, not once for each.
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    func refresh() async {
        let rule = rule
        do {
            let totals = try await book.totals(now: now())
            var progress: [AwardProgress] = []
            for award in Award.allCases {
                let table = try await book.result(for: award).table
                progress.append(.init(award: award, worked: table.worked(), confirmed: table.confirmed(by: rule), target: table.target))
            }
            guard !Task.isCancelled else { return }
            (self.totals, self.progress, problem) = (totals, progress, nil)
        } catch {
            guard !Task.isCancelled else { return }
            problem = "The log could not be read: \(error.localizedDescription)"
        }
    }

    /// Turns the Awards panel to this award.
    func pick(_ award: Award) { awards.award = award }
}
