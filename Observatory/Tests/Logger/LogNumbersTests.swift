import Foundation
import SwiftUI
import Testing
@testable import Observatory

@Suite("Statistics and grid tracker") @MainActor struct LogNumbersTests {
    private let now = UtcTime.make(2026, 6, 1, 12)

    private func bench(_ qsos: [Qso]) async throws -> (AwardBook, AwardsModel, QsoStore) {
        let store = try LoggerTest.store(), settings = LoggerSettingsStore(url: nil)
        try await store.createBulk(qsos)
        let book = AwardBook(store: store, reference: TestReference.data, station: OperatorStation(settings: settings))
        return (book, AwardsModel(book: book, settings: settings), store)
    }

    @Test func totalsCountTheLog() {
        let old = UtcTime.make(2023, 3, 1)
        let t = AwardTest.log([
            AwardTest.qso("DL1ABC", "20m", "CW", country: "Germany", grid: "JN58td", date: now, confirmed: [.lotw]),
            AwardTest.qso("DL1ABC", "40m", "FT8", country: "Fed. Rep. of Germany", grid: "JN58", date: now - 86_400, confirmed: [.eqsl]),
            AwardTest.qso("W1AW", "20m", "cw", country: "United States", grid: "FN31", date: old),
        ]).totals(now: now)
        #expect(t.contacts == 3 && t.today == 1 && t.thisYear == 2 && t.calls == 2 && t.countries == 2 && t.grids == 2)
        #expect(t.confirmed == 2 && t.confirmedForAwards == 1)
        #expect(t.bands == [.init(name: "40m", contacts: 1), .init(name: "20m", contacts: 2)])
        #expect(t.modes.first == .init(name: "CW", contacts: 2) && t.continents.first == .init(name: "EU", contacts: 2))
        #expect(t.years.map(\.name) == ["2023", "2024", "2025", "2026"] && t.years.map(\.contacts) == [1, 0, 0, 2])
        #expect(AwardTest.log([]).totals(now: now) == LogTotals())
    }

    @Test func sidebandsAreOneModeAndNoPositionIsNoGrid() {
        let t = AwardTest.log([
            AwardTest.qso("W1AW", "20m", "USB", country: "United States", grid: "JJ00aa", date: now),
            AwardTest.qso("K1ABC", "40m", "LSB", country: "United States", grid: "JJ00AA", date: now),
            AwardTest.qso("K2ABC", "40m", "SSB", country: "United States", grid: "FN31", date: now),
            AwardTest.qso("G4ABC/MM", "20m", "CW", country: "England", grid: "JJ00", date: now),
        ]).totals(now: now)
        #expect(t.modes == [.init(name: "SSB", contacts: 3), .init(name: "CW", contacts: 1)] && t.grids == 2)
    }

    @Test func theStatisticsPanelShowsEveryAwardAndOpensOne() async throws {
        let (book, awards, _) = try await bench([AwardTest.qso("DL1ABC", country: "Germany", confirmed: [.lotw]), AwardTest.qso("JA1XYZ", country: "Japan")])
        let m = StatisticsModel(book: book, awards: awards)
        await m.refresh()
        #expect(m.progress.map(\.award) == Award.allCases && m.totals?.contacts == 2 && m.problem == nil)
        let dxcc = try #require(m.progress.first { $0.award == .dxcc })
        #expect(dxcc.worked == 2 && dxcc.confirmed == 1 && (dxcc.target ?? 0) > 300)
        m.pick(.waz)
        #expect(awards.award == .waz)
    }

