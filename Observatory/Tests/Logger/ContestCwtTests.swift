import Foundation
import Testing
@testable import Observatory

/// The CWops CWT, by the rules at https://cwops.org/cwops-tests/: name and member number (or state,
/// province or country prefix) both ways, a point a contact, each station once a band, and every
/// different call a multiplier once.
@MainActor
struct ContestCwtTests {
    private static let id = "cwops-cwt"
    private var seed: ContestDefinition { ContestFixture.seed(Self.id) }

    private static func exchange(_ name: String, _ nr: String) -> [String: String] { ["name": name, "exch1": nr] }

    private func started(name: String = "BRENT", nr: String = "OH") async throws -> ContestBench {
        let b = try ContestBench()
        var me = ContestMyExchange(name: name)
        me.sentFields = ["exch1": nr]
        try await b.service.start(Self.id, exchange: me)
        return b
    }

    @Test func theRules() {
        let d = seed
        #expect(d.name == "CWops CWT" && d.builtin && d.modes == ["CW"] && d.dupeRule == .perBand && d.serial == .none)
        #expect(d.bands == ["160M", "80M", "40M", "20M", "15M", "10M"])
        #expect(d.rcvdExchange.map(\.key) == ["name", "exch1"] && d.sentExchange.map(\.key) == ["name", "exch1"])
        #expect(d.rcvdExchange.allSatisfy(\.required) && d.multiplierRules == [ContestMultRule(source: .callsign)])
    }

    /// Whatever was sent is logged as it was sent: XX would be no state in a state field.
    @Test(arguments: ["7", "3284", "12345", "CT", "ON", "DL", "9A", "KH6", "3D2", "CWA", "XX", "CT?"])
    func anyExchangeIsAccepted(_ nr: String) async throws {
        #expect(ContestExchange.problem(Self.exchange("BOB", nr), fields: seed.rcvdExchange) == nil)
        let q = try await started().log("K1ABC", Self.exchange("BOB", nr))
        #expect(q.contest?.exchange == "BOB \(nr)" && q.contest?.rcvdState == nil && q.contest?.serialRcvd == nil && q.station?.state == nil)
    }

    /// Eight contacts that count and one duplicate, worked out by hand: six different calls.
    @Test func aHandWorkedScoreAndTheSameAfterReopening() async throws {
        let b = try await started()
        let log: [(band: String, call: String, nr: String, points: Int, mults: Int)] = [
            ("20m", "K1ABC", "7", 1, 1), ("20m", "W2DEF", "1234", 1, 1), ("20m", "DL1XYZ", "DL", 1, 1),
            ("20m", "K1ABC", "7", 0, 0), ("40m", "K1ABC", "7", 1, 0), ("40m", "N3GHI", "PA", 1, 1),
            ("40m", "W2DEF", "1234", 1, 0), ("15m", "VE3JKL", "ON", 1, 1),
            // A portable call is another call, as it is for the duplicate check.
            ("15m", "K1ABC/4", "7", 1, 1),
        ]
        for c in log {
            let q = try await b.log(c.call, band: c.band, Self.exchange("BOB", c.nr))
            #expect(q.contest?.qsoPoints == c.points && (q.contest?.mults?.count ?? 0) == c.mults, "\(c.call) \(c.band)")
        }
        let t = b.service.totals
        #expect((t.qsos, t.dupes, t.points, t.multipliers, t.score) == (8, 1, 8, 6, 48))
        #expect(t.multsBySource["Callsign"] == ["DL1XYZ", "K1ABC", "K1ABC/4", "N3GHI", "VE3JKL", "W2DEF"])

        let again = await b.reopened()
        #expect(again.totals == t && again.contacts == b.service.contacts)
        var stored = again.contacts
        #expect(ContestTally.rescore(&stored, again.definition!, me: again.session!.myExchange).changed.isEmpty)
    }

