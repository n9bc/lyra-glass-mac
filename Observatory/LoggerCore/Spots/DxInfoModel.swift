import Foundation
import Observation

/// DXpeditions, DX news and the contest calendar, read while their window is open and each asked
/// no more than every half hour.
@Observable @MainActor
final class DxInfoModel {
    private(set) var dxpeditions: [Dxpedition] = []
    private(set) var news: [DxNewsItem] = []
    /// Contests not over and starting within a week.
    var contests: [ContestEvent] { upcoming(days: 7) }
    private(set) var calendar: [ContestEvent] = []
    /// What failed, by feed name.
    private(set) var problems: [String: String] = [:]

    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored private let dxpeditionFeed: TimedFeed<[Dxpedition]>
    @ObservationIgnored private let newsFeed: TimedFeed<[DxNewsItem]>
    @ObservationIgnored private let contestFeed: TimedFeed<[ContestEvent]>
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// The panels on show that read from here.
    @ObservationIgnored private var panels: Set<String> = []

    static let interval: TimeInterval = 30 * 60

    init(feeds: DxFeeds) {
        now = feeds.now
        dxpeditionFeed = TimedFeed(every: Self.interval, now: feeds.now) { try await feeds.dxpeditions() }
        newsFeed = TimedFeed(every: Self.interval, now: feeds.now) { try await feeds.news() }
        contestFeed = TimedFeed(every: Self.interval, now: feeds.now) { try await feeds.contests() }
    }

    deinit { loop?.cancel() }

    /// The contests on the air now, the soonest to end first.
    var liveContests: [ContestEvent] {
        let t = now()
        return contests.filter { $0.isLive(at: t) }.sorted { $0.end < $1.end }
    }

    func refresh() async {
        async let d = dxpeditionFeed.read(), n = newsFeed.read(), c = contestFeed.read()
        let (dx, nw, ct) = await (d, n, c)
        dxpeditions = dx.value ?? []
        news = nw.value ?? []
        calendar = ct.value ?? []
        problems = [("DXpeditions", dx.problem), ("DX news", nw.problem), ("Contests", ct.problem)]
            .reduce(into: [:]) { if let p = $1.1 { $0[$1.0] = p } }
    }

    func upcoming(days: Int) -> [ContestEvent] { ContestEvent.upcoming(calendar, days: days, now: now()) }

    /// Reads at once on opening, then every few minutes while a panel is open (the feeds themselves hold back).
    func setShown(_ shown: Bool, for panel: String = "Hot List") {
        if shown { panels.insert(panel) } else { panels.remove(panel) }
        guard !panels.isEmpty else {
            loop?.cancel()
            return loop = nil
        }
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(5 * 60))
            }
        }
    }
}