    @Test func gridsFollowTheFilterAndShowWhatIsHeardNow() async throws {
        let (book, awards, _) = try await bench([
            AwardTest.qso("DL1ABC", "20m", "FT8", grid: "JN58td", confirmed: [.lotw]), AwardTest.qso("W1AW", "40m", "CW", grid: "FN31"),
        ])
        let radio = FakeRadio(), now = now
        func heard(_ call: String, _ grid: String?, _ ago: Double, band: String = "20m") -> WsjtxHeard {
            WsjtxHeard(callsign: call, dxCall: "CQ0CQ", grid: grid, band: band, heardAt: now - ago, decode: WsjtxDecode(id: "WSJT-X", isNew: true, msSinceMidnight: 0, snr: -10, deltaTime: 0, deltaHz: 1500))
        }
        let heards = [heard("DL2XYZ", "JN58", 30), heard("K1ABC", "FN31", 60), heard("W1AW", "FN31", 90), heard("JA1XYZ", "PM95", 20 * 60),
                      heard("G4ABC", nil, 5), heard("K5ABC", "EM12", 10, band: "40m")]
        let m = GridTrackerModel(book: book, awards: awards, radio: radio, decodes: { heards }, pause: .zero)
        await m.refresh()
        #expect(m.status("JN58") == .confirmed && m.status("FN31") == .worked && m.status("EM12") == .needed && m.confirmed == 1)
        #expect(m.live(at: now).keys.sorted() == ["EM12", "FN31", "JN58"], "the old one and the one without a grid are out")
        radio.reading = RadioReading(connected: true, frequencyHz: 14_074_000, mode: "DIGU", transmitting: false)
        m.followsRadio = true
        #expect(try await LoggerTest.eventually { m.grids.count == 1 })
        let live = m.live(at: now)
        #expect(live["FN31"]?.needed == true && live["FN31"]?.call == "K1ABC" && live["JN58"]?.needed == false && live["EM12"] == nil)
    }

    @Test func theCalendarStaysReadWhileEitherPanelIsOpen() async throws {
        let rss = try DxFeedTests.fixture("contestcalendar.rss"), now = UtcTime.make(2026, 12, 21, 2, 45)
        let info = DxInfoModel(feeds: DxFeeds(http: FakeHttpTransport { _ in HttpResponse(status: 200, body: rss) }, now: { now }))
        info.setShown(true)
        info.setShown(true, for: "Contests")
        info.setShown(false)
        #expect(try await LoggerTest.eventually { !info.calendar.isEmpty })
        #expect(info.upcoming(days: 14).count == 6 && info.contests.count == 5 && info.upcoming(days: 3).count < 5)
        info.setShown(false, for: "Contests")
    }
}

@Suite("QRZ profile") @MainActor struct ProfileTests {
    nonisolated static let record = "<Callsign><call>W1AW</call><fname>Hiram</fname><name>MAXIM</name><nickname>Old Man</nickname><addr1>225 Main St</addr1>"
        + "<addr2>Newington</addr2><state>CT</state><zip>06111</zip><born>1869</born><aliases>1AW, W1MK</aliases><bio>1200</bio><land>United States</land></Callsign>"
    nonisolated static let page = "<html><head><title>x</title></head><style>p { color: red }</style><script>var a = 1 < 2;</script><p>Rig: K3 &amp; beam</p><!-- hidden --><p>73</p></html>"

    private func web(_ page: String = page) -> FakeHttpTransport {
        CallbookTests.web(qrz: { f in
            f["html"] != nil ? page : CallbookTests.qrz((f["callsign"] == nil ? "" : Self.record) + CallbookTests.qrzSession())
        })
    }

    @Test func readsTheAddressAndTheBiographyWithTheOperatorsLogin() async throws {
        let http = web(), book = try CallbookTests.callbook(http)
        let i = try #require(await book.lookup("W1AW"))
        #expect(i.nickname == "Old Man" && i.street == "225 Main St" && i.postalCode == "06111" && i.born == 1869 && i.aliases == ["1AW", "W1MK"])
        #expect(i.hasBiography && ProfilePanelView.address(i) == "225 Main St\nNewington, CT 06111")
        #expect(await book.biography("W1AW/P") == "Rig: K3 & beam\n73")
        #expect(await book.biography("W1AW") != nil)
        #expect(http.bodies.filter { $0.contains("html=W1AW") }.count == 1, "asked once")
        #expect(http.requests.allSatisfy { $0.url?.query() == nil })
    }

    @Test func aStationAbroadDoesNotShowItsHomeAddress() async throws {
        let i = try #require(await CallbookTests.callbook(web()).lookup("F/W1AW"))
        #expect(i.street == nil && i.postalCode == nil && i.country == "France" && ProfilePanelView.address(i) == nil)
    }

