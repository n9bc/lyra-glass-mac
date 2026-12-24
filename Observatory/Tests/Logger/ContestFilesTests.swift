import Foundation
import Testing
@testable import Observatory

private typealias F = ContestFixture

/// Ported from ContestSerialsTests and ContestStaleSessionTests.
struct ContestSessionTests {
    @Test func oneSequenceForAllBands() {
        var s = ContestSession()
        let given = ["20m", "40m"].map { s.takeSerial(.allBand, band: $0) }
        #expect(given == [1, 2] && s.peekSerial(.allBand, band: "15m") == 3)
    }

    @Test func aSequenceForEachBand() {
        var s = ContestSession()
        let given = ["20m", "20m", "40m"].map { s.takeSerial(.perBand, band: $0) }
        #expect(given == [1, 2, 1] && s.peekSerial(.perBand, band: "20m") == 3)
    }

    @Test func noSerials() {
        var s = ContestSession()
        #expect(s.takeSerial(.none, band: "20m") == 0 && s.nextSerial == 1 && s.nextSerialPerBand.isEmpty)
    }

    @Test(arguments: [(1, "001"), (5, "005"), (42, "042"), (1234, "1234")])
    func serialText(n: Int, text: String) { #expect(ContestSession.serialText(n) == text) }

    @Test(arguments: [
        (-1.0, [], false), (-365 * 24.0, [], true), (-47.0, [-47.0, -1.0 / 3], false), (-168.0, [-168.0, -162.0], true),
        (-72 - 1.0 / 60, [], true), (-72 + 1.0 / 60, [], false),
        // Dated ahead, a contact is no sign of work; rounded to just after now, it is.
        (-100, [24], true), (-100, [-80, 24], true), (-100, [-1, 24], false), (-100, [0.0000001], false),
    ] as [(Double, [Double], Bool)])
    func stale(started: Double, contacts: [Double], isStale: Bool) {
        let now = UtcTime.make(2026, 7, 17, 12)
        func at(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }
        #expect(ContestSession.isStale(startedAt: at(started), contacts: contacts.map(at), now: now) == isStale)
    }
}

/// Ported from ContestDefinitionServiceTests.
struct ContestCatalogTests {
    private let folder = LoggerTest.temporaryFolder().appending(path: "contests", directoryHint: .isDirectory)
    private static let sprint = ContestDefinition(name: "My Sprint", bands: ["20M", "40M"], modes: ["CW"],
                                                  rcvdExchange: [ContestField(key: "serial", label: "Nr", type: .serial)])

    @Test func theSeedsAreThereAndValid() {
        let all = ContestCatalog(folder: nil).all
        #expect(all.count == ContestSeeds.all.count && Set(all.map(\.id)).count == all.count)
        #expect(all.contains { $0.id == "cq-ww-cw" && $0.builtin } && all.contains { $0.id == "arrl-dx-cw" })
        for d in all { #expect(ContestCatalog.problems(d).isEmpty, "\(d.id)") }
    }

    @Test func savedAndDeleted() throws {
        var catalog = ContestCatalog(folder: folder)
        let saved = try catalog.save(Self.sprint)
        #expect(saved.id == "my-sprint" && !saved.builtin)
        let file = folder.appending(path: "my-sprint.json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(ContestCatalog(folder: folder)["my-sprint"] == saved)
        try catalog.delete("my-sprint")
        #expect(catalog["my-sprint"] == nil && !FileManager.default.fileExists(atPath: file.path))
    }

    @Test func builtInContestsStay() {
        var catalog = ContestCatalog(folder: nil)
        #expect(throws: ContestError("A built-in contest cannot be deleted.")) { try catalog.delete("cq-ww-cw") }
        var d = Self.sprint
        d.name = "CQ WW CW"
        #expect(throws: ContestError.self) { try catalog.save(d) }
    }

    @Test func anIdCannotLeaveTheFolder() throws {
        var catalog = ContestCatalog(folder: folder), d = Self.sprint
        d.id = "../../escape"
        #expect(try catalog.save(d).id == "escape")
    }

    @Test func aContestNeedsAnExchange() {
        #expect(ContestCatalog.problems(ContestDefinition(name: "X", bands: ["20M"], modes: ["CW"])) == ["It needs at least one received field."])
    }

    @Test func copyingABuiltIn() throws {
        let copy = try ContestCatalog(folder: nil).copy(of: "cq-ww-cw", named: "My WW")
        #expect(copy.id == "my-ww" && copy.name == "My WW" && !copy.builtin && !copy.rcvdExchange.isEmpty)
    }

    @Test func aFileMayLeaveOutDefaultsAndABadOneIsReported() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"name":"Club Test","bands":["40M"],"modes":["CW"],"rcvdExchange":[{"key":"rst","type":"Rst"}]}"#.utf8)
            .write(to: folder.appending(path: "club.json"))
        try Data("not json".utf8).write(to: folder.appending(path: "broken.json"))
        let catalog = ContestCatalog(folder: folder)
        #expect(catalog["club"]?.dupeRule == .perBandMode && catalog["club"]?.qsoPoints.default == 1)
        #expect(catalog.unreadable == ["broken.json"])
    }

