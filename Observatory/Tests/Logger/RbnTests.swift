import Foundation
import Testing
@testable import Observatory

/// Ported from RbnHeardMeLogicTests, RbnHeardMeControllerTests and BandOpeningTests, plus the
/// telnet session against a stand-in server on loopback.
@Suite("Reverse Beacon Network")
struct RbnTests {
    static let now = UtcTime.make(2026, 6, 1, 18, 40)

    static func spot(_ skimmer: String, _ dx: String, _ khz: Double, time: Date = now, snr: Int = 20) -> RbnSpot {
        RbnSpot(skimmer: skimmer, frequencyKhz: khz, dxCall: dx, mode: "CW", snr: snr, time: time)
    }

    // MARK: Who hears me

    @Test func heardByMatchesTheCallInAnyCase() {
        let spots = [Self.spot("W3LPL", "K1ABC", 14025), Self.spot("N4ZR", "W9XYZ", 7025)]
        #expect(RbnHeardMe.heardBy(spots, call: "k1abc", band: nil).map(\.skimmer) == ["W3LPL"])
    }

    @Test func heardByFiltersByBand() {
        let spots = [Self.spot("W3LPL", "K1ABC", 14025), Self.spot("N4ZR", "K1ABC", 7025)]
        #expect(RbnHeardMe.heardBy(spots, call: "K1ABC", band: "20m").count == 1)
        #expect(RbnHeardMe.heardBy(spots, call: "K1ABC", band: nil).count == 2)
    }

    @Test(arguments: [(0, 5), (10, 10), (15, 15), (999, 15)])
    func windowIsFiveToFifteenMinutes(_ input: Int, _ expected: Int) {
        #expect(RbnHeardMe.clampWindow(input) == expected)
    }

    @Test func placePrefersTheCallbookThenTheCountry() {
        #expect(RbnHeardMe.place(latitude: 40, longitude: -75, country: (1, 2)) == StationPlace(latitude: 40, longitude: -75, precise: true))
        #expect(RbnHeardMe.place(latitude: nil, longitude: nil, country: (1, 2)) == StationPlace(latitude: 1, longitude: 2, precise: false))
        #expect(RbnHeardMe.place(latitude: 40, longitude: nil, country: (1, 2)) == StationPlace(latitude: 1, longitude: 2, precise: false))
        #expect(RbnHeardMe.place(latitude: nil, longitude: nil, country: nil) == nil)
        var middle = CallsignInfo(callsign: "X")
        (middle.latitude, middle.longitude, middle.isApproximate) = (1, 2, true)
        #expect(RbnHeardMe.place(middle)?.precise == false)
    }

    @Test func theLogKeepsOnlyMyCallWithinItsLimits() {
        var log = HeardMeLog()
        log.add(Self.spot("W3LPL", "OTHER", 14025), myCall: "K1ABC", now: Self.now)
        log.add(Self.spot("W3LPL", "k1abc", 14025, time: Self.now.addingTimeInterval(-16 * 60)), myCall: "K1ABC", now: Self.now)
        #expect(log.spots.isEmpty)
        for i in 0..<(HeardMeLog.maxSpots + 20) { log.add(Self.spot("S\(i)", "K1ABC", 14025), myCall: "K1ABC", now: Self.now) }
        #expect(log.spots.count == HeardMeLog.maxSpots)
        #expect(log.spots.first?.skimmer == "S20")
        log.prune(now: Self.now.addingTimeInterval(16 * 60))
        #expect(log.spots.isEmpty)
    }

    @Test @MainActor func reportsPlaceSkimmersAndTheCoachGetsOnlyPlacedOnes() async {
        var w3lpl = CallsignInfo(callsign: "W3LPL")
        (w3lpl.latitude, w3lpl.longitude) = (39, -77)
        let m = HeardMeModel(feed: RbnFeed(settings: LoggerSettingsStore(url: nil), station: LoggerTest.station("K1ABC")),
                             lookup: FakeLookup(answers: ["W3LPL": w3lpl]), now: { Self.now })
        m.myCall = { "K1ABC" }
        m.home = { StationIdentity(callsign: "K1ABC", grid: "FN42") }
        await m.add(Self.spot("W3LPL-#", "K1ABC", 14025, snr: 25))
        await m.add(Self.spot("NOLOC-#", "K1ABC", 14025, snr: 10))
        await m.add(Self.spot("N4ZR-#", "OTHER", 14025, snr: 30))
        #expect(m.reports.map(\.skimmer).sorted() == ["NOLOC-#", "W3LPL-#"])
        #expect(m.located.map(\.skimmer) == ["W3LPL-#"])
        #expect(m.located.first?.place == StationPlace(latitude: 39, longitude: -77, precise: true))
        #expect(m.located.first?.path != nil)
        m.band = "40m"
        #expect(m.reports.isEmpty)
    }

