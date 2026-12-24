import Foundation
import Testing
@testable import Observatory

/// A contest service over a log in memory.
@MainActor
struct ContestBench {
    let clock = TestClock(UtcTime.make(2026, 11, 28))
    let store: QsoStore
    let settings = LoggerSettingsStore(url: nil)
    let http = FakeHttpTransport("OK")
    let service: ContestService

    static let reference = try! ReferenceData.load(from: ReferenceData.bundledFolder)

    init(folder: URL? = nil) throws {
        store = try LoggerTest.store(now: clock.read)
        try settings.update { $0.station.callsign = "N9BC"; $0.station.grid = "EN61" }
        service = ContestService(book: LogBook(store: store, now: clock.read), settings: settings, reference: Self.reference,
                                 http: http, folder: folder)
    }

    /// Another program run over the same log.
    func reopened() async -> ContestService {
        let s = ContestService(book: LogBook(store: store, now: clock.read), settings: settings, reference: Self.reference, http: http, folder: nil)
        await s.load()
        return s
    }

    @discardableResult func log(_ call: String, band: String = "20m", mode: String = "CW", _ received: [String: String] = [:]) async throws -> Qso {
        clock.advance(60)
        return try await service.log(.init(callsign: call, band: band, mode: mode, frequencyKhz: nil, rstSent: "599", received: received))
    }
}

@MainActor
struct ContestServiceTests {
    /// A CQ WW CW log worked out by hand. From the USA: 0 points in the country, 2 within North
    /// America, 3 beyond. Countries and zones count once a band, and Sicily apart from Italy.
    static let recorded: [(band: String, call: String, zone: String, points: Int, mults: Int)] = [
        ("20m", "DL1ABC", "14", 3, 2), ("20m", "G3XYZ", "14", 3, 1), ("20m", "K1ABC", "5", 0, 2), ("20m", "VE3XYZ", "4", 2, 2),
        ("20m", "DL1ABC", "14", 0, 0), ("20m", "IT9ABC", "15", 3, 2), ("20m", "I2ABC", "15", 3, 1),
        ("40m", "DL1ABC", "14", 3, 2), ("40m", "JA1ABC", "25", 3, 2), ("40m", "XE1ABC", "6", 2, 2),
        ("15m", "PY2ABC", "11", 3, 2), ("15m", "VK2ABC", "30", 3, 2), ("15m", "K5XYZ", "4", 0, 2), ("15m", "W6ABC", "3", 0, 1),
    ]
    static let recordedTotals = (qsos: 13, dupes: 1, points: 28, multipliers: 23, score: 28 * 23)

    private func check(_ t: ContestTotals, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect((t.qsos, t.dupes, t.points, t.multipliers, t.score) == Self.recordedTotals, sourceLocation: sourceLocation)
    }

