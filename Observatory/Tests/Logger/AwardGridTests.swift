import Foundation
import Testing
@testable import Observatory

/// Ported from AwardsServiceFfmaTests and the VUCC half of GridConfirmationRuleTests.
@Suite struct AwardGridTests {
    private static let four = FfmaGrids(text: "EN82 EN74 FN31 EM79")

    /// The grid is on the contact itself, as an import leaves it, or only on the station.
    private func q(_ grid: String?, station: String? = nil, _ confirmed: [ConfirmationSource] = [], band: String = "6m", date: Date = AwardTest.noon) -> Qso {
        AwardTest.qso("AA5HH", band, "FT8", grid: station, date: date, confirmed: confirmed) { $0.grid = grid }
    }
    private func ffma(_ qsos: [Qso], _ filter: AwardFilter = .init()) -> AwardTable {
        AwardTest.log(qsos, ffma: Self.four).result(for: .ffma, filter).table
    }
    private func status(_ t: AwardTable, _ grid: String) -> AwardStatus? { t[grid]?.total.status(by: .any) }

    @Test func everyRequiredGridIsNeededAtFirst() {
        let t = ffma([])
        #expect(t.target == 4 && t.rows.map(\.id) == ["EM79", "EN74", "EN82", "FN31"] && t.worked() == 0)
        #expect(t.rows.allSatisfy { $0.total.status(by: .any) == .needed })
    }

    @Test func ffmaTakesLotwAndCardsOnly() {
        let t = ffma([q("EN82", [.lotw]), q("EN74", [.card]), q("FN31", [.eqsl, .qrz])])
        #expect(t.confirmed(by: .any) == 2 && t.confirmed(by: .awardRules) == 2 && t.worked() == 3, "whichever rule is chosen")
        #expect(status(t, "FN31") == .worked && status(t, "EM79") == .needed)
    }

    @Test func ffmaLeavesOutOtherGridsAndBands() {
        let t = ffma([q("JN58", [.lotw]), q("EN82", [.lotw], band: "2m")])
        #expect(t.worked() == 0 && t["JN58"] == nil)
    }

    @Test func ffmaIgnoresTheBandAndModeFilters() {
        let old = UtcTime.make(2025, 1, 1)
        let log = [q("EN82"), q("EN74", date: old)]
        #expect(ffma(log, AwardFilter(band: "20m", mode: .exact("CW"))).worked() == 2)
        #expect(ffma(log, AwardFilter(from: UtcTime.make(2025, 6, 1))).workedIds == ["EN82"])
    }

    @Test func longGridsAreOneSquareAndStayConfirmed() {
        let t = ffma([q("EN82dk"), q("EN82fm", [.lotw]), q("EN82")])
        #expect(status(t, "EN82") == .confirmed && t["EN82"]?.total.qsos == 3 && t.confirmed(by: .awardRules) == 1)
    }

    @Test func theStationsGridCountsAndComesFirst() {
        #expect(status(ffma([q("EN82"), q(nil, station: "EN82", [.lotw])]), "EN82") == .confirmed)
        #expect(ffma([q("JN58", station: "EN74", [.lotw])]).workedIds == ["EN74"])
        let vucc = AwardTest.table(.vucc, [q(nil, station: "EN82dk", [.lotw]), q("AA00", station: "EN74")])
        #expect(vucc.workedIds == ["EN82", "EN74"])
    }

    // VUCC

    @Test func vuccUnderEitherRule() {
        let t = AwardTest.table(.vucc, [q("EN82", [.eqsl]), q("EN74", [.lotw]), q("EN75", [.qrz])])
        #expect(t.confirmed(in: "6m", by: .awardRules) == 1 && t.confirmed(in: "6m", by: .any) == 3)
        #expect(t["EN82"]?.total.status(by: .awardRules) == .worked)
    }

    @Test func vuccGoals() {
        let t = AwardTest.table(.vucc, [q("EN82"), q("EN82", band: "2M"), q("EN82", band: "20m"), q("EN8")])
        #expect(t.goals.map(\.column) == ["6m", "2m", "70cm", "23cm", "sat"] && t.goals.map(\.target) == [100, 100, 50, 25, 100])
        #expect(t.worked() == 1 && t.qsos() == 2 && t.worked(in: "2m") == 1)
    }
}

