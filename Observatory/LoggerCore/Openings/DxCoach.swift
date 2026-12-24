import Foundation
import Observation

/// Turns live spots into ranked award chances. Each one gets one confidence, from the strongest
/// evidence there is: the operator's own signal heard near the DX, a spotter near the operator, a
/// spotter on the same continent, then only the forecast. The coach ranks by this and does not
/// hide by it: a spot proves someone is working that station, so a wrong forecast may cost a place
/// in the list but never a new country. Only "unlikely" can be hidden, and only when asked.
enum DxCoach {
    enum Need: Sendable { case newDxcc, newBand }
    enum ZoneNeed: Sendable { case newZone, newZoneBand }

    /// One spot as the coach needs it. The spot list fills this in.
    struct Spot: Equatable, Sendable {
        var dxCall: String
        var spotter: String
        var frequencyKhz: Double
        var time: Date
        var need: Need?
        var zoneNeed: ZoneNeed?
        var cqZone: Int?
        var dx: Maidenhead.Point?
        var spotterPlace: StationPlace?
        var spotterContinent: String?
        var heardFromMyContinent = false
        /// The DX's country, for the voice.
        var country: String?
    }

    enum ReasonKind: Int, Sendable, Comparable {
        // The raw value is the ranking weight: a DXCC entity first, a CQ zone next, then band fills.
        case newZoneBand = 45, newBand = 50, newZone = 85, newDxcc = 100
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    struct Reason: Equatable, Sendable {
        var kind: ReasonKind
        var chip: String
        var detail: String
    }

    enum Confidence: String, Sendable {
        case heardMe, heardNear, heardRegion, likely, possible, unlikely, unknown

        /// Smaller than the gaps between award tiers on purpose: a new DXCC that looks unlikely
        /// still outranks a band fill nobody has confirmed.
        var score: Int {
            switch self {
            case .heardMe: 40
            case .heardNear: 30
            case .heardRegion: 20
            case .likely: 12
            case .possible, .unknown: 0
            case .unlikely: -25
            }
        }
    }

    struct Evidence: Equatable, Sendable {
        var confidence: Confidence
        /// For the chip: "Heard near you".
        var label: String
        /// One sentence saying exactly why.
        var detail: String
    }

    /// A report of the operator's own signal.
    struct Reception: Equatable, Sendable {
        var receiver: String
        var place: Maidenhead.Point
        var band: String
        var ageMinutes: Int
        var source: String
    }

    struct Options: Equatable, Sendable {
        var hideUnlikely = false
        var showDxcc = true, showWaz = true
        var showLowBand = true, showHf = true, show6m = true, showVhf = true, showUhf = true

        init(_ s: LoggerSettings.DxCoach = .init()) {
            (hideUnlikely, showDxcc, showWaz) = (s.hideUnlikely, s.showDxcc, s.showWaz)
            (showLowBand, showHf, show6m, showVhf, showUhf) = (s.showLowBand, s.showHf, s.show6m, s.showVhf, s.showUhf)
        }
    }

    struct Context: Sendable {
        var qth: Maidenhead.Point?
        var sfi: Double?
        var kIndex: Double?
        var rigBand: String?
        /// Ranked first in place of the radio's band, just after a click in the list.
        var rankBand: String??
        var heardMe: [Reception] = []
        var now: Date
    }

    struct Opportunity: Equatable, Sendable, Identifiable {
        var id: String { "\(spot.dxCall)|\(band)" }
        var spot: Spot
        var band: String
        var reasons: [Reason]
        var onRigBand: Bool
        var propagation: Propagation.Assessment
        var evidence: Evidence
        var score: Int
        /// How many live spots of this station on this band were folded into it.
        var count: Int
    }

    /// A spotter or receiver this close counts as local evidence.
    static let nearKm = 1500.0
    static let likelyMin = 50, possibleMin = 20

    static func reasons(_ s: Spot, band: String) -> [Reason] {
        var out: [Reason] = []
        switch s.need {
        case .newDxcc: out.append(Reason(kind: .newDxcc, chip: "New DXCC", detail: "New country for DXCC"))
        case .newBand: out.append(Reason(kind: .newBand, chip: "New band", detail: "New band-slot on \(band)"))
        case nil: break
        }
        let zone = s.cqZone.map { " \($0)" } ?? ""
        switch s.zoneNeed {
        case .newZone: out.append(Reason(kind: .newZone, chip: "New zone\(zone)", detail: "New CQ zone\(zone)"))
        case .newZoneBand: out.append(Reason(kind: .newZoneBand, chip: "Zone\(zone) · band", detail: "Zone\(zone) — new on \(band)"))
        case nil: break
        }
        return out.sorted { $0.kind > $1.kind }
    }

