import Foundation
import Testing
@testable import Observatory

/// RBN's CW spots on the spectrum and the 2D map in place of the radio's own, and a layout's hold on that.
@Suite("RBN spots in place of the radio's") @MainActor
struct RbnSpotsTests {
    nonisolated static let now = UtcTime.make(2026, 12, 24, 3)
    let settings = LoggerSettingsStore(url: nil)
    let defaults = UserDefaults(suiteName: "rbn-spots-\(UUID().uuidString)")!
    let board = FakeSpotBoard()
    let radio = FakeRadio()

    private func rbn() -> RbnSpots {
        let m = RbnSpots(feed: RbnFeed(settings: settings, station: LoggerTest.station("W1AW")), defaults: defaults, now: { Self.now })
        m.band = { [radio] in radio.reading.band }
        return m
    }
    private func heard(_ call: String, _ khz: Double, by skimmer: String = "W3LPL-#", snr: Int = 20, mode: String = "CW") -> RbnSpot {
        RbnSpot(skimmer: skimmer, frequencyKhz: khz, dxCall: call, mode: mode, snr: snr, speed: 28, time: Self.now)
    }
    private func spots(_ rbn: RbnSpots) async throws -> SpotsModel {
        let store = try LoggerTest.store(), cty = SpotsModelTests.reference.cty
        try await store.createBulk([LoggerTest.qso("DL1ABC", band: "20m", mode: "CW") { $0.country = "Germany" }])
        let worked = WorkedLog(store: store, cty: { cty }, settings: settings, station: OperatorStation(settings: settings))
        await worked.rebuild()
        let m = SpotsModel(board: board, radio: radio, worked: worked, hotList: HotListModel(settings: settings, cty: { cty }, announcer: FakeAnnouncer()),
                           settings: settings, cty: { cty }, feeds: nil)
        m.follow(rbn)
        m.start()
        return m
    }
    private func own(_ call: String, _ hz: Int64) -> BoardSpot { BoardSpot(call: call, frequencyHz: hz, mode: "CW", comment: "", spottedAt: Self.now) }

    // MARK: The spots

    @Test func eachCwStationOnTheBandInUseOnce() {
        let m = rbn()
        m.show(true)
        for s in [heard("K1ABC", 14025), heard("K1ABC", 14025.1, by: "DK9IP-#"), heard("DL1AA", 14030), heard("JA1AA", 7010),
                  heard("K5RT", 14080, mode: "RTTY"), heard("K1ABC", 7012)] { m.add(s) }
        m.publish()
        #expect(m.spots.map(\.call).sorted() == ["DL1AA", "K1ABC"])
        #expect(m.spots.first { $0.call == "K1ABC" }?.frequencyHz == 14_025_000, "skimmers 100 Hz apart don't make the label jump")
        m.add(heard("K1ABC", 14033))
        radio.reading.frequencyHz = 14_050_000
        m.publish()
        #expect(m.spots.first { $0.call == "K1ABC" }?.frequencyHz == 14_033_000, "but it moves when the station does")
        radio.reading.frequencyHz = 7_020_000
        m.publish()
        #expect(m.spots.map(\.call).sorted() == ["JA1AA", "K1ABC"], "the band changed")
        m.take(.connected)
        for hz in [Int64(9_900_000), 0] {
            radio.reading.frequencyHz = hz
            m.publish()
            #expect(m.spots.isEmpty, "off the bands there are none, not every band's")
            #expect(m.problem == "Tune to an amateur band to see RBN\u{2019}s spots")
        }
    }

    @Test func aStationNoLongerHeardGoes() {
        let clock = Locked(Self.now)
        let m = RbnSpots(feed: RbnFeed(settings: settings, station: LoggerTest.station("W1AW")), defaults: defaults, now: { clock.withLock { $0 } })
        m.band = { "20m" }
        m.show(true)
        m.add(heard("K1ABC", 14025))
        clock.withLock { $0 += RbnBank.keep - 1 }
        m.publish()
        #expect(m.spots.count == 1)
        clock.withLock { $0 += 2 }
        m.publish()
        #expect(m.spots.isEmpty)
    }

