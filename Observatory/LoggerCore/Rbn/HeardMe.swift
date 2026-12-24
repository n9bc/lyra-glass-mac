import Foundation
import Observation

/// Where a station is. `precise` means its own QTH from a callbook; otherwise only its country's
/// middle, which for a big country can be thousands of kilometres off.
struct StationPlace: Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    var precise: Bool
    var point: Maidenhead.Point { .init(latitude: latitude, longitude: longitude) }
}

/// The rules for "who hears me", apart from any network.
enum RbnHeardMe {
    static func clampWindow(_ minutes: Int) -> Int { min(max(minutes, 5), 15) }

    /// Spots where `call` is the station heard, on one band when given.
    static func heardBy(_ spots: [RbnSpot], call: String, band: String?) -> [RbnSpot] {
        let call = call.trimmed
        let band = band?.nonBlank
        return spots.filter { s in
            s.dxCall.caseInsensitiveCompare(call) == .orderedSame
                && (band.map { s.band.caseInsensitiveCompare($0) == .orderedSame } ?? true)
        }
    }

    /// The callbook's position when it has both halves, else the country's middle, else nothing.
    static func place(latitude: Double?, longitude: Double?, country: (latitude: Double, longitude: Double)?) -> StationPlace? {
        if let latitude, let longitude { return StationPlace(latitude: latitude, longitude: longitude, precise: true) }
        return country.map { StationPlace(latitude: $0.latitude, longitude: $0.longitude, precise: false) }
    }

    /// Where a callbook answer puts the station. Its position may be only the country's middle.
    static func place(_ info: CallsignInfo?) -> StationPlace? {
        guard let i = info, let lat = i.latitude, let lon = i.longitude else { return nil }
        return i.isApproximate ? place(latitude: nil, longitude: nil, country: (lat, lon)) : place(latitude: lat, longitude: lon, country: nil)
    }

    /// Skimmers report as "W3LPL-#", cluster users as "N8SDR-2": the part before the dash is the station.
    static func stationCall(_ spotter: String) -> String {
        String(spotter.split(separator: "-").first ?? "").trimmed.uppercased()
    }
}

/// Spots of the operator's own call, with a hard cap and an age limit so the network cannot grow it.
struct HeardMeLog: Sendable {
    static let maxSpots = 500
    static let maxAge: TimeInterval = 15 * 60
    private(set) var spots: [RbnSpot] = []

    /// Keeps the spot only when it is of `myCall`.
    mutating func add(_ spot: RbnSpot, myCall: String, now: Date) {
        guard !myCall.isEmpty, spot.dxCall.caseInsensitiveCompare(myCall) == .orderedSame else { return }
        spots.append(spot)
        prune(now: now)
    }

    mutating func prune(now: Date) {
        spots.removeAll { now.timeIntervalSince($0.time) > Self.maxAge }
        if spots.count > Self.maxSpots { spots.removeFirst(spots.count - Self.maxSpots) }
    }

    /// Newest first.
    func within(minutes: Int, now: Date) -> [RbnSpot] {
        let cutoff = now.addingTimeInterval(-Double(RbnHeardMe.clampWindow(minutes)) * 60)
        return spots.filter { $0.time >= cutoff }.sorted { $0.time > $1.time }
    }
}

/// Where a report of the operator's signal came from.
enum HeardMeSource: Sendable {
    case rbn, pskReporter
    var title: String { self == .rbn ? "RBN" : "PSK Reporter" }
}

/// "Who hears me": the skimmers (RBN) and digital receivers (PSK Reporter, when switched on) that
/// heard the operator's call in the last few minutes.
@Observable @MainActor
final class HeardMeModel {
    struct Report: Identifiable, Equatable {
        var id: String { "\(source.title)|\(skimmer)|\(frequencyKhz)|\(time.timeIntervalSince1970)" }
        var skimmer: String
        var place: StationPlace?
        var path: PathTo?
        var frequencyKhz: Double
        var band: String
        var mode: String
        var snr: Int
        var time: Date
        var ageSeconds: Int
        var source = HeardMeSource.rbn
    }

    private(set) var reports: [Report] = []
    private(set) var status = RbnFeed.Status.off("Off")
    /// Why the last PSK Reporter poll failed; its earlier reports are kept meanwhile.
    private(set) var pskProblem: String?
    var minutes = 15 { didSet { if RbnHeardMe.clampWindow(minutes) != minutes { minutes = RbnHeardMe.clampWindow(minutes) } else { refresh() } } }
    /// Nil shows every band.
    var band: String? { didSet { refresh() } }

    @ObservationIgnored var myCall: @MainActor () -> String = { "" }
    @ObservationIgnored var home: @MainActor () -> StationIdentity = { StationIdentity() }
    private let feed: RbnFeed
    private let lookup: any CallsignLookup
    let psk: PskReporterClient?
    private let now: @Sendable () -> Date
    @ObservationIgnored private var log = HeardMeLog()
    @ObservationIgnored private var pskReports: [PskReception] = []
    @ObservationIgnored private var places: [String: StationPlace] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    private static let maxPlaces = 2000

