import Foundation
import Testing
@testable import Observatory

/// The radio's spot list in a test: spots the test sets, and the marks and clicks it receives.
@MainActor final class FakeSpotBoard: SpotBoard {
    var spots: [BoardSpot] = [] { didSet { onChange?() } }
    var onChange: (@MainActor () -> Void)?
    private(set) var marks: [String: SpotMark] = [:]
    private(set) var markCalls = 0
    private(set) var activated: [String] = []

    func mark(call: String, frequencyHz: Int64, _ mark: SpotMark) {
        markCalls += 1
        let key = "\(call)|\(BandHelper.band(hz: frequencyHz))"
        if mark == .none { marks.removeValue(forKey: key) } else { marks[key] = mark }
    }
    func activate(call: String) { activated.append(call) }
    private(set) var rbn: [BoardSpot]?
    /// The engine says its display changed, as for any spot.
    func showRbn(_ spots: [BoardSpot]?) {
        rbn = spots
        onChange?()
    }
}

/// Includes ComboWorkedTests: with no contest the log decides; with one only a dupe is worked.
@Suite("Spots against the log") @MainActor
struct SpotsModelTests {
    nonisolated static let reference = try! ReferenceData.load(from: ReferenceData.bundledFolder)
    let store: QsoStore
    let settings = LoggerSettingsStore(url: nil)
    let board = FakeSpotBoard()
    let radio = FakeRadio()
    let announcer = FakeAnnouncer()
    let at = UtcTime.make(2026, 12, 21, 15)

    init() throws { store = try LoggerTest.store() }

    private func model(_ qsos: [Qso] = [], feeds: DxFeeds? = nil) async throws -> (SpotsModel, WorkedLog, HotListModel) {
        try await store.createBulk(qsos)
        let worked = WorkedLog(store: store, cty: { Self.reference.cty }, settings: settings, station: OperatorStation(settings: settings))
        await worked.rebuild()
        let hot = HotListModel(settings: settings, cty: { Self.reference.cty }, announcer: announcer)
        let m = SpotsModel(board: board, radio: radio, worked: worked, hotList: hot, settings: settings, cty: { Self.reference.cty }, feeds: feeds)
        m.start()
        return (m, worked, hot)
    }
    private func spot(_ call: String, _ hz: Int64, _ mode: String = "CW", comment: String = "") -> BoardSpot {
        BoardSpot(call: call, frequencyHz: hz, mode: mode, comment: comment, spottedAt: at)
    }

    @Test func marksEachSpotNewDxccNewBandOrWorked() async throws {
        let (m, _, _) = try await model([LoggerTest.qso("DL1ABC", band: "40m", mode: "CW") { $0.country = "Germany" }])
        board.spots = [spot("DL1ABC", 7_012_000), spot("DL2XYZ", 14_025_000), spot("JA1ABC", 14_030_000), spot("DL3QQ", 7_020_000)]
        #expect(board.marks == ["DL1ABC|40m": .worked, "DL2XYZ|20m": .newBand, "JA1ABC|20m": .newDxcc])
        #expect(m.rows.count == 4)
        let ja = try #require(m.rows.first { $0.call == "JA1ABC" })
        #expect(ja.entity == "Japan" && ja.verdict.badge == .newDxcc && ja.band == "20m")
    }