    @Test func aRecordedContestReplaysToItsScore() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        for c in Self.recorded {
            let q = try await b.log(c.call, band: c.band, ["rst": "599", "zone": c.zone])
            #expect(q.contest?.qsoPoints == c.points && (q.contest?.mults?.count ?? 0) == c.mults, "\(c.call) \(c.band)")
        }
        check(b.service.totals)
        // The same after a restart, which scores the log from the file.
        let again = await b.reopened()
        check(again.totals)
        #expect(again.contacts == b.service.contacts && again.contacts.count == Self.recorded.count)
        // And scoring it all again finds nothing to change.
        var log = again.contacts
        #expect(ContestTally.rescore(&log, again.definition!, me: again.session!.myExchange).changed.isEmpty)
        let cabrillo = try await b.service.cabrillo(b.service.session!)
        #expect(cabrillo.name == "N9BC_cq-ww-cw.cbr" && cabrillo.text.contains("CLAIMED-SCORE: 644\n"))
        #expect(cabrillo.text.components(separatedBy: "\nQSO: ").count - 1 == Self.recorded.count)
        #expect(cabrillo.text.contains("QSO: 14030 CW 2026-11-28 0001 N9BC          599    5      DL1ABC        599    14\n"))
    }

    // MARK: Sessions

    @Test func startingFillsInWhereTheOperatorIs() async throws {
        let b = try ContestBench()
        try await b.service.start("arrl-dx-cw")
        let s = try #require(b.service.session)
        #expect(s.label == "ARRL DX CW 2026" && s.callsign == "N9BC" && s.role == .inArea)
        #expect(s.myExchange.country == "United States" && s.myExchange.cqZone == 5 && s.myExchange.continent == "NA")
        try await b.service.start("arrl-dx-cw", callsign: "dl1abc")
        #expect(b.service.session?.role == .dx && b.service.sessions.filter(\.active).count == 1)
    }

    @Test func aCallIsNeeded() async throws {
        let b = try ContestBench()
        try b.settings.update { $0.station.callsign = "" }
        await #expect(throws: ContestError("Enter the callsign you are using.")) { try await b.service.start("cq-ww-cw") }
        await #expect(throws: ContestError("No contest is running.")) { try await b.log("DL1ABC") }
    }

    @Test func stoppingAndGoingBack() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        try await b.log("DL1ABC", ["zone": "14"])
        let first = try #require(b.service.session)
        try await b.service.stop()
        #expect(b.service.session == nil && b.service.contacts.isEmpty && b.service.sessions.first?.endedAt != nil)
        #expect(await b.reopened().session == nil)
        try await b.service.activate(b.service.sessions[0])
        #expect(b.service.session?.id == first.id && b.service.totals.qsos == 1)
        try await b.service.delete(first)
        #expect(b.service.session == nil && b.service.sessions.isEmpty)
        #expect(try await b.store.count() == 1)
    }

    @Test func aStaleSessionAsksFirst() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        b.clock.advance(73 * 3600)
        #expect(!b.service.isStale)
        let later = await b.reopened()
        #expect(later.isStale)
        later.resume()
        #expect(!later.isStale)
    }

    // MARK: Logging

    @Test func serialsGoOnAfterADuplicateAndARestart() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-wpx-cw")
        #expect(try await b.log("DL1ABC", ["serial": "12"]).contest?.serialSent == "001")
        let dupe = try await b.log("DL1ABC", ["serial": "13"])
        #expect(dupe.contest?.serialSent == "002" && dupe.contest?.isDupe == true && dupe.contest?.qsoPoints == 0)
        #expect(await b.reopened().session?.nextSerial == 3)
    }

    /// A contest under the operator's own call is theirs; one under a club's call is not.
    @Test func anotherCallKeepsTheContactOutOfTheOperatorsOwn() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        let own = try await b.log("DL1ABC", ["zone": "14"])
        #expect(own.contest?.stationCallsign == nil && own.contest?.sessionId == b.service.session?.id && own.contest?.contestId == "cq-ww-cw")
        try await b.service.start("cq-ww-cw", callsign: "W9CLUB")
        let club = try await b.log("DL1ABC", ["zone": "14"])
        #expect(club.contest?.stationCallsign == "W9CLUB" && club.contest?.operator == "N9BC")
        #expect(!QsoOwnership.isPersonal(club, myCall: "N9BC") && QsoOwnership.isPersonal(own, myCall: "N9BC"))
    }

    @Test func aContactThatCannotBeSavedIsNotCounted() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        await b.store.close()
        await #expect(throws: (any Error).self) { try await b.log("DL1ABC", ["zone": "14"]) }
        #expect(b.service.totals.qsos == 0 && b.service.contacts.isEmpty)
    }

    // MARK: Corrections

    @Test func correctingAndDeletingScoreTheLogAgain() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        let first = try await b.log("DL1ABC", ["rst": "599", "zone": "14"])
        let second = try await b.log("DL1ABC", ["rst": "599", "zone": "14"])
        #expect(b.service.totals.dupes == 1)
        try await b.service.correct(first.id, callsign: "ja1abc", received: ["rst": "599", "zone": "25"])
        #expect((b.service.totals.qsos, b.service.totals.dupes, b.service.totals.multipliers) == (2, 0, 4))
        let fixed = try #require(try await b.store.get(first.id))
        #expect(fixed.callsign == "JA1ABC" && fixed.country == "Japan" && fixed.contest?.rcvdZone == "25")
        #expect(try await b.store.get(second.id)?.contest?.qsoPoints == 3)
        try await b.service.remove(first.id)
        #expect((b.service.totals.qsos, b.service.totals.multipliers) == (1, 2))
    }

    /// A state corrected away must not go on counting as a multiplier.
    @Test func aCorrectedCallLosesTheOldState() async throws {
        let b = try ContestBench()
        try await b.service.start("arrl-rtty-roundup")
        let q = try await b.log("W1AW", mode: "RTTY", ["rst": "599", "state": "CT"])
        try await b.service.correct(q.id, callsign: "DL1ABC", received: ["rst": "599", "state": "CT", "serial": "5"])
        #expect(b.service.totals.multsBySource == ["Dxcc": ["230"]])
    }

    @Test func aDeletionInLogHistoryCounts() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        let q = try await b.log("DL1ABC", ["zone": "14"])
        try await b.log("DL1ABC", ["zone": "14"])
        try await b.store.delete(q.id)
        #expect(try await LoggerTest.eventually { b.service.totals.qsos == 1 && b.service.totals.dupes == 0 })
    }

    @Test func changingTheExchangeScoresAgain() async throws {
        let b = try ContestBench()
        try await b.service.start("arrl-field-day")
        try await b.log("W1AW", ["class": "1D", "section": "CT"])
        #expect(b.service.totals.score == 2)
        var me = b.service.session!.myExchange
        me.power = "LOW"
        try await b.service.setExchange(me)
        #expect(b.service.totals.score == 4)
        #expect(await b.reopened().session?.myExchange.power == "LOW")
        // The next contest starts with it, and a cleared zone goes back to the country's.
        #expect(b.service.lastExchange().power == "LOW" && b.service.lastExchange().country == nil)
        me.cqZone = nil
        try await b.service.setExchange(me)
        #expect(b.service.session?.myExchange.cqZone == 5)
    }

    // MARK: Checks and prefill

    @Test func checkingACall() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        try await b.log("DL1ABC", ["zone": "14"])
        let dupe = try #require(b.service.check(.init(callsign: "dl1abc", band: "20m", mode: "CW")))
        #expect(dupe.evaluation.isDupe && !dupe.isNewMult && dupe.workedBands == ["20m"])
        #expect(b.service.check(.init(callsign: "DL1ABC", band: "15m", mode: "CW"))?.isNewMult == true)
        #expect(b.service.check(.init(callsign: "DL2XYZ", band: "20m", mode: "CW"))?.isNewMult == false)
    }

    @Test func expectedExchange() async throws {
        let b = try ContestBench()
        try await b.service.start("naqp-cw")
        try await b.log("K1ABC", ["name": "JOHN", "state": "NH"])
        #expect(await b.service.expected(from: "K1ABC") == ["name": "JOHN", "state": "NH"])
        try b.service.importCallHistory(Data("Call,Name,Grid\nK1ABC,JACK,FN42".utf8))
        // The file wins, the log fills the rest, and only what this contest sends is offered.
        #expect(await b.service.expected(from: "K1ABC") == ["name": "JACK", "state": "NH"])
        #expect(await b.service.expected(from: "K9ZZZ").isEmpty)
        #expect(throws: ContestError.self) { try b.service.importCallHistory(Data("no header".utf8)) }
        #expect(b.service.callHistory.count == 1)
    }

    @Test func callHistoryIsKept() throws {
        let folder = LoggerTest.temporaryFolder()
        try ContestBench(folder: folder).service.importCallHistory(Data("Call,Name\nK1ABC,JACK".utf8))
        #expect(try ContestBench(folder: folder).service.callHistory["K1ABC"] == ["name": "JACK"])
    }

    // MARK: Broadcasts

    @Test func nothingIsSentUnlessTurnedOn() async throws {
        let b = try ContestBench()
        #expect(!b.settings.current.contest.n1mmUdpEnabled && !b.settings.current.contest.onlineScoreEnabled)
        try await b.service.start("cq-ww-cw")
        try await b.log("DL1ABC", ["zone": "14"])
        #expect(b.http.requests.isEmpty && b.service.problem == nil)
    }

    @Test func contactsAndScoresAreSent() async throws {
        let b = try ContestBench(), listener = try await UdpListener.start(port: 0, localOnly: true)
        try b.settings.update {
            $0.contest.n1mmUdpEnabled = true
            $0.contest.n1mmUdpPort = listener.port
            $0.contest.onlineScoreEnabled = true
            $0.contest.onlineScoreUrl = "https://scores.example/post/"
        }
        try await b.service.start("cq-ww-cw")
        try await b.log("DL1ABC", ["zone": "14"])
        var heard: [String] = []
        for await d in listener.datagrams {
            heard.append(String(decoding: d.data, as: UTF8.self))
            if heard.count == 2 { break }
        }
        #expect(heard[0].contains("<call>DL1ABC</call>") && heard[0].contains("<countryprefix>DL</countryprefix>"))
        #expect(heard[1].contains("<score>6</score>"))
        #expect(try await LoggerTest.eventually { b.http.bodies == [heard[1]] })
    }

    @Test func aFailedPostIsReportedAndTheContactStays() async throws {
        let store = try LoggerTest.store(), settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.station.callsign = "N9BC"; $0.contest.onlineScoreEnabled = true }
        let service = ContestService(book: LogBook(store: store), settings: settings, reference: ContestBench.reference,
                                     http: FakeHttpTransport(status: 500, ""), folder: nil)
        try await service.start("cq-ww-cw")
        try await service.log(.init(callsign: "DL1ABC", band: "20m", mode: "CW", received: ["zone": "14"]))
        #expect(service.totals.qsos == 1)
        #expect(try await LoggerTest.eventually { service.problem?.contains("500") == true })
    }
}

