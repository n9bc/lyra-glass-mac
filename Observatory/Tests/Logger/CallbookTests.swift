import Foundation
import Security
import Testing
@testable import Observatory

/// Ports QrzServiceParseTriStateTests, CallbookGapFillerTests and the lookup chain in LogHub.
@Suite("Callbook")
struct CallbookTests {
    static let reference = try! ReferenceData.load(from: ReferenceData.bundledFolder)

    static func qrzSession(key: String? = "k1", error: String? = nil) -> String {
        "<Session>\(key.map { "<Key>\($0)</Key>" } ?? "")\(error.map { "<Error>\($0)</Error>" } ?? "")</Session>"
    }
    static func qrz(_ inner: String) -> String {
        "<?xml version=\"1.0\"?><QRZDatabase version=\"1.36\" xmlns=\"http://xmldata.qrz.com\">\(inner)</QRZDatabase>"
    }
    static let w1aw = """
    <Callsign><call>W1AW</call><fname>Hiram</fname><name>MAXIM</name><addr1>225 Main St</addr1><addr2>Newington</addr2>\
    <state>CT</state><county>Hartford</county><country>United States</country><land>United States</land><grid>FN31pr</grid>\
    <lat>41.714775</lat><lon>-72.727260</lon><dxcc>291</dxcc><cqzone>5</cqzone><ituzone>8</ituzone><lotw>1</lotw><mqsl>0</mqsl>\
    <image>https://example.com/w1aw.jpg</image></Callsign>
    """
    static func hamqth(_ inner: String) -> String { "<?xml version=\"1.0\"?><HamQTH version=\"2.8\" xmlns=\"https://www.hamqth.com\">\(inner)</HamQTH>" }

    /// Answers each service from its own script, called with the fields sent.
    static func web(qrz: @escaping @Sendable ([String: String]) -> String = { _ in "" },
                    hamqth: @escaping @Sendable ([String: String]) -> String = { _ in "" }) -> FakeHttpTransport {
        FakeHttpTransport { r in
            let isQrz = r.url!.host() == "xmldata.qrz.com"
            let text = isQrz ? String(decoding: r.httpBody ?? Data(), as: UTF8.self) : r.url!.query() ?? ""
            var parts = URLComponents()
            parts.percentEncodedQuery = text
            let fields = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            return HttpResponse(status: 200, body: Data((isQrz ? qrz(fields) : hamqth(fields)).utf8))
        }
    }

    /// QRZ taking a moment to answer.
    static func slow(_ qrz: @escaping @Sendable ([String: String]) -> String) -> FakeHttpTransport {
        let web = web(qrz: qrz)
        return FakeHttpTransport { r in
            let answer = try await web.send(r)
            try await Task.sleep(for: .milliseconds(100))
            return answer
        }
    }

