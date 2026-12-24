import Foundation
import Testing
@testable import Observatory

@Suite("Where a spot is on the map") @MainActor
struct SpotPlaceTests {
    let cty = TestReference.data.cty
    private func km(_ a: Maidenhead.Point, _ latitude: Double, _ longitude: Double) -> Double {
        Maidenhead.distanceKm(from: a, to: .init(latitude: latitude, longitude: longitude))
    }

    @Test func theGridInTheSpotIsBest() throws {
        let known = SpotPlace(point: .init(latitude: 50, longitude: 10), source: .callbook)
        let p = try #require(SpotPlace.of("DL1ABC", comment: "FT8 -12 dB JN48 tnx", cty: cty, known: known))
        #expect(p.source == .spot(grid: "JN48") && p.point == Maidenhead.center(of: "JN48") && !p.isRough)
        #expect(p.text == "Grid JN48 in the spot, within 125 km")
        #expect(SpotPlace.of("DL1ABC", comment: "JN48ax", cty: cty)?.text == "Grid JN48ax in the spot, within 6 km")
    }

    @Test(arguments: [("RR73", nil), ("EN52<>JN48", "JN48"), ("JN48<TR>JO31", nil), ("CQ NA 599", nil), ("FN42 only", nil), ("up 2 op25", nil)] as [(String, String?)])
    func aWordThatIsNotTheStationsGridIsNotTaken(comment: String, grid: String?) {
        #expect(SpotPlace.grid(in: comment, near: .init(latitude: 51, longitude: 10)) == grid)
    }

    @Test func thenWhatIsKnownThenTheCallAreaThenTheCountry() throws {
        let log = SpotPlace(point: .init(latitude: -8, longitude: -35), source: .log(grid: "HI21"))
        #expect(SpotPlace.of("PY7ABC", comment: "", cty: cty, known: log) == log)
        let area = try #require(SpotPlace.of("PY7ABC", comment: "", cty: cty))
        #expect(area.source == .area && area.isRough)
        // Recife: nearer than the middle of Brazil.
        #expect(km(area.point, -8, -35) < km(.init(latitude: -10, longitude: -53), -8, -35))
        let country = try #require(SpotPlace.of("PY2ABC", comment: "", cty: cty))
        #expect(country.source == .country && country.point == .init(latitude: -10, longitude: -53) && country.text == "Middle of the country")
    }

    /// Each place given for a zone is nearer its own land than the country's middle is.
    @Test(arguments: [("BY0AA", 43.8, 87.6), ("CE8AA", -53.2, -70.9), ("VE2AA", 45.5, -73.6), ("VY1AA", 60.7, -135.1), ("VO2AA", 53.3, -60.3), ("VK4AA", -27.5, 153.0),
                      ("LU1XAA", -51.6, -69.2), ("UA1ZAA", 69.0, 33.1), ("RA0TAA", 52.3, 104.3), ("YB9AA", -8.7, 115.2)] as [(String, Double, Double)])
    func aCallAreaIsBetterThanTheMiddleOfTheCountry(call: String, latitude: Double, longitude: Double) throws {
        let p = try #require(SpotPlace.of(call, comment: "", cty: cty)), entity = try #require(cty.lookup(call))
        #expect(p.source == .area)
        #expect(km(p.point, latitude, longitude) < km(.init(latitude: entity.latitude, longitude: entity.longitude), latitude, longitude))
    }

    @Test func theLogKnowsWhereACallWasLastWorked() {
        let day = UtcTime.make(2026, 5, 1)
        func q(_ call: String, _ grid: String?, days: Double) -> Qso { LoggerTest.qso(call, date: day + days * 86400) { $0.grid = grid } }
        let log = WorkedIndex([q("K1ABC", "FN42", days: 9), q("K1ABC", nil, days: 10), q("K1ABC", "EM12", days: 1), q("K1ABC/4", "EL96", days: 11), q("K5RT", "JJ00", days: 1)],
                              cty: cty, myCall: nil, rule: .any)
        #expect(log.place("k1abc") == SpotPlace(point: Maidenhead.center(of: "FN42")!, source: .log(grid: "FN42")), "unconfirmed contacts count, the newest wins")
        #expect(log.place("K1ABC/4")?.source == .log(grid: "EL96"))
        #expect(log.place("K5RT") == nil && log.place("W1AW") == nil)
    }

    @Test func theCallbooksMemoryIsReadWithoutAsking() async {
        let settings = LoggerSettingsStore(url: nil), http = FakeHttpTransport(status: 503, "")
        let book = Callbook(settings: settings, secrets: MemorySecretStore(), http: http, reference: TestReference.data)
        #expect(book.known("W1AW") == nil && http.requests.isEmpty)
        var info = CallsignInfo(callsign: "W1AW")
        (info.latitude, info.longitude) = (41.7, -72.7)
        book.remember(info, home: "W1AW")
        #expect(book.known("w1aw") == SpotPlace(point: .init(latitude: 41.7, longitude: -72.7), source: .callbook))
        #expect(book.known("DL/W1AW") == nil, "not at home")
        info.isApproximate = true
        book.remember(info, home: "K1ZZ")
        #expect(book.known("K1ZZ") == nil && http.requests.isEmpty)
    }

    @Test func stationsInOnePlaceShareAMarkAndPlacedOnesStandApart() {
        func row(_ call: String, _ comment: String = "") -> SpotsModel.Row {
            .init(call: call, frequencyHz: 14_025_000, mode: "CW", comment: comment, band: "20m", verdict: WorkedVerdict(), workedHere: false, hot: false)
        }
        let marks = WorldMapModel.marks(spots: [row("DL1ABC", "JN48"), row("DL2XYZ"), row("DL3XYZ"), row("DL4XYZ", "JN48")], cty: cty)
        #expect(marks.map(\.title) == ["DL1ABC", "DL2XYZ"] && marks.map(\.isRough) == [false, true])
        #expect(marks[0].detail.contains("1 more from Fed. Rep. of Germany") && marks[0].detail.hasSuffix("Grid JN48 in the spot, within 125 km"))
        #expect(marks[1].detail.hasSuffix("Middle of the country"))
        #expect(Set(marks.map(\.id)).count == 2)
    }

    @Test func theTwoRbnButtonsSayWhichIsWhich() {
        #expect(MapLayer.rbnSpots.title == "RBN spots" && MapLayer.rbn.title == "RBN hears me" && MapLayer.psk.title == "PSK hears me")
        #expect(MapLayer.rbn.help.contains("until you transmit") && !MapLayer.rbnSpots.help.contains("heard you"))
        #expect(Set(MapLayer.allCases.map(\.title)).count == MapLayer.allCases.count)
    }
}
