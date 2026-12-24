import Foundation
import Testing
@testable import Observatory

/// Ported from PskReporterControllerTests, plus the poll's limits and its place in "who hears me".
@Suite("PSK Reporter") @MainActor
struct PskReporterTests {
    nonisolated static let fixture = try! Data(contentsOf: DxFeedTests.folder.appending(path: "pskreporter.xml"))
    /// Just after the newest report in the recording.
    nonisolated static let now = Date(timeIntervalSince1970: 1_781_290_660)
    let settings = LoggerSettingsStore(url: nil)
    let clock = Locked(PskReporterTests.now)

    private func client(_ http: FakeHttpTransport) -> PskReporterClient {
        let clock = clock
        return PskReporterClient(http: http, settings: settings, now: { clock.withLock { $0 } })
    }

    @Test func readsEveryField() throws {
        let reports = PskReporter.parse(Self.fixture)
        #expect(reports.map(\.receiver) == ["K1RA-PI", "VE3ABC", "DL1XYZ"])
        let first = try #require(reports.first)
        #expect(first.receiverLocator == "FM18cr" && first.sender == "W1AW" && first.senderLocator == "EM65vi")
        #expect(first.frequencyHz == 14_075_745 && first.mode == "FT8" && first.snr == -18)
        #expect(first.time == Date(timeIntervalSince1970: 1_781_290_305))
    }

    /// SDRLoggerPlus drew a path, so it needed both grids. Who hears me needs only the receiver's.
    @Test func aReportWithoutTheReceiversGridIsSkipped() {
        let xml = """
            <receptionReports>
              <receptionReport receiverCallsign="A" receiverLocator="FN03" senderCallsign="W1AW" frequency="14074000" sNR="-5" />
              <receptionReport receiverCallsign="B" senderCallsign="W1AW" senderLocator="EM65" frequency="14074000" sNR="-5" />
              <receptionReport receiverCallsign="C" receiverLocator="not a grid" senderCallsign="W1AW" frequency="14074000" sNR="-5" />
            </receptionReports>
            """
        #expect(PskReporter.parse(Data(xml.utf8)).map(\.receiver) == ["A"])
    }

    @Test(arguments: ["", "   ", "not xml at all <<<", "<html><body>503 rate limited</body></html>",
                      "<!DOCTYPE r [<!ENTITY x SYSTEM \"file:///etc/passwd\">]><receptionReports><receptionReport receiverCallsign=\"&x;\" receiverLocator=\"FN03\"/></receptionReports>"])
    func badInputGivesNothing(_ text: String) {
        #expect(PskReporter.parse(Data(text.utf8)).isEmpty)
    }

    @Test(arguments: [(0, 5), (3, 5), (5, 5), (30, 30), (60, 60), (120, 60)])
    func theWindowIsClamped(_ input: Int, _ expected: Int) {
        #expect(PskReporter.clampWindow(input) == expected)
    }

    @Test func offByDefaultAndAsksNothing() async {
        let http = FakeHttpTransport(String(decoding: Self.fixture, as: UTF8.self))
        #expect(await client(http).poll(callsign: "W1AW") == .off)
        #expect(http.requests.isEmpty)
    }

