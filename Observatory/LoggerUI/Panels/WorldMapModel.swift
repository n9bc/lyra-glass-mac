import CoreGraphics
import ImageIO
import Observation
import SwiftUI

/// What can be laid over the 2D map, as in SDRLogger+.
enum MapLayer: String, CaseIterable, Identifiable {
    /// `psk` and `rbn` are who hears the operator. `rbnSpots` is `spots` with RBN's in place of the radio's, and is never saved.
    case daylight, grayLine, lightning, aurora, grid, gridLines, spots, rbnSpots, pota, psk, rbn, antenna

    var id: String { rawValue }
    var title: String {
        switch self {
        case .daylight: "Day and night"
        case .grayLine: "Gray line"
        case .lightning: "Lightning"
        case .aurora: "Aurora"
        case .grid: "Worked grids"
        case .gridLines: "Grid lines"
        case .psk: "PSK hears me"
        case .rbn: "RBN hears me"
        case .spots: "Spots"
        case .rbnSpots: "RBN spots"
        case .pota: "POTA"
        case .antenna: "Antenna"
        }
    }
    var help: String {
        switch self {
        case .daylight: "Day and night as they are now, with the sun and the moon"
        case .grayLine: "The band of twilight, where low bands open"
        case .lightning: "Each strike as it happens, a minute late, over the Americas and the oceans beside them, from NOAA's GOES satellites. Elsewhere, the latest pictures from EUMETSAT and NOAA"
        case .aurora: "NOAA's aurora forecast for the next hour"
        case .grid: "Grid squares worked and confirmed, on the Grid Tracker's band and mode"
        case .gridLines: "The Maidenhead grid itself: its lines and names"
        case .psk: "Who hears you: digital stations that heard you lately, so none until you transmit. Sends your callsign to PSK Reporter every 5 minutes"
        case .rbn: "Who hears you: RBN's CW and RTTY skimmers that heard you lately, so none until you transmit. Sends your callsign to the Reverse Beacon Network to sign in"
        case .spots: "The radio's own spots, here and on the spectrum. \(SpotPlace.help)"
        case .rbnSpots: "The CW stations RBN hears on the band you are on, here and on the spectrum in place of the radio's own spots. Sends your callsign to the Reverse Beacon Network to sign in. Off brings the radio's own back. \(SpotPlace.help)"
        case .pota: "Park activators on the air now"
        case .antenna: "Where the rotor points the antenna now, and the path from there. While it is on, a click on the map turns the antenna to that place"
        }
    }
    static let atFirst: Set<MapLayer> = [.daylight, .grayLine, .lightning, .grid, .gridLines, .psk, .rbn, .spots, .antenna]
}

/// Something on the map to point at.
struct MapMark: Identifiable, Equatable {
    enum Kind: Equatable { case heardMe, spot, pota }
    var id: String
    var kind: Kind
    var place: Maidenhead.Point
    var title: String
    var detail: String
    /// Spots of something needed, which are drawn in the accent.
    var isNeeded = false
    /// Only the middle of a country or call area, so its distance and heading would mislead.
    var isRough = false
    /// What Tune goes to.
    var spot: SpotsModel.Row?
}

/// The 2D map: which layers are on, and the live ones' data while the map is on show.
@Observable @MainActor
final class WorldMapModel {
    var window = WorldWindow()
    private(set) var layers: Set<MapLayer>
    private(set) var picture: CGImage?
    /// Where lightning struck outside the satellites' view, gathered into half-degree squares.
    private(set) var strikes: [Maidenhead.Point] = []
    /// The satellites' strikes of the last quarter of an hour, oldest first.
    private(set) var live: [LiveLightning.Strike] = []
    private(set) var liveProblem: String?
    static let strikesLast: TimeInterval = 15 * 60
    private(set) var aurora: CGImage?
    private(set) var parks: [PotaSpot] = []
    private(set) var problems: [MapLayer: String] = [:]

    private let settings: LoggerSettingsStore
    private let defaults: UserDefaults
    @ObservationIgnored private let lightningFeed: TimedFeed<Data>
    @ObservationIgnored private let europeFeed: TimedFeed<Data>
    @ObservationIgnored private let satellites: LiveLightning
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let auroraFeed: TimedFeed<MapFeeds.Aurora>
    @ObservationIgnored private let parkFeed: TimedFeed<[PotaSpot]>
    private static let key = "worldMapLayers", antennaKey = "worldMapAntennaChosen"

    /// Whose spots are shown, here and on the spectrum.
    let rbnSpots: RbnSpots?