    enum BandClass { case mf, hf, sixMetres, vhf, uhf }

    static func bandClass(khz: Double) -> BandClass? {
        switch khz {
        case ..<135: nil
        case ..<1800: .mf
        case ..<30000: .hf
        case 50000..<54000: .sixMetres
        case ..<300000: .vhf
        default: .uhf
        }
    }

    private static func km(_ d: Double) -> String { "\(Int(d.rounded()).formatted(.number.locale(Locale(identifier: "en_US")))) km" }
    private static func age(_ t: Date, _ now: Date) -> Int { max(0, Int((now.timeIntervalSince(t) / 60).rounded())) }

    /// The strongest evidence for one station on one band.
    static func judge(_ spots: [Spot], band: String, dx: Maidenhead.Point?, propagation p: Propagation.Assessment, _ ctx: Context) -> Evidence {
        if let dx {
            let near = ctx.heardMe.filter { $0.band == band }.map { ($0, Maidenhead.distanceKm(from: $0.place, to: dx)) }.filter { $0.1 <= nearKm }
            if let best = near.min(by: { $0.0.ageMinutes < $1.0.ageMinutes }) {
                return Evidence(confidence: .heardMe, label: "Your signal heard there",
                                detail: "\(best.0.receiver) heard YOU on \(band) \(best.0.ageMinutes) min ago (\(best.0.source)), \(km(best.1)) from this station.")
            }
        }
        if let qth = ctx.qth {
            let near = spots.compactMap { s in s.spotterPlace.flatMap { $0.precise ? (s, Maidenhead.distanceKm(from: qth, to: $0.point)) : nil } }
                .filter { $0.1 <= nearKm }
            if let best = near.min(by: { $0.1 < $1.1 }) {
                return Evidence(confidence: .heardNear, label: "Heard near you",
                                detail: "\(best.0.spotter) heard this station \(age(best.0.time, ctx.now)) min ago, \(km(best.1)) from you.")
            }
        }
        if let regional = spots.first(where: \.heardFromMyContinent) {
            let place = regional.spotterContinent ?? "your continent"
            return Evidence(confidence: .heardRegion, label: "Heard in \(place)",
                            detail: "\(regional.spotter) (\(place)) heard this station \(age(regional.time, ctx.now)) min ago.")
        }
        guard let r = p.reliability else {
            return Evidence(confidence: .unknown, label: "No forecast", detail: "Not enough location data to judge this path.")
        }
        let detail = "No reports from near you yet. \(p.summary)."
        if r >= likelyMin { return Evidence(confidence: .likely, label: "Forecast: likely", detail: detail) }
        if r >= possibleMin { return Evidence(confidence: .possible, label: "Forecast: possible", detail: detail) }
        return Evidence(confidence: .unlikely, label: "Forecast: unlikely", detail: detail)
    }

    static func opportunities(_ spots: [Spot], options o: Options, _ ctx: Context) -> [Opportunity] {
        // Spots of one station on one band (several spotters, repeats) pool their evidence.
        var groups: [String: (spots: [Spot], band: String, reasons: [Reason])] = [:], order: [String] = []
        for s in spots {
            let band = BandHelper.band(khz: s.frequencyKhz)
            let reasons = reasons(s, band: band).filter { [.newDxcc, .newBand].contains($0.kind) ? o.showDxcc : o.showWaz }
            guard !reasons.isEmpty else { continue }
            switch bandClass(khz: s.frequencyKhz) {
            case .mf: if !o.showLowBand { continue }
            case .hf: if !o.showHf { continue }
            case .sixMetres: if !o.show6m { continue }
            case .vhf: if !o.showVhf { continue }
            case .uhf: if !o.showUhf { continue }
            case nil: break
            }
            let key = "\(s.dxCall.uppercased())|\(band)"
            if groups[key] == nil {
                groups[key] = ([], band, reasons)
                order.append(key)
            }
            groups[key]?.spots.append(s)
        }
        var out: [Opportunity] = []
        for key in order {
            guard let g = groups[key], let spot = g.spots.max(by: { $0.time < $1.time }) else { continue }
            let p = Propagation.assess(freqMHz: spot.frequencyKhz / 1000, me: ctx.qth, dx: spot.dx, sfi: ctx.sfi, kIndex: ctx.kIndex, now: ctx.now)
            let evidence = judge(g.spots, band: g.band, dx: spot.dx, propagation: p, ctx)
            if o.hideUnlikely && evidence.confidence == .unlikely { continue }
            let onRig = ctx.rigBand.map { $0 == g.band && $0 != BandHelper.unknown } ?? false
            var score = g.reasons[0].kind.rawValue + evidence.confidence.score + ((ctx.rankBand ?? ctx.rigBand) == g.band && g.band != BandHelper.unknown ? 15 : 0)
            if let gray = p.grayLine { score += gray.active ? 10 : 6 }
            out.append(Opportunity(spot: spot, band: g.band, reasons: g.reasons, onRigBand: onRig, propagation: p, evidence: evidence,
                                   score: score, count: g.spots.count))
        }
        return out.sorted { $0.score != $1.score ? $0.score > $1.score : $0.spot.time > $1.spot.time }
    }