    @Test func everySeedSurvivesAFile() throws {
        for d in ContestSeeds.all { #expect(try JSONDecoder().decode(ContestDefinition.self, from: JSONEncoder().encode(d)) == d) }
    }
}

/// Ported from CallHistoryParseTests. The known-call list is tested with the reference data.
struct CallHistoryTests {
    @Test func columnsBecomeFields() {
        let h = CallHistory(text: "# my call history\nCall,Name,State,CQZ,Grid\nK1ABC,John,NH,5,FN43\r\nn8sdr,Rick,OH,4,EN81")
        #expect(h["K1ABC"] == ["name": "John", "state": "NH", "zone": "5", "grid": "FN43"])
        #expect(h["N8SDR"]?["name"] == "Rick" && h.count == 2)
    }

    @Test func theOrderColumnIsSkipped() {
        #expect(CallHistory(text: "!!Order!!,Call,Name,State\n1,K1ABC,John,NH")["k1abc"] == ["name": "John", "state": "NH"])
    }

    @Test func blankValuesAreLeftOut() {
        #expect(CallHistory(text: "Call,Name,State\nK1ABC,,NH")["K1ABC"] == ["state": "NH"])
    }
}

/// Ported from CabrilloExporterTests and CabrilloExchangeWiringTests.
struct ContestCabrilloTests {
    private static func wpx(_ call: String, _ sent: String, _ rcvd: String) -> Qso {
        qso(call, contest: ContestInfo(serialSent: sent, serialRcvd: rcvd)) { ($0.dxcc, $0.continent) = (230, "EU") }
    }
    private static func qso(_ call: String, contest: ContestInfo, _ setup: (inout Qso) -> Void = { _ in }) -> Qso {
        LoggerTest.qso(call, mode: "CW", date: UtcTime.make(2026, 5, 30, 12, 1, 30), timeOn: "120130") {
            $0.frequency = 14042
            ($0.rstSent, $0.rstRcvd, $0.contest) = ("599", "599", contest)
            setup(&$0)
        }
    }
    private static let american = ContestSession(myExchange: .init(dxcc: 291, continent: "NA", power: "LOW"))
    private static func log(_ id: String, as session: ContestSession = american, _ contacts: [Qso],
                            call: String = "N9BC", grid: String? = nil) -> [String] {
        ContestCabrillo.log(id == "oh-qp" ? F.ohioParty : F.seed(id), session: session, contacts: contacts, callsign: call, grid: grid)
            .components(separatedBy: "\n")
    }
    private static func tokens(_ lines: [String]) -> [String] {
        lines.first { $0.hasPrefix("QSO:") }?.split(separator: " ").map(String.init) ?? []
    }

    @Test func headerAndTrailer() {
        let lines = Self.log("cq-wpx-cw", [Self.wpx("DL1ABC", "001", "025")], grid: "EN61")
        #expect(lines.first == "START-OF-LOG: 3.0" && lines.suffix(2) == ["END-OF-LOG:", ""])
        for l in ["CONTEST: CQ-WPX-CW", "CALLSIGN: N9BC", "CATEGORY-MODE: CW", "CATEGORY-POWER: LOW", "GRID-LOCATOR: EN61",
                  "CATEGORY-OPERATOR: SINGLE-OP", "OPERATORS: N9BC"] {
            #expect(lines.contains(l))
        }
    }

    @Test func contactLine() {
        #expect(Self.tokens(Self.log("cq-wpx-cw", [Self.wpx("DL1ABC", "001", "025")]))
            == ["QSO:", "14042", "CW", "2026-05-30", "1201", "N9BC", "599", "001", "DL1ABC", "599", "025"])
    }

    @Test func theClaimedScoreIsTheTallys() {
        #expect(Self.log("cq-wpx-cw", [Self.wpx("DL1ABC", "001", "010"), Self.wpx("G3XYZ", "002", "011")]).contains("CLAIMED-SCORE: 12"))
    }

    @Test func aMissingFrequencyIsTheBands() {
        var q = Self.wpx("DL1ABC", "001", "025")
        q.frequency = nil
        #expect(Self.tokens(Self.log("cq-wpx-cw", [q]))[1] == "14030")
    }

    @Test func eachSideSendsItsOwn() {
        let q = [Self.qso("W8XYZ", contest: ContestInfo(rcvdState: "GEAU"))]
        let ohio = ContestSession(myExchange: .init(state: "OH", county: "CUYA"), role: .inArea)
        #expect(Self.tokens(Self.log("oh-qp", as: ohio, q))[6...8] == ["599", "CUYA", "W8XYZ"])
        let texas = ContestSession(myExchange: .init(state: "TX"), role: .outArea)
        #expect(Self.tokens(Self.log("oh-qp", as: texas, q))[7] == "TX")
    }

