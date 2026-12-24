import Foundation

/// Counts awards from the log away from the main thread, and keeps each answer until the log, the
/// station call or the country file changes.
actor AwardBook {
    /// Sent when answers given earlier may be out of date.
    nonisolated let changes = Broadcaster<Void>()

    /// How often the log was read and an award counted.
    private(set) var logReads = 0
    private(set) var counts = 0

    private struct Question: Hashable {
        var award: Award
        var filter: AwardFilter
    }

    private let store: QsoStore
    private let reference: ReferenceData
    private let station: OperatorStation
    private var log: AwardLog?
    private var results: [Question: AwardResult] = [:]
    private var generation = 0

    init(store: QsoStore, reference: ReferenceData, station: OperatorStation) {
        self.store = store
        self.reference = reference
        self.station = station
        let logChanges = store.changes.stream(), stationChanges = station.changes.stream()
        let call = station.current.callsign
        Task { [weak self] in
            for await _ in logChanges { await self?.forget() }
        }
        Task { [weak self] in
            var call = call
            for await _ in stationChanges {
                let new = station.current.callsign
                guard new != call else { continue }
                call = new
                await self?.forget()
            }
        }
    }

    func result(for award: Award, _ filter: AwardFilter = .init()) async throws -> AwardResult {
        let log = try await current()
        let question = Question(award: award, filter: filter)
        // Another log may have been read while this waited; its answers are not this one's.
        if log.id == self.log?.id, let known = results[question] { return known }
        counts += 1
        let result = log.result(for: award, filter)
        if log.id == self.log?.id {
            if results.count >= 64 { results = [:] }
            results[question] = result
        }
        return result
    }

    func glance(typing call: String) async throws -> DxccGlance? { try await current().glance(typing: call) }
    func past(with call: String) async throws -> PastContacts { try await current().past(with: call) }

    func grids(_ filter: AwardFilter) async throws -> [String: AwardTally] { try await current().grids(filter) }
    func totals(now: Date) async throws -> LogTotals { try await current().totals(now: now) }

    /// The bands and modes the filters can offer.
    func choices() async throws -> (bands: [String], modes: [String]) {
        let log = try await current()
        return (log.bands, log.modes)
    }

    private func forget() {
        generation += 1
        log = nil
        results = [:]
        changes.send(())
    }

    private func current() async throws -> AwardLog {
        let call = station.current.callsign
        if let log, log.myCall == call, log.cty === reference.cty { return log }
        let started = generation
        let new = AwardLog(try await store.all(), myCall: call, reference: reference)
        logReads += 1
        // A contact written meanwhile may be missing here: good enough to show, not to keep.
        if started == generation {
            log = new
            results = [:]
        }
        return new
    }
}