    /// PSK Reporter is polled this often; the client itself keeps to one query in five minutes,
    /// so switching it on takes effect within a minute without asking more often.
    static let pskTick: TimeInterval = 60

    init(feed: RbnFeed, lookup: any CallsignLookup, psk: PskReporterClient? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.feed = feed
        self.lookup = lookup
        self.psk = psk
        self.now = now
    }

    deinit { for t in tasks { t.cancel() } }

    /// Listens to the feed. The feed itself is started by whoever owns it.
    func start() {
        guard tasks.isEmpty else { return }
        let spots = feed.spots.stream(), statuses = feed.statuses.stream()
        tasks.append(Task { [weak self] in
            for await s in spots { await self?.add(s) }
        })
        tasks.append(Task { [weak self] in
            for await s in statuses { self?.status = s }
        })
        if psk != nil {
            tasks.append(Task { [weak self] in
                while !Task.isCancelled {
                    await self?.pollPsk()
                    try? await Task.sleep(for: .seconds(Self.pskTick))
                }
            })
        }
    }

    /// Asks PSK Reporter, if it is on and has not been asked within five minutes.
    func pollPsk() async {
        guard let psk else { return }
        switch await psk.poll(callsign: myCall()) {
        case .waiting: return
        case .off: (pskReports, pskProblem) = ([], nil)
        case .reports(let r): (pskReports, pskProblem) = (r, nil)
        case .failed(let why): pskProblem = why
        }
        refresh()
    }

    func add(_ spot: RbnSpot) async {
        log.add(spot, myCall: myCall().trimmed.uppercased(), now: now())
        guard log.spots.last == spot else { return }
        refresh()
        await locate(RbnHeardMe.stationCall(spot.skimmer))
    }

    /// Bands with reports, for the filter chips.
    var bands: [String] {
        let t = now(), cutoff = t.addingTimeInterval(-Double(minutes) * 60)
        let psk = pskReports.filter { $0.time >= cutoff }.map { BandHelper.band(hz: $0.frequencyHz) }
        return Array(Set(log.within(minutes: minutes, now: t).map(\.band) + psk)).filter { $0 != BandHelper.unknown }.sorted { (BandHelper.range($0)?.lowerBound ?? 0) < (BandHelper.range($1)?.lowerBound ?? 0) }
    }

    /// The reports the DX Coach counts as evidence: those whose skimmer can be placed.
    var located: [Report] { reports.filter { $0.place != nil } }

    func refresh() {
        log.prune(now: now())
        let t = now(), me = home().position
        reports = RbnHeardMe.heardBy(log.within(minutes: minutes, now: t), call: myCall(), band: band).map { s in
            let place = places[RbnHeardMe.stationCall(s.skimmer)]
            return Report(skimmer: s.skimmer, place: place, path: me.flatMap { m in place.map { PathTo(from: m, to: $0.point) } },
                          frequencyKhz: s.frequencyKhz, band: s.band, mode: s.mode, snr: s.snr, time: s.time,
                          ageSeconds: max(0, Int(t.timeIntervalSince(s.time))))
        } + pskRows(at: t, from: me)
        reports.sort { $0.time > $1.time }
    }

    /// PSK Reporter's reports in the window. Each gives the receiver's own grid, so its place
    /// needs no callbook.
    private func pskRows(at t: Date, from me: Maidenhead.Point?) -> [Report] {
        let cutoff = t.addingTimeInterval(-Double(minutes) * 60), call = myCall().trimmed.uppercased()
        return pskReports.compactMap { r in
            let band = BandHelper.band(hz: r.frequencyHz)
            guard r.time >= cutoff, r.sender.caseInsensitiveCompare(call) == .orderedSame, self.band.map({ $0 == band }) ?? true,
                  let point = Maidenhead.center(of: r.receiverLocator) else { return nil }
            let place = StationPlace(latitude: point.latitude, longitude: point.longitude, precise: true)
            return Report(skimmer: r.receiver, place: place, path: me.map { PathTo(from: $0, to: point) },
                          frequencyKhz: Double(r.frequencyHz) / 1000, band: band, mode: r.mode, snr: r.snr, time: r.time,
                          ageSeconds: max(0, Int(t.timeIntervalSince(r.time))), source: .pskReporter)
        }
    }

    /// Asks the callbook once per skimmer, one at a time. Only an answer is kept, so a failed
    /// lookup is tried again when that skimmer next hears the operator.
    private func locate(_ call: String) async {
        guard !call.isEmpty, places[call] == nil, !asked.contains(call) else { return }
        asked.insert(call)
        defer { asked.remove(call) }
        guard let place = RbnHeardMe.place(await lookup.lookup(call)) else { return }
        if places.count >= Self.maxPlaces { places.removeAll() }
        places[call] = place
        refresh()
    }
}