    @Test func aDupeIsByBand() async throws {
        let b = try await started()
        try await b.log("K1ABC", Self.exchange("BOB", "7"))
        #expect(b.service.check(.init(callsign: "k1abc", band: "20m", mode: "CW"))?.evaluation.isDupe == true)
        let other = try #require(b.service.check(.init(callsign: "K1ABC", band: "40m", mode: "CW")))
        #expect(!other.evaluation.isDupe && other.evaluation.points == 1 && !other.isNewMult)
        #expect(b.service.check(.init(callsign: "K2NEW", band: "40m", mode: "CW"))?.isNewMult == true)
    }

    /// A member number is neither a serial number nor a state, and RST, which CWT does not send,
    /// is still in the log for ADIF and QSL.
    @Test func whatIsStored() async throws {
        let b = try await started()
        let q = try await b.log("W1AW", Self.exchange("BOB", "1234"))
        #expect(q.contest?.rcvdFields == ["name": "BOB", "exch1": "1234"] && q.contest?.exchange == "BOB 1234")
        #expect(q.contest?.rcvdName == "BOB" && q.name == "BOB")
        #expect(q.contest?.serialRcvd == nil && q.contest?.serialSent == nil && q.contest?.rcvdState == nil && q.station?.state == nil)
        #expect(q.rstSent == "599" && q.rstRcvd == "599")

        let adif = AdifMapper.record(from: q)
        #expect(adif["SRX"] == nil && adif["STX"] == nil && adif["STATE"] == nil && adif["SRX_STRING"] == "BOB 1234")
        #expect(adif["RST_SENT"] == "599" && adif["RST_RCVD"] == "599" && adif["CONTEST_ID"] == Self.id)
        var issues: [AdifFieldIssue] = []
        #expect(try AdifMapper.qso(from: adif, issues: &issues).contest == q.contest)

        // A correction keeps the report.
        try await b.service.correct(q.id, callsign: "W1AW", received: Self.exchange("ROB", "CT"))
        let fixed = try #require(try await b.store.get(q.id))
        #expect(fixed.rstRcvd == "599" && fixed.contest?.exchange == "ROB CT" && fixed.contest?.rcvdState == nil && fixed.station?.state == nil)
    }

    @Test func otherContestsAreLoggedAsBefore() async throws {
        let b = try ContestBench()
        try await b.service.start("naqp-cw")
        #expect(try await b.log("K1ABC", ["name": "BOB", "state": "NH"]).rstRcvd == nil)
    }

    @Test func whatIsSentIsTypedOnce() async throws {
        let b = try await started(name: "Brent", nr: "1234")
        try await b.service.stop()
        let next = b.service.lastExchange()
        #expect(next.name == "Brent" && next.sentFields?["exch1"] == "1234")
        // The 10-10 number is another one.
        let tenTen = try #require(ContestFixture.seed("ten-ten").sentExchange.first { $0.key == "nr" })
        #expect(next[tenTen] == "")
    }

    @Test func messages() async throws {
        let b = try await started(name: "BRENT", nr: "OH")
        let radio = FakeRadio()
        radio.reading = RadioReading(connected: true, frequencyHz: 14_035_000, mode: "CWU", transmitting: false)
        let keyer = ContestEntryModelTests.FakeKeyer()
        let model = ContestEntryModel(service: b.service, radio: radio, keyer: keyer, pause: .zero)
        model.type(call: "K1ABC")
        for key in 1...3 { model.send(key: key) }
        model.isRunning = false
        for key in 1...3 { model.send(key: key) }
        #expect(keyer.sent == ["CQ CWT N9BC", "K1ABC BRENT OH", "TU N9BC", "N9BC", "TU BRENT OH", "TU"])

        try await b.service.start("cq-ww-cw")
        model.isRunning = true
        #expect(model.messages == ContestMessage.running && model.text(of: model.messages[0]) == "CQ TEST N9BC")
    }