/// Ported from the score and multiplier panels' tests, with the band map's rules.
struct ContestDisplayTests {
    private static let start = UtcTime.make(2026, 5, 30)

    @Test(arguments: [(0.0, "0:00"), (7, "0:07"), (247, "4:07"), (3847, "1:04:07"), (-5, "0:00")])
    func elapsed(seconds: Double, text: String) {
        #expect(ContestRates(times: [], qsos: 0, startedAt: Self.start, now: Self.start + seconds).elapsed == text)
    }

    @Test func rates() {
        // One contact a minute for two hours, the last one a minute ago.
        let times = (0..<120).map { Self.start + Double($0) * 60 }
        let r = ContestRates(times: times, qsos: 118, startedAt: Self.start, now: Self.start + 7200)
        #expect(r.lastHour == 60 && r.lastTen == 60 && r.average == 59)
        #expect(ContestRates(times: [Self.start], qsos: 1, startedAt: Self.start, now: Self.start + 20).average == 0)
    }

    @Test func neededZonesByBand() {
        let d = ContestFixture.seed("cq-ww-cw")
        let t = ContestMultTable(d.multiplierRules[1], definition: d, totals: ContestTotals(multsBySource: ["CqZone": ["14@20m", "5@20m", "14@40m"]]))
        #expect(t.columns == ["160m", "80m", "40m", "20m", "15m", "10m"] && t.values(in: "20m").count == 40)
        #expect(t.values(in: "20m").filter(\.worked).map(\.name) == ["5", "14"])
        #expect(t.count(in: "20m") == "2 of 40" && t.count(in: "15m") == "0 of 40")
    }