    /// The band map has filters of its own, so the Spots card's don't thin it out.
    @Test func theContestBandMapGetsEverySpot() async throws {
        let (m, _, _) = try await model()
        m.search = "JA"
        board.spots = [spot("DL1ABC", 14_012_000), spot("JA1ABC", 14_018_000, "")]
        #expect(m.rows.map(\.call) == ["JA1ABC"])
        #expect(m.heardLately == [ContestSpot(callsign: "DL1ABC", frequencyHz: 14_012_000, mode: "CW", time: at),
                                  ContestSpot(callsign: "JA1ABC", frequencyHz: 14_018_000, mode: nil, time: at)])
    }

    @Test func commentsOfACallForTheAiHelper() async throws {
        let (m, _, _) = try await model()
        board.spots = [spot("JA1ABC", 14_030_000, comment: "UP 2  de W3LPL"), spot("ja1abc", 7_012_000, comment: " "),
                       spot("VK2ABC", 14_040_000, comment: "CQ")]
        #expect(m.comments(for: "ja1abc") == ["UP 2  de W3LPL"] && m.comments(for: "K1ABC").isEmpty)
    }

    @Test func onlyChangesAreSentAndGoneSpotsAreCleared() async throws {
        let (m, _, _) = try await model()
        board.spots = [spot("JA1ABC", 14_030_000), spot("VK2ABC", 14_040_000)]
        let sent = board.markCalls
        board.onChange?()
        #expect(board.markCalls == sent, "nothing changed, nothing sent")
        board.spots = [spot("VK2ABC", 14_040_000)]
        #expect(board.marks == ["VK2ABC|20m": .newDxcc] && m.rows.map(\.call) == ["VK2ABC"])
    }

    @Test func loggingAContactUpdatesTheMarks() async throws {
        let (m, worked, _) = try await model()
        worked.start()
        board.spots = [spot("JA1ABC", 14_030_000)]
        #expect(board.marks["JA1ABC|20m"] == .newDxcc)
        try await store.create(LoggerTest.qso("JA1ABC", band: "20m", mode: "CW"))
        #expect(try await LoggerTest.eventually { board.marks["JA1ABC|20m"] == .worked })
        #expect(m.rows.first?.workedHere == true)
    }

    @Test func theSettingsChooseWhichMarksAreSent() async throws {
        let (m, _, _) = try await model([LoggerTest.qso("DL1ABC", band: "40m", mode: "CW")])
        try settings.update { $0.spots.showWorked = false; $0.spots.showNewBand = false }
        board.spots = [spot("DL1ABC", 7_012_000), spot("DL2XYZ", 14_025_000), spot("JA1ABC", 14_030_000)]
        #expect(board.marks == ["JA1ABC|20m": .newDxcc])
        try settings.update { $0.spots.statusEnabled = false }
        #expect(try await LoggerTest.eventually { board.marks.isEmpty })
        #expect(m.rows.count == 3, "the list still shows every spot")
    }

    @Test func withAContestRunningOnlyADupeIsWorked() async throws {
        let (m, _, _) = try await model([LoggerTest.qso("DL1ABC", band: "40m", mode: "CW")])
        m.contestDupe = { call, _, _ in call == "K1ABC" }
        board.spots = [spot("DL1ABC", 7_012_000), spot("K1ABC", 7_015_000)]
        #expect(board.marks["K1ABC|40m"] == .worked)
        #expect(board.marks["DL1ABC|40m"] == nil, "worked before the contest is not worked in it")
        m.contestDupe = nil
        m.refresh()
        #expect(board.marks["DL1ABC|40m"] == .worked && board.marks["K1ABC|40m"] == .newDxcc)
    }

    /// The radio keeps one spot of each call, so its mark is always for the mode it was last spotted in.
    @Test func aStationSpottedAgainInAnotherModeIsMarkedAgain() async throws {
        let (m, _, _) = try await model([LoggerTest.qso("K1ABC", band: "40m", mode: "CW")])
        m.contestDupe = { call, _, mode in call == "K1ABC" && mode == "CW" }
        board.spots = [spot("K1ABC", 7_015_000)]
        #expect(board.marks["K1ABC|40m"] == .worked)
        board.spots = [spot("K1ABC", 7_200_000, "LSB")]
        #expect(board.marks["K1ABC|40m"] != .worked)
        board.spots = [spot("K1ABC", 7_015_000)]
        #expect(board.marks["K1ABC|40m"] == .worked)
    }

    /// A contest beside the spots, wired as the logger wires it.
    private func contest(_ id: String, clock: TestClock) async throws -> (SpotsModel, ContestService) {
        try settings.update { $0.station.callsign = "N9BC" }
        let service = ContestService(book: LogBook(store: store, now: clock.read), settings: settings, reference: Self.reference,
                                     http: FakeHttpTransport("OK"), folder: nil, staleCheck: .milliseconds(5))
        let entry = ContestEntryModel(service: service, radio: radio, pause: .zero)
        let worked = WorkedLog(store: store, cty: { Self.reference.cty }, settings: settings, station: OperatorStation(settings: settings))
        await worked.rebuild()
        let hot = HotListModel(settings: settings, cty: { Self.reference.cty }, announcer: announcer)
        let m = SpotsModel(board: board, radio: radio, worked: worked, hotList: hot, settings: settings, cty: { Self.reference.cty }, feeds: nil)
        m.contestDupe = { entry.isDupe($0, band: $1, spotted: $2) }
        m.contestState = { .init(session: entry.service.checkingSession, isIdle: entry.service.isIdle, mode: entry.mode.mode) }
        m.start()
        try await service.start(id)
        return (m, service)
    }

    /// The marks follow the contest by themselves: here nothing else changes, neither spots nor log.
    @Test func startingEndingAndAStaleSessionRefreshTheMarks() async throws {
        let clock = TestClock(at)
        // In the log on 40 m, so without a contest it is worked, and in a new one it is not.
        try await store.create(LoggerTest.qso("K1ABC", band: "40m", mode: "CW"))
        board.spots = [spot("K1ABC", 7_015_000)]
        let (m, service) = try await contest("cwops-cwt", clock: clock)
        #expect(try await LoggerTest.eventually { board.marks["K1ABC|40m"] != .worked })
        try await service.log(.init(callsign: "K1ABC", band: "40m", mode: "CW"))
        m.refresh()
        #expect(board.marks["K1ABC|40m"] == .worked)
        // Worked last time says nothing of the next session, and neither does the log.
        clock.advance(3601)
        #expect(try await LoggerTest.eventually { board.marks["K1ABC|40m"] != .worked })
        #expect(m.rows.map(\.workedHere) == [false])
        service.resume()
        #expect(try await LoggerTest.eventually { board.marks["K1ABC|40m"] == .worked })
        // Ended while it is stale, the log decides again.
        clock.advance(3601)
        #expect(try await LoggerTest.eventually { board.marks["K1ABC|40m"] != .worked })
        try await service.stop()
        #expect(try await LoggerTest.eventually { board.marks["K1ABC|40m"] == .worked })
        try await service.start("cwops-cwt")
        #expect(try await LoggerTest.eventually { board.marks["K1ABC|40m"] != .worked })
        #expect(m.rows.map(\.workedHere) == [false])
    }

    @Test func aSpotWithoutAModeFollowsTheContestModeButNotTheDial() async throws {
        radio.reading = RadioReading(connected: true, frequencyHz: 28_025_000, mode: "CWU", transmitting: false)
        board.spots = [spot("K1ABC", 28_030_000, "")]
        // Each station counts once a mode in this one.
        let (m, service) = try await contest("arrl-10m", clock: TestClock(at))
        #expect(service.definition?.dupeRule == .perBandMode)
        try await service.log(.init(callsign: "K1ABC", band: "10m", mode: "CW"))
        m.refresh()
        #expect(board.marks["K1ABC|10m"] == .worked)
        radio.setMode("USB")
        #expect(try await LoggerTest.eventually { board.marks["K1ABC|10m"] != .worked })
        radio.setMode("CWL")
        #expect(try await LoggerTest.eventually { board.marks["K1ABC|10m"] == .worked })

        var reads = 0
        m.onBoardRead = { _ in reads += 1 }
        for i in 1...20 {
            radio.reading.frequencyHz += Int64(i) * 10
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(reads == 0, "tuning reads nothing again")
    }

    @Test func filters() async throws {
        let (m, _, _) = try await model([LoggerTest.qso("DL1ABC", band: "40m", mode: "CW")])
        board.spots = [spot("DL1ABC", 7_012_000), spot("JA1ABC", 14_030_000, "USB", comment: "up 5"), spot("VK2ABC", 14_074_000, "FT8")]
        #expect(m.bands == ["40m", "20m"])
        m.band = "20m"
        #expect(Set(m.rows.map(\.call)) == ["JA1ABC", "VK2ABC"])
        m.modeFamily = .phone
        #expect(m.rows.map(\.call) == ["JA1ABC"])
        (m.band, m.modeFamily) = (nil, nil)
        m.neededOnly = true
        #expect(Set(m.rows.map(\.call)) == ["JA1ABC", "VK2ABC"])
        m.neededOnly = false
        m.search = "up 5"
        #expect(m.rows.map(\.call) == ["JA1ABC"])
        m.search = "japan"
        #expect(m.rows.map(\.call) == ["JA1ABC"])
    }

    @Test func clickingASpotTunesAndFillsLogEntry() async throws {
        let (m, _, _) = try await model()
        var picked: [LogEntryModel.Pick] = []
        m.onPick = { picked.append($0) }
        board.spots = [spot("JA1ABC", 14_030_000)]
        m.pick(try #require(m.rows.first))
        #expect(board.activated == ["JA1ABC"])
        #expect(picked == [.init(callsign: "JA1ABC", frequencyHz: 14_030_000, mode: "CW", park: nil)])
    }

    /// The coach's list is the radio's whole list, whatever the Spots filters hide.
    @Test func aCoachChanceGoesTheWayOfAClickedSpot() async throws {
        let (m, worked, _) = try await model()
        var picked: [LogEntryModel.Pick] = [], heard: [BoardSpot] = []
        m.onPick = { picked.append($0) }
        m.onBoardRead = { heard = $0 }
        board.spots = [spot("JA1ABC", 14_030_120), spot("VK2ABC", 7_012_000)]
        m.band = "40m"
        let chances = DxCoach.spots(from: heard, worked: worked, cty: Self.reference.cty, home: StationIdentity())
        m.pick(try #require(chances.first { $0.dxCall == "JA1ABC" }))
        #expect(board.activated == ["JA1ABC"] && radio.tuned.isEmpty)
        #expect(picked == [.init(callsign: "JA1ABC", frequencyHz: 14_030_120, mode: "CW", park: nil)])
        board.spots = []
        m.pick(chances[0])
        #expect(board.activated.count == 1 && picked.count == 1, "a spot that is gone goes nowhere")
    }

    @Test func aHotSpotIsSaidOncePerSpot() async throws {
        try settings.update { $0.hotList = .init(enabled: true, speak: true, callsigns: ["3Y0K"], cooldownMinutes: 0) }
        let (m, _, _) = try await model()
        board.spots = [spot("3Y0K", 14_025_000)]
        #expect(m.rows.first?.hot == true)
        m.refresh()
        #expect(announcer.said == ["Hot spot. 3 Y 0 K. 14.025 CW"], "the same spot is not said again")
        board.spots = [BoardSpot(call: "3Y0K", frequencyHz: 14_025_000, mode: "CW", comment: "", spottedAt: at + 60)]
        #expect(announcer.said.count == 2, "a new spot of it is")
    }

    @Test func potaSpotsTuneTheRadioAndCarryThePark() async throws {
        let body = try DxFeedTests.fixture("pota-activator.json")
        let http = FakeHttpTransport { _ in HttpResponse(status: 200, body: body) }
        let (m, _, _) = try await model(feeds: DxFeeds(http: http, now: { Date() }))
        var picked: [LogEntryModel.Pick] = []
        m.onPick = { picked.append($0) }
        m.source = .pota
        #expect(try await LoggerTest.eventually { m.rows.count == 2 })
        let k = try #require(m.rows.first { $0.call == "K1ABC" })
        #expect(k.park == "US-0001" && k.parkName == "Acadia National Park")
        m.pick(k)
        #expect(radio.tuned.last?.hz == 14_062_000 && radio.tuned.last?.mode == "CWU" && board.activated.isEmpty)
        #expect(picked.last?.park == "US-0001")
        m.refreshPota()
        #expect(http.requests.count == 1, "POTA is asked at most once a minute")
        // Following the radio's band keeps the 20 m activator only.
        try settings.update { $0.spots.potaFollowBand = true }
        (radio.reading.connected, radio.reading.frequencyHz) = (true, 14_070_000)
        m.search = ""
        #expect(m.rows.map(\.call) == ["K1ABC"])
    }
}