    // MARK: Spot lines

    @Test func aCwSpotIsRead() throws {
        let s = try #require(RbnSpot.parse("DX de W3OA-#:     50125.1  K5XYZ          CW    24 dB  22 WPM  CQ      1830Z", now: Self.now))
        #expect(s.skimmer == "W3OA-#" && s.frequencyKhz == 50125.1 && s.dxCall == "K5XYZ" && s.mode == "CW" && s.snr == 24)
        #expect(s.speed == 22 && s.time == UtcTime.make(2026, 6, 1, 18, 30) && s.band == "6m")
    }

    @Test func anFt8SpotWithBaudOrNegativeReportIsRead() throws {
        let s = try #require(RbnSpot.parse("DX de KM3T-2-#:   144174.0  W1ABC          FT8   15 dB  6 BPS   CQ      0405Z", now: Self.now))
        #expect(s.mode == "FT8" && s.frequencyKhz == 144174.0)
        #expect(RbnSpot.parse("DX de KM3T-2-#: 14074.0 w1abc FT8 -12 dB CQ 1839Z", now: Self.now)?.snr == -12)
    }

    @Test func aTimeAheadOfNowIsYesterday() {
        #expect(RbnSpot.hhmmz("2350Z", now: Self.now) == UtcTime.make(2026, 5, 31, 23, 50))
        #expect(RbnSpot.hhmmz("1844Z", now: Self.now) == UtcTime.make(2026, 6, 1, 18, 44))
    }

    @Test(arguments: ["login: ", "Welcome to the Reverse Beacon Network", "", "DX de W3OA-#: abc K5XYZ CW 24 dB 1830Z",
                      "DX de W3OA-#: 50125.1 K5XYZ CW 24 dB 22 WPM CQ 2590Z"])
    func otherLinesAreNotSpots(_ line: String) {
        #expect(RbnSpot.parse(line, now: Self.now) == nil)
    }

    @Test(arguments: ["<b>K5XYZ</b>", "K5XYZ\u{7}", "K5XYZ-#", "K5\u{D8}YZ", "\u{FF2B}5XYZ", "ABCDEFGHIJKLMNOPQ"])
    func onlyACallIsTakenForOne(_ call: String) {
        func spot(_ call: String, by skimmer: String = "W3OA-#") -> RbnSpot? {
            RbnSpot.parse("DX de \(skimmer):  14025.1  \(call)  CW  24 dB  22 WPM  CQ  1830Z", now: Self.now)
        }
        #expect(spot(call) == nil)
        #expect(spot("K5XYZ", by: "W3\u{7}OA") == nil)
        #expect(spot("vp2e/dl1abc/p")?.dxCall == "VP2E/DL1ABC/P")
    }

    @Test(arguments: [("W3OA-#", "W3OA"),("KM3T-2-#", "KM3T"), ("DL9GTB-11", "DL9GTB"), ("K5XYZ", "K5XYZ")])
    func skimmerSuffixesAreStripped(_ raw: String, _ call: String) {
        #expect(RbnSpot.skimmerCall(raw) == call)
    }

    @Test func overLongLinesAreDroppedWhole() {
        var s = BoundedLineSplitter(maxLine: 10)
        #expect(s.add(Data("short\r\n0123456789ABCDEF".utf8)) == ["short"])
        #expect(s.add(Data(String(repeating: "x", count: 100_000).utf8)).isEmpty)
        #expect(s.add(Data("tail\nok\n".utf8)) == ["ok"])
    }

    // MARK: Band openings

    @Test(arguments: [(28500.0, "10m"), (50125, "6m"), (144200, "2m"), (432100, "70cm"), (14025, nil)] as [(Double, String?)])
    func alertBands(_ khz: Double, _ band: String?) {
        #expect(BandOpeningRules.alertBand(khz: khz) == band)
    }

