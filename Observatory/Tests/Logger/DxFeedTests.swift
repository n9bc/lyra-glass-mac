import Foundation
import Testing
@testable import Observatory

/// POTA, NG3K, DX-World and WA7BNM, read from recorded answers in each site's format. The reference
/// has no tests for these.
@Suite("DX feeds")
struct DxFeedTests {
    static let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/feeds")
    static func fixture(_ name: String) throws -> Data { try Data(contentsOf: folder.appending(path: name)) }

    @Test func potaSpots() throws {
        let spots = try PotaSpot.parse(Self.fixture("pota-activator.json"))
        #expect(spots.map(\.activator) == ["K1ABC", "VE3ABC/P", "N0CALL"], "a spot with no activator is dropped")
        let k = spots[0]
        #expect(k.frequencyHz == 14_062_000 && k.mode == "CW" && k.reference == "US-0001")
        #expect(k.parkName == "Acadia National Park" && k.locationDesc == "US-ME" && k.comments == "tnx park to park")
        #expect(k.spottedAt == UtcTime.make(2026, 12, 21, 15, 4, 5), "POTA's times are UTC without the Z")
        #expect(spots[1].frequencyHz == 7_185_500 && spots[1].parkName == "Algonquin" && spots[1].spottedAt != nil)
        #expect(spots[2].frequencyHz == nil)
    }

    @Test func dxpeditions() throws {
        let html = String(decoding: try Self.fixture("ng3k-adxoplain.html"), as: UTF8.self)
        let list = Dxpedition.parse(html: html, today: UtcTime.make(2026, 12, 21, 12))
        try #require(list.count == 4)
        #expect(list.map(\.callsign) == ["3Y0K", "VK9CZ", "TX5Z", "9H3XX"], "active, upcoming, then the rest; one per call")
        #expect(list[0].entity == "Bouvet" && list[0].qsl == "LoTW" && list[0].isActive)
        #expect(list[0].info == "By a team of 12 & friends, 160-6m CW SSB FT8")
        #expect(list[0].start == UtcTime.make(2026, 12, 1) && list[0].end == UtcTime.make(2027, 1, 15))
        #expect(list[1].entity == "Cocos (Keeling) Is." && list[1].isActive)
        #expect(list[2].entity == "Chesterfield Is." && list[2].isUpcoming && !list[2].isActive)
        #expect(!list[3].isActive && !list[3].isUpcoming)
    }

    @Test(arguments: [
        ("Jan 1-Feb 16, 2026", UtcTime.make(2026, 1, 1), UtcTime.make(2026, 2, 16)),
        ("Mar 3-10", UtcTime.make(2026, 3, 3), UtcTime.make(2026, 3, 10)),
        ("Apr 20", UtcTime.make(2026, 4, 20), UtcTime.make(2026, 4, 30)),
        ("Dec 28-Jan 5", UtcTime.make(2026, 12, 28), UtcTime.make(2027, 1, 5)),
        ("Feb 25", UtcTime.make(2026, 2, 25), UtcTime.make(2026, 2, 28)),
        ("Jan 20-Feb 2, 2027", UtcTime.make(2027, 1, 20), UtcTime.make(2027, 2, 2)),
        ("Dec 28-Jan 5, 2027", UtcTime.make(2026, 12, 28), UtcTime.make(2027, 1, 5)),
    ])
    func dxpeditionDates(text: String, start: Date, end: Date) throws {
        let r = try #require(Dxpedition.dateRange(text, year: 2026))
        #expect(r.start == start && r.end == end)
    }

    @Test func aBadDateIsNoDate() {
        #expect(Dxpedition.dateRange("Feb 30", year: 2026) == nil)
        #expect(Dxpedition.dateRange("Foo 3", year: 2026) == nil)
    }

    @Test func news() throws {
        let items = try #require(DxNewsItem.parse(Self.fixture("dxworld-feed.xml")))
        #expect(items.count == 2)
        #expect(items[0].title == "3Y0K Bouvet – team on the island" && items[0].link == "https://www.dx-world.net/3y0k-bouvet/")
        #expect(items[0].summary == "The team is on the island and QRV.")
        #expect(items[0].published == UtcTime.make(2026, 12, 20, 18, 30))
        #expect(DxNewsItem.parse(Data("not xml <".utf8)) == nil)
    }

    /// WordPress feeds escape their own entities, so the title arrives as "&#8217;" after the XML is read.
    @Test func newsDecodesNumberedEntities() throws {
        let xml = """
        <?xml version="1.0"?><rss><channel><item><title>VP8 &amp;#8211; Team&amp;#8217;s &amp;amp; QSL &amp;#x2019;</title>
        <link>https://example.org/a</link><description>It&amp;#8217;s on &amp;#38; QRV &amp;#99999999;</description></item></channel></rss>
        """
        let item = try #require(DxNewsItem.parse(Data(xml.utf8))?.first)
        #expect(item.title == "VP8 \u{2013} Team\u{2019}s & QSL \u{2019}")
        #expect(item.summary == "It\u{2019}s on & QRV &#99999999;")
    }