    @Test func multipliersByMode() {
        let d = ContestFixture.seed("arrl-10m"), totals = ContestTotals(multsBySource: ["State": ["OH+CW", "JAL+PH"], "Dxcc": ["230+CW"]])
        let states = ContestMultTable(d.multiplierRules[0], definition: d, totals: totals)
        #expect(states.columns == ["CW", "PH"] && states.count(in: "CW") == "1 of 64")
        // A Mexican state is on no list, and still shows as worked.
        #expect(states.values(in: "PH").filter(\.worked).map(\.name) == ["JAL"] && states.values(in: "PH").count == 65)
        let countries = ContestMultTable(d.multiplierRules[1], definition: d, totals: totals, countries: ["230": "Germany"])
        #expect(countries.count(in: "CW") == "1" && countries.values(in: "CW").map(\.name) == ["Germany"])
    }

    @Test func bandMap() {
        let now = Self.start + 3600
        func spot(_ call: String, _ khz: Int64, minutesAgo: Double) -> ContestSpot {
            ContestSpot(callsign: call, frequencyHz: khz * 1000, time: now - minutesAgo * 60)
        }
        let rows = ContestBandRow.rows(
            [spot("JA1ABC", 14_030, minutesAgo: 1), spot("dl1abc", 14_010, minutesAgo: 9), spot("DL1ABC", 14_012, minutesAgo: 3),
             spot("OLD", 14_001, minutesAgo: 15), spot("K1ABC", 7_010, minutesAgo: 1)], band: "20m", now: now
        ) { s in .init(evaluation: .init(isDupe: s.callsign == "DL1ABC", mults: s.callsign == "JA1ABC" ? ["CqZone:25@20m"] : [])) }
        #expect(rows.map(\.spot.callsign) == ["DL1ABC", "JA1ABC"] && rows[0].spot.frequencyHz == 14_012_000)
        #expect(rows.map(\.isDupe) == [true, false] && rows.map(\.isNewMult) == [false, true])
        #expect(rows[0].freshness == 0.8)
    }
}