    static func callbook(_ http: any HttpTransport, qrz: Bool = true, username: String = "me", hamqth: Bool = false, patience: Duration = .seconds(6),
                         clock: TestClock = TestClock()) throws -> Callbook {
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.lookup = .init(qrzEnabled: qrz, qrzUsername: username, hamqthEnabled: hamqth, hamqthUsername: "me") }
        return Callbook(settings: settings, secrets: MemorySecretStore([.qrzPassword: "s3cret&1", .hamqthPassword: "s3cret&1"]),
                        http: http, reference: reference, patience: patience, now: clock.read)
    }

    // MARK: QRZ

    @Test func blankAndUnexpectedAnswersAreUnknownNotNo() {
        #expect(QrzClient.triState("1") == true)
        #expect(QrzClient.triState("0") == false)
        for s in [nil, "", "  ", "Y"] as [String?] { #expect(QrzClient.triState(s) == nil) }
    }

    @Test func readsAQrzRecord() async throws {
        let http = Self.web(qrz: { $0["callsign"] == nil ? Self.qrz(Self.qrzSession()) : Self.qrz(Self.w1aw + Self.qrzSession()) })
        let i = try #require(await Self.callbook(http).lookup("w1aw"))
        #expect(i.name == "Hiram MAXIM" && i.firstName == "Hiram" && i.qth == "Newington, CT" && i.county == "Hartford")
        #expect(i.grid == "FN31pr" && i.dxcc == 291 && i.cqZone == 5 && i.continent == "NA" && i.latitude == 41.714775)
        #expect(i.acceptsLotw == true && i.acceptsCard == false && i.acceptsEqsl == nil)
        #expect(i.source == "QRZ" && !i.isApproximate)
    }

    @Test func thePasswordIsNeverInTheAddressAndOneSessionServesManyCalls() async throws {
        let http = Self.web(qrz: { $0["callsign"] == nil ? Self.qrz(Self.qrzSession()) : Self.qrz(Self.w1aw + Self.qrzSession()) })
        let c = try Self.callbook(http)
        _ = await c.lookup("W1AW")
        _ = await c.lookup("K1ABC")
        #expect(http.requests.count == 3)
        #expect(http.requests.allSatisfy { $0.url?.query() == nil })
    }

    /// A password macOS keeps back is not the same as none, and QRZ must not be asked without it.
    @Test func aPasswordThatCannotBeReadSaysSo() async throws {
        struct Refusing: SecretStore {
            func fetch(_ secret: LoggerSecret) throws -> String? { throw KeychainError(status: errSecAuthFailed) }
            func write(_ secret: LoggerSecret, _ value: String) throws {}
        }
        let settings = LoggerSettingsStore(url: nil), http = Self.web()
        try settings.update { $0.lookup = .init(qrzEnabled: true, qrzUsername: "me", hamqthEnabled: false, hamqthUsername: "") }
        let c = Callbook(settings: settings, secrets: Refusing(), http: http, reference: Self.reference)
        _ = await c.lookup("W1AW")
        #expect(await c.problem == "QRZ: macOS did not let this app read the saved password")
        #expect(http.requests.isEmpty)
        #expect(Refusing().read(.qrzPassword) == nil)
    }

    @Test func anExpiredSessionLogsInAgain() async throws {
        let logins = Locked(0)
        let http = Self.web(qrz: { f in
            if f["callsign"] == nil { return Self.qrz(Self.qrzSession(key: "k\(logins.withLock { $0 += 1; return $0 })")) }
            return Self.qrz(f["s"] == "k1" ? Self.qrzSession(key: nil, error: "Session Timeout") : Self.w1aw + Self.qrzSession(key: "k2"))
        })
        #expect(try await Self.callbook(http).lookup("W1AW")?.source == "QRZ")
        #expect(logins.withLock { $0 } == 2)
    }

    @Test func aRefusedLoginIsReportedWithoutThePassword() async throws {
        let c = try Self.callbook(Self.web(qrz: { _ in Self.qrz(Self.qrzSession(key: nil, error: "Password incorrect: s3cret&amp;1")) }))
        #expect(await c.lookup("W1AW")?.source == "cty.dat")
        let problem = try #require(await c.problem)
        #expect(problem.contains("Password incorrect") && !problem.contains("s3cret"))
    }

    /// Asking again with a login QRZ has refused gains nothing and can get the account locked.
    @Test func aRefusedLoginIsNotTriedAgainUntilItChanges() async throws {
        let good = Locked(false)
        let http = Self.web(qrz: { f in
            Self.qrz((f["callsign"] == nil ? "" : Self.w1aw) + (good.withLock { $0 } ? Self.qrzSession() : Self.qrzSession(key: nil, error: "Username/password incorrect")))
        })
        let c = try Self.callbook(http)
        for call in ["W1AW", "K1ABC", "W1AW"] { _ = await c.lookup(call) }
        _ = await c.biography("K1ABC")
        #expect(http.requests.count == 1)
        #expect(await c.problem?.contains("incorrect") == true)
        #expect(await c.biography(of: CallsignInfo(callsign: "K1ABC")) == .refused)
        good.withLock { $0 = true }
        await c.forget()
        #expect(await c.lookup("W1AW")?.source == "QRZ")

        let q = QrzClient(http: Self.web(qrz: { f in Self.qrz(f["password"] == "new" ? Self.qrzSession() : Self.qrzSession(key: nil, error: "Password incorrect")) }))
        await #expect(throws: LookupFailure.self) { try await q.login("me", "old") }
        #expect(try await q.login("me", "new") == "k1", "a changed login is tried")
    }

    /// QRZ may have been wrong, or the account put right there.
    @Test func aRefusalLapsesAfterAQuarterOfAnHour() async throws {
        let clock = TestClock(), http = Self.web(qrz: { _ in Self.qrz(Self.qrzSession(key: nil, error: "Password incorrect")) })
        let q = QrzClient(http: http, now: clock.read)
        for (wait, requests) in [(0, 1), (899, 1), (2, 2), (60, 2)] as [(TimeInterval, Int)] {
            clock.advance(wait)
            await #expect(throws: LookupFailure.refused("Password incorrect")) { try await q.login("me", "pw") }
            #expect(http.requests.count == requests)
        }
    }

    @Test func theRefusalNoteSaysWhatToDo() throws {
        let note = try #require(StationBiography.refused.note(for: "W1AW"))
        #expect(note.contains("refused") && note.hasSuffix("Check the login in Settings and press Test."))
    }

    /// Log Entry and the talk points ask at the same moment.
    @Test(arguments: [true, false]) func lookupsAtTheSameMomentShareOneLogin(_ good: Bool) async throws {
        let http = Self.slow { f in
            Self.qrz(f["callsign"] != nil ? Self.w1aw + Self.qrzSession() : good ? Self.qrzSession() : Self.qrzSession(key: nil, error: "Password incorrect"))
        }
        let c = try Self.callbook(http)
        async let one = c.lookup("W1AW"), two = c.lookup("K1ABC"), three = c.biography("DL6KVA")
        _ = await (one, two, three)
        #expect(http.bodies.filter { $0.contains("username=") }.count == 1)
        #expect(await c.lookup("W1AW")?.source == (good ? "QRZ" : "cty.dat"))
        #expect(http.bodies.filter { $0.contains("username=") }.count == 1)
    }

    /// Test, pressed while an older login is on its way, gets an answer of its own.
    @Test func aLoginForgottenOnItsWayIsNotRemembered() async throws {
        let count = Locked(0)
        let http = Self.slow { _ in
            Self.qrz(count.withLock { $0 += 1; return $0 } == 1 ? Self.qrzSession(key: nil, error: "Password incorrect") : Self.qrzSession(key: "k2"))
        }
        let q = QrzClient(http: http)
        let old = Task { try await q.login("me", "pw") }
        #expect(try await LoggerTest.eventually { http.requests.count == 1 })
        await q.forget()
        await #expect(throws: LookupFailure.self) { try await old.value }
        #expect(try await q.login("me", "pw") == "k2")
    }

    /// Waiting for a login someone else started still ends when the caller gives up.
    @Test func aWaitForASharedLoginCanBeGivenUp() async throws {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let http = FakeHttpTransport { _ in
            for await _ in gate { break }
            return HttpResponse(status: 200, body: Data(Self.qrz(Self.qrzSession()).utf8))
        }
        let q = QrzClient(http: http)
        let first = Task { try await q.login("me", "pw") }
        #expect(try await LoggerTest.eventually { http.requests.count == 1 })
        let second = Task { try await q.login("me", "pw") }
        try await Task.sleep(for: .milliseconds(50))
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        open.yield()
        #expect(try await first.value == "k1", "the other one still gets its answer")
        #expect(http.requests.count == 1)
    }

    /// QRZ being down, or refusing for a reason of its own, says nothing about the login.
    @Test func otherLoginFailuresAreTriedAgain() async throws {
        for http in [FakeHttpTransport(status: 503, ""), Self.web(qrz: { _ in Self.qrz(Self.qrzSession(key: nil, error: "Connection refused")) })] {
            let q = QrzClient(http: http)
            for _ in 1...2 { await #expect(throws: LookupFailure.self) { try await q.login("me", "pw") } }
            #expect(http.requests.count == 2)
        }
    }

    /// A password is sent exactly as typed: spaces at either end and form characters included.
    @Test func aPasswordReachesQrzExactlyAsTyped() async throws {
        let password = " p@ss w+rd&=;%é "
        let sent = Locked<String?>(nil)
        let http = Self.web(qrz: { f in sent.withLock { $0 = f["password"] }; return Self.qrz(Self.qrzSession()) })
        try await QrzClient(http: http).login("n0call", password)
        #expect(sent.withLock { $0 } == password)
    }

    @Test func aSecretIsStoredExactlyAsTyped() throws {
        let store = MemorySecretStore()
        try store.write(.qrzPassword, "  two spaces  ")
        #expect(store.read(.qrzPassword) == "  two spaces  ")
        try store.write(.qrzPassword, "   ")
        #expect(store.read(.qrzPassword) == nil)
    }

    @Test func millionthsOfADegreeAreScaledAndNonsenseIsDropped() {
        #expect(CallsignInfo.position("41714775", "-72727260") == (41.714775, -72.72726))
        #expect(CallsignInfo.position("41.7", "") == (nil, nil))
        #expect(CallsignInfo.position("0", "0") == (nil, nil))
        #expect(CallsignInfo.position("nan", "5") == (nil, nil))
    }

    // MARK: The chain

    @Test func hamQthFillsOnlyWhatQrzLeftOut() async throws {
        let http = Self.web(
            qrz: { $0["callsign"] == nil ? Self.qrz(Self.qrzSession()) : Self.qrz("<Callsign><call>DL1ABC</call><fname>Hans</fname></Callsign>") },
            hamqth: { $0["callsign"] == nil ? Self.hamqth("<session><session_id>h1</session_id></session>")
                : Self.hamqth("<search><callsign>DL1ABC</callsign><nick>Johann</nick><adr_city>Berlin</adr_city><grid>JO62</grid><latitude>52.5</latitude><longitude>13.4</longitude></search>") })
        let i = try #require(await Self.callbook(http, hamqth: true).lookup("DL1ABC"))
        #expect(i.name == "Hans" && i.city == "Berlin" && i.latitude == 52.5 && i.dxcc == 230 && !i.isApproximate)
    }

    @Test func hamQthRenewsItsSessionOnce() async throws {
        let logins = Locked(0)
        let http = Self.web(hamqth: { f in
            if f["callsign"] == nil { return Self.hamqth("<session><session_id>h\(logins.withLock { $0 += 1; return $0 })</session_id></session>") }
            return Self.hamqth(f["id"] == "h1" ? "<session><error>Session does not exist or expired</error></session>" : "<search><nick>Ada</nick></search>")
        })
        #expect(try await Self.callbook(http, qrz: false, hamqth: true).lookup("G4XYZ")?.name == "Ada")
        #expect(logins.withLock { $0 } == 2)
    }

    @Test func withNoCallbookTheCountryFileStillPlacesTheStation() async throws {
        let http = Self.web()
        let i = try #require(await Self.callbook(http, qrz: false).lookup("JA1XYZ"))
        #expect(i.country == "Japan" && i.dxcc == 339 && i.isApproximate && i.position != nil && i.source == "cty.dat")
        #expect(http.requests.isEmpty)
        #expect(try await Self.callbook(http, qrz: false).lookup("QQ") == nil)
    }

    @Test func aStationAwayInAnotherCountryDoesNotKeepItsHomeAddress() async throws {
        let asked = Locked<[String]>([])
        let http = Self.web(qrz: { f in
            guard let call = f["callsign"] else { return Self.qrz(Self.qrzSession()) }
            asked.withLock { $0.append(call) }
            return Self.qrz("<Callsign><call>HB9GUX</call><fname>Urs</fname><addr2>Bern</addr2><grid>JN36</grid><land>Switzerland</land><dxcc>287</dxcc><lat>46.9</lat><lon>7.4</lon></Callsign>")
        })
        let c = try Self.callbook(http)
        let i = try #require(await c.lookup("F/HB9GUX"))
        #expect(asked.withLock { $0 } == ["HB9GUX"])
        #expect(i.callsign == "F/HB9GUX" && i.name == "Urs" && i.country == "France" && i.dxcc == 227)
        #expect(i.grid == nil && i.city == nil && i.isApproximate)
        #expect(i.compoundNote == "HB9GUX operating from France")
        // Portable at home keeps the address, from the same remembered answer.
        #expect(await c.lookup("HB9GUX/P")?.city == "Bern")
        #expect(asked.withLock { $0.count } == 1)
    }

    @Test func aSlowCallbookDoesNotHoldUpTheForm() async throws {
        let http = FakeHttpTransport { _ in
            try await Task.sleep(for: .seconds(60))
            return HttpResponse(status: 200, body: Data())
        }
        let c = try Self.callbook(http, patience: .milliseconds(20))
        #expect(await c.lookup("W1AW")?.source == "cty.dat")
        #expect(await c.problem?.contains("No answer in time") == true)
    }

    @Test func anAnswerIsRememberedForTenMinutesButAFailureIsNot() async throws {
        let clock = TestClock()
        let http = Self.web(qrz: { $0["callsign"] == nil ? Self.qrz(Self.qrzSession()) : Self.qrz(Self.qrzSession(error: "Not found: K1ZZZ")) })
        let c = try Self.callbook(http, clock: clock)
        for _ in 0..<3 { _ = await c.lookup("K1ZZZ") }
        #expect(http.requests.count == 2)
        clock.advance(601)
        _ = await c.lookup("K1ZZZ")
        #expect(http.requests.count == 3)
        let down = FakeHttpTransport(status: 503, "")
        let d = try Self.callbook(down)
        for _ in 0..<2 { _ = await d.lookup("K1ZZZ") }
        #expect(down.requests.count == 2)
    }

    // MARK: Filling gaps in contacts another program logged

    static func draft(name: String? = nil, grid: String? = nil, country: String? = nil, qth: String? = nil) -> QsoDraft {
        var d = QsoDraft(callsign: "N9BC", date: UtcTime.make(2026, 7, 18, 12), band: "20m", mode: "FT8")
        (d.name, d.grid, d.country, d.qth) = (name, grid, country, qth)
        return d
    }
    static func info(name: String? = nil, city: String? = nil, state: String? = nil, grid: String? = nil) -> CallsignInfo {
        var i = CallsignInfo(callsign: "N9BC")
        (i.name, i.city, i.state, i.grid) = (name, city, state, grid)
        return i
    }

    @Test func theGridSentOverTheAirWins() {
        #expect(Self.draft(grid: "EN61").fillingGaps(from: Self.info(grid: "FN31PR")).grid == "EN61")
        #expect(Self.draft().fillingGaps(from: Self.info(grid: "FN31PR")).grid == "FN31PR")
    }

    @Test(arguments: [("Newington", "CT", "Newington, CT"), ("Green Bay", nil, "Green Bay"), (nil, "WI", "WI"), (nil, nil, nil)] as [(String?, String?, String?)])
    func qthComesFromWhateverIsKnown(_ city: String?, _ state: String?, _ expected: String?) {
        #expect(Self.draft().fillingGaps(from: Self.info(city: city, state: state)).qth == expected)
    }

    @Test func onlyEmptyFieldsAreFilled() {
        #expect(Self.draft(qth: "Portable /R").fillingGaps(from: Self.info(city: "Newington", state: "CT")).qth == "Portable /R")
        #expect(Self.draft(name: "   ").fillingGaps(from: Self.info(name: "Hiram Maxim")).name == "Hiram Maxim")
        let d = Self.draft(grid: "EN61"), filled = d.fillingGaps(from: Self.info(name: "Hiram", city: "Newington"))
        #expect((filled.callsign, filled.band, filled.mode) == (d.callsign, d.band, d.mode) && filled.date == d.date)
    }

    @Test func aStationAwayFromItsHomeGridDoesNotGetItsHomeState() {
        let d = Self.draft(grid: "EN61").fillingGaps(from: Self.info(name: "Hiram", city: "Newington", state: "CT", grid: "FN31pr"))
        #expect(d.name == "Hiram" && d.state == nil && d.qth == nil)
        #expect(Self.draft(grid: "FN31").fillingGaps(from: Self.info(city: "Newington", state: "CT", grid: "FN31pr")).state == "CT")
    }

    @Test func aGapIsAnyMissingListField() {
        #expect(!Self.draft(name: "Hiram", grid: "FN31", country: "United States", qth: "Newington, CT").hasCallbookGap)
        #expect(Self.draft(grid: "EN61", country: "United States").hasCallbookGap)
    }
}

@Suite("Logger settings window") @MainActor
struct LoggerSettingsModelTests {
    @Test func changesAreSavedAndSecretsStayOutOfThem() throws {
        let store = LoggerSettingsStore(url: nil), secrets = MemorySecretStore()
        let m = LoggerSettingsModel(store: store, secrets: secrets)
        var changed: [LoggerSecret] = []
        m.secretChanged = { changed.append($0) }
        m.change { $0.lookup.qrzUsername = "me" }
        m.save(.qrzPassword, "s3cret")
        #expect(store.current.lookup.qrzUsername == "me" && m.value == store.current)
        #expect(secrets.read(.qrzPassword) == "s3cret" && m.stored == [.qrzPassword] && changed == [.qrzPassword])
        #expect(!String(decoding: try LoggerSettingsStore.encode(store.current), as: UTF8.self).contains("s3cret"))
        m.save(.qrzPassword, "")
        #expect(secrets.read(.qrzPassword) == nil && m.stored.isEmpty)
    }

    @Test func lyrasOwnCallAndGridFillTheBlanks() {
        var s = LoggerSettings.Station()
        let lyra = StationIdentity(callsign: "w1aw", grid: "FN31pr")
        #expect(StationIdentity(s, lyra: lyra).callsign == "W1AW")
        s.callsign = "k1abc"
        let mine = StationIdentity(s, lyra: lyra)
        #expect(mine.callsign == "K1ABC" && mine.grid == "FN31pr" && mine.position != nil)
    }
}