    /// A page of openers with no ends once made the reader search the whole page again for each one.
    @Test(.timeLimit(.minutes(1))) func aBrokenPageIsReadOnce() async throws {
        let http = web("<html><p>Hello</p>" + String(repeating: "<style ", count: 30_000))
        #expect(await (try CallbookTests.callbook(http)).biography("W1AW") == "Hello")
        #expect(QrzBiography.plainText(fromHtml: "<p>Hello</p>" + String(repeating: "<", count: 1_000_000)) == "Hello")
        #expect(QrzBiography.plainText(fromHtml: "<p>Hello</p>" + String(repeating: "<\u{301}", count: 500_000)) == "Hello")
        #expect(QrzBiography.plainText(fromHtml: "Hello" + String(repeating: "<", count: 1_000_000) + "<p>") == "Hello")
        #expect(QrzBiography.plainText(fromHtml: "a <> b<BR/>c<b>d</b><div class='x'>e</div>") == "a <> b\ncd\ne")
    }

    /// What the AI helper asks: a text, or the reason there is none.
    @Test func theBiographyOrWhyThereIsNone() async throws {
        let http = web(), book = try CallbookTests.callbook(http)
        let i = try #require(await book.lookup("W1AW"))
        async let one = book.biography("W1AW"), two = book.biography(of: i)
        #expect(await one == "Rig: K3 & beam\n73")
        #expect(await two == .text("Rig: K3 & beam\n73"))
        #expect(http.bodies.filter { $0.contains("html=W1AW") }.count == 1, "two cards at once make one request")

        let plain = CallbookTests.web(qrz: { f in CallbookTests.qrz((f["callsign"] == nil ? "" : CallbookTests.w1aw) + CallbookTests.qrzSession()) })
        let none = try CallbookTests.callbook(plain)
        #expect(await none.biography(of: try #require(await none.lookup("W1AW"))) == .none)
        #expect(!plain.bodies.contains { $0.contains("html=") } && plain.requests.allSatisfy { $0.url?.host() == "xmldata.qrz.com" }, "not asked for")

        let bad = CallbookTests.web(qrz: { _ in CallbookTests.qrz(CallbookTests.qrzSession(key: nil, error: "Username/password incorrect")) })
        let refused = try CallbookTests.callbook(bad)
        #expect(await refused.biography(of: try #require(await refused.lookup("W1AW"))) == .refused)

        let down = try CallbookTests.callbook(FakeHttpTransport(status: 503, ""))
        #expect(await down.biography(of: try #require(await down.lookup("W1AW"))) == .unread)

        let broken = web(CallbookTests.qrz(CallbookTests.qrzSession(error: "Internal error"))), book2 = try CallbookTests.callbook(broken)
        #expect(await book2.biography(of: try #require(await book2.lookup("W1AW"))) == .unread, "QRZ says there is one")
    }

    @Test func anEndedSessionIsRenewedOnceForTheBiography() async throws {
        for (ends, text, logins) in [(1, "Rig: K3 & beam\n73", 2), (9, nil, 2)] as [(Int, String?, Int)] {
            let left = Locked(ends)
            let http = CallbookTests.web(qrz: { f in
                guard f["html"] != nil else { return CallbookTests.qrz(CallbookTests.qrzSession()) }
                return left.withLock { $0 -= 1; return $0 >= 0 } ? CallbookTests.qrz(CallbookTests.qrzSession(key: nil, error: "Session Timeout")) : Self.page
            })
            #expect(try await QrzClient(http: http).biography("W1AW", username: "me", password: "pw") == text)
            #expect(http.bodies.filter { $0.contains("username=") }.count == logins && http.bodies.filter { $0.contains("html=") }.count == 2)
        }
    }

    /// Without a QRZ login only the public page is left.
    @Test func withoutALoginThePublicPageIsRead() async throws {
        let page = "Base64.decode(\"\(Data("<p>The ARRL headquarters station.</p>".utf8).base64EncodedString())\") );"
        let http = FakeHttpTransport(page)
        #expect(await (try CallbookTests.callbook(http, username: "")).biography(of: CallsignInfo(callsign: "W1AW/P")) == .text("The ARRL headquarters station."))
        #expect(http.requests.map { $0.url?.absoluteString } == ["https://www.qrz.com/db/W1AW"])
        #expect(await (try CallbookTests.callbook(FakeHttpTransport("<html></html>"), username: "")).biography(of: CallsignInfo(callsign: "W1AW")) == .noLogin)
        let off = FakeHttpTransport(page)
        #expect(await (try CallbookTests.callbook(off, qrz: false)).biography(of: CallsignInfo(callsign: "W1AW")) == .off)
        #expect(off.requests.isEmpty, "switched off means QRZ is not asked at all")
    }