    @Test func distanceChicagoToMilwaukee() {
        let km = Maidenhead.distanceKm(from: .init(latitude: 41.88, longitude: -87.63), to: .init(latitude: 43.04, longitude: -87.91))
        #expect(abs(km - 131) < 5)
    }

    @Test func cooldownIsPerBand() {
        var gate = BandCooldownGate()
        let t0 = Self.now
        let answers = [("6m", 0.0), ("6m", 5), ("2m", 5), ("6m", 16)].map { gate.shouldAlert($0.0, cooldownMinutes: 15, now: t0.addingTimeInterval($0.1 * 60)) }
        #expect(answers == [true, false, true, true])
    }

    @Test func spokenAlert() {
        let o = BandOpening(band: "6m", dxCall: "K5XYZ", skimmer: "W3OA-#", distance: 320, inMiles: true, snr: 24, mode: "CW", time: Self.now)
        #expect(BandOpeningRules.spoken(o) == "Band opening! 6 meters. K 5 X Y Z. CW. 320 miles away. 24 dB.")
        var cm = o
        (cm.band, cm.inMiles) = ("70cm", false)
        #expect(BandOpeningRules.spoken(cm).hasPrefix("Band opening! 70 centimeters.") && BandOpeningRules.spoken(cm).contains("kilometers"))
    }

    @MainActor func openings(_ lookup: FakeLookup, setup: (inout LoggerSettings) -> Void = { _ in }) throws -> (OpeningsModel, LoggerSettingsStore, TestClock) {
        let settings = LoggerSettingsStore(url: nil), clock = TestClock(Self.now)
        try settings.update {
            $0.rbn.enabled = true
            setup(&$0)
        }
        let m = OpeningsModel(feed: RbnFeed(settings: settings, station: LoggerTest.station("K1ABC")), settings: settings, lookup: lookup, now: clock.read)
        m.home = { StationIdentity(callsign: "K1ABC", grid: "EM79") }
        return (m, settings, clock)
    }

    static func skimmer(_ call: String, grid: String?) -> CallsignInfo {
        var i = CallsignInfo(callsign: call)
        i.grid = grid
        return i
    }

    @Test @MainActor func aNearbySkimmerOnAWatchedBandOpensIt() async throws {
        let lookup = FakeLookup(answers: ["W8NEAR": Self.skimmer("W8NEAR", grid: "EM89"), "W6FAR": Self.skimmer("W6FAR", grid: "CM87"),
                                          "NOGRID": Self.skimmer("NOGRID", grid: nil)])
        let (m, settings, clock) = try openings(lookup)
        var spoken: [String] = []
        m.speak = { spoken.append($0) }
        #expect(await m.consider(Self.spot("W6FAR-#", "K5XYZ", 50125)) == nil)
        #expect(await m.consider(Self.spot("NOGRID-#", "K5XYZ", 50125)) == nil)
        #expect(await m.consider(Self.spot("W8NEAR-#", "K5XYZ", 14025)) == nil)
        #expect(await m.consider(Self.spot("W8NEAR-#", "K5XYZ", 28025)) == nil)
        let o = try #require(await m.consider(Self.spot("W8NEAR-#", "K5XYZ", 50125, snr: 24)))
        #expect(o.band == "6m" && o.inMiles && o.distance > 100 && o.distance < 115)
        #expect(spoken.count == 1)
        #expect(await m.consider(Self.spot("W8NEAR-#", "N0ABC", 50126)) == nil)
        #expect(await m.consider(Self.spot("W8NEAR-#", "N0ABC", 144200)) != nil)
        clock.advance(16 * 60)
        try settings.update { $0.rbn.voice = false; $0.rbn.distanceInMiles = false }
        let km = try #require(await m.consider(Self.spot("W8NEAR-2", "N0ABC", 50126)))
        #expect(!km.inMiles && km.distance > 100 && spoken.count == 2)
        #expect(m.openings.count == 3)
        try settings.update { $0.rbn.enabled = false }
        clock.advance(16 * 60)
        #expect(await m.consider(Self.spot("W8NEAR-#", "N0ABC", 50126)) == nil)
    }

    // MARK: The telnet session

