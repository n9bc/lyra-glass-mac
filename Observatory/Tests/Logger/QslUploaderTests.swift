import Foundation
import Testing
@testable import Observatory

private func contact(_ setup: (inout Qso) -> Void = { _ in }) -> Qso {
    LoggerTest.qso("K5XYZ", band: "20m", mode: "SSB", date: UtcTime.make(2026, 6, 11, 18, 30), timeOn: "1830") {
        $0.id = "1"
        $0.frequency = 14250
        $0.rstSent = "59"
        $0.rstRcvd = "57"
        $0.grid = "EM12"
        setup(&$0)
    }
}

private func clubLogError(_ code: String, _ message: String) -> String {
    #"{"error":{"code":"\#(code)","message":"\#(message)","details":null}}"#
}

/// Ported from ClubLogServiceTests (and QslBlockPersistenceTests for the stop kept in a file).
struct ClubLogUploaderTests {
    let f = QslFixture([.clubLogToken: "cl_abc123"])
    let replies = Locked<[HttpResponse]>([])
    let http: FakeHttpTransport

    init() {
        let replies = replies
        http = FakeHttpTransport { _ in
            replies.withLock { $0.isEmpty ? .text(#"{"status":"created","qsoid":12345}"#, status: 201) : $0.removeFirst() }
        }
        f.set {
            $0.clubLog.enabled = true
            $0.clubLog.callsign = "n9bc"
        }
    }

    func then(_ r: HttpResponse...) { replies.withLock { $0 += r } }
    func uploader(block: ClubLogBlockFile? = nil) -> ClubLogUploader { ClubLogUploader(account: f.account(http), blockFile: block) }

    @Test func theRecordHasTheContactAndEndsTheRecord() {
        let adif = QslAdif.record(contact(), fields: QslAdif.basic, stationCallsign: "N9BC")
        for part in ["<CALL:5>K5XYZ", "<STATION_CALLSIGN:4>N9BC", "<QSO_DATE:8>20260611", "<TIME_ON:6>183000", "<BAND:3>20M",
                     "<MODE:3>SSB", "<RST_SENT:2>59", "<GRIDSQUARE:4>EM12"] {
            #expect(adif.contains(part))
        }
        #expect(adif.hasSuffix("<EOR>"))
    }

    @Test func cwSidebandsGoAsCw() {
        #expect(QslAdif.record(contact { $0.mode = "CWU" }, fields: QslAdif.basic, stationCallsign: "N9BC").contains("<MODE:2>CW"))
    }

    @Test func offOrWithoutATokenSendsNothing() async {
        f.set { $0.clubLog.enabled = false }
        #expect(await uploader().upload(contact()).kind == .notConfigured)
        f.set { $0.clubLog.enabled = true }
        try? f.secrets.write(.clubLogToken, "")
        let r = await uploader().upload(contact())
        #expect(r.kind == .notConfigured)
        #expect(r.error?.contains("token") == true)
        #expect(http.requests.isEmpty)
    }

    @Test func postsJsonWithTheBearerTokenToTheQsoEndpoint() async throws {
        #expect(await uploader().upload(contact()).ok)
        let r = try #require(http.requests.first)
        #expect(http.requests.count == 1)
        #expect(r.httpMethod == "POST")
        #expect(r.url?.absoluteString == "https://clublog.org/api/v1/qso")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer cl_abc123")
        let json = try #require(try JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: String])
        #expect(json["call"] == "N9BC", "the call is sent in capitals")
        #expect(json["adif"]?.contains("<CALL:5>K5XYZ") == true)
        #expect(json["adif"]?.hasSuffix("<EOR>") == true)
    }

    @Test func fallsBackToTheStationCall() async {
        f.set {
            $0.clubLog.callsign = ""
            $0.station.callsign = "W8ABC"
        }
        _ = await uploader().upload(contact())
        #expect(http.bodies.first?.contains(#""call":"W8ABC""#) == true)
    }

    @Test(arguments: [(201, #"{"status":"created","qsoid":7}"#), (201, #"{"status":"created","qsoid":7,"warning":"Odd band"}"#),
                      (200, #"{"status":"duplicate","qsoid":7}"#), (200, #"{"status":"updated","qsoid":7}"#)])
    func createdDuplicateOrUpdatedIsSuccess(status: Int, body: String) async {
        then(.text(body, status: status))
        #expect(await uploader().upload(contact()).ok)
    }

    @Test func a401StopsEveryFurtherUpload() async {
        then(.text(clubLogError("unauthorized", "Token not recognised"), status: 401))
        let u = uploader()
        let r = await u.upload(contact())
        #expect(r.kind == .auth)
        #expect(r.error?.contains("Token not recognised") == true && r.error?.contains("stopped") == true)
        #expect(await u.isBlocked)
        // Club Log blocks addresses that keep sending refused requests: the next one is not sent.
        #expect(await u.upload(contact()).kind == .auth)
        #expect(http.requests.count == 1)
    }

    @Test func a403IsTheCallNotTheTokenAndAlsoStops() async {
        then(.text(clubLogError("forbidden", "N9BC is not on this account"), status: 403))
        let u = uploader()
        let r = await u.upload(contact())
        #expect(r.kind == .auth)
        #expect(r.error?.contains("N9BC isn't on the account") == true && r.error?.contains("N9BC is not on this account") == true)
        #expect(await u.isBlocked)
    }

    @Test func resetAllowsUploadsAgain() async {
        then(.text(clubLogError("unauthorized", "bad token"), status: 401))
        let u = uploader()
        _ = await u.upload(contact())
        await u.resetBlock()
        #expect(await u.upload(contact()).ok)
    }

    @Test func a422IsRejectedWithClubLogsReasonAndDoesNotStop() async {
        then(.text(clubLogError("invalid_qso", "Frequency is outside the band"), status: 422))
        let u = uploader()
        let r = await u.upload(contact())
        #expect(r.kind == .rejected)
        #expect(r.error?.contains("Frequency is outside the band") == true)
        #expect(await !u.isBlocked)
        #expect(await u.upload(contact()).ok)
    }

    @Test func a429HoldsUploadsUntilRetryAfter() async {
        then(.text(clubLogError("rate_limited", "Slow down"), status: 429, headers: ["retry-after": "90"]))
        let u = uploader()
        #expect(await u.upload(contact()).kind == .temporary)
        f.clock.advance(60)
        #expect(await u.upload(contact()).kind == .temporary)
        #expect(http.requests.count == 1, "nothing is sent inside the wait")
        f.clock.advance(31)
        #expect(await u.upload(contact()).ok)
        #expect(await !u.isBlocked, "a rate limit is not a login problem")
    }

    @Test func aServerErrorIsTemporaryAndDoesNotStop() async {
        then(.text("<html>bad gateway</html>", status: 502))
        let u = uploader()
        #expect(await u.upload(contact()).kind == .temporary)
        #expect(await !u.isBlocked)
    }

    @Test func aSuccessCodeWithAnUnreadableBodyIsRejectedNotRetried() async {
        then(.text("<html>maintenance</html>"))
        let r = await uploader().upload(contact())
        #expect(r.kind == .rejected)
        #expect(r.error?.contains("unexpected reply") == true)
    }

    @Test func aNetworkFailureIsTemporaryAndNeverQuotesTheToken() async {
        let http = FakeHttpTransport { _ in throw QslError("connection to cl_abc123 lost") }
        let r = await ClubLogUploader(account: f.account(http), blockFile: nil).upload(contact())
        #expect(r.kind == .temporary)
        #expect(r.error?.contains("cl_abc123") == false)
    }

    // MARK: Login test

    @Test func testWithoutATokenSaysWhereToGetOne() async {
        try? f.secrets.write(.clubLogToken, "")
        let r = await uploader().test()
        #expect(!r.ok)
        #expect(r.message.contains("Settings → API"))
        #expect(http.requests.isEmpty)
    }

    @Test func testRefusesACallClubLogCannotTakeInAPath() async {
        f.set { $0.clubLog.callsign = "N9BC?x=1" }
        #expect(await !uploader().test().ok)
        #expect(http.requests.isEmpty)
    }

    @Test func testChecksTokenThenCallReadOnlyAndClearsAStop() async {
        then(.text(clubLogError("unauthorized", "x"), status: 401))
        let u = uploader()
        _ = await u.upload(contact())
        #expect(await u.isBlocked)
        then(.text(#"{"call":"N9BC","dxcc":291}"#), .text(#"{"qsos":[]}"#))
        let r = await u.test()
        #expect(r.ok)
        #expect(r.message.contains("N9BC is on that account"))
        #expect(await !u.isBlocked)
        let tests = Array(http.requests.dropFirst())
        #expect(tests.allSatisfy { $0.httpMethod == "GET" }, "a test never writes")
        #expect(tests.map { $0.url?.absoluteString } == ["https://clublog.org/api/v1/dxcc/lookup?call=N9BC", "https://clublog.org/api/v1/logs/N9BC/qsos"])
        #expect(tests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer cl_abc123" })
    }

    @Test func aPortableCallKeepsItsSlashInThePath() async {
        f.set { $0.clubLog.callsign = "VP8/N9BC" }
        _ = await uploader().test()
        #expect(http.requests.last?.url?.path() == "/api/v1/logs/VP8/N9BC/qsos")
    }

    @Test func test401ExplainsTheTokenAndKeepsClubLogsWords() async {
        then(.text(clubLogError("unauthorized", "The token was not recognised"), status: 401))
        let r = await uploader().test()
        #expect(!r.ok)
        #expect(r.message.contains("HTTP 401") && r.message.contains("The token was not recognised") && r.message.contains("Settings → API"))
        #expect(http.requests.count == 1, "the call check is pointless once the token is refused")
    }

    @Test func test403OnTheLogSaysTheCallIsNotOnTheAccount() async {
        then(.text("{}"), .text(clubLogError("forbidden", "Callsign not on account"), status: 403))
        let r = await uploader().test()
        #expect(!r.ok)
        #expect(r.message.contains("N9BC isn't on the Club Log account") && r.message.contains("Callsign not on account"))
    }

    @Test func test404OnTheLogAcceptsTheTokenAndSaysThereIsNoLogYet() async {
        then(.text("{}"), .text(clubLogError("not_found", "No log for N9BC"), status: 404))
        let r = await uploader().test()
        #expect(r.ok)
        #expect(r.message.contains("accepted the token") && r.message.contains("no log for N9BC yet"))
    }

    @Test func theTypedValuesAreWhatGetsTested() async {
        let r = await uploader().test(token: " cl_draft ", callsign: "k1abc")
        #expect(r.ok)
        #expect(r.message.contains("K1ABC"))
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer cl_draft" })
        #expect(http.requests.first?.url?.query() == "call=K1ABC")
    }

    @Test func testNeverEchoesTheToken() async {
        then(.text(clubLogError("unauthorized", "Token cl_abc123 is revoked"), status: 401))
        #expect(await !uploader().test().message.contains("cl_abc123"))
    }

    // MARK: The stop survives a restart

    @Test func theStopIsKeptInAFileAndOutlivesARestart() async throws {
        let file = ClubLogBlockFile(url: LoggerTest.temporaryFolder().appending(path: "clublog-block.json"))
        then(.text(clubLogError("unauthorized", "x"), status: 401))
        let u = uploader(block: file)
        #expect(await u.upload(contact()).kind == .auth)
        #expect(file.load()?.reason.contains("401") == true)
        // The restart that used to re-arm uploads against a refused login.
        let again = uploader(block: file)
        #expect(await again.isBlocked)
        #expect(await again.upload(contact()).kind == .auth)
        #expect(http.requests.count == 1)
        await again.resetBlock()
        #expect(file.load() == nil)
        #expect(await !uploader(block: file).isBlocked)
    }

    @Test func aMissingOrDamagedFileIsNoStop() throws {
        let url = LoggerTest.temporaryFolder().appending(path: "clublog-block.json")
        #expect(ClubLogBlockFile(url: url).load() == nil)
        try Data("{ not json".utf8).write(to: url)
        #expect(ClubLogBlockFile(url: url).load() == nil, "failing closed would stop uploads for good over a cut-short file")
    }

    @Test func savingLeavesOnlyTheFile() throws {
        let folder = LoggerTest.temporaryFolder(), file = ClubLogBlockFile(url: folder.appending(path: "clublog-block.json"))
        try file.save(.init(blockedAt: UtcTime.make(2026, 1, 1), reason: "403 again"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["clublog-block.json"])
        #expect(file.load()?.reason == "403 again")
    }

    @Test func aStopThatCannotBeSavedIsReported() async throws {
        let folder = LoggerTest.temporaryFolder()
        // A folder where the file should be: it cannot be written.
        let url = folder.appending(path: "clublog-block.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        then(.text(clubLogError("unauthorized", "x"), status: 401))
        let u = uploader(block: ClubLogBlockFile(url: url))
        _ = await u.upload(contact())
        #expect(await u.isBlocked, "the stop still holds for this run")
        #expect(await u.blockNotSaved != nil)
    }
}

/// eQSL's answers. Ported from QslReviewFixTests (the eQSL part).
struct EqslUploaderTests {
    let f = QslFixture.allOn()

    func upload(_ status: Int, _ body: String) async -> QslUploadResult {
        await EqslUploader(account: f.account(FakeHttpTransport(status: status, body))).upload(contact())
    }

    @Test(arguments: [500, 503, 429]) func serverFaultsAreTemporary(status: Int) async {
        let r = await upload(status, "<html>down</html>")
        #expect(!r.ok)
        #expect(r.kind == .temporary)
    }

    @Test func otherClientErrorsAreRejected() async { #expect(await upload(400, "nope").kind == .rejected) }
    @Test func addedIsSuccess() async { #expect(await upload(200, "Result: 1 out of 1 records added").ok) }
    @Test func aDuplicateIsSuccess() async {
        #expect(await upload(200, "Result: 0 out of 1 records added<BR>Warning: Y=2026 M=06 D=11 K5XYZ Bad record: Duplicate").ok)
    }
    @Test func aBadLoginIsAuth() async { #expect(await upload(200, "Error: Bad Callsign/Password").kind == .auth) }
    @Test func anErrorIsRejectedAndNeverQuotesThePassword() async {
        let r = await upload(200, "ERROR: record refused for eq-test-000")
        #expect(r.kind == .rejected)
        #expect(r.error?.contains("eq-test-000") == false)
    }

    @Test func theFormCarriesTheLoginAndTheNickname() async throws {
        f.set { $0.eqsl.qthNickname = "Home" }
        let http = FakeHttpTransport(status: 200, "Result: 1 out of 1 records added")
        _ = await EqslUploader(account: f.account(http)).upload(contact())
        let form = try #require(http.requests.first?.form)
        #expect(form["EQSL_USER"] == "N9BC" && form["EQSL_PSWD"] == "eq-test-000" && form["EQSL_QTHNICKNAME"] == "Home")
        #expect(form["ADIFData"]?.contains("<APP_EQSL_QTH_NICKNAME:4>Home") == true)
        #expect(http.requests.first?.url?.query() == nil, "the password is never in the address of an upload")
    }

    @Test func theInboxIsFetchedThroughItsLinkAndANewerThanDateIsSent() async throws {
        let http = FakeHttpTransport { r in
            r.url?.path().hasSuffix("DownloadInBox.cfm") == true
                ? .text(#"<a href="/downloadedfiles/abc123.adi">here</a>"#) : .text("<EOH><CALL:4>K1AB<EOR>")
        }
        let adif = try await EqslUploader(account: f.account(http)).downloadInbox(since: UtcTime.make(2026, 3, 4, 5, 6))
        #expect(adif.contains("K1AB"))
        #expect(http.requests.first?.url?.query()?.contains("RcvdSince=202603040506") == true)
        #expect(http.requests.last?.url?.absoluteString == "https://www.eQSL.cc/downloadedfiles/abc123.adi")
    }

    @Test func aStrangeLinkIsNoCrashAndStaysOnEqsl() async {
        let http = FakeHttpTransport { r in
            r.url?.path().hasSuffix("DownloadInBox.cfm") == true ? .text(#"<a href="/downloadedfiles/a\b{|}.adi">here</a>"#) : .text("")
        }
        _ = try? await EqslUploader(account: f.account(http)).downloadInbox(since: nil)
        #expect(http.requests.allSatisfy { $0.url?.host() == "www.eQSL.cc" })
    }

    @Test func aRefusedInboxLoginSaysSo() async {
        let http = FakeHttpTransport(status: 200, "<html>Error: Bad password</html>")
        await #expect(throws: QslError.self) { try await EqslUploader(account: f.account(http)).downloadInbox(since: nil) }
    }
}

/// HRDLog's answers.
struct HrdLogUploaderTests {
    let f = QslFixture.allOn()
    func upload(_ status: Int, _ body: String) async -> QslUploadResult {
        await HrdLogUploader(account: f.account(FakeHttpTransport(status: status, body))).upload(contact())
    }

    @Test func any2xxIsAcceptedUnlessTheBodyRefuses() async {
        #expect(await upload(200, "<xml>inserted</xml>").ok)
        #expect(await upload(200, "Upload code not authorized").kind == .auth)
        #expect(await upload(200, "Invalid ADIF").kind == .rejected)
        #expect(await upload(503, "").kind == .temporary)
        #expect(await upload(404, "").kind == .rejected)
    }

    @Test func theFormCarriesTheCallAndCode() async throws {
        let http = FakeHttpTransport(status: 200, "OK")
        _ = await HrdLogUploader(account: f.account(http)).upload(contact())
        let form = try #require(http.requests.first?.form)
        #expect(form["Callsign"] == "N9BC" && form["Code"] == "hrd-test-000" && form["App"] == "Lyra")
    }

    @Test func offSendsNothing() async {
        f.set { $0.hrdLog.enabled = false }
        let http = FakeHttpTransport(status: 200, "OK")
        #expect(await HrdLogUploader(account: f.account(http)).upload(contact()).kind == .notConfigured)
        #expect(http.requests.isEmpty)
    }
}

/// The QRZ Logbook half of QrzServiceTests, and the upload and fetch rules.
struct QrzLogbookTests {
    let f = QslFixture.allOn()

    func logbook(_ http: any HttpTransport) throws -> QrzLogbook { QrzLogbook(account: f.account(http), store: try LoggerTest.store()) }

    @Test func insertPostsTheKeyAndTheContactWithFrequencyInMegahertz() async throws {
        let http = FakeHttpTransport(status: 200, "RESULT=OK&LOGID=12345&COUNT=1")
        let r = try await logbook(http).insert(contact { $0.frequency = 14250.5 })
        #expect(r == .init(result: .success, logId: "12345"))
        let req = try #require(http.requests.first)
        #expect(req.url?.absoluteString == "https://logbook.qrz.com/api" && req.httpMethod == "POST")
        #expect(req.form["KEY"] == "qrz-test-000" && req.form["ACTION"] == "INSERT")
        let freq = try #require(req.form["ADIF"]?.firstMatch(of: /<FREQ:\d+>([0-9.]+)/)?.output.1)
        #expect(Double(freq) == 14.2505)
    }

    @Test(arguments: [
        ("RESULT=OK&LOGID=1", 200, QslFailureKind.none),
        ("RESULT=REPLACE&LOGID=1", 200, .none),
        ("RESULT=FAIL&REASON=Unable to add QSO to database: duplicate", 200, .none),
        ("RESULT=FAIL&REASON=QSO already exists", 200, .none),
        ("RESULT=AUTH&REASON=invalid api key qrz-test-000", 200, .auth),
        ("RESULT=FAIL&REASON=missing call", 200, .rejected),
        ("<html>gateway</html>", 502, .temporary),
        ("RESULT=FAIL&REASON=busy", 503, .temporary),
        ("<html>maintenance</html>", 200, .temporary),
    ])
    func answersAreClassified(body: String, status: Int, kind: QslFailureKind) {
        let r = QrzLogbook.classify(.text(body, status: status), key: "qrz-test-000")
        #expect(r.result.kind == kind)
        #expect(r.result.ok == (kind == .none))
        #expect(r.result.error?.contains("qrz-test-000") != true, "the key is never quoted back")
    }

    @Test func onlyAnUploadThatWorkedMarksTheContactOnQrz() async throws {
        let store = try LoggerTest.store()
        f.set { $0.qrz.autoUpload = true }
        let q = try await store.create(contact())
        let bad = QrzLogbook(account: f.account(FakeHttpTransport(status: 200, "RESULT=FAIL&REASON=nope")), store: store)
        #expect(await bad.upload(q).kind == .rejected)
        #expect(try await store.get(q.id)?.qrzSyncStatus == .notSynced)
        let good = QrzLogbook(account: f.account(FakeHttpTransport(status: 200, "RESULT=OK&LOGID=777")), store: store)
        #expect(await good.upload(q).ok)
        let after = try #require(try await store.get(q.id))
        #expect(after.qrzSyncStatus == .synced && after.qrzLogId == "777")
    }

    @Test func uploadOnLogNeedsTheSwitchAndTheKey() async throws {
        let http = FakeHttpTransport(status: 200, "RESULT=OK")
        #expect(await (try logbook(http)).notConfiguredReason() != nil)
        f.set { $0.qrz.autoUpload = true }
        #expect(await (try logbook(http)).notConfiguredReason() == nil)
        try f.secrets.write(.qrzApiKey, "")
        #expect(await (try logbook(http)).notConfiguredReason() != nil)
    }

    private static func page(_ ids: [Int]) -> String {
        let records = ids.map { "&lt;call:4&gt;K\($0)AB&lt;app_qrzlog_logid:\("\($0)".count)&gt;\($0)&lt;eor&gt;\n" }.joined()
        return "RESULT=OK&COUNT=\(ids.count)&ADIF=" + records
    }

    @Test func fetchPagesAfterTheHighestLogIdAndDecodesTheAdif() async throws {
        let http = FakeHttpTransport { r in
            switch r.form["OPTION"] {
            case nil: .text(Self.page([101, 102]))
            case "AFTERLOGID:102": .text(Self.page([103]))
            default: .text("RESULT=OK&COUNT=0")
            }
        }
        let adif = try await logbook(http).fetch()
        #expect(adif.contains("<call:4>K101AB") && adif.contains("K103AB"))
        #expect(http.requests.map { $0.form["OPTION"] } == [nil, "AFTERLOGID:102", "AFTERLOGID:103"])
        #expect(http.requests.allSatisfy { $0.form["ACTION"] == "FETCH" })
    }

    @Test func fetchStopsAfterTwoHundredFiftyPages() async throws {
        let n = Locked(0)
        let http = FakeHttpTransport { _ in .text(Self.page([n.withLock { $0 += 1; return $0 }])) }
        _ = try await logbook(http).fetch()
        #expect(http.requests.count == QrzLogbook.maxPages)
    }

    @Test func aRefusedKeyIsAnErrorNotAnEmptyLogbook() async throws {
        let http = FakeHttpTransport(status: 200, "RESULT=AUTH&REASON=invalid api key")
        await #expect(throws: QslError.self) { try await logbook(http).fetch() }
        #expect(try await logbook(FakeHttpTransport(status: 200, "RESULT=OK&COUNT=0")).fetch() == "")
    }
}

/// Every uploader agrees on date, time and FREQ. Ported from UploaderUtcConsistencyTests and the
/// upload half of QsoFrequencyUnitTests.
struct QslAdifAgreementTests {
    static let services: [(String, [String])] = [("Club Log, eQSL, HRDLog", QslAdif.basic), ("QRZ", QslAdif.qrz), ("LoTW", QslAdif.lotw)]

    private static func freq(_ adif: String) -> String? { adif.firstMatch(of: /<FREQ:\d+>([^<\s]+)/).map { String($0.output.1) } }

    @Test func anEveningContactKeepsItsUtcDate() {
        let q = LoggerTest.qso("G0AMO", date: UtcTime.make(2026, 3, 10, 2, 30), timeOn: "0230")
        for (_, fields) in Self.services {
            let adif = QslAdif.record(q, fields: fields, stationCallsign: "N9BC")
            #expect(adif.contains("<QSO_DATE:8>20260310") && adif.contains("<TIME_ON:6>023000"))
        }
    }

    @Test(arguments: [(14074.0, "20m", 14.074), (50125.0, "6m", 50.125), (7268.0, "40m", 7.268), (474.0, "630m", 0.474), (144174.0, "2m", 144.174)])
    func frequencyGoesOutInMegahertz(khz: Double, band: String, mhz: Double) throws {
        let q = LoggerTest.qso(band: band) { $0.frequency = khz }
        let values = try Self.services.map { try #require(Self.freq(QslAdif.record(q, fields: $0.1, stationCallsign: "N9BC"))) }
        for v in values {
            #expect(abs((Double(v) ?? 0) - mhz) < 0.0000005)
            #expect(v.contains(".") && !v.contains(","))
        }
        #expect(Set(values).count == 1, "every service sends the same FREQ")
    }

    @Test func noFrequencyNoFreq() {
        for (_, fields) in Self.services {
            #expect(!QslAdif.record(LoggerTest.qso(), fields: fields, stationCallsign: "N9BC").contains("<FREQ:"))
        }
    }

    /// FREQ and BAND are the uplink (what was sent), FREQ_RX and BAND_RX the downlink.
    @Test func aSatelliteContactGivesLotwBothSidesAndTheSatellite() throws {
        var draft = QsoDraft(callsign: "K5XYZ", date: UtcTime.make(2026, 6, 1, 12))
        draft.satellite = .init(name: "rs-44", uplinkMhz: 145.965, downlinkMhz: 435.64, upMode: "LSB", downMode: "USB")
        let q = draft.qso()
        let adif = QslAdif.record(q, fields: QslAdif.lotw, stationCallsign: "N9BC")
        let r = AdifParser(Data((adif).utf8)).first { _ in true }
        let rec = try #require(r)
        #expect(rec["PROP_MODE"] == "SAT")
        #expect(rec["SAT_NAME"] == "RS-44")
        #expect(rec["BAND"] == "2M")
        #expect(Double(rec["FREQ"] ?? "") == 145.965)
        #expect(rec["BAND_RX"] == "70CM")
        #expect(Double(rec["FREQ_RX"] ?? "") == 435.64)
        #expect(rec["STATION_CALLSIGN"] == "N9BC")
    }
}

/// The confirmation rules the services feed. Ported from GridConfirmationRuleTests (the policy part).
struct QslConfirmationRuleTests {
    /// ADIF's V, "verified", is a confirmation already credited to an award.
    @Test func onlyYesAndVerifiedCount() {
        for flag in ["N", "R", "Q", "I", "", "yes"] {
            #expect(!ConfirmationPolicy.any(LoggerTest.qso { $0.qsl = QslStatus(rcvd: flag, lotw: .init(rcvd: flag), eqsl: .init(rcvd: flag), qrz: .init(rcvd: flag)) }))
        }
        #expect(ConfirmationPolicy.any(LoggerTest.qso { $0.qsl = QslStatus(lotw: .init(rcvd: "y")) }))
        #expect(ConfirmationPolicy.awardRules(LoggerTest.qso { $0.qsl = QslStatus(lotw: .init(rcvd: "V")) }))
    }

    @Test func lotwCountsOnlyLotw() {
        let eqslOnly = LoggerTest.qso { $0.qsl = QslStatus(eqsl: .init(rcvd: "Y"), qrz: .init(rcvd: "Y")) }
        #expect(!ConfirmationPolicy.lotw(eqslOnly) && !ConfirmationPolicy.awardRules(eqslOnly) && ConfirmationPolicy.any(eqslOnly))
    }
}