    /// The last CWT contact knows the name a station gives here and its number, better than a later
    /// ragchew; the operator's call history file still wins.
    @Test func expectedFromTheLastCwtContact() async throws {
        let b = try await started()
        try await b.log("K1ABC", Self.exchange("BOB", "7"))
        b.clock.advance(3600)
        var ragchew = Qso(callsign: "K1ABC", qsoDate: b.clock.read(), timeOn: UtcTime.hhmmss(b.clock.read()), band: "20m", mode: "SSB")
        ragchew.name = "Robert"
        try await b.store.create(ragchew)
        #expect(await b.service.expected(from: "K1ABC") == ["name": "BOB", "exch1": "7"])

        // Worked only outside the CWT: the name is offered, and there is no number to offer.
        var other = ragchew
        (other.id, other.callsign, other.name) = (UUID().uuidString, "K2XYZ", "Ann")
        try await b.store.create(other)
        #expect(await b.service.expected(from: "K2XYZ") == ["name": "Ann"])

        try b.service.importCallHistory(Data("Call,Name\nK1ABC,BOBBY".utf8))
        #expect(await b.service.expected(from: "K1ABC") == ["name": "BOBBY", "exch1": "7"])
        // A file made for N1MM has the number too.
        try b.service.importCallHistory(Data("!!Order!!,Call,Name,Exch1,UserText\nK1ABC,BOBBY,3284,\nW2DEF,JIM,NJ,".utf8))
        #expect(await b.service.expected(from: "K1ABC") == ["name": "BOBBY", "exch1": "3284"])
        #expect(await b.service.expected(from: "W2DEF") == ["name": "JIM", "exch1": "NJ"])
    }

    /// In every other contest the newest contact is still the one that counts.
    @Test func otherContestsExpectAsBefore() async throws {
        let b = try ContestBench()
        try await b.service.start("naqp-cw")
        try await b.log("K1ABC", ["name": "BOB", "state": "NH"])
        b.clock.advance(3600)
        var ragchew = Qso(callsign: "K1ABC", qsoDate: b.clock.read(), timeOn: UtcTime.hhmmss(b.clock.read()), band: "20m", mode: "SSB")
        ragchew.name = "Robert"
        try await b.store.create(ragchew)
        #expect(await b.service.expected(from: "K1ABC") == ["name": "Robert"])
    }

    /// Four sessions a week need telling apart, and the next one must not go on with the last one's
    /// contacts, which would make every station a duplicate.
    @Test func eachWeeklySessionIsItsOwn() async throws {
        let b = try await started()
        let first = try #require(b.service.session)
        #expect(first.label == "CWops CWT 2026-11-28 0000Z")
        try await b.log("K1ABC", Self.exchange("BOB", "7"))
        #expect(!(await b.reopened().isStale))
        b.clock.advance(5 * 3600)
        let later = await b.reopened()
        #expect(later.isStale)
        later.resume()
        #expect(!later.isStale)

        try await b.service.start(Self.id)
        #expect(b.service.session?.label == "CWops CWT 2026-11-28 0501Z")
        #expect(b.service.check(.init(callsign: "K1ABC", band: "20m", mode: "CW"))?.isNewMult == true)

        // The others are held once a year and run for days.
        try await b.service.start("cq-ww-cw")
        #expect(b.service.session?.label == "CQ WW DX CW 2026")
        b.clock.advance(5 * 3600)
        #expect(!(await b.reopened().isStale))
    }

    /// Left open from one session to the next, the app asks as it would after a restart.
    @Test func aSessionGoesStaleWhileTheAppStaysOpen() async throws {
        let b = try await started()
        b.clock.advance(3600)
        #expect(!b.service.isStale, "an hour, not more")
        b.clock.advance(1)
        #expect(b.service.isStale)
        b.service.resume()
        #expect(!b.service.isStale)
        // Going on lasts another hour, and opening an earlier session does too.
        b.clock.advance(3601)
        #expect(b.service.isStale)
        try await b.service.stop()
        try await b.service.activate(b.service.sessions[0])
        #expect(!b.service.isStale)
        b.clock.advance(3601)
        #expect(b.service.isStale)
    }

    /// Dated by a clock that was ahead, or by a correction: it is no sign of work going on.
    @Test func aContactDatedAheadDoesNotKeepASessionGoing() async throws {
        let b = try await started()
        try await b.log("K1ABC", Self.exchange("BOB", "7"))
        var ahead = try await b.log("K2ABC", Self.exchange("BOB", "7"))
        ahead.qsoDate += 24 * 3600
        try await b.store.update(ahead)
        #expect(try await LoggerTest.eventually { b.service.contacts.contains { $0.qsoDate > b.clock.now } })
        #expect(!b.service.isIdle && !b.service.isStale)
        b.clock.advance(3601)
        #expect(b.service.isIdle && b.service.isStale)
    }

