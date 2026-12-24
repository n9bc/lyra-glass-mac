import Foundation
import Testing
@testable import Observatory

/// A stand-in for TQSL that the test writes itself: it saves its arguments and the file it was
/// given, prints a line, and exits with the code in `code`.
struct FakeTqsl {
    let folder = LoggerTest.temporaryFolder()
    var url: URL { folder.appending(path: "tqsl") }

    init(exitCode: Int32 = 0, script: String? = nil) throws {
        let body = script ?? """
        #!/bin/sh
        dir=$(dirname "$0")
        printf '%s\\n' "$@" > "$dir/args.txt"
        for a; do last=$a; done
        cp "$last" "$dir/sent.adi"
        echo "Signing contacts"
        echo "Final status: done"
        exit $(cat "$dir/code")
        """
        try Data(body.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        setExit(exitCode)
    }

    func setExit(_ code: Int32) { try? Data("\(code)".utf8).write(to: folder.appending(path: "code")) }
    var arguments: [String] { ((try? String(contentsOf: folder.appending(path: "args.txt"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var sent: String { (try? String(contentsOf: folder.appending(path: "sent.adi"), encoding: .utf8)) ?? "" }
}

/// Ported from LotwUploadEligibilityTests and LotwMarkSentSyncStateTests, with the TQSL run.
struct LotwTests {
    let f = QslFixture.allOn()
    let store: QsoStore
    let uploads = LoggerTest.temporaryFolder()

    init() throws { store = try LoggerTest.store() }

    func lotw(_ tqsl: FakeTqsl, http: any HttpTransport = FakeHttpTransport(status: 500, ""), limit: Duration = .seconds(20)) -> LotwService {
        f.set {
            $0.lotw.enabled = true
            $0.lotw.tqslPath = tqsl.url.path
        }
        return LotwService(account: f.account(http), store: store, tqsl: TqslRunner(timeLimit: limit), uploadsFolder: uploads)
    }

    private func sent(_ flag: String?) -> Qso { LoggerTest.qso { $0.qsl = QslStatus(lotw: .init(sent: flag)) } }

    // MARK: Which contacts

    @Test(arguments: ["Y", "y", " Y "]) func alreadySentIsNeverEligibleEvenWithTheOptIns(flag: String) {
        #expect(!LotwService.isEligible(sent(flag), includeIgnored: true, includeNotSent: true))
        #expect(!LotwService.isEligible(sent(flag)))
    }

    @Test(arguments: [nil, "", "R", "Q"] as [String?]) func notYetSentIsEligible(flag: String?) {
        #expect(LotwService.isEligible(sent(flag)))
    }

    @Test func ignoredAndNotSentAreOptInOnly() {
        #expect(!LotwService.isEligible(sent("I")) && LotwService.isEligible(sent("I"), includeIgnored: true))
        #expect(!LotwService.isEligible(sent("N")) && LotwService.isEligible(sent("N"), includeNotSent: true))
    }

    // MARK: Upload through TQSL

    @Test func tqslGetsAnArgumentListWithTheStationLocationAndAFile() throws {
        let file = URL(filePath: "/tmp/x y.adi")
        #expect(TqslRunner.uploadArguments(file: file, stationLocation: "Home QTH") == ["-d", "-q", "-l", "Home QTH", "-u", "/tmp/x y.adi"])
        #expect(TqslRunner.uploadArguments(file: file, stationLocation: " ") == ["-d", "-q", "-u", "/tmp/x y.adi"])
    }

    @Test func anUploadSignsWaitingPersonalContactsAndMarksThemSent() async throws {
        let tqsl = try FakeTqsl()
        f.set { $0.lotw.stationLocation = "Home" }
        let waiting = try await store.create(LoggerTest.qso("K1AA") { $0.qrzSyncStatus = .synced })
        let done = try await store.create(LoggerTest.qso("K2BB") { $0.qsl = QslStatus(lotw: .init(sent: "Y")) })
        let club = try await store.create(LoggerTest.qso("K3CC") { $0.contest = ContestInfo(stationCallsign: "W1CLUB") })
        let r = await lotw(tqsl).upload()
        #expect(r.ok && r.count == 1 && r.marked == 1 && r.exitCode == 0)
        #expect(r.message.contains("Final status: done"), "TQSL's own words are shown")
        #expect(tqsl.arguments.prefix(5) == ["-d", "-q", "-l", "Home", "-u"])
        #expect(tqsl.sent.contains("<CALL:4>K1AA") && !tqsl.sent.contains("K2BB") && !tqsl.sent.contains("K3CC"))
        #expect(tqsl.sent.contains("<STATION_CALLSIGN:4>N9BC"))
        let after = try #require(try await store.get(waiting.id))
        #expect(after.qsl?.lotw?.sent == "Y" && after.lotwSyncStatus == .synced && after.qslSync?.lotw?.status == .synced)
        #expect(after.qrzSyncStatus == .synced && after.updatedAt == waiting.updatedAt, "marking sent is not an edit, so QRZ is not queued again")
        #expect(try await store.get(done.id)?.qslSync == nil)
        #expect(try await store.get(club.id)?.qsl?.lotw?.sent == nil)
        #expect(f.settings.current.lotw.lastUploadAt != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: uploads.path).isEmpty, "the file goes once LoTW has it")
    }

    @Test func aChosenContactIsSentAgainEvenIfMarkedSent() async throws {
        let tqsl = try FakeTqsl()
        let q = try await store.create(LoggerTest.qso("K2BB") { $0.qsl = QslStatus(lotw: .init(sent: "Y")) })
        #expect(await lotw(tqsl).upload(ids: [q.id]).ok)
        #expect(tqsl.sent.contains("K2BB"))
    }

    @Test(arguments: [(Int32(0), true), (9, true), (8, true), (1, false), (2, false), (5, false), (11, false), (42, false)])
    func exitCodesDecide(code: Int32, ok: Bool) async throws {
        let tqsl = try FakeTqsl(exitCode: code)
        let q = try await store.create(LoggerTest.qso())
        let r = await lotw(tqsl).upload()
        #expect(r.ok == ok && r.exitCode == code)
        let e = try #require(try await store.get(q.id)?.qslSync?.lotw)
        #expect(e.status == (ok ? .synced : .notSynced))
        #expect(try await store.get(q.id)?.qsl?.lotw?.sent == (ok ? "Y" : nil))
        if !ok {
            #expect(e.failureKind == (code == 11 ? .temporary : .rejected), "only a connection problem is retried")
            #expect(r.message.contains("The file is kept at"))
            #expect(try FileManager.default.contentsOfDirectory(atPath: uploads.path).count == 1)
        }
    }

    /// The kept file is a copy of the operator's contacts: readable by them alone.
    @Test func aKeptFileIsTheOperatorsAlone() async throws {
        _ = try await store.create(LoggerTest.qso())
        #expect(await lotw(try FakeTqsl(exitCode: 1)).upload().ok == false)
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: uploads.path).first)
        let mode = try FileManager.default.attributesOfItem(atPath: uploads.appending(path: name).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aTqslThatHangsIsStoppedAtTheTimeLimit() async throws {
        let tqsl = try FakeTqsl(script: "#!/bin/sh\nexec sleep 30\n")
        let q = try await store.create(LoggerTest.qso())
        let started = ContinuousClock.now
        let r = await lotw(tqsl, limit: .milliseconds(300)).upload()
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(!r.ok && r.message.contains("did not finish in time"))
        #expect(try await store.get(q.id)?.qslSync?.lotw?.failureKind == .temporary)
    }

    @Test func aWrongProgramIsNeverRun() async throws {
        let folder = LoggerTest.temporaryFolder(), other = folder.appending(path: "Lyra")
        try Data("#!/bin/sh\ntouch \"$(dirname \"$0\")/ran\"\n".utf8).write(to: other)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: other.path)
        f.set { $0.lotw.tqslPath = other.path }
        _ = try await store.create(LoggerTest.qso())
        let s = LotwService(account: f.account(FakeHttpTransport(status: 500, "")), store: store, uploadsFolder: uploads)
        #expect(await !s.upload().ok)
        #expect(s.tqslProblem()?.contains("does not look like TQSL") == true)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "ran").path))
        f.set { $0.lotw.tqslPath = "/nonexistent/tqsl" }
        #expect(s.tqslProblem()?.contains("not at") == true)
    }

    @Test func theVersionTestRunsTqsl() async throws {
        let tqsl = try FakeTqsl(script: "#!/bin/sh\necho \"TQSL Version 2.7.5\" >&2\n")
        let v = await TqslRunner().version(tqsl: tqsl.url)
        #expect(v.ok && v.text == "TQSL Version 2.7.5")
    }

    @Test func noPasswordIsEverOnTqslsCommandLine() async throws {
        let tqsl = try FakeTqsl()
        _ = try await store.create(LoggerTest.qso())
        _ = await lotw(tqsl).upload()
        #expect(!tqsl.arguments.contains("-p"))
        #expect(!tqsl.arguments.contains { $0.contains("lotw-test-000") })
    }

    @Test func aFailedLotwUploadIsRetriedInOneBatchOnceDue() async throws {
        let tqsl = try FakeTqsl(exitCode: 11)
        let s = lotw(tqsl)
        let center = QslCenter(store: store, account: f.account(FakeHttpTransport(status: 500, "")), clubLogBlockFile: nil, lotwUploads: uploads)
        await center.setSpacing(.zero)
        let a = try await store.create(LoggerTest.qso("K1AA")), b = try await store.create(LoggerTest.qso("K2BB"))
        #expect(await !s.upload().ok)
        #expect(await center.retryPass() == 0, "not due yet")
        tqsl.setExit(0)
        f.clock.advance(5 * 60)
        #expect(await center.retryPass() == 2)
        #expect(try await store.get(a.id)?.qsl?.lotw?.sent == "Y")
        #expect(try await store.get(b.id)?.qsl?.lotw?.sent == "Y")
    }

    // MARK: Confirmations

    @Test func confirmationsAreDownloadedAndMerged() async throws {
        f.set { $0.lotw.username = "n9bc" }
        let q = try await store.create(LoggerTest.qso("K1AA", band: "20m", mode: "FT8", date: UtcTime.make(2026, 5, 2, 10, 30)))
        let report = "<PROGRAMID:4>LoTW<eoh><CALL:4>K1AA<BAND:3>20M<MODE:3>FT8<QSO_DATE:8>20260502<TIME_ON:6>103000<QSL_RCVD:1>Y<QSLRDATE:8>20260510<eor>"
        let http = FakeHttpTransport(status: 200, report)
        let r = try await lotw(try FakeTqsl(), http: http).downloadConfirmations()
        #expect(r.updated == 1)
        #expect(try await store.get(q.id)?.qsl?.lotw?.rcvd == "Y")
        let url = try #require(http.requests.first?.url)
        #expect(url.host() == "lotw.arrl.org" && url.query()?.contains("qso_qsl=yes") == true && url.query()?.contains("qso_qslsince") == false)
        #expect(f.settings.current.lotw.lastConfirmationSync == f.clock.now)
        // The next download asks only for what came in since.
        _ = try await lotw(try FakeTqsl(), http: http).downloadConfirmations()
        #expect(http.requests.last?.url?.query()?.contains("qso_qslsince=2026-11-30") == true)
    }

    @Test func aRefusedLotwLoginIsAnErrorNotZeroConfirmations() async throws {
        f.set { $0.lotw.username = "n9bc" }
        let http = FakeHttpTransport(status: 200, "<html>Username/password incorrect for lotw-test-000</html>")
        do {
            _ = try await lotw(try FakeTqsl(), http: http).downloadConfirmations()
            Issue.record("expected an error")
        } catch let e as QslError {
            #expect(e.message.contains("refused the login") && !e.message.contains("lotw-test-000"))
        }
        #expect(f.settings.current.lotw.lastConfirmationSync == nil)
    }
}

/// The automatic confirmation download. Ported from the ConfirmationSync service tests.
struct ConfirmationSyncTests {
    let f = QslFixture.allOn()
    let store: QsoStore
    let center: QslCenter
    let http: FakeHttpTransport

    init() throws {
        store = try LoggerTest.store()
        http = FakeHttpTransport { r in
            switch r.url?.host()?.lowercased() {
            case "logbook.qrz.com": .text("RESULT=OK&COUNT=1&ADIF=&lt;call:4&gt;K1AA&lt;band:3&gt;20m&lt;mode:3&gt;SSB&lt;qso_date:8&gt;20260502&lt;time_on:4&gt;1030&lt;app_qrzlog_status:1&gt;C&lt;app_qrzlog_logid:2&gt;11&lt;eor&gt;")
            case "lotw.arrl.org": .text("<eoh>")
            default: r.url?.path().contains("DownloadInBox") == true ? .text("<html>No new</html>") : .text("", status: 404)
            }
        }
        f.set { $0.lotw.username = "n9bc" }
        center = QslCenter(store: store, account: f.account(http), clubLogBlockFile: nil, lotwUploads: LoggerTest.temporaryFolder())
    }

    @Test func offMeansNoDownload() async {
        #expect(await center.confirmationTick().isEmpty)
        #expect(http.requests.isEmpty)
    }

    @Test func onStartupRunsAtTheFirstCheckThenWaitsForTheInterval() async {
        f.set { $0.confirmationSync.auto = true; $0.confirmationSync.intervalHours = 6 }
        #expect(await center.confirmationTick() == [.lotw, .eqsl, .qrz])
        f.clock.advance(5 * 3600)
        #expect(await center.confirmationTick().isEmpty)
        f.clock.advance(3600)
        #expect(await center.confirmationTick() == [.lotw, .eqsl, .qrz])
    }

    @Test func withoutOnStartupTheClockStartsAtTheFirstCheck() async {
        f.set { $0.confirmationSync.auto = true; $0.confirmationSync.onStartup = false; $0.confirmationSync.intervalHours = 0 }
        #expect(await center.confirmationTick().isEmpty)
        f.clock.advance(3600)
        #expect(await center.confirmationTick().count == 3, "an interval under an hour counts as one hour")
    }

    @Test func sourcesThatAreOffOrLackALoginAreSkipped() async throws {
        f.set { $0.confirmationSync.auto = true; $0.confirmationSync.eqsl = false }
        try f.secrets.write(.lotwPassword, "")
        #expect(await center.confirmationTick() == [.qrz])
    }

    @Test func qrzConfirmationsAreMergedAndResultsKept() async throws {
        let q = try await store.create(LoggerTest.qso("K1AA", band: "20m", mode: "SSB", date: UtcTime.make(2026, 5, 2, 10, 30)))
        let r = await center.syncConfirmations(.qrz)
        #expect(try r.get().updated == 1)
        #expect(try await store.get(q.id)?.qsl?.qrz?.rcvd == "Y")
        #expect(await center.lastConfirmation[.qrz]?.contains("1 newly confirmed") == true)
    }

    @Test func aFailedDownloadIsReportedNotThrown() async {
        try? f.secrets.write(.qrzApiKey, "")
        guard case .failure(let e) = await center.syncConfirmations(.qrz) else { Issue.record("expected a failure"); return }
        #expect(e.message.contains("API key"))
        #expect(await center.lastConfirmation[.qrz]?.contains("API key") == true)
    }

    @Test func anEmptyEqslInboxIsNotAnError() async throws {
        let r = await center.syncConfirmations(.eqsl)
        #expect(try r.get().records == 0)
        #expect(f.settings.current.eqsl.lastConfirmationSync == f.clock.now)
    }
}