@MainActor
struct ContestEntryModelTests {
    final class FakeKeyer: ContestKeyer {
        private(set) var sent: [String] = []
        let refusal: String? = nil
        var isSending = false
        func send(text: String, refusedBy: @escaping @MainActor () -> String?) { sent.append(text) }
        func stop() -> Bool { false }
    }

    let bench: ContestBench
    let radio = FakeRadio()
    let keyer = FakeKeyer()
    let model: ContestEntryModel

    init() throws {
        bench = try ContestBench()
        model = ContestEntryModel(service: bench.service, radio: radio, keyer: keyer, pause: .zero)
        radio.reading = RadioReading(connected: true, frequencyHz: 14_025_000, mode: "CWU", transmitting: false)
    }

    private func field(_ key: String) throws -> ContestField { try #require(model.fields.first { $0.key == key }) }

    @Test func loggingFromTheRadio() async throws {
        try await bench.service.start("cq-ww-cw")
        model.type(call: "dl1abc")
        #expect(model.call == "DL1ABC" && model.received == ["rst": "599"] && model.check?.isNewMult == true)
        model.type("14", in: try field("zone"))
        #expect(await model.submit())
        #expect(model.call.isEmpty && model.lastResult == "DL1ABC: 3 points, 2 new multipliers")
        let q = try #require(bench.service.contacts.first)
        #expect(q.band == "20m" && q.mode == "CW" && q.frequency == 14025 && q.rstSent == "599" && q.rstRcvd == "599")
        model.type(call: "DL1ABC")
        #expect(model.check?.evaluation.isDupe == true)
    }

    @Test func aSpotIsADupeOnlyInTheModeItWasWorkedIn() async throws {
        #expect(model.isDupe("DL1ABC", band: "10m", spotted: "CW") == nil, "no contest is running")
        try await bench.service.start("arrl-10m")
        radio.reading.frequencyHz = 28_025_000
        try await bench.log("DL1ABC", band: "10m", mode: "CW", ["rst": "599"])
        #expect(model.isDupe("DL1ABC", band: "10m", spotted: "CW") == true)
        #expect(model.isDupe("DL1ABC", band: "10m", spotted: "USB") == false)
        // Many cluster spots name no mode.
        #expect(model.isDupe("DL1ABC", band: "10m", spotted: "") == true)
        radio.reading.mode = "USB"
        #expect(model.isDupe("DL1ABC", band: "10m", spotted: "") == false)
    }

    @Test func aMissingFieldAsksOnce() async throws {
        try await bench.service.start("cq-ww-cw")
        model.type(call: "DL1ABC")
        #expect(await !model.submit() && model.problem?.contains("Zone") == true && bench.service.contacts.isEmpty)
        #expect(await model.submit() && bench.service.contacts.count == 1)
    }

    @Test func aWrongStateIsNotLogged() async throws {
        try await bench.service.start("naqp-cw")
        model.type(call: "K1ABC")
        model.type("XQ", in: try field("state"))
        #expect(await !model.submit())
        #expect(await !model.submit() && bench.service.contacts.isEmpty)
    }

    @Test func theBoxesFollowTheWorkedStation() async throws {
        try await bench.service.start("arrl-10m")
        #expect(model.fields.map(\.key) == ["rst", "state"])
        radio.reading.frequencyHz = 28_010_000
        model.type(call: "DL1ABC")
        #expect(model.fields.map(\.key) == ["rst", "serial"])
    }

    @Test func offTheContestsBands() async throws {
        try await bench.service.start("cq-ww-cw")
        radio.reading.frequencyHz = 10_110_000
        #expect(model.band == nil && model.radioWarning?.contains("band") == true)
        model.type(call: "DL1ABC")
        model.type("14", in: try field("zone"))
        #expect(await !model.submit() && bench.service.contacts.isEmpty)
        radio.reading.frequencyHz = 14_200_000
        radio.reading.mode = "USB"
        #expect(model.radioWarning?.contains("SSB") == true)
    }

    @Test func withoutARadioTheBandIsChosen() async throws {
        try await bench.service.start("arrl-field-day")
        radio.reading.connected = false
        (model.chosenBand, model.chosenMode) = ("40m", "SSB")
        #expect(model.band == "40m" && model.mode.mode == "SSB")
        model.type(call: "W1AW")
        model.type("1D", in: try field("class"))
        model.type("CT", in: try field("section"))
        #expect(await model.submit() && bench.service.contacts.first?.frequency == nil && bench.service.contacts.first?.band == "40m")
    }

    @Test func aLostRadioLeavesTheBandAndMode() async throws {
        try await bench.service.start("arrl-field-day")
        radio.reading.frequencyHz = 7_200_000
        radio.reading.mode = "LSB"
        model.radioChanged()
        radio.reading.connected = false
        #expect(model.band == "40m" && model.mode.mode == "SSB")
    }

    @Test func knownExchangesAreFilledInAndGoWithTheCall() async throws {
        try await bench.service.start("naqp-cw")
        try bench.service.importCallHistory(Data("Call,Name,State\nK1ABC,JOHN,NH".utf8))
        model.type(call: "K1ABC")
        #expect(try await LoggerTest.eventually { model.received == ["name": "JOHN", "state": "NH"] })
        model.type("MA", in: try field("state"))
        model.type(call: "K1AB")
        // What the operator typed stays.
        #expect(model.received == ["state": "MA"])
    }

    @Test func correctingAContact() async throws {
        try await bench.service.start("cq-ww-cw")
        let q = try await bench.log("DL1ABC", ["rst": "599", "zone": "15"])
        model.correct(q)
        #expect(model.call == "DL1ABC" && model.received == ["rst": "599", "zone": "15"] && model.check == nil)
        model.type("14", in: try field("zone"))
        #expect(await model.submit())
        #expect(model.correcting == nil && bench.service.contacts.count == 1 && bench.service.contacts[0].contest?.rcvdZone == "14")
        await model.remove(q)
        #expect(bench.service.contacts.isEmpty)
    }

    @Test func aSpotFillsTheCallAndTunes() async throws {
        try await bench.service.start("cq-ww-cw")
        model.take(ContestSpot(callsign: "JA1ABC", frequencyHz: 7_011_000, mode: "CW", time: bench.clock.now))
        #expect(model.call == "JA1ABC" && !model.isRunning && model.band == "40m")
        #expect(radio.tuned.first?.hz == 7_011_000 && radio.tuned.first?.mode == "CWU")
    }

    @Test func messageKeys() async throws {
        try await bench.service.start("cq-wpx-cw")
        model.type(call: "DL1ABC")
        model.send(key: 1)
        model.send(key: 2)
        model.isRunning = false
        model.send(key: 1)
        #expect(keyer.sent == ["CQ TEST N9BC", "DL1ABC 5NN 001", "N9BC"])
        #expect(!model.send(key: 12))
        model.keyer = nil
        #expect(!model.send(key: 1) && keyer.sent.count == 3)
    }

    @Test func suggestions() async throws {
        try await bench.service.start("cq-ww-cw")
        try await bench.log("DL1ABC", ["zone": "14"])
        await model.refreshSuggestions()
        model.type(call: "DL1AB")
        #expect(model.suggestions.first == .init(call: "DL1ABC", worked: true))
    }
}

struct ContestKnownCallsTests {
    static let calls = (0..<150).map { "K\($0 % 10)A\($0)" }
    static func site(etag: String = "a1", status: Int = 200, body: String = calls.joined(separator: "\n")) -> FakeHttpTransport {
        FakeHttpTransport { r in
            if r.url == ReferenceData.masterCallIndex {
                return HttpResponse(status: 200, body: Data(#"[{"name":"MASTER.DTA","size":1,"etag":"zz","modified":"2026-12-18T00:05:07.18Z"},{"name":"MASTER.SCP","size":2,"etag":"\#(etag)","modified":"2026-12-18T00:05:07.156794144Z"}]"#.utf8))
            }
            return HttpResponse(status: status, body: Data(body.utf8), headers: ["etag": "\"\(etag)\""])
        }
    }
    static let list = ReferenceData.masterCallFolder.appending(path: "MASTER.SCP")
    private func data(_ folder: URL) throws -> ReferenceData { try .load(from: ReferenceData.bundledFolder, userFolder: folder) }

    @Test func theFullListReplacesTheSeedAndIsKept() async throws {
        let folder = LoggerTest.temporaryFolder(), when = UtcTime.make(2026, 12, 23)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mine = try data(folder), http = Self.site()
        #expect(!mine.hasOwnMasterCalls)
        #expect(try await mine.updateMasterCalls(using: http, now: { when }) == 150 && mine.masterCalls == Self.calls.sorted())
        #expect(http.requests.map(\.url) == [ReferenceData.masterCallIndex, Self.list])
        let again = try data(folder)
        #expect(again.masterCalls == Self.calls.sorted() && again.hasOwnMasterCalls)
        #expect(again.masterCallsStatus.etag == "a1" && again.masterCallsStatus.checked == when)
        #expect(again.masterCallsStatus.published.map { UtcTime.components($0).day } == 18)
    }

    @Test func anUnchangedListIsNotDownloadedAgain() async throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await data(folder).updateMasterCalls(using: Self.site())
        let mine = try data(folder), same = Self.site(), newer = Self.site(etag: "b2", status: 304, body: "")
        #expect(try await mine.updateMasterCalls(using: same) == 150)
        #expect(same.requests.map(\.url) == [ReferenceData.masterCallIndex])
        #expect(try await mine.updateMasterCalls(using: newer) == 150)
        #expect(newer.requests.last?.value(forHTTPHeaderField: "If-None-Match") == "\"a1\"")
    }

    @Test func aBadAnswerKeepsTheListInUse() async throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mine = try data(folder)
        _ = try await mine.updateMasterCalls(using: Self.site())
        for bad in [Self.site(etag: "b2", body: "<html>Sign in</html>"), Self.site(etag: "b2", status: 503), FakeHttpTransport("<html>"), FakeHttpTransport(status: 500, "")] {
            await #expect(throws: ReferenceData.UpdateError.noCallList) { try await mine.updateMasterCalls(using: bad) }
        }
        #expect(mine.masterCalls.count == 150 && mine.masterCallsStatus.etag == "a1")
        #expect(try data(folder).masterCalls.count == 150)
    }