    @Test func anErrorIsNotABiography() async throws {
        let http = web(CallbookTests.qrz(CallbookTests.qrzSession(key: nil, error: "Session Timeout")))
        #expect(await (try CallbookTests.callbook(http)).biography("W1AW") == nil)
    }

    @Test func clearingTheEntryClearsTheProfile() async {
        var a = CallsignInfo(callsign: "W1AW")
        a.hasBiography = true
        let m = ProfileModel(biography: { "About \($0)" })
        await m.show(a)
        #expect(m.biography(of: a) == "About W1AW" && m.biography(of: CallsignInfo(callsign: "K1ABC")) == nil)
        await m.show(nil)
        #expect(m.info == nil && m.biography == nil && !m.isReadingBiography)
        await m.show(CallsignInfo(callsign: "K1ABC"))
        #expect(m.info?.callsign == "K1ABC" && m.biography == nil)
    }

    /// The entry is cleared while the biography is still on its way.
    @Test func aLateBiographyDoesNotComeBack() async {
        var a = CallsignInfo(callsign: "W1AW")
        a.hasBiography = true
        let (gate, open) = AsyncStream<Void>.makeStream()
        let m = ProfileModel(biography: { _ in for await _ in gate { break }; return "Late" })
        let reading = Task { await m.show(a) }
        while !m.isReadingBiography { await Task.yield() }
        await m.show(nil)
        open.yield()
        await reading.value
        #expect(m.info == nil && m.biography == nil && !m.isReadingBiography)
    }

    @Test func thePageIsTheHomeCallsAndOnlyLettersGoIn() {
        #expect(ProfileModel.page(for: "f/hb9gux")?.absoluteString == "https://www.qrz.com/db/HB9GUX")
        #expect(ProfileModel.page(for: "W1AW?x=1") == nil && ProfileModel.page(for: "") == nil)
    }
}

@Suite("Pictures of the new cards", .serialized) @MainActor struct NewCardPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func maps() async throws {
        let home = Maidenhead.Point(latitude: 35, longitude: -97), size = CGSize(width: 900, height: 600)
        let now = UtcTime.make(2026, 12, 22, 13)
        let picture = await EarthPictures.shared.flat(at: now, daylight: true, grayLine: true)
        let strikes = WorldMapModel.strikes(inPicture: try DxFeedTests.fixture("nowcoast-lightning.png"))
        // The same with the real tiles, from the web.
        let store = EarthTileStore(http: UrlSessionTransport(), folder: nil)
        for zoom in [1.0, 5, 20, 230] {
            var window = WorldWindow(center: .init(latitude: zoom == 1 ? 0 : 35, longitude: -97), zoom: zoom)
            let sharp = try #require(await EarthPictures.shared.closeUp(window, size: size, scale: 2, sunAt: now, grayLine: true, from: store))
            try PanelPictures.draw(WorldSurface(window: .init(get: { window }, set: { window = $0 }), picture: picture, home: home) { c, s in
                for r in window.rects(of: sharp.region, in: s) { c.draw(Image(decorative: sharp.image, scale: 1), in: r) }
                GridDrawing.fill(["EM12", "FN31", "JN58", "PM95", "DM79"], GridDrawing.confirmed, window, &c, s)
                GridDrawing.fill(["EM13", "EM25", "FN42", "JO62", "DM65"], GridDrawing.worked, window, &c, s)
                // With the lines and, in between, with only the worked squares' names.
                if zoom == 20 { GridDrawing.names(of: ["EM12", "EM13", "EM25"], window, &c, s) } else { GridDrawing.lines(window, &c, s) }
                for p in strikes { WorldMarks.dot(at: window.point(p, in: s), 1.5, .yellow, &c) }
                c.stroke(WorldMapModel.path(from: home, to: .init(latitude: 36, longitude: 138), window, s), with: .color(.cyan), lineWidth: 2)
                WorldBeam.draw(from: home, heading: 55, target: zoom == 5 ? 180 : nil, window, &c, s)
                WorldMarks.station(at: window.point(home, in: s), &c)
            }, name: "map-\(Int(zoom))", size: size)
        }
    }
}