    /// Pauses for a moment instead of the asked time, and remembers what was asked.
    final class Pauses: Sendable {
        let asked = Locked<[Duration]>([])
        var pause: @Sendable (Duration) async throws -> Void {
            { [asked] d in
                asked.withLock { $0.append(d) }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    static func settings(port: Int, enabled: Bool = true) throws -> LoggerSettingsStore {
        let s = LoggerSettingsStore(url: nil)
        try s.update {
            $0.rbn.enabled = enabled
            $0.rbn.host = "127.0.0.1"
            $0.rbn.port = port
        }
        return s
    }

    /// Reads what the stand-in server receives until it holds `text`.
    static func read(_ c: TcpConnection, until text: String) async throws -> String {
        var got = ""
        for try await d in c.received {
            got += String(decoding: d, as: UTF8.self)
            if got.contains(text) { break }
        }
        return got
    }

    @Test func logsInWithTheCallAndPassesSpotsOn() async throws {
        let server = try await TcpServer.start()
        let pauses = Pauses()
        let feed = RbnFeed(settings: try Self.settings(port: server.port), station: LoggerTest.station("k1abc"), now: { Self.now }, pause: pauses.pause)
        let spots = feed.spots.stream()
        await feed.start()
        var connections = server.connections.makeAsyncIterator()
        let next = await connections.next()
        let c = try #require(next)
        try await c.send("Welcome to the RBN\r\nPlease enter your call: ")
        #expect(try await Self.read(c, until: "\r\n") == "K1ABC\r\n")
        try await c.send("DX de W3OA-#:  14025.0  K1ABC  CW  24 dB  22 WPM  CQ  1830Z\r\nnot a spot\r\n" + String(repeating: "x", count: 5000) + "\n")
        try await c.send("DX de N4ZR-#:  7025.0  W9XYZ  CW  12 dB  25 WPM  CQ  1831Z\r\n")
        var it = spots.makeAsyncIterator()
        let first = await it.next(), second = await it.next()
        #expect(first?.skimmer == "W3OA-#")
        #expect(second?.dxCall == "W9XYZ")
        #expect(await feed.status == .connected)
        await feed.stop()
        server.stop()
    }

    @Test func retriesWithGrowingPausesAndStartsOverAfterSpots() async throws {
        let server = try await TcpServer.start()
        let port = server.port
        let attempts = Locked(0)
        let pauses = Pauses()
        let feed = RbnFeed(settings: try Self.settings(port: port), station: LoggerTest.station("K1ABC"), now: { Self.now }, pause: pauses.pause) { host, port in
            let n = attempts.withLock { $0 += 1; return $0 }
            if n <= 3 || n == 5 { throw SocketError(message: "refused") }
            return try await TcpConnection.connect(host: host, port: port)
        }
        await feed.start()
        var connections = server.connections.makeAsyncIterator()
        let next = await connections.next()
        let c = try #require(next)
        try await c.send("login: ")
        _ = try await Self.read(c, until: "\r\n")
        try await c.send("DX de W3OA-#:  14025.0  K1ABC  CW  24 dB  22 WPM  CQ  1830Z\r\n")
        _ = try await LoggerTest.eventually { await feed.status == .connected }
        try await Task.sleep(for: .milliseconds(50))
        c.close()
        _ = try await LoggerTest.eventually { attempts.withLock { $0 } >= 6 }
        await feed.stop()
        let retries = pauses.asked.withLock { $0 }.filter { $0 != RbnFeed.idleCheck }
        #expect(Array(retries.prefix(5)) == [.seconds(15), .seconds(30), .seconds(60), .seconds(15), .seconds(30)])
        server.stop()
    }

    @Test func aSilentConnectionIsDropped() async throws {
        let server = try await TcpServer.start()
        let clock = TestClock(Self.now)
        let feed = RbnFeed(settings: try Self.settings(port: server.port), station: LoggerTest.station("K1ABC"), now: clock.read, pause: Pauses().pause)
        await feed.start()
        var connections = server.connections.makeAsyncIterator()
        let next = await connections.next()
        let c = try #require(next)
        _ = try await LoggerTest.eventually { await feed.status == .connected }
        let statuses = feed.statuses.stream()
        clock.advance(RbnFeed.idleLimit + 1)
        var retried = false
        for await s in statuses {
            if case .retrying = s { retried = true; break }
        }
        #expect(retried)
        c.close()
        await feed.stop()
        server.stop()
    }

    @Test func aNewCallLogsInAgainOnce() async throws {
        let settings = try Self.settings(port: 7000)
        let station = OperatorStation(settings: settings, lyra: StationIdentity(callsign: "K1ABC"))
        let logins = Locked<[String]>([])
        let feed = RbnFeed(settings: settings, station: station, connect: { _, _ in
            logins.withLock { $0.append(station.current.callsign) }
            throw SocketError(message: "refused")
        })
        await feed.start()
        #expect(try await LoggerTest.eventually { logins.withLock { $0 } == ["K1ABC"] })

        station.lyra = StationIdentity(callsign: "N9BC")
        #expect(try await LoggerTest.eventually(within: 5) { logins.withLock { $0 } == ["K1ABC", "N9BC"] }, "Lyra's call")
        // The logbook's own call is saved at each key.
        for typed in ["W", "W8", "W8C", "W8CL", "W8CLU", "W8CLUB"] {
            try settings.update { $0.station.callsign = typed }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try await LoggerTest.eventually(within: 5) { logins.withLock { $0.last } == "W8CLUB" })
        // Lyra's call no longer counts, and a new grid is not a new login.
        station.lyra = StationIdentity(callsign: "K1ABC", grid: "FN42")
        _ = try await LoggerTest.eventually(within: 3) { false }
        #expect(logins.withLock { $0 } == ["K1ABC", "N9BC", "W8CLUB"], "one login, not one a key")
        await feed.stop()
    }

    @Test func staysOffWhenSwitchedOffOrWithoutAUsableCall() async throws {
        let refused = Locked(0)
        func feed(_ settings: LoggerSettingsStore, call: String) -> RbnFeed {
            RbnFeed(settings: settings, station: LoggerTest.station(call), pause: Pauses().pause) { _, _ in
                refused.withLock { $0 += 1 }
                throw SocketError(message: "no")
            }
        }
        let off = feed(try Self.settings(port: 7000, enabled: false), call: "K1ABC")
        await off.start()
        #expect(await off.status == .off("Off"))
        let injected = feed(try Self.settings(port: 7000), call: "K1ABC\r\nset/skimmer")
        await injected.start()
        _ = try await LoggerTest.eventually(within: 0.2) { false }
        #expect(await injected.status == .off("Set your callsign in Log Settings first"))
        #expect(refused.withLock { $0 } == 0)
        await off.stop()
        await injected.stop()
    }

    /// The milestone's check: a recorded feed played to the logger raises a 6 m alert.
    @Test @MainActor func aRecordedFeedRaisesAnOpening() async throws {
        let server = try await TcpServer.start()
        let settings = try Self.settings(port: server.port)
        let feed = RbnFeed(settings: settings, station: LoggerTest.station("K1ABC"), now: { Self.now }, pause: Pauses().pause)
        let m = OpeningsModel(feed: feed, settings: settings, lookup: FakeLookup(answers: ["W8NEAR": Self.skimmer("W8NEAR", grid: "EM89")]),
                              now: { Self.now })
        m.home = { StationIdentity(callsign: "K1ABC", grid: "EM79") }
        var announced: [BandOpening] = []
        m.announce = { announced.append($0) }
        m.start()
        await feed.start()
        var connections = server.connections.makeAsyncIterator()
        let next = await connections.next()
        let c = try #require(next)
        try await c.send("\r\nWelcome to the Reverse Beacon Network telnet server.\r\n\r\nPlease enter your call: ")
        _ = try await Self.read(c, until: "\r\n")
        try await c.send("""
            Hello K1ABC, this is the RBN.\r
            DX de DK8NE-#:   14012.0  OH2BH        CW    18 dB  26 WPM  CQ      1830Z\r
            DX de W6FAR-#:   50110.0  XE1KK        CW    11 dB  18 WPM  CQ      1830Z\r
            DX de W8NEAR-#:  50096.5  K5XYZ        CW    24 dB  22 WPM  BEACON  1831Z\r
            DX de W8NEAR-#:  50097.0  N0ABC        CW    20 dB  20 WPM  CQ      1831Z\r

            """)
        #expect(try await LoggerTest.eventually { !announced.isEmpty })
        try await Task.sleep(for: .milliseconds(50))
        #expect(announced.map(\.dxCall) == ["K5XYZ"])
        #expect(m.openings.first?.band == "6m" && m.status == .connected)
        await feed.stop()
        server.stop()
    }
}
