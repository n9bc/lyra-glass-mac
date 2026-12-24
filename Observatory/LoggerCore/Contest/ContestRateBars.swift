import Foundation

/// How many minutes one bar of the rate graph stands for.
enum ContestRateStep: Int, CaseIterable, Sendable {
    case five = 5, ten = 10

    /// Where the choice is kept.
    static let key = "contestRateStep"
    var seconds: TimeInterval { TimeInterval(rawValue * 60) }
}

/// When the contacts that count were made. Read from the log once for each change to it, so that the card,
/// which redraws every second, only has to look at the last few of them.
struct ContestRateLog: Equatable, Sendable {
    /// Oldest first, without the duplicates.
    let times: [Date]
    let startedAt: Date

    init(_ contacts: [Qso], startedAt: Date) {
        times = contacts.filter { $0.contest?.isDupe != true }.map(\.qsoDate).sorted()
        self.startedAt = startedAt
    }

    private init(times: [Date], startedAt: Date) { (self.times, self.startedAt) = (times, startedAt) }

    /// Without what is dated later than now, by a clock that is ahead or a correction.
    func made(by now: Date) -> ContestRateLog {
        ContestRateLog(times: Array(times.prefix(first(at: Self.end(now)))), startedAt: startedAt)
    }

    /// A time is kept to the millisecond, which can round it to just after now.
    private static func end(_ now: Date) -> Date { now + 1 }

    /// Ten minutes: each contact is then worth exactly the 0.1 a minute that is shown, a slow band still gives a
    /// number, and the rate is back at 0.0 ten minutes after the last contact.
    static let window: TimeInterval = 600

    /// Contacts a minute over the last ten minutes, or since the start when that is shorter. Up to now, not to the
    /// last contact, so it falls while nothing is logged.
    func perMinute(now: Date) -> Double {
        let recent = first(at: now - Self.window)..<max(first(at: now - Self.window), first(at: Self.end(now)))
        guard !recent.isEmpty else { return 0 }
        // A contact can be edited to before the start. The first minute would show a wild number.
        let from = max(now - Self.window, min(startedAt, times[recent.lowerBound]))
        return Double(recent.count) / max(1, now.timeIntervalSince(from) / 60)
    }

    /// The figures beside the rate, by the same contacts.
    func rates(qsos: Int, now: Date) -> ContestRates {
        ContestRates(times: times[..<first(at: Self.end(now))], qsos: qsos, startedAt: startedAt, now: now)
    }

    /// Contacts in each step of the clock (:00, :05, :10), oldest first. The last one is still running, and counts up to now.
    func bars(_ step: ContestRateStep, count: Int, now: Date) -> [ContestRateBar] {
        let current = (now.timeIntervalSince1970 / step.seconds).rounded(.down) * step.seconds
        return (0..<max(1, count)).reversed().map { back in
            let start = Date(timeIntervalSince1970: current - Double(back) * step.seconds), end = start + step.seconds
            return ContestRateBar(start: start, end: end, count: first(at: min(end, Self.end(now))) - first(at: start), isRunning: back == 0)
        }
    }

    /// The place of the first contact at or after `date`.
    private func first(at date: Date) -> Int {
        var low = 0, high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] < date { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

/// The contacts of one step.
struct ContestRateBar: Equatable, Sendable, Identifiable {
    let start, end: Date
    let count: Int
    /// The step is not over yet.
    let isRunning: Bool

    var id: Date { start }
    /// "1305 to 1310 UTC"
    var time: String { "\(UtcTime.hhmm(start)) to \(UtcTime.hhmm(end)) UTC" }
    /// "7 contacts", and "so far" while the step runs.
    var text: String { "\(count) contact\(count == 1 ? "" : "s")\(isRunning ? " so far" : "")" }

    /// The top of the scale: an even number, so that its middle line is a whole one. Never under 4, or a single
    /// contact would look like a run.
    static func top(_ bars: [ContestRateBar]) -> Int {
        let most = bars.map(\.count).max() ?? 0
        for tens in sequence(first: 1, next: { $0 * 10 }) {
            for step in [4, 6, 8, 10, 12, 16, 20, 30] where step * tens >= most { return step * tens }
        }
        return most
    }
}
