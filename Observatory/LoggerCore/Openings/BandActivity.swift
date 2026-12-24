import Foundation
import Observation

/// How well a band is working from here, by what receivers near the station decode.
struct BandHearing: Equatable, Sendable {
    enum Level: String, Sendable { case none = "None", poor = "Poor", fair = "Fair", good = "Good" }
    /// Stations heard in one sample, on average: those close to the receiver, and those far away.
    var nearby: Double
    var distant: Double
    var near: Level { Self.level(nearby) }
    var far: Level { Self.level(distant) }

    /// One sample is about a minute of the world's reports.
    static func level(_ stations: Double) -> Level {
        switch stations { case 10...: .good; case 3...: .fair; case let n where n > 0: .poor; default: .none }
    }
}

/// Counts the reports of receivers near the station, band by band.
enum BandActivityRules {
    /// 500 miles: both how close a receiver must be to speak for the station, and where a signal stops being nearby.
    static let nearKm = 500 * BandOpeningRules.kmPerMile
    /// Fewer stations than this in all the samples kept say nothing about a band.
    static let fewest = 3
    static let kept: TimeInterval = 20 * 60

    struct Sample: Sendable {
        var time: Date
        /// Band, as "40m", to the calls heard near and far.
        var near: [String: Set<String>] = [:]
        var far: [String: Set<String>] = [:]
    }

    static func sample(_ reports: [PskReception], home: Maidenhead.Point, at time: Date) -> Sample {
        var s = Sample(time: time)
        for r in reports {
            guard !r.sender.isEmpty, let rx = Maidenhead.center(of: r.receiverLocator), Maidenhead.distanceKm(from: home, to: rx) <= nearKm,
                  let tx = Maidenhead.center(of: r.senderLocator) else { continue }
            let band = BandHelper.band(hz: r.frequencyHz)
            if Maidenhead.distanceKm(from: rx, to: tx) <= nearKm { s.near[band, default: []].insert(r.sender) } else { s.far[band, default: []].insert(r.sender) }
        }
        return s
    }

    /// Bands with too few stations heard are left out, so the forecast can stand in for them.
    static func hearing(_ samples: [Sample]) -> [String: BandHearing] {
        guard !samples.isEmpty else { return [:] }
        var out: [String: BandHearing] = [:]
        for band in Set(samples.flatMap { Array($0.near.keys) + Array($0.far.keys) }) where band != BandHelper.unknown {
            let all = samples.reduce(into: Set<String>()) { $0.formUnion($1.near[band] ?? []); $0.formUnion($1.far[band] ?? []) }
            guard all.count >= fewest else { continue }
            func mean(_ side: KeyPath<Sample, [String: Set<String>]>) -> Double {
                Double(samples.reduce(0) { $0 + ($1[keyPath: side][band]?.count ?? 0) }) / Double(samples.count)
            }
            out[band] = BandHearing(nearby: mean(\.near), distant: mean(\.far))
        }
        return out
    }
}

/// Keeps the last few samples of PSK Reporter's reports and rates the bands by them.
@Observable @MainActor
final class BandActivityModel {
    private(set) var hearing: [String: BandHearing] = [:]
    /// When the newest sample was taken; nil while there is none to go by.
    private(set) var heardAt: Date?
    @ObservationIgnored private var samples: [BandActivityRules.Sample] = []
    @ObservationIgnored private var sampledFrom: Maidenhead.Point?
    @ObservationIgnored private let ask: () async -> PskReporterClient.Answer
    @ObservationIgnored private let home: () -> Maidenhead.Point?
    @ObservationIgnored private let now: () -> Date

    init(ask: @escaping () async -> PskReporterClient.Answer, home: @escaping () -> Maidenhead.Point?, now: @escaping () -> Date = { Date() }) {
        (self.ask, self.home, self.now) = (ask, home, now)
    }

    /// Asks when the client allows it, and forgets samples that are too old to go by.
    func poll() async {
        guard let here = home() else { samples = []; publish(); return }
        if sampledFrom != here { (samples, sampledFrom) = ([], here) }
        if case .reports(let r) = await ask(), !r.isEmpty, sampledFrom == here { samples.append(BandActivityRules.sample(r, home: here, at: now())) }
        let oldest = now().addingTimeInterval(-BandActivityRules.kept)
        samples.removeAll { $0.time < oldest }
        publish()
    }

    private func publish() { (hearing, heardAt) = (BandActivityRules.hearing(samples), samples.last?.time) }
}