    /// Reports of the operator's signal (RBN, PSK Reporter), as coach evidence.
    static func receptions(_ reports: [HeardMeModel.Report]) -> [Reception] {
        reports.compactMap { r in
            r.place.map { Reception(receiver: r.skimmer, place: $0.point, band: r.band, ageMinutes: Int((Double(r.ageSeconds) / 60).rounded()),
                                    source: r.source.title) }
        }
    }

    /// Who a spot is credited to when the radio's own CW Skim hears it.
    static let ownSkimmer = "Your CW Skim"

    /// The radio's spots as the coach needs them: what each would add to the log, and where the
    /// DX and the spotter are. cty.dat places a spotter only roughly (its country's middle), which
    /// is enough for "heard on your continent" but never for "heard near you"; only the radio's own
    /// CW Skim is known to be here. A spot whose source names no spotter is judged by the forecast
    /// and the operator's own reports alone.
    static func spots(from board: [BoardSpot], worked: any WorkedStatus, cty: CtyDatabase, home: StationIdentity) -> [Spot] {
        let myContinent = cty.lookup(home.callsign)?.continent
        return board.compactMap { b in
            let call = b.call.trimmed.uppercased()
            guard !call.isEmpty else { return nil }
            let entity = cty.lookup(call)
            let v = worked.verdict(callsign: call, country: entity?.name, frequencyHz: b.frequencyHz, mode: b.mode, grid: nil)
            var s = Spot(dxCall: call, spotter: b.spotter.trimmed.uppercased(), frequencyKhz: Double(b.frequencyHz) / 1000, time: b.spottedAt)
            s.need = switch v.entity { case .newDxcc: .newDxcc; case .newBand: .newBand; default: nil }
            s.zoneNeed = switch v.zone { case .new: .newZone; case .newOnBand: .newZoneBand; case nil: nil }
            s.cqZone = entity?.cqZone
            s.dx = entity.map { Maidenhead.Point(latitude: $0.latitude, longitude: $0.longitude) }
            s.country = entity?.name
            if b.heardHere, let here = home.position {
                s.spotter = ownSkimmer
                s.spotterPlace = StationPlace(latitude: here.latitude, longitude: here.longitude, precise: true)
                s.spotterContinent = myContinent
                s.heardFromMyContinent = myContinent != nil
            } else if let place = cty.lookup(RbnHeardMe.stationCall(s.spotter)) {
                s.spotterPlace = StationPlace(latitude: place.latitude, longitude: place.longitude, precise: false)
                s.spotterContinent = place.continent
                s.heardFromMyContinent = place.continent == myContinent
            }
            return s
        }
    }

    /// "New D X C C. Z S 6 C C Y. South Africa. 15 meters."
    static func spoken(_ o: Opportunity) -> String {
        let call = o.spot.dxCall.uppercased().map(String.init).joined(separator: " ")
        let band = o.band.hasSuffix("cm") ? o.band.dropLast(2) + " centimeters" : o.band.dropLast() + " meters"
        let lead = o.reasons.first?.kind == .newDxcc
            ? "New D X C C. \(call)." + (o.spot.country.map { " \($0)." } ?? "")
            : "New zone\(o.spot.cqZone.map { " \($0)" } ?? ""). \(call)."
        return "\(lead) \(band)."
    }
}

/// The DX Coach's list. The spot list hands it spots with their award needs; solar indices come
/// from the radio's propagation panel when set (else the forecast says it has none).
@Observable @MainActor
final class DxCoachModel {
    var spots: [DxCoach.Spot] = [] { didSet { announce() } }
    var sfi: Double?
    var kIndex: Double?
    var rigBand: String?
    /// The radio, for the solar indices and the dial's band when none are set here.
    @ObservationIgnored var radio: (@MainActor () -> RadioReading)?
    private(set) var options: DxCoach.Options
    /// The coach says its best new pick out loud.
    private(set) var voice: Bool