    /// Contacts 50 minutes apart are slow going, but never a reason to ask.
    @Test func aSessionBeingWorkedIsNeverInterrupted() async throws {
        let b = try await started()
        for i in 1...6 {
            b.clock.advance(50 * 60)
            #expect(!b.service.isStale)
            try await b.log("K\(i)ABC", Self.exchange("BOB", "7"))
        }
        #expect(b.service.contacts.count == 6)
    }

    @Test func aContactIsNotLoggedIntoAStaleSessionNorLost() async throws {
        let b = try await started()
        let radio = FakeRadio()
        radio.reading = RadioReading(connected: true, frequencyHz: 14_035_000, mode: "CWU", transmitting: false)
        let model = ContestEntryModel(service: b.service, radio: radio, pause: .zero)
        try await b.log("K1ABC", Self.exchange("BOB", "7"))
        b.clock.advance(6 * 3600)
        #expect(b.service.check(.init(callsign: "K1ABC", band: "20m", mode: "CW")) == nil)

        model.type(call: "K1ABC")
        for f in model.fields { model.type(f.key == "name" ? "BOB" : "7", in: f) }
        #expect(!(await model.submit()))
        #expect(model.problem?.hasPrefix("NOT saved: ") == true)
        #expect(try await b.store.count() == 1 && b.service.contacts.count == 1)
        #expect(model.call == "K1ABC" && model.received == Self.exchange("BOB", "7"))

        // A new session takes what was typed, and it is no duplicate there.
        try await b.service.stop()
        try await b.service.start(Self.id)
        #expect(await model.submit())
        #expect(b.service.totals.qsos == 1 && b.service.totals.dupes == 0 && b.service.contacts.count == 1)
    }

    @Test func goingOnTakesTheContactToo() async throws {
        let b = try await started()
        try await b.log("K1ABC", Self.exchange("BOB", "7"))
        b.clock.advance(6 * 3600)
        await #expect(throws: ContestError.self) { try await b.log("K2ABC", Self.exchange("ANN", "8")) }
        b.service.resume()
        #expect(b.service.check(.init(callsign: "K1ABC", band: "20m", mode: "CW"))?.evaluation.isDupe == true)
        try await b.log("K2ABC", Self.exchange("ANN", "8"))
        #expect(b.service.contacts.map(\.callsign) == ["K1ABC", "K2ABC"])
    }