    @MainActor @Test func updatesByItselfOnceAMonth() async throws {
        let folder = LoggerTest.temporaryFolder(), clock = Locked(UtcTime.make(2026, 12, 23))
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = LoggerSettingsStore(url: nil), broken = Locked(true)
        let http = FakeHttpTransport { r in
            if broken.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
            return try await Self.site().send(r)
        }
        let m = KnownCallsModel(reference: try data(folder), http: http, settings: settings, now: { clock.withLock { $0 } })
        var changes = 0
        m.onChange = { changes += 1 }
        func pass(days: Double) { clock.withLock { $0 += days * 86_400 } }
        #expect(m.isDue && !m.isFull)
        await m.update()
        #expect(m.result?.good == false && !m.isDue, "a failure is not tried again the same day")
        pass(days: 1.1)
        broken.withLock { $0 = false }
        #expect(m.isDue)
        await m.update()
        #expect(m.result?.good == true && m.isFull && m.count == 150 && changes == 1 && !m.isDue)
        pass(days: 29)
        #expect(!m.isDue)
        pass(days: 2)
        #expect(m.isDue)
        try settings.update { $0.knownCalls.updates = false }
        #expect(!m.isDue, "it can be switched off")
        await m.update()
        #expect(changes == 1, "the same list is no news")
    }

    /// The real list is 50,000 calls and the log 22,000, and this runs at each letter typed.
    @Test func matchingIsQuickOnTheFullList() {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let known = (0..<72_000).map { "\(letters[$0 % 26])\($0 % 10)\(letters[$0 / 26 % 26])\(letters[$0 / 676 % 26])\(letters[$0 / 7919 % 26])" }
        let s = CallSuggester(worked: Array(known.prefix(22_000)), known: known)
        let took = ContinuousClock().measure { _ = s.matches("Q0QQ") }
        #expect(took < .milliseconds(250), "took \(took)")
    }
}
