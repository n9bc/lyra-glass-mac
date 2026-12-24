import Foundation
import Observation

/// The rules for band-opening alerts: when a skimmer close to the station hears anyone on a
/// watched VHF or UHF band, that band is open here.
enum BandOpeningRules {
    /// The bands an alert can be for, in kHz.
    static let alertBands: [(band: String, low: Double, high: Double)] = [
        ("10m", 28000, 29700), ("6m", 50000, 54000), ("2m", 144000, 148000), ("70cm", 420000, 450000),
    ]

    static func alertBand(khz: Double) -> String? {
        alertBands.first { khz >= $0.low && khz <= $0.high }?.band
    }

    static let kmPerMile = 1.609344

    /// "Band opening! 6 meters. K 5 X Y Z. CW. 320 miles away. 24 dB."
    static func spoken(_ o: BandOpening) -> String {
        let band = o.band.hasSuffix("cm") ? o.band.dropLast(2) + " centimeters" : o.band.dropLast() + " meters"
        let call = o.dxCall.uppercased().map(String.init).joined(separator: " ")
        return "Band opening! \(band). \(call). \(o.mode). \(o.distance) \(o.inMiles ? "miles" : "kilometers") away. \(o.snr) dB."
    }
}

/// One alert per band per cooldown, so an opening does not alert on every spot.
struct BandCooldownGate: Sendable {
    private var lastAlert: [String: Date] = [:]

    mutating func shouldAlert(_ band: String, cooldownMinutes: Int, now: Date) -> Bool {
        if let last = lastAlert[band], now.timeIntervalSince(last) < Double(cooldownMinutes) * 60 { return false }
        lastAlert[band] = now
        return true
    }
}

struct BandOpening: Identifiable, Equatable, Sendable {
    let id = UUID()
    var band: String
    var dxCall: String
    var skimmer: String
    /// Whole miles or kilometres, as `inMiles` says.
    var distance: Int
    var inMiles: Bool
    var snr: Int
    var mode: String
    var time: Date
}

/// Watches the RBN feed for openings on the bands chosen in settings.
@Observable @MainActor
final class OpeningsModel {
    static let kept = 50

    /// Newest first.
    private(set) var openings: [BandOpening] = []
    private(set) var status = RbnFeed.Status.off("Off")
    private(set) var rbn: LoggerSettings.Rbn

    /// Told of each opening, for a notice; `speak` gets the words when voice is on.
    @ObservationIgnored var announce: (@MainActor (BandOpening) -> Void)?
    @ObservationIgnored var speak: (@MainActor (String) -> Void)?
    @ObservationIgnored var home: @MainActor () -> StationIdentity = { StationIdentity() }

    private let feed: RbnFeed
    private let settings: LoggerSettingsStore
    private let lookup: any CallsignLookup
    private let now: @Sendable () -> Date
    @ObservationIgnored private var gate = BandCooldownGate()
    /// Skimmer → where it is, including "nowhere known", so the callbook is asked once per skimmer.
    @ObservationIgnored private var skimmers: [String: Maidenhead.Point?] = [:]
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    private static let maxSkimmers = 2000

    init(feed: RbnFeed, settings: LoggerSettingsStore, lookup: any CallsignLookup, now: @escaping @Sendable () -> Date = { Date() }) {
        self.feed = feed
        self.settings = settings
        self.lookup = lookup
        self.now = now
        rbn = settings.current.rbn
    }

    deinit { for t in tasks { t.cancel() } }

    func start() {
        guard tasks.isEmpty else { return }
        let spots = feed.spots.stream(), statuses = feed.statuses.stream(), changes = settings.changes.stream()
        tasks.append(Task { [weak self] in
            for await s in spots { await self?.consider(s) }
        })
        tasks.append(Task { [weak self] in
            for await s in statuses { self?.status = s }
        })
        tasks.append(Task { [weak self] in
            for await s in changes { self?.rbn = s.rbn }
        })
    }

    /// Decides whether one spot shows an opening, and announces it.
    @discardableResult func consider(_ spot: RbnSpot) async -> BandOpening? {
        let s = settings.current.rbn
        guard s.enabled, let band = BandOpeningRules.alertBand(khz: spot.frequencyKhz), s.bands.contains(band),
              let me = home().position, let there = await place(of: spot.skimmer) else { return nil }
        let km = Maidenhead.distanceKm(from: me, to: there)
        let distance = s.distanceInMiles ? km / BandOpeningRules.kmPerMile : km
        guard distance <= max(1, s.distance), gate.shouldAlert(band, cooldownMinutes: max(1, s.cooldownMinutes), now: now()) else { return nil }
        let o = BandOpening(band: band, dxCall: spot.dxCall, skimmer: spot.skimmer, distance: Int(distance.rounded()),
                            inMiles: s.distanceInMiles, snr: spot.snr, mode: spot.mode, time: now())
        openings.insert(o, at: 0)
        if openings.count > Self.kept { openings.removeLast(openings.count - Self.kept) }
        announce?(o)
        if s.voice { speak?(BandOpeningRules.spoken(o)) }
        return o
    }

    /// The skimmer's grid from the callbook. A country's middle is no use for a distance of a few
    /// hundred miles, so only a real grid counts.
    private func place(of skimmer: String) async -> Maidenhead.Point? {
        let call = RbnSpot.skimmerCall(skimmer)
        if let known = skimmers[call] { return known }
        let point = await lookup.lookup(call)?.grid.flatMap(Maidenhead.center(of:))
        if skimmers.count >= Self.maxSkimmers { skimmers.removeAll() }
        skimmers[call] = point
        return point
    }
}