    init(http: any HttpTransport, settings: LoggerSettingsStore, defaults: UserDefaults = .standard, rbnSpots: RbnSpots? = nil,
         now: @escaping @Sendable () -> Date = { Date() }) {
        (self.settings, self.defaults, self.rbnSpots) = (settings, defaults, rbnSpots)
        let saved = defaults.stringArray(forKey: Self.key).map { Set($0.compactMap(MapLayer.init)) } ?? MapLayer.atFirst
        // The antenna is newer than most saved choices, so it starts on until it is switched off.
        layers = defaults.bool(forKey: Self.antennaKey) ? saved : saved.union([.antenna])
        let feeds = MapFeeds(http: http), dx = DxFeeds(http: http, now: now)
        self.now = now
        satellites = LiveLightning(http: http, now: now)
        lightningFeed = TimedFeed(every: 5 * 60, now: now) { try await feeds.lightning() }
        europeFeed = TimedFeed(every: 5 * 60, now: now) { try await feeds.europeLightning() }
        auroraFeed = TimedFeed(every: 10 * 60, now: now) { try await feeds.aurora() }
        parkFeed = TimedFeed(every: 60, now: now) { try await dx.potaSpots() }
    }

    /// PSK Reporter and RBN learn the operator's call, so those layers are on only once their own switch is.
    func isOn(_ layer: MapLayer) -> Bool {
        switch layer {
        case .psk: layers.contains(layer) && settings.current.rbn.pskReporter
        case .rbn: layers.contains(layer) && settings.current.rbn.enabled
        // One layer with two sources.
        case .spots: layers.contains(.spots) && !showsRbnSpots
        case .rbnSpots: layers.contains(.spots) && showsRbnSpots && settings.current.rbn.enabled
        default: layers.contains(layer)
        }
    }

    private var showsRbnSpots: Bool { rbnSpots?.isShown == true }

    /// Why the map has no spots, when it should have RBN's.
    var spotProblem: String? { layers.contains(.spots) ? rbnSpots?.problem : nil }

    func toggle(_ layer: MapLayer) {
        let on = !isOn(layer)
        if layer == .rbnSpots {
            // Off brings the radio's own spots back, here and on the spectrum.
            layers.insert(.spots)
            rbnSpots?.show(on)
        } else {
            if on { layers.insert(layer) } else { layers.remove(layer) }
            if on, layer == .spots { rbnSpots?.show(false) }
        }
        if on, layer == .psk { try? settings.update { $0.rbn.pskReporter = true } }
        if on, layer == .rbn || layer == .rbnSpots { try? settings.update { $0.rbn.enabled = true } }
        if layer == .antenna { defaults.set(true, forKey: Self.antennaKey) }
        save()
    }

    /// All of them at once, as a layout has them.
    func set(_ new: Set<MapLayer>) {
        layers = new.subtracting([.rbnSpots])
        defaults.set(true, forKey: Self.antennaKey)
        save()
    }

    private func save() { defaults.set(layers.map(\.rawValue).sorted(), forKey: Self.key) }

    func drawPicture(at date: Date) async {
        let new = await EarthPictures.shared.flat(at: date, daylight: isOn(.daylight), grayLine: isOn(.grayLine))
        if !Task.isCancelled, let new { picture = new }
    }

    /// Reads the live layers that are on. The feeds themselves hold back.
    func refresh() async {
        if isOn(.lightning) {
            async let world = lightningFeed.read(), europe = europeFeed.read()
            let both = await [world, europe]
            strikes = both.compactMap(\.value).flatMap(Self.strikes(inPicture:)).filter { !LiveLightning.covers($0) }
            problems[.lightning] = both.compactMap(\.problem).first
        }
        if isOn(.aurora) {
            let r = await auroraFeed.read()
            aurora = r.value.flatMap(Self.picture(of:))
            problems[.aurora] = r.problem
        }
        if isOn(.pota) {
            let r = await parkFeed.read()
            parks = r.value ?? []
            problems[.pota] = r.problem
        }
    }

    /// Reads the strikes the satellites saw since last asked.
    func refreshLive() async {
        guard isOn(.lightning) else { return }
        do {
            let new = try await satellites.new()
            let oldest = now().addingTimeInterval(-LiveLightning.delay - Self.strikesLast)
            live = (live + new).filter { $0.at > oldest }.sorted { $0.at < $1.at }
            liveProblem = nil
        } catch { liveProblem = error.localizedDescription }
    }

    /// How many strikes the satellites saw in the minute being shown.
    func strikesAMinute(at date: Date) -> Int {
        let end = date.addingTimeInterval(-LiveLightning.delay)
        return live.count { $0.at <= end && $0.at > end.addingTimeInterval(-60) }
    }

    // MARK: Pictures