    /// Time passing changes nothing a view can see, so the service has to look and tell.
    @Test func goingStaleIsSeenWithoutAnythingElseChanging() async throws {
        let b = try ContestBench()
        let service = ContestService(book: LogBook(store: b.store, now: b.clock.read), settings: b.settings, reference: ContestBench.reference,
                                     http: b.http, folder: nil, staleCheck: .milliseconds(5))
        try await service.start(Self.id)
        let told = Locked(false)
        withObservationTracking { _ = service.isStale } onChange: { told.withLock { $0 = true } }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!told.withLock { $0 }, "looking alone redraws nothing")
        b.clock.advance(3601)
        #expect(try await LoggerTest.eventually { told.withLock { $0 } })
        #expect(service.isStale && service.checkingSession == nil)
    }

    // MARK: Operating

    /// A CWT session opened early, and its entry form on the CW Console's keyer.
    private func operating() async throws -> (bench: ContestBench, model: ContestEntryModel, keyer: ContestEntryModelTests.FakeKeyer) {
        let b = try await started(), radio = FakeRadio(), keyer = ContestEntryModelTests.FakeKeyer()
        radio.reading = RadioReading(connected: true, frequencyHz: 14_035_000, mode: "CWU", transmitting: false)
        return (b, ContestEntryModel(service: b.service, radio: radio, keyer: keyer, pause: .zero), keyer)
    }

    /// Calling CQ and typing until the next session begins would put its contacts into this one.
    @Test func onlyAContactKeepsASessionGoing() async throws {
        let (b, model, _) = try await operating()
        try await b.log("K9OLD", Self.exchange("BOB", "7"))
        b.clock.advance(50 * 60)
        #expect(model.send(key: 1))
        model.type(call: "K1ABC")
        model.type("BOB", in: try #require(model.fields.first))
        b.clock.advance(11 * 60)
        #expect(b.service.isIdle && b.service.checkingSession == nil)
        #expect(!b.service.isStale, "not while a call is in the box")
        model.clear()
        #expect(b.service.isStale)
        model.goOn()
        #expect(!b.service.isIdle && !b.service.isStale)
        b.clock.advance(50 * 60)
        try await b.log("K1ABC", Self.exchange("BOB", "7"))
        b.clock.advance(50 * 60)
        #expect(!b.service.isIdle, "an hour since the last contact, not since Go on")
    }

    @Test func theQuestionWaitsForTheCallBoxAndTheMessage() async throws {
        let (b, model, keyer) = try await operating()
        model.type(call: "K1")
        b.clock.advance(2 * 3600)
        #expect(!b.service.isStale)
        keyer.isSending = true
        model.clear()
        #expect(!b.service.isStale, "its Stop button is on the entry card")
        keyer.isSending = false
        #expect(b.service.isStale)
    }

    /// What is typed after the hour brings nothing back: the session is last time's, so Return asks.
    @Test func returnIntoLastTimesSessionStillAsks() async throws {
        let (b, model, keyer) = try await operating()
        try await b.log("K9OLD", Self.exchange("BOB", "7"))
        model.type(call: "K1")
        b.clock.advance(6 * 3600)
        model.type(call: "K1ABC")
        for f in model.fields { model.type(f.key == "name" ? "BOB" : "7", in: f) }
        #expect(model.send(key: 2))
        keyer.isSending = true
        #expect(!b.service.isStale && model.check == nil, "and the call is not judged by last time's contacts")
        #expect(!(await model.submit()) && b.service.contacts.count == 1)
        #expect(!b.service.isStale, "the message ends first")
        keyer.isSending = false
        #expect(b.service.isStale && model.call == "K1ABC")
        model.goOn()
        #expect(!b.service.isStale && model.check?.isNewMult == true)
        #expect(await model.submit() && b.service.contacts.count == 2)
    }

    @Test func endingItFromTheQuestionKeepsWhatWasTyped() async throws {
        let (b, model, _) = try await operating()
        model.type(call: "K1ABC")
        for f in model.fields { model.type(f.key == "name" ? "BOB" : "7", in: f) }
        b.clock.advance(2 * 3600)
        #expect(!(await model.submit()) && b.service.isStale)
        try await model.endContest()
        #expect(b.service.session == nil && !b.service.isStale)
        #expect(model.call == "K1ABC" && model.received == Self.exchange("BOB", "7"))
    }

    @Test func nothingIsWatchedOnceItIsStale() async throws {
        let b = try ContestBench()
        let service = ContestService(book: LogBook(store: b.store, now: b.clock.read), settings: b.settings, reference: ContestBench.reference,
                                     http: b.http, folder: nil, staleCheck: .milliseconds(5))
        #expect(!service.isWatchingForIdle)
        try await service.start(Self.id)
        #expect(service.isWatchingForIdle)
        b.clock.advance(3601)
        #expect(try await LoggerTest.eventually { !service.isWatchingForIdle })
        #expect(service.isStale)
        service.resume()
        #expect(service.isWatchingForIdle)
        // And it is noticed again.
        b.clock.advance(3601)
        #expect(try await LoggerTest.eventually { !service.isWatchingForIdle })
        try await service.start("cq-ww-cw")
        #expect(!service.isWatchingForIdle)
    }

    /// A contest run for days asks only after a restart, and takes whatever is logged.
    @Test func otherContestsAreNotAskedAboutWhileOpen() async throws {
        let b = try ContestBench()
        try await b.service.start("cq-ww-cw")
        try await b.log("DL1ABC", ["zone": "14"])
        b.clock.advance(80 * 3600)
        #expect(!b.service.isStale)
        let later = await b.reopened()
        #expect(later.isStale && later.checkingSession == later.session?.id)
        #expect(later.check(.init(callsign: "DL1ABC", band: "20m", mode: "CW"))?.evaluation.isDupe == true)
        try await later.log(.init(callsign: "G3XYZ", band: "20m", mode: "CW", received: ["zone": "14"]))
        #expect(later.contacts.count == 2)
    }

    @Test func filesAndBroadcasts() async throws {
        let b = try await started(name: "BRENT", nr: "OH")
        let q = try await b.log("W1AW", Self.exchange("BOB", "1234"))
        let cabrillo = try await b.service.cabrillo(b.service.session!)
        #expect(cabrillo.name == "N9BC_cwops-cwt.cbr" && cabrillo.text.contains("CONTEST: CWOPS-CWT\n") && cabrillo.text.contains("CLAIMED-SCORE: 1\n"))
        let line = try #require(cabrillo.text.split(separator: "\n").first { $0.hasPrefix("QSO:") })
        #expect(line.split(separator: " ") == ["QSO:", "14030", "CW", "2026-11-28", "0001", "N9BC", "BRENT", "OH", "W1AW", "BOB", "1234"])

        // The number is not sent as a serial number.
        let contact = ContestN1mm.contactInfo(seed, q, myCall: "N9BC", operatorCall: nil, prefix: "K")
        #expect(contact.contains("<contestname>CWOPS-CWT</contestname>") && contact.contains("<name>BOB</name>"))
        #expect(contact.contains("<rcvnr></rcvnr>") && contact.contains("<sntnr></sntnr>") && contact.contains("<ismultiplier1>1</ismultiplier1>"))
        let score = ContestN1mm.dynamicResults(seed, b.service.totals, myCall: "N9BC", operatorCall: nil, now: b.clock.now)
        #expect(score.contains("<qsos>1</qsos><points>1</points><mults>1</mults><score>1</score>"))
    }

    /// A contact without its name leaves only a number, which must not come back as a serial.
    @Test func aNumberAloneIsNoSerialNumber() async throws {
        let q = try await started().log("W1AW", ["exch1": "1234"])
        let adif = AdifMapper.record(from: q)
        #expect(adif["SRX"] == nil && adif["SRX_STRING"] == "1234")
        var issues: [AdifFieldIssue] = []
        let back = try AdifMapper.qso(from: adif, issues: &issues)
        #expect(back.contest == q.contest && back.contest?.serialRcvd == nil)
    }

    @Test func multipliersShowAsACount() {
        let calls = (0..<200).map { "K\($0)AA" }
        let t = ContestMultTable(seed.multiplierRules[0], definition: seed, totals: ContestTotals(multsBySource: ["Callsign": calls]))
        #expect(t.title == "Different callsigns" && t.columns == [""] && t.count(in: "") == "200" && t.values(in: "").isEmpty)
    }

    @Test func aContestFileCanUseTheNewSourceAndAnUnknownOneStillFails() throws {
        let known = try JSONDecoder().decode(ContestMultRule.self, from: Data(#"{"source":"Callsign"}"#.utf8))
        #expect(known == ContestMultRule(source: .callsign))
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ContestMultRule.self, from: Data(#"{"source":"Moon"}"#.utf8)) }
    }

    /// A file from before the CWT reads as it did, and writes nothing new. A copy of the CWT keeps
    /// what makes it one.
    @Test func ownContestFiles() throws {
        let old = #"{"name":"Club Test","bands":["40M"],"modes":["CW"],"rcvdExchange":[{"key":"rst","type":"Rst"}],"multiplierRules":[{"source":"WpxPrefix"}]}"#
        let d = try JSONDecoder().decode(ContestDefinition.self, from: Data(old.utf8))
        #expect(d.cqWord == nil && d.assumesReport == nil && d.sessionHours == nil && d.multiplierRules == [ContestMultRule(source: .wpxPrefix)])
        let written = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any])
        #expect(Set(written.keys).isDisjoint(with: ["cqWord", "assumesReport", "sessionHours"]))

        let copy = try ContestCatalog(folder: nil).copy(of: Self.id, named: "Club Sprint")
        #expect(copy.cqWord == "CWT" && copy.assumesReport == true && copy.sessionHours == 1)
    }
}
