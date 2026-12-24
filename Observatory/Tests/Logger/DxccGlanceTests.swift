import Foundation
import Testing
@testable import Observatory

/// Ported from AwardsServiceDxccGlanceTests. Which entity a half-typed call means is in CtyDatabaseTests.
@Suite struct DxccGlanceTests {
    private func us(_ call: String, _ band: String = "20m", _ mode: String = "USB", confirmed: [ConfirmationSource] = [],
                    _ setup: (inout Qso) -> Void = { _ in }) -> Qso {
        AwardTest.qso(call, band, mode, country: "United States", confirmed: confirmed, setup)
    }
    private func glance(_ call: String, _ qsos: [Qso], myCall: String? = nil) throws -> DxccGlance {
        try #require(AwardTest.log(qsos, myCall: myCall).glance(typing: call))
    }
    private func at(_ g: DxccGlance, _ mode: AwardModeGroup, _ band: String) throws -> DxccGlance.Cell {
        let row = try #require(g.rows.first { $0.mode == mode })
        return row.cells[try #require(g.bands.firstIndex(of: band), "\(band) should be a column")]
    }

    @Test(arguments: ["", "K", "VP8", "QQ0ZZZ"]) func nothingWhileTheEntityIsUnknown(call: String) {
        #expect(AwardTest.log([]).glance(typing: call) == nil)
    }

    @Test func aNeverWorkedEntityIsAllEmpty() throws {
        let g = try glance("KH6", [])
        #expect(g.entity.name == "Hawaii" && g.entity.primaryPrefix == "KH6" && g.bands == AwardBands.glance)
        #expect(g.rows.map(\.mode) == [.phone, .cw, .digital])
        #expect(g.rows.allSatisfy { $0.cells == Array(repeating: .init(), count: 18) })
    }

    @Test func aPrefixInFrontIsTheEntity() throws {
        let g = try glance("F/HB9GUX", [AwardTest.qso("HB9GUX", country: "Switzerland"), AwardTest.qso("F5ABC", country: "France")])
        #expect(g.entity.name == "France")
        #expect(try at(g, .phone, "20m").tally.qsos == 1)
    }

    @Test func anAreaOnlyTheWaeListKnowsIsItsDxccEntity() throws {
        let g = try glance("IT9XYZ", [AwardTest.qso("I2ABC", country: "Italy"), AwardTest.qso("IT9ABC", country: "Sicily")])
        #expect(g.entity.name == "Italy")
        #expect(try at(g, .phone, "20m").tally.qsos == 2)
    }

    @Test(arguments: [
        (AwardModeGroup.phone, ["USB", "LSB", "SSB", "AM", "FM", "DSB", "ssb"]),
        (.cw, ["CW", "CWU", "CWL", "CWR", "CW-R"]),
        (.digital, ["FT8", "FT4", "RTTY", "PSK31", "PSK", "PSK63", "PSK125", "DATA-U", "DATA"]),
        (nil, ["SPEC", "WIDGET", "", "   "]),
    ] as [(AwardModeGroup?, [String])]) func aModeFillsItsOwnRowOnly(group: AwardModeGroup?, modes: [String]) throws {
        for mode in modes {
            let g = try glance("W1AW", [us("W1AW", "20m", mode)])
            #expect(g.rows.filter { $0.cells != [.init()] }.map(\.mode) == (group.map { [$0] } ?? []), "\(mode)")
        }
    }

    @Test func aBlankBandFillsNothing() throws {
        let g = try glance("W1AW", [us("W1AW", "  ")])
        #expect(g.bands.isEmpty && g.rows.allSatisfy(\.cells.isEmpty))
    }

    @Test(arguments: [ConfirmationSource.lotw, .card, .eqsl, .qrz]) func anyChannelConfirms(channel: ConfirmationSource) throws {
        #expect(try at(glance("W1AW", [us("W1AW", confirmed: [channel])]), .phone, "20m").tally.status(by: .any) == .confirmed)
    }

    @Test func sentIsNotConfirmed() throws {
        let sent = us("W1AW") { $0.qsl = QslStatus(sent: "Y", rcvd: "N", lotw: .init(sent: "Y", rcvd: "N"), eqsl: .init(sent: "Y")) }
        #expect(try at(glance("W1AW", [sent]), .phone, "20m").tally.status(by: .any) == .worked)
    }

    @Test func oneConfirmedContactIsEnough() throws {
        let c = try at(glance("W1AW", [us("W1AW"), us("K1JT", confirmed: [.lotw])]), .phone, "20m")
        #expect(c.tally.qsos == 2 && c.tally.status(by: .any) == .confirmed && c.callWorked)
    }

    @Test func theCallMarkIsForThisStationOnly() throws {
        let log = [us("W1AW"), AwardTest.qso("HB9GUX/P", country: "Switzerland"), AwardTest.qso("F/HB9GUX", "40m", "CW", country: "France"),
                   AwardTest.qso("F5ABC", "40m", "CW", country: "France")]
        for (call, mode, band, qsos, marked) in [
            ("W1AW", .phone, "20m", 1, true), ("K1JT", .phone, "20m", 1, false), ("HB9GUX", .phone, "20m", 1, true),
            ("HB9GUX/MM", .phone, "20m", 1, true), ("HB9YYY", .phone, "20m", 1, false), ("F/HB9GUX", .cw, "40m", 2, true),
        ] as [(String, AwardModeGroup, String, Int, Bool)] {
            let c = try at(glance(call, log), mode, band)
            #expect(c.tally.qsos == qsos && c.callWorked == marked, "\(call)")
        }
    }

    @Test func anotherCallAreaIsAnotherStation() throws {
        let g = try glance("w1aw", [us("W1AW"), us("W1AW/P", "15m"), us("W1AW/4", "40m", "CW"), us("W1AW/7", "10m"),
                                    AwardTest.qso("W1AW/KH6", "17m", country: "Hawaii"), us("K1JT", "80m")])
        #expect(g.workedHere == ["20m Phone", "15m Phone"] && g.elsewhere == 3 && g.call == "W1AW")
        #expect(try glance("W1AW/4", [us("W1AW"), us("W1AW/4", "40m", "CW")]).workedHere == ["40m CW"])
        #expect(try glance("K1ABC", [us("W1AW")]).workedHere.isEmpty)
    }

    /// The Log card once showed the country's marks under a call never worked.
    @Test func aStationNeverWorkedHasNoMarksOfItsOwn() throws {
        let g = try glance("K1ABC", [us("W1AW"), us("K1JT", "40m", "CW")])
        #expect(g.rows.allSatisfy { $0.cells.allSatisfy { $0.station == .init() } } && g.contacts == 0)
        #expect(g.stationText == "not worked yet")
        #expect(g.entityText == "United States: worked on 2 bands, any station")
        #expect(try glance("KH6ABC", [us("W1AW")]).entityText == "Hawaii: not worked yet")
    }

    @Test func aStationsMarksAreItsOwnContactsAndConfirmations() throws {
        let g = try glance("W1AW", [us("W1AW"), us("W1AW"), us("K1JT", confirmed: [.lotw]), us("K1JT", "40m")])
        let c = try at(g, .phone, "20m")
        #expect(c.station.qsos == 2 && c.station.status(by: .any) == .worked && c.tally.status(by: .any) == .confirmed)
        #expect(try at(g, .phone, "40m").station == .init())
        #expect(g.contacts == 2 && g.stationText == "2 contacts")
    }

    @Test func aStationLoggedWithNoCountryIsStillWorked() throws {
        let g = try glance("W1AW", [us("W1AW") { ($0.country, $0.station) = (nil, nil) }])
        #expect(g.workedHere == ["20m Phone"] && g.contacts == 1 && g.entityContacts == 0)
    }

    @Test func aContactInAnOddModeStillCounts() throws {
        #expect(try glance("W1AW", [us("W1AW", "20m", "29")]).contacts == 1)
    }

    @Test func myOwnCallIsNotAStationToWork() throws {
        #expect(try glance("N8SDR", [us("W1AW")], myCall: "n8sdr").stationText == "is your own call")
        #expect(try glance("N8SDR/P", [us("W1AW")], myCall: "N8SDR").isMine)
        #expect(try !glance("N8SDS", [us("W1AW")], myCall: "N8SDR").isMine)
    }

    @Test func aClubsContactsAreNotMine() throws {
        func contest(_ call: String, _ band: String, _ station: String?) -> Qso {
            us(call, band) { $0.contest = ContestInfo(contestId: "CQ-WW-SSB", stationCallsign: station) }
        }
        let g = try glance("W1AW", [contest("W1AW", "20m", nil), contest("K1JT", "40m", "W1AW"), contest("K1JT", "15m", "n8sdr")], myCall: "N8SDR")
        #expect(g.bands == ["20m", "15m"])
    }

    @Test func aContactWithNoCountryOfItsOwnUsesTheStations() throws {
        func bare(_ call: String, _ band: String, _ mode: String, station: String?) -> Qso {
            us(call, band, mode) { ($0.country, $0.station) = (nil, StationInfo(country: station)) }
        }
        let log = [bare("W1AW", "20m", "USB", station: "United States"), bare("K1JT", "40m", "CW", station: nil),
                   bare("QQ0ZZZ", "15m", "FT8", station: "United States")]
        let g = try glance("W1AW", log)
        #expect(g.bands == ["40m", "20m", "15m"])
        #expect(try at(g, .phone, "20m").tally.qsos == 1 && at(g, .digital, "15m").tally.qsos == 1)
        #expect(try at(g, .cw, "40m") == .init())
        // The DXCC table counts only what carries its country, and says how many it left out.
        let t = AwardTest.table(.dxcc, log)
        #expect(t.worked() == 0 && t.withoutCountry == 3)
    }

    @Test func bandsInOrderAndOnlyTheOnesUsed() throws {
        let g = try glance("W1AW", [us("W1AW", "10m"), us("K1JT", "80m"), us("K1JT", "80M"), us("N5DX", "13cm", "FM")])
        #expect(g.bands == ["80m", "10m"])
        #expect(try at(g, .phone, "80m").tally.qsos == 2)
    }

    @Test func aCallThatNoLongerResolvesCountsByItsNumber() throws {
        let g = try glance("W1AW", [us("W1AW") { $0.dxcc = 291 }, us("QQ0ZZZ", "40m", "CW") { $0.dxcc = 291 }, us("QQ0YYY", "15m", "CW") { $0.dxcc = 999 }])
        #expect(try at(g, .cw, "40m").tally.qsos == 1)
        #expect(try at(g, .cw, "15m") == .init())
    }
}