    @ObservationIgnored var home: @MainActor () -> StationIdentity = { StationIdentity() }
    /// Gets the words when the voice is on; the logger hands it the band openings' announcer.
    @ObservationIgnored var speak: (@MainActor (String) -> Void)?
    private let heardMe: HeardMeModel?
    private let now: @Sendable () -> Date
    @ObservationIgnored private var follow: Task<Void, Never>?
    /// "CALL|band|kind" → when it was last said (or passed over), so a pick is said once per cooldown.
    @ObservationIgnored private var said: [String: Date] = [:]
    @ObservationIgnored private var voiceWasOn = false
    @ObservationIgnored private var kept: (from: String?, to: String, until: Date)?

    /// A pick is said again only after this long, and only from a spot this fresh, so a pileup
    /// spotted over and over does not repeat and an old spot is not read out as news.
    static let voiceCooldown: TimeInterval = 10 * 60
    static let voiceFresh: TimeInterval = 3 * 60

    init(settings: LoggerSettingsStore, heardMe: HeardMeModel?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.heardMe = heardMe
        self.now = now
        options = DxCoach.Options(settings.current.dxCoach)
        voice = settings.current.dxCoach.voice
        let changes = settings.changes.stream()
        follow = Task { [weak self] in
            for await s in changes {
                guard let self else { return }
                self.options = DxCoach.Options(s.dxCoach)
                if s.dxCoach.voice != self.voice {
                    self.voice = s.dxCoach.voice
                    self.announce()
                }
            }
        }
    }

    deinit { follow?.cancel() }

    /// Takes the spot list's spots each time it reads the radio's list or the log changes.
    func follow(_ list: SpotsModel, worked: any WorkedStatus, cty: @escaping @Sendable () -> CtyDatabase) {
        list.onBoardRead = { [weak self] board in
            guard let self else { return }
            self.spots = DxCoach.spots(from: board, worked: worked, cty: cty(), home: self.home())
        }
    }

    /// Says the best new DXCC or zone that has just come up. What is listed when the voice comes
    /// on is only noted, so switching it on does not read out the whole list.
    private func announce() {
        guard voice else {
            voiceWasOn = false
            return
        }
        let t = now(), seedOnly = !voiceWasOn
        voiceWasOn = true
        said = said.filter { t.timeIntervalSince($0.value) < Self.voiceCooldown }
        var pick: DxCoach.Opportunity?
        for o in opportunities {
            guard let top = o.reasons.first?.kind, top == .newDxcc || top == .newZone else { continue }
            let key = "\(o.spot.dxCall.uppercased())|\(o.band)|\(top.rawValue)"
            guard said[key] == nil else { continue }
            said[key] = t
            if seedOnly || t.timeIntervalSince(o.spot.time) > Self.voiceFresh { continue }
            if pick == nil { pick = o }
        }
        if let pick { speak?(DxCoach.spoken(pick)) }
    }

    /// The radio is about to go to a clicked chance's band. The list keeps its order for a while, so
    /// it does not move under the pointer.
    func keepOrder(goingTo band: String) {
        kept = (rankBand(rigBand ?? radio?().band), band, now().addingTimeInterval(Self.orderKept))
    }

    static let orderKept: TimeInterval = 2 * 60

    private func rankBand(_ rig: String?) -> String? {
        guard let kept, kept.to == rig, now() < kept.until else { return rig }
        return kept.from
    }

    var opportunities: [DxCoach.Opportunity] {
        let r = radio?(), rig = rigBand ?? r?.band
        let ctx = DxCoach.Context(qth: home().position, sfi: sfi ?? r?.sfi, kIndex: kIndex ?? r?.kIndex, rigBand: rig, rankBand: .some(rankBand(rig)),
                                  heardMe: DxCoach.receptions(heardMe?.located ?? []), now: now())
        return DxCoach.opportunities(spots, options: options, ctx)
    }
}