    @Test func asksForTheCallOnlyWithAGenericName() async throws {
        try settings.update { $0.rbn.pskReporter = true }
        let http = FakeHttpTransport(String(decoding: Self.fixture, as: UTF8.self))
        guard case .reports(let r) = await client(http).poll(callsign: " w1aw ") else { Issue.record("no reports"); return }
        #expect(r.count == 3)
        let request = try #require(http.requests.first)
        let url = try #require(request.url)
        #expect(url.scheme == "https" && url.host() == "retrieve.pskreporter.info" && url.path() == "/query")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            == ["senderCallsign": "W1AW", "flowStartSeconds": "-900", "rronly": "1", "noactive": "1"])
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "LyraLogger/1.0")
        #expect(request.httpMethod ?? "GET" == "GET" && request.httpBody == nil)
    }

    @Test func atMostOneQueryEveryFiveMinutesEvenAfterAFailure() async throws {
        try settings.update { $0.rbn.pskReporter = true }
        let status = Locked(503)
        let http = FakeHttpTransport { _ in HttpResponse(status: status.withLock { $0 }, body: Self.fixture) }
        let c = client(http)
        guard case .failed = await c.poll(callsign: "W1AW") else { Issue.record("a 503 is a failure"); return }
        status.withLock { $0 = 200 }
        clock.withLock { $0 += 4 * 60 + 59 }
        #expect(await c.poll(callsign: "W1AW") == .waiting)
        #expect(await c.poll(callsign: "K1ABC") == .waiting, "one query at a time for the whole app, whatever the call")
        clock.withLock { $0 += 1 }
        guard case .reports = await c.poll(callsign: "W1AW") else { Issue.record("five minutes on it asks again"); return }
        #expect(http.requests.count == 2)
    }

    @Test func aHugeAnswerIsRefused() async throws {
        try settings.update { $0.rbn.pskReporter = true }
        let http = FakeHttpTransport { _ in HttpResponse(status: 200, body: Data(count: PskReporter.maxBytes + 1)) }
        guard case .failed = await client(http).poll(callsign: "W1AW") else { Issue.record("too big"); return }
    }

    @Test func noCallAsksNothing() async throws {
        try settings.update { $0.rbn.pskReporter = true }
        let http = FakeHttpTransport("")
        #expect(await client(http).poll(callsign: "  ") == .off)
        #expect(http.requests.isEmpty)
    }

    // MARK: Who hears me

    @Test func psksReportsJoinRbnsInWhoHearsMeAndReachTheCoach() async throws {
        try settings.update { $0.rbn.pskReporter = true }
        let http = FakeHttpTransport(String(decoding: Self.fixture, as: UTF8.self))
        let clock = clock
        var w3lpl = CallsignInfo(callsign: "W3LPL")
        (w3lpl.latitude, w3lpl.longitude) = (39, -77)
        let m = HeardMeModel(feed: RbnFeed(settings: settings, station: LoggerTest.station("W1AW")), lookup: FakeLookup(answers: ["W3LPL": w3lpl]),
                             psk: client(http), now: { clock.withLock { $0 } })
        m.myCall = { "W1AW" }
        m.home = { StationIdentity(callsign: "W1AW", grid: "FN31") }
        await m.add(RbnSpot(skimmer: "W3LPL-#", frequencyKhz: 14025, dxCall: "W1AW", mode: "CW", snr: 25, time: Self.now.addingTimeInterval(-30)))
        await m.pollPsk()
        #expect(m.reports.map(\.skimmer) == ["W3LPL-#", "DL1XYZ", "K1RA-PI", "VE3ABC"], "newest first, whatever the source")
        #expect(m.reports.map(\.source) == [.rbn, .pskReporter, .pskReporter, .pskReporter])
        let dl = try #require(m.reports.first { $0.skimmer == "DL1XYZ" })
        #expect(dl.band == "20m" && dl.mode == "FT8" && dl.snr == -11 && dl.place?.precise == true && dl.path != nil)
        #expect(m.bands == ["40m", "20m"])
        m.minutes = 5
        #expect(m.reports.map(\.skimmer) == ["W3LPL-#", "DL1XYZ"])

        #expect(DxCoach.receptions(m.located).map(\.source) == ["RBN", "PSK Reporter"])

        try settings.update { $0.rbn.pskReporter = false }
        clock.withLock { $0 += 1 }
        await m.pollPsk()
        #expect(m.reports.map(\.source) == [.rbn], "switching it off drops its reports")
    }

    @Test func aFailedPollKeepsTheLastReportsAndSaysWhy() async throws {
        try settings.update { $0.rbn.pskReporter = true }
        let status = Locked(200)
        let http = FakeHttpTransport { _ in HttpResponse(status: status.withLock { $0 }, body: Self.fixture) }
        let clock = clock
        let m = HeardMeModel(feed: RbnFeed(settings: settings, station: LoggerTest.station("W1AW")), lookup: FakeLookup(), psk: client(http),
                             now: { clock.withLock { $0 } })
        m.myCall = { "W1AW" }
        await m.pollPsk()
        #expect(m.reports.count == 3 && m.pskProblem == nil)
        status.withLock { $0 = 503 }
        clock.withLock { $0 += 300 }
        await m.pollPsk()
        #expect(m.pskProblem != nil && m.reports.count == 2, "kept, and the oldest has aged out of the window")
    }
}
