import Foundation
import Observation

/// The CW stations RBN's skimmers hear now, each once on a band.
struct RbnBank: Sendable {
    /// A station not heard for this long is gone.
    static let keep: TimeInterval = 10 * 60
    /// The network's frequencies are to 100 Hz, and skimmers differ by as much, so a step this small is not a move.
    static let jitterHz: Int64 = 100
    private var stations: [String: BoardSpot] = [:]

    mutating func add(_ s: RbnSpot, now: Date) {
        guard s.mode.hasPrefix("CW"), !s.isBeacon, s.band != BandHelper.unknown else { return }
        let key = "\(s.dxCall)|\(s.band)"
        var hz = Int64((s.frequencyKhz * 1000).rounded())
        if let old = stations[key]?.frequencyHz, abs(old - hz) <= Self.jitterHz { hz = old }
        stations[key] = BoardSpot(call: s.dxCall, frequencyHz: hz, mode: "CW", comment: "\(s.snr) dB" + (s.speed.map { "  \($0) WPM" } ?? ""),
                                  spottedAt: now, spotter: s.skimmer)
    }

    /// Newest first; none when there is no `band`.
    mutating func spots(on band: String?, now: Date) -> [BoardSpot] {
        stations = stations.filter { now.timeIntervalSince($0.value.spottedAt) <= Self.keep }
        guard let band else { return [] }
        return stations.values.filter { BandHelper.band(hz: $0.frequencyHz) == band }
            .sorted { ($1.spottedAt, $0.call) < ($0.spottedAt, $1.call) }
    }
}

/// RBN's CW spots on the band in use, for the spectrum and the 2D map in place of the radio's own spots. The radio's
/// own go on arriving for the Spots list and the log. It listens to the feed that is there and never switches it on.
@Observable @MainActor
final class RbnSpots {
    /// The spectrum and the map show these rather than the radio's own.
    private(set) var isShown: Bool
    private(set) var spots: [BoardSpot] = []
    private(set) var status = RbnFeed.Status.off("Off")

    /// The radio's band; nil off the amateur bands, where there are no spots to show.
    @ObservationIgnored var band: @MainActor () -> String? = { nil }
    /// After `isShown` or `spots` changes.
    @ObservationIgnored var onChange: @MainActor () -> Void = {}

    private let feed: RbnFeed
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    @ObservationIgnored private var bank = RbnBank()
    @ObservationIgnored private var isTold = false
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var listening: [Task<Void, Never>] = []
    private static let key = "spotsFromRbn"
    /// The network sends many a second; the display is told this often.
    static let pace: Duration = .seconds(2)

    init(feed: RbnFeed, defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = { Date() }) {
        (self.feed, self.defaults, self.now) = (feed, defaults, now)
        isShown = defaults.bool(forKey: Self.key)
    }

    deinit {
        statusTask?.cancel()
        listening.forEach { $0.cancel() }
    }

    /// Before the feed starts, so that its first status is not missed.
    func start() {
        guard statusTask == nil else { return }
        let statuses = feed.statuses.stream()
        statusTask = Task { [weak self] in for await s in statuses { self?.take(s) } }
        if isShown { listen(); onChange() }
    }

    func show(_ on: Bool) {
        guard on != isShown else { return }
        isShown = on
        defaults.set(on, forKey: Self.key)
        if on, statusTask != nil { listen() }
        if !on {
            listening.forEach { $0.cancel() }
            (listening, bank, spots) = ([], RbnBank(), [])
        }
        onChange()
    }

    private func listen() {
        let heard = feed.spots.stream()
        listening = [
            Task { [weak self] in for await s in heard { self?.add(s) } },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.pace)
                    self?.publish()
                }
            },
        ]
    }

    func take(_ s: RbnFeed.Status) { status = s }
    func add(_ s: RbnSpot) { if isShown { bank.add(s, now: now()) } }

    func publish() {
        guard isShown else { return }
        let new = bank.spots(on: band(), now: now())
        // The first time even when there are none: at launch the engine is not there yet for `start` to tell.
        guard new != spots || !isTold else { return }
        (spots, isTold) = (new, true)
        onChange()
    }

    /// Why nothing shows, while these are what should.
    var problem: String? {
        guard isShown else { return nil }
        switch status {
        case .off("Off"): return "RBN is off. " + (SettingsCatalog.isOne ? "Switch it on in \(SettingsCatalog.log("spots"))" : "Click RBN spots on the 2D Map to switch it on")
        case .off(let why): return "RBN: \(why)"
        case .connecting: return "Connecting to RBN\u{2026}"
        case .retrying(let at, let why): return "RBN: \(why). Trying again at \(at.formatted(date: .omitted, time: .shortened))"
        case .connected:
            guard spots.isEmpty else { return nil }
            return band().map { "RBN has no CW spots on \($0) yet" } ?? "Tune to an amateur band to see RBN\u{2019}s spots"
        }
    }
}