    @Test func aPowerClassIsSentAsWatts() {
        let s = ContestSession(myExchange: .init(dxcc: 230, continent: "EU", power: "LOW"), role: .dx)
        let lines = Self.log("arrl-dx-cw", as: s, [Self.qso("N9BC", contest: ContestInfo(rcvdState: "OH"))], call: "DL1ABC")
        #expect(Self.tokens(lines)[7] == "100" && lines.contains("CATEGORY-POWER: LOW"))
    }

    @Test func cq160DxSendsItsZone() {
        let s = ContestSession(myExchange: .init(country: "Germany", continent: "EU", cqZone: 14), role: .dx)
        let q = Self.qso("W1AW", contest: ContestInfo(rcvdState: "CT")) { ($0.country, $0.continent, $0.frequency) = ("United States", "NA", 1830) }
        #expect(Self.tokens(Self.log("cq-160-cw", as: s, [q], call: "DL1ABC"))[6...] == ["599", "14", "W1AW", "599", "CT"])
    }

    /// Every required field a contest sends must be one the operator can enter. Each value goes in
    /// the way the form puts it there, so a field without a place to live shows up blank.
    @Test func everyRequiredFieldCanBeSent() {
        let q = LoggerTest.qso { $0.contest = ContestInfo(serialSent: "001") }
        for d in ContestSeeds.all {
            for role in [ContestRole.all, .inArea, .outArea, .dx] {
                var me = ContestMyExchange()
                for f in d.sentFields(as: role) { me[f] = "5" }
                for f in d.sentFields(as: role) where f.required {
                    #expect(ContestCabrillo.sent(f, me: me, q).nonBlank != nil, "\(d.id) \(role) \(f.key)")
                }
            }
        }
    }
}

/// Ported from N1mmXmlBuilderTests.
struct ContestN1mmTests {
    private static func values(_ xml: String) throws -> (name: String, [String: String]) {
        let root = try #require(try XMLDocument(xmlString: xml).rootElement())
        return (root.name!, Dictionary(uniqueKeysWithValues: (root.children ?? []).map { ($0.name!, $0.stringValue ?? "") }))
    }

    @Test func contact() throws {
        let q = LoggerTest.qso("DL1ABC", mode: "CW", date: UtcTime.make(2026, 5, 30, 12, 1, 30), timeOn: "120130") {
            ($0.frequency, $0.rstSent, $0.rstRcvd, $0.continent) = (14042, "599", "599", "EU")
            $0.contest = ContestInfo(rcvdZone: "14", rcvdName: "A & <B>\u{1}", qsoPoints: 3, mults: ["CqZone:14@20m"])
        }
        let (name, v) = try Self.values(ContestN1mm.contactInfo(F.seed("cq-ww-cw"), q, myCall: "n9bc", operatorCall: nil, prefix: "DL"))
        #expect(name == "contactinfo")
        let expected = ["contestname": "CQ-WW-CW", "mycall": "N9BC", "operator": "N9BC", "call": "DL1ABC", "band": "14",
                        "txfreq": "1404200", "mode": "CW", "zone": "14", "wpxprefix": "DL1", "points": "3", "ismultiplier1": "1",
                        "timestamp": "2026-05-30 12:01:30", "countryprefix": "DL", "name": "A & <B>"]
        for (key, value) in expected { #expect(v[key] == value, "\(key)") }
    }

    @Test func score() throws {
        let t = ContestTotals(qsos: 4, dupes: 1, points: 12, multipliers: 7, score: 84)
        let (name, v) = try Self.values(ContestN1mm.dynamicResults(F.seed("cq-ww-cw"), t, myCall: "N9BC", operatorCall: nil,
                                                                   now: UtcTime.make(2026, 5, 30, 12)))
        #expect(name == "dynamicresults")
        #expect(v == ["contest": "CQ-WW-CW", "call": "N9BC", "ops": "N9BC", "qsos": "4", "points": "12", "mults": "7", "score": "84",
                      "timestamp": "2026-05-30 12:00:00"])
    }

    @Test func messagesReachTheListener() async throws {
        let listener = try await UdpListener.start(port: 0, localOnly: true)
        let problem = await ContestBroadcast(http: FakeHttpTransport("")).udp(["<a/>", "<b/>"], host: "127.0.0.1", port: listener.port)
        #expect(problem == nil)
        var heard: [String] = []
        for await d in listener.datagrams {
            heard.append(String(decoding: d.data, as: UTF8.self))
            if heard.count == 2 { break }
        }
        #expect(heard == ["<a/>", "<b/>"])
    }

    @Test func scorePosting() async {
        let http = FakeHttpTransport("OK")
        #expect(await ContestBroadcast(http: http).post("<x/>", to: "https://scores.example/post/") == nil)
        #expect(http.requests.first?.httpMethod == "POST" && http.bodies == ["<x/>"])
        #expect(http.requests.first?.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/xml") == true)
        #expect(await ContestBroadcast(http: http).post("<x/>", to: "file:///etc/hosts") != nil && http.requests.count == 1)
        #expect(await ContestBroadcast(http: FakeHttpTransport(status: 500, "")).post("<x/>", to: "https://scores.example/")?.contains("500") == true)
    }
}