    /// The places that are not see-through in a picture of the whole world.
    static func strikes(inPicture data: Data) -> [Maidenhead.Point] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        let (w, h) = (image.width, image.height)
        guard w > 0, h > 0, w <= 8192, h <= 4096 else { return [] }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var cells = Set<Int>()
        for y in 0..<h { for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 40 { cells.insert(y * 360 / h * 720 + x * 720 / w) } }
        return cells.sorted().map { .init(latitude: 89.75 - Double($0 / 720) / 2, longitude: -179.75 + Double($0 % 720) / 2) }
    }

    /// A soft green glow, stronger where aurora is likelier, laid out as the world map is.
    static func picture(of a: MapFeeds.Aurora) -> CGImage? {
        let (w, h) = (MapFeeds.Aurora.width, MapFeeds.Aurora.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                // Under 3 percent is noise.
                let chance = Double(a.chance[y * w + (x + 180) % 360]), alpha = chance < 3 ? 0 : min(0.75, 0.10 + chance / 60), i = (y * w + x) * 4
                pixels[i] = UInt8(70 * alpha); pixels[i + 1] = UInt8(255 * alpha); pixels[i + 2] = UInt8(150 * alpha); pixels[i + 3] = UInt8(255 * alpha)
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Marks

    static func marks(heardMe reports: [HeardMeModel.Report], psk: Bool, rbn: Bool) -> [MapMark] {
        var seen = Set<String>()
        return reports.compactMap { r in
            guard r.source == .rbn ? rbn : psk, let place = r.place, seen.insert(r.skimmer).inserted else { return nil }
            return MapMark(id: "heard|\(r.skimmer)", kind: .heardMe, place: place.point, title: "\(r.skimmer) heard you",
                           detail: "\(r.band) \(r.mode)  ·  \(r.snr) dB  ·  \(r.ageSeconds / 60) min ago  ·  \(r.source.title)")
        }
    }

    /// One mark for each place: a station's own where that is known, else the middle of its call area or country, which
    /// all of them there share. The first is the newest.
    static func marks(spots: [SpotsModel.Row], cty: CtyDatabase) -> [MapMark] {
        var order: [String] = [], groups: [String: (String, SpotPlace, [SpotsModel.Row])] = [:]
        for s in spots where s.park == nil {
            guard let country = s.entity ?? cty.lookup(s.call)?.name, let place = s.place ?? SpotPlace.of(s.call, comment: s.comment, cty: cty) else { continue }
            let key = "spot|\(country)|\(place.point.latitude)|\(place.point.longitude)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: (country, place, [])].2.append(s)
        }
        return order.compactMap { key in groups[key].map { (key, $0.0, $0.1, $0.2) } }.map { key, country, place, rows in
            let needed = rows.first { $0.verdict.isNeeded && !$0.workedHere }, first = needed ?? rows[0]
            let more = rows.count > 1 ? "\(rows.count - 1) more from \(country)" : country
            return MapMark(id: key, kind: .spot, place: place.point, title: first.call,
                           detail: [Self.where(first.frequencyHz, first.mode), more, (first.place ?? place).text].joined(separator: "  ·  "),
                           isNeeded: needed != nil, isRough: place.isRough, spot: first)
        }
    }

    static func marks(parks: [PotaSpot]) -> [MapMark] {
        parks.compactMap { p in
            guard let place = p.place, let hz = p.frequencyHz else { return nil }
            let row = SpotsModel.Row(call: p.activator, frequencyHz: hz, mode: p.mode, comment: p.comments, band: BandHelper.band(hz: hz), spottedAt: p.spottedAt,
                                     verdict: WorkedVerdict(), workedHere: false, hot: false, park: p.reference, parkName: p.parkName)
            return MapMark(id: "pota|\(p.activator)|\(p.reference)", kind: .pota, place: place, title: "\(p.activator) at \(p.reference)",
                           detail: Self.where(hz, p.mode) + "  ·  " + p.parkName, spot: row)
        }
    }

    private static func `where`(_ hz: Int64, _ mode: String) -> String {
        "\(LogFrequency.text(khz: LogFrequency.khz(hz: hz))) MHz \(mode)"
    }

    /// The mark under the pointer, if one is close.
    static func nearest(_ marks: [MapMark], to p: CGPoint, _ window: WorldWindow, _ size: CGSize) -> MapMark? {
        marks.map { ($0, hypot(window.point($0.place, in: size).x - p.x, window.point($0.place, in: size).y - p.y)) }
            .filter { $0.1 < 11 }.min { $0.1 < $1.1 }?.0
    }

    /// Where a click turns the antenna: the short path to that place. A click on a mark is for the mark, and one on
    /// the station itself has no direction.
    static func heading(from home: Maidenhead.Point, toClick p: CGPoint, _ marks: [MapMark], _ window: WorldWindow, _ size: CGSize) -> Double? {
        let h = window.point(home, in: size)
        guard nearest(marks, to: p, window, size) == nil, hypot(h.x - p.x, h.y - p.y) > 12 else { return nil }
        return Maidenhead.bearing(from: home, to: window.place(at: p, in: size))
    }

    /// The great circle between two places, cut where it leaves one side of the map for the other.
    static func path(from a: Maidenhead.Point, to b: Maidenhead.Point, _ window: WorldWindow, _ size: CGSize) -> Path {
        let steps = max(2, Int(Maidenhead.distanceKm(from: a, to: b) / 150)), half = 180 * window.scale(in: size)
        var path = Path(), last: CGPoint?
        for i in 0...steps {
            let p = window.point(Propagation.intermediate(a, b, Double(i) / Double(steps)), in: size)
            if let last, abs(p.x - last.x) < half { path.addLine(to: p) } else { path.move(to: p) }
            last = p
        }
        return path
    }
}