    @Test func contests() throws {
        let now = UtcTime.make(2026, 12, 21, 2, 45)
        let all = try #require(ContestEvent.parse(Self.fixture("contestcalendar.rss"), now: now))
        #expect(all.count == 6, "a contest with no readable time is left out")
        let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
        let sprint = try #require(byName["Late Night Sprint"])
        #expect(sprint.start == UtcTime.make(2026, 12, 21, 23) && sprint.end == UtcTime.make(2026, 12, 22, 1), "past midnight")
        let qrp = try #require(byName["Original QRP Contest CW"])
        #expect(qrp.end == UtcTime.make(2026, 12, 27, 15) && qrp.mode == "CW", "the first session")
        let rtty = try #require(byName["ARRL RTTY Roundup"])
        #expect(rtty.start == UtcTime.make(2027, 1, 2, 18) && rtty.end == UtcTime.make(2027, 1, 4), "next January; 2400Z is midnight")
        #expect(rtty.mode == "RTTY" && byName["Phone Fray"]?.mode == "SSB" && byName["RAC Winter Contest"]?.mode == "Mixed")

        let fray = try #require(byName["Phone Fray"])
        #expect(fray.isLive(at: now) && fray.timeLeft(at: now) == "15m")
        #expect(sprint.startsSoon(at: now) && !sprint.isLive(at: now))
        #expect(ContestEvent.upcoming(all, now: now).map(\.name)
                == ["Phone Fray", "Late Night Sprint", "RAC Winter Contest", "Stew Perry Topband Challenge", "Original QRP Contest CW"])
        #expect(qrp.timeLeft(at: UtcTime.make(2026, 12, 26, 12)) == "1d 3h")
    }

    // MARK: Fetching

    @Test func fetchesAndChecksTheAnswer() async throws {
        let http = FakeHttpTransport { r in
            switch r.url {
            case DxFeeds.potaSpotsUrl: HttpResponse(status: 200, body: try Self.fixture("pota-activator.json"))
            case DxFeeds.newsUrl: HttpResponse(status: 503, body: Data())
            default: HttpResponse(status: 200, body: Data(repeating: 0x41, count: 2_000_001))
            }
        }
        let feeds = DxFeeds(http: http, now: { UtcTime.make(2026, 12, 21) })
        #expect(try await feeds.potaSpots().count == 3)
        await #expect(throws: DxFeeds.Failure.self) { try await feeds.news() }
        await #expect(throws: DxFeeds.Failure.self) { try await feeds.contests() }
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Accept") != nil })
    }

    @Test func aFeedIsAskedNoMoreThanItsIntervalAndKeepsItsLastGoodAnswer() async {
        let clock = TestClock()
        let calls = Locked(0)
        let feed = TimedFeed<Int>(every: 60, now: clock.read) {
            let n = calls.withLock { $0 += 1; return $0 }
            if n == 2 { throw DxFeeds.Failure(errorDescription: "down") }
            return n
        }
        #expect(await feed.read().value == 1)
        clock.advance(30)
        #expect(await feed.read().value == 1 && calls.withLock { $0 } == 1)
        clock.advance(31)
        let failed = await feed.read()
        #expect(failed.value == 1 && failed.problem == "down")
        clock.advance(10)
        #expect(await feed.read().problem == "down" && calls.withLock { $0 } == 2, "a failure waits out the interval too")
        clock.advance(60)
        let back = await feed.read()
        #expect(back.value == 3 && back.problem == nil)
    }

    /// NG3K gives each entry's announcement date and notes last, and that date looks like the next entry's start.
    @Test func dxpeditionDatesLeaveOutTheEntryBefore() {
        let html = "Dec 1-20, 2026 DXCC: Palau Callsign: T8KT QSL: LoTW Source: A (Dec 18, 2026) Info: By F4GPK; HF; also FY/F4GPK "
            + "Jan 10-Mar 3, 2027 DXCC: Kenya Callsign: 5Z4 QSL: LoTW Source: B (Dec 19, 2026) Info: HF"
        let found = Dxpedition.parse(html: html, today: UtcTime.make(2026, 12, 22))
        #expect(found.first { $0.callsign == "5Z4" }?.dates == "Jan 10-Mar 3, 2027")
        #expect(found.first { $0.callsign == "5Z4" }?.isActive == false)
        #expect(found.first { $0.callsign == "T8KT" }?.dates == "Dec 1-20, 2026")
    }
}