/// Ported from AwardsServiceSatellitesTests; SatelliteContact itself is tested with the reference data.
@Suite struct AwardSatelliteTests {
    private func sat(_ call: String, _ bird: String?, _ grid: String? = "EN61", state: String? = nil, country: String = "United States",
                     band: String = "70cm", confirmed: [ConfirmationSource] = []) -> Qso {
        var extra: AdifExtra = ["PROP_MODE": "SAT"]
        extra["SAT_NAME"] = bird
        return AwardTest.qso(call, band, country: country, state: state, grid: grid, confirmed: confirmed, extra: extra) { $0.grid = grid }
    }
    private func result(_ qsos: [Qso]) throws -> (table: AwardTable, sat: AwardResult.Satellites) {
        let r = AwardTest.log(qsos).result(for: .sat)
        return (r.table, try #require(r.satellites))
    }
    private let terrestrial = AwardTest.qso("W9ABC", "70cm", country: "United States", state: "TX", grid: "EM12")

    @Test func birdsMostWorkedFirst() throws {
        let r = try result([sat("N0CALL", "AO-7", "EM48"), sat("W1AW", "IO-117"), sat("K2XY", "io-117", "FN31"), terrestrial])
        #expect(r.sat.birds.map(\.name) == ["IO-117", "AO-7"] && r.sat.birds.map(\.total.qsos) == [2, 1])
        #expect(r.sat.birds[0].grids == 2)
        #expect(r.table.worked() == 3 && r.table.target == 100)
    }

    @Test func aGridCountsOnceAcrossBirds() throws {
        let r = try result([sat("W1AW", "IO-117", confirmed: [.lotw]), sat("K2XY", "AO-7"), sat("N0CALL", "IO-117", "FN31")])
        #expect(r.table.worked() == 2 && r.table.confirmed(by: .awardRules) == 1, "a later unconfirmed contact takes nothing away")
        #expect(r.sat.birds.first?.total.confirmedQsos(by: .awardRules) == 1)
    }

    @Test func statesAndEntitiesWorkedBySatelliteOnly() throws {
        let r = try result([sat("W1AW", "IO-117", state: "MN"), sat("K2XY", "IO-117", state: "MN"),
                            sat("VE3ABC", "IO-117", country: "Canada"), terrestrial])
        #expect(r.sat.states == 1 && r.sat.entities == 2)
    }

    @Test func aContactThatNamesNoBirdStillCounts() throws {
        let r = try result([sat("W1AW", nil)])
        #expect(r.table.worked() == 1 && r.sat.birds.isEmpty)
    }

    @Test func anUnusableGridCountsForTheBirdOnly() throws {
        let r = try result([sat("W1AW", "IO-117", nil), sat("K2XY", "IO-117", "XX")])
        #expect(r.table.worked() == 0 && r.sat.birds.map(\.total.qsos) == [2] && r.sat.birds[0].grids == 0)
    }

    @Test func vuccShowsSatelliteBesideTheBands() {
        let t = AwardTest.table(.vucc, [
            sat("W1AW", "IO-117"), sat("K2XY", "IO-117", "FN31"), sat("K3XY", "XW-2A", "EM10", band: "10m"),
            AwardTest.qso("N0CALL", "6m", grid: "EM48"),
        ])
        #expect(t.worked(in: "sat") == 3 && t.worked(in: "70cm") == 2 && t.worked(in: "6m") == 1)
        #expect(!t.columns.contains("10m") && t["EN61"]?.total.qsos == 1, "one contact, in two columns")
    }
}

/// Ported from AwardsServiceCountiesTests.
@Suite struct AwardCountyTests {
    private func us(_ call: String, _ state: String, _ county: String?, _ band: String = "20m", confirmed: [ConfirmationSource] = [],
                    extra: AdifExtra = [:]) -> Qso {
        AwardTest.us(call, state, band, county: county, confirmed: confirmed, extra: extra)
    }
    private func table(_ qsos: Qso..., filter: AwardFilter = .init()) -> AwardTable { AwardTest.table(.counties, qsos, filter) }

    @Test func aCountyCountsOnceWhateverBandOrMode() {
        let t = table(us("W1AW", "MN", "Hennepin"), us("W1AW", "MN", "Hennepin", "40m"), us("K2XY", "MN", "Ramsey"))
        #expect(t.worked() == 2 && t["MN,Hennepin"]?.total.qsos == 2)
        #expect(t.rows.filter { $0.group == "MN" && $0.total.qsos > 0 }.count == 2)
    }

    @Test func spellingsAndTheAdifFieldAreOneCounty() {
        let t = table(us("W1AW", "CA", "Los Angeles"), us("K2XY", "CA", "LOS ANGELES"),
                      us("K3ZZ", "CA", nil, extra: ["cnty": "CA,Los Angeles County"]))
        #expect(t.worked() == 1 && t.qsos() == 3)
    }

    @Test func whatDoesNotCount() {
        let english = AwardTest.qso("G0ABC", country: "England", state: "MN") { $0.station?.county = "Hennepin" }
        #expect(table(english, us("W1AW", "MN", nil), us("W1AW", "MN", "   "), us("W1AW", "MN", "Hennepin", extra: ["PROP_MODE": "SAT"])).worked() == 0)
    }

    @Test func cardsAndEqslConfirmButLotwDoesNot() {
        let t = table(us("W1AW", "MN", "Hennepin", confirmed: [.card]), us("W1AW", "MN", "Hennepin", "40m"),
                      us("K2XY", "MN", "Ramsey", confirmed: [.eqsl]), us("K3ZZ", "MN", "Anoka", confirmed: [.lotw]))
        #expect(t.worked() == 3 && t.confirmed(by: .any) == 2 && t.confirmed(by: .awardRules) == 2)
    }

    @Test func everyCountyIsListedWorkedOrNot() throws {
        let t = AwardTest.table(.counties, [
            AwardTest.qso("W1AW", country: "United States", state: "DE", date: UtcTime.make(2026, 5, 1)) { $0.station?.county = "Kent" },
            AwardTest.qso("W1AW", country: "United States", state: "DE", date: UtcTime.make(2026, 3, 1), confirmed: [.card]) { $0.station?.county = "Kent" },
        ])
        #expect(Set(t.rows.map(\.group)).count == 50 && t.rows.count == t.target && (3000...3200).contains(t.rows.count))
        #expect(t.rows.filter { $0.group == "TX" }.count == 254)
        let delaware = t.rows.filter { $0.group == "DE" }
        #expect(delaware.map(\.name) == ["Kent", "New Castle", "Sussex"] && delaware.map(\.total.qsos) == [2, 0, 0])
        let kent = try #require(delaware.first).total
        #expect(kent.first == UtcTime.make(2026, 3, 1) && kent.last == UtcTime.make(2026, 5, 1))
    }

    @Test func aBandNarrowsTheCount() {
        #expect(table(us("W1AW", "MN", "Hennepin"), us("K2XY", "MN", "Ramsey", "40m"), filter: AwardFilter(band: "20m")).worked() == 1)
    }
}