    @Test func beaconsAreNotStationsToWork() throws {
        let line = "DX de W3OA-#:  14100.0  4U1UN  CW  24 dB  22 WPM  NCDXF B 1830Z"
        let m = rbn()
        m.show(true)
        m.add(try #require(RbnSpot.parse(line, now: Self.now)))
        m.publish()
        #expect(m.spots.isEmpty)
    }

    @Test func theChoiceIsKept() {
        #expect(!rbn().isShown, "as always, until it is asked for")
        rbn().show(true)
        #expect(rbn().isShown)
        rbn().show(false)
        #expect(!rbn().isShown)
    }

    // MARK: On the radio and the map

    @Test func theDisplayGetsThemAndTheListKeepsTheRadiosOwn() async throws {
        let r = rbn(), m = try await spots(r)
        board.spots = [own("W7JET", 14_040_000)]
        #expect(m.mapRows.map(\.call) == ["W7JET"] && board.rbn == nil)
        r.show(true)
        r.add(heard("DL1ABC", 14025))
        r.add(heard("JA1AA", 14028))
        r.publish()
        #expect(Set(board.rbn?.map(\.call) ?? []) == ["DL1ABC", "JA1AA"])
        #expect(Set(m.mapRows.map(\.call)) == ["DL1ABC", "JA1AA"])
        #expect(m.rows.map(\.call) == ["W7JET"] && m.heardLately.map(\.callsign) == ["W7JET"], "the logbook's list goes on")
        #expect(board.marks["DL1ABC|20m"] == .worked && board.marks["JA1AA|20m"] == .newDxcc, "judged against the log as any spot")
        r.show(false)
        #expect(board.rbn == nil && m.mapRows.map(\.call) == ["W7JET"] && board.marks["JA1AA|20m"] == nil)
    }

    /// RBN's change every two seconds, so they must not have the radio's whole list judged again.
    @Test func anUpdateFromRbnJudgesOnlyRbnsOwn() async throws {
        let r = rbn(), m = try await spots(r)
        var judged: [String] = [], reads = 0
        m.contestDupe = { call, _, _ in judged.append(call); return nil }
        m.onBoardRead = { _ in reads += 1 }
        board.spots = [own("W7JET", 14_040_000), own("JA1AA", 14_050_000)]
        r.show(true)
        (judged, reads) = ([], 0)
        r.add(heard("DL1ABC", 14025))
        r.publish()
        #expect(judged == ["DL1ABC"] && reads == 0)
        #expect(m.mapRows.map(\.call) == ["DL1ABC"] && board.marks["DL1ABC|20m"] == .worked)
        #expect(board.marks["JA1AA|20m"] == .newDxcc, "the radio's own keep their marks")
        board.spots.append(own("VK2ABC", 14_045_000))
        #expect(reads == 1 && Set(m.rows.map(\.call)) == ["W7JET", "JA1AA", "VK2ABC"], "a spot that arrives is taken as always")
        #expect(board.marks["DL1ABC|20m"] == .worked && board.marks["VK2ABC|20m"] == .newDxcc)
    }

    @Test func aRowOfTheListGoesToItsOwnFrequency() async throws {
        let r = rbn(), m = try await spots(r)
        board.spots = [own("K1ABC", 7_012_000), own("W7JET", 14_040_000)]
        r.show(true)
        r.add(heard("K1ABC", 14025))
        r.publish()
        m.pick(try #require(m.mapRows.first))
        #expect(board.activated == ["K1ABC"])
        m.pick(try #require(m.rows.first { $0.call == "K1ABC" }))
        #expect(board.activated == ["K1ABC"] && radio.tuned.map(\.hz) == [7_012_000], "not to RBN's on another band")
        m.pick(try #require(m.rows.first { $0.call == "W7JET" }))
        #expect(board.activated == ["K1ABC", "W7JET"])
    }

    // MARK: Off or not connected

    @Test func itSaysWhyThereIsNothing() {
        let m = rbn()
        #expect(m.problem == nil, "nothing to say while the radio's own spots show")
        m.show(true)
        #expect(m.problem?.contains("RBN is off") == true)
        m.take(.connecting)
        #expect(m.problem == "Connecting to RBN\u{2026}")
        m.take(.retrying(at: Self.now, why: "No answer"))
        #expect(m.problem?.hasPrefix("RBN: No answer. Trying again at ") == true)
        m.take(.connected)
        #expect(m.problem == "RBN has no CW spots on 20m yet")
        m.add(heard("K1ABC", 14025))
        m.publish()
        #expect(m.problem == nil)
        #expect(!settings.current.rbn.enabled, "showing them doesn't sign the operator in to RBN")
    }

    // MARK: The map's buttons

    @Test func theMapsTwoSpotButtonsAreOneChoice() {
        let r = rbn(), map = WorldMapModel(http: FakeHttpTransport(""), settings: settings, defaults: defaults, rbnSpots: r)
        #expect(map.isOn(.spots) && !map.isOn(.rbnSpots))
        map.toggle(.rbnSpots)
        #expect(!map.isOn(.spots) && map.isOn(.rbnSpots) && r.isShown && settings.current.rbn.enabled, "a click signs in, as its help says")
        map.toggle(.rbnSpots)
        #expect(!map.isOn(.rbnSpots) && map.isOn(.spots) && !r.isShown, "off brings the radio's own back, on the spectrum too")
        map.toggle(.spots)
        #expect(!map.isOn(.spots) && !map.isOn(.rbnSpots) && !r.isShown, "and those can be hidden on the map as always")
        map.toggle(.rbnSpots)
        map.toggle(.spots)
        #expect(map.isOn(.spots) && !r.isShown)
        #expect(!map.layers.contains(.rbnSpots), "never saved as a layer of its own")
    }

    // MARK: Layouts

    @Test func aLayoutBringsItsSpotsAndLayersBack() throws {
        let r = rbn(), map = WorldMapModel(http: FakeHttpTransport(""), settings: settings, defaults: defaults, rbnSpots: r)
        let was = SpotSetup(r, map)
        SpotSetup(fromRbn: true, mapLayers: ["spots", "daylight", "fromALaterVersion"]).use(r, map)
        #expect(r.isShown && map.layers == [.spots, .daylight] && !settings.current.rbn.enabled)
        #expect(WorldMapModel(http: FakeHttpTransport(""), settings: settings, defaults: defaults).layers == [.spots, .daylight], "remembered as they are")
        was.use(r, map)
        #expect(!r.isShown && map.layers == MapLayer.atFirst)
        let back = try JSONDecoder().decode(SpotSetup.self, from: JSONEncoder().encode(was))
        #expect(back == was)
    }

    /// The owner's layouts from before this was kept: CW ones by the mode they set.
    @Test(arguments: ["CWU", "CWL"]) func anOlderCwLayoutGetsRbnAndNoLightning(mode: String) {
        let s = SpotSetup.first(mode: mode, layers: [.antenna, .daylight, .lightning])
        #expect(s == SpotSetup(fromRbn: true, mapLayers: ["antenna", "daylight", "spots"]))
    }

    @Test(arguments: ["USB", "LSB", "DIGU", "AM", nil] as [String?]) func anyOtherOlderLayoutStaysAsItIsNow(mode: String?) {
        #expect(SpotSetup.first(mode: mode, layers: [.antenna, .daylight, .lightning])
            == SpotSetup(fromRbn: false, mapLayers: ["antenna", "daylight", "lightning"]))
    }
}
