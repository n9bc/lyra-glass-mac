import Foundation
import Observation

/// The Grid Tracker panel: every grid square worked, and those heard on WSJT-X now.
@Observable @MainActor
final class GridTrackerModel {
    struct Live: Equatable, Sendable {
        /// The latest call heard there.
        var call: String
        var heardAt: Date
        /// Not worked yet, on the band and mode chosen.
        var needed: Bool
    }

    var filter = AwardFilter() { didSet { if filter != oldValue { ask() } } }
    /// Keeps the band filter on the radio's band.
    var followsRadio = false { didSet { followRadio() } }
    private(set) var grids: [String: AwardTally] = [:]
    private(set) var bands: [String] = []
    private(set) var problem: String?
    private(set) var isLoaded = false

    /// A decode counts as now for this long.
    static let liveFor: TimeInterval = 15 * 60

    private let book: AwardBook
    private let awards: AwardsModel
    private let radio: any RadioLink
    private let decodes: @MainActor () -> [WsjtxHeard]
    private let pause: Duration
    @ObservationIgnored private var asking: Task<Void, Never>?

    init(book: AwardBook, awards: AwardsModel, radio: any RadioLink, decodes: @escaping @MainActor () -> [WsjtxHeard],
         pause: Duration = .milliseconds(750)) {
        (self.book, self.awards, self.radio, self.decodes, self.pause) = (book, awards, radio, decodes, pause)
    }

    /// The radio's band, for a view to watch and hand to `followRadio()`.
    var radioBand: String? { radio.reading.connected ? radio.reading.band : nil }

    func followRadio() {
        if followsRadio, let band = radioBand { filter.band = band }
    }

    func status(_ grid: String) -> AwardStatus { grids[grid]?.status(by: awards.rule) ?? .needed }
    var confirmed: Int { grids.values.count { $0.status(by: awards.rule) == .confirmed } }

    /// The squares heard lately, on the band chosen.
    func live(at now: Date) -> [String: Live] {
        decodes().reduce(into: [:]) { live, d in
            guard let grid = Maidenhead.square(d.grid), now.timeIntervalSince(d.heardAt) < Self.liveFor,
                  filter.band == nil || d.band?.lowercased() == filter.band else { return }
            if let known = live[grid], known.heardAt >= d.heardAt { return }
            live[grid] = Live(call: d.callsign, heardAt: d.heardAt, needed: grids[grid] == nil)
        }
    }

    /// Keeps the squares in step with the log until cancelled: run it while the panel is showing.
    func follow() async {
        let changes = book.changes.stream()
        await refresh()
        for await _ in changes { ask(after: pause) }
    }

    func refresh() async {
        let filter = filter
        do {
            let grids = try await book.grids(filter), bands = try await book.choices().bands
            guard !Task.isCancelled else { return }
            (self.grids, self.bands, problem, isLoaded) = (grids, bands, nil, true)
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
