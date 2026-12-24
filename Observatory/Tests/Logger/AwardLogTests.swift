import Foundation
import Testing
@testable import Observatory

/// What the award tests build contacts from.
enum AwardTest {
    static let noon = UtcTime.make(2026, 1, 1, 12)

    static func log(_ qsos: [Qso], myCall: String? = nil, ffma: FfmaGrids? = nil) -> AwardLog {
        let r = TestReference.data
        return AwardLog(qsos, myCall: myCall, cty: r.cty, counties: r.counties, ffmaGrids: ffma ?? r.ffma)
    }

    static func table(_ award: Award, _ qsos: [Qso], _ filter: AwardFilter = .init()) -> AwardTable {
        log(qsos).result(for: award, filter).table
    }

    static func qso(_ call: String, _ band: String = "20m", _ mode: String = "SSB", country: String? = nil, state: String? = nil,
                    grid: String? = nil, date: Date = noon, confirmed: [ConfirmationSource] = [], extra: AdifExtra = [:],
                    _ setup: (inout Qso) -> Void = { _ in }) -> Qso {
        LoggerTest.qso(call, band: band, mode: mode, date: date) { q in
            q.country = country
            q.station = StationInfo(grid: grid, country: country, state: state)
            q.adifExtra = extra
            for source in confirmed { _ = ConfirmationPolicy.record(&q, source: source, rcvdDate: noon) }
            setup(&q)
        }
    }

    static func us(_ call: String, _ state: String?, _ band: String = "20m", _ mode: String = "SSB",
                   county: String? = nil, confirmed: [ConfirmationSource] = [], extra: AdifExtra = [:]) -> Qso {
        qso(call, band, mode, country: "United States", state: state, confirmed: confirmed, extra: extra) { $0.station?.county = county }
    }
}

extension AwardTable {
    subscript(id: String) -> AwardRow? { rows.first { $0.id == id } }
    var workedIds: Set<String> { Set(rows.filter { $0.total.qsos > 0 }.map(\.id)) }
}

/// Ported from AwardsServiceAwardsTests, with DXCC added.
@Suite struct AwardLogTests {
    private func table(_ award: Award, _ qsos: [Qso], _ filter: AwardFilter = .init()) -> AwardTable { AwardTest.table(award, qsos, filter) }
    private func qso(_ call: String, _ band: String = "20m", _ mode: String = "SSB", country: String? = nil,
                     confirmed: [ConfirmationSource] = [], _ setup: (inout Qso) -> Void = { _ in }) -> Qso {
        AwardTest.qso(call, band, mode, country: country, confirmed: confirmed, setup)
    }

    // WAS

    @Test func statesComeFromTheStateTheQthOrTheEntity() {
        let t = table(.was, [
            AwardTest.us("W8ABC", "OH"), AwardTest.us("W8GHI", "OH", "40m"),
            qso("KL7XYZ", country: "Alaska"),
            qso("W5DEF", country: "United States") { $0.station?.qth = "Dallas, TX" },
            qso("JA1ABC", country: "Japan") { $0.station?.state = "TX" },
        ])
        #expect(t.workedIds == ["OH", "AK", "TX"])
        #expect(t.worked() == 3 && t.target == 50 && t.rows.count == 50, "every state is listed, worked or not")
        #expect(t["OH"]?.total.qsos == 2 && t["OH"]?.cells.keys.sorted() == ["20m", "40m"])
        #expect(t["TX"]?.total.qsos == 1, "not the Japanese one")
    }

    @Test func aBandFilterLimitsTheCount() {
        let t = table(.was, [AwardTest.us("W8ABC", "OH"), AwardTest.us("W5DEF", "TX", "40m")], AwardFilter(band: "20M"))
        #expect(t.workedIds == ["OH"])
    }

    @Test func fiveBandWasLeavesOutOtherBands() {
        let t = table(.was, [AwardTest.us("W8ABC", "OH"), AwardTest.us("W8ABC", "OH", "40m"), AwardTest.us("W5DEF", "TX"),
                             AwardTest.us("W6GHI", "CA", "6m")])
        #expect(t.goals.map(\.column) == ["80m", "40m", "20m", "15m", "10m"] && t.goals.allSatisfy { $0.target == 50 })
        #expect(t.goals.map { t.worked(in: $0.column) } == [0, 1, 2, 0, 0])
        #expect(!t.reachedEveryGoal(by: .any))
    }

    @Test func fiveBandWasNeedsEveryStateConfirmedOnEveryBand() {
        let states = TestReference.data.counties.states
        var all = AwardBands.fiveBand.flatMap { band in states.map { AwardTest.us("W1AW", $0, band, confirmed: [.lotw]) } }
        #expect(table(.was, all).reachedEveryGoal(by: .awardRules))
        all[7].qsl = nil
        #expect(!table(.was, all).reachedEveryGoal(by: .awardRules))
    }

    // WAZ

    @Test func zonesComeFromTheContactOrTheCall() {
        let t = table(.waz, [
            qso("W1AW", country: "United States") { $0.station?.cqZone = 5 }, qso("JA1ABC", country: "Japan"),
            qso("DL1ABC") { $0.station?.cqZone = 41 },
        ])
        #expect(t.workedIds == ["5", "25"] && t.target == 40 && t.rows.count == 40)
        #expect(t["25"]?.detail == "Japan")
    }

    // WPX

    @Test func prefixesAreCountedOnce() {
        let t = table(.wpx, [qso("N8AAA"), qso("N8BBB", "40m"), qso("VK9/N8SDR")])
        #expect(t.workedIds == ["N8", "VK9"] && t.target == nil)
        #expect(t["N8"]?.detail == "N8AAA, N8BBB" && t["N8"]?.cells.count == 2)
    }

    // WAC

    @Test func sixContinentsAndAntarcticaBeside() {
        func on(_ continent: String?, _ call: String, _ country: String?) -> Qso { qso(call, country: country) { $0.continent = continent } }
        let five = [on("NA", "W1AW", "United States"), on("SA", "PY2ABC", "Brazil"), on("EU", "DL1ABC", "Germany"),
                    on("as", "JA1ABC", "Japan"), on("AF", "ZS1ABC", "South Africa")]
        #expect(table(.wac, five).worked() == 5)
        let t = table(.wac, five + [on(nil, "VK2ABC", "Australia"), on("AN", "KC4AAA", "Antarctica")])
        #expect(t.worked() == 6 && t.target == 6)
        #expect(t["AN"]?.standing == .extra && t["AN"]?.total.qsos == 1)
        #expect(t["OC"]?.detail == "Australia")
    }

    // DXCC

    @Test func fiveBandDxccCountsEntitiesOnEachBand() {
        let t = table(.dxcc, [qso("JA1ABC", country: "Japan"), qso("DL1ABC", country: "Germany"), qso("JA2DEF", "15m", country: "Japan")])
        #expect(t.worked(in: "20m") == 2 && t.worked(in: "15m") == 1 && t.worked() == 2)
        #expect(t.goals.allSatisfy { $0.target == 100 })
    }

    @Test func aModeFilterIsExactOrAGroup() {
        let log = [qso("JA1ABC", "20m", "CW", country: "Japan"), qso("DL1ABC", "20m", "USB", country: "Germany"),
                   qso("G4ABC", "20m", "ft8", country: "England")]
        func worked(_ mode: AwardFilter.Mode) -> [String] { table(.dxcc, log, AwardFilter(mode: mode)).rows.filter { $0.total.qsos > 0 }.map(\.name) }
        #expect(worked(.exact("CW")) == ["Japan"])
        #expect(worked(.exact("FT8")) == ["England"])
        #expect(worked(.group(.phone)) == ["Fed. Rep. of Germany"])
        #expect(worked(.group(.digital)) == ["England"])
    }

    @Test func oneEntityHoweverItWasLogged() {
        let t = table(.dxcc, [
            qso("DL1ABC", country: "Fed. Rep. of Germany") { $0.dxcc = 230 }, qso("DL2ABC", "40M", country: "Germany"),
            qso("DL3ABC", country: "Allemagne"), qso("DL4ABC", country: "Germany") { $0.dxcc = 0 },
        ])
        #expect(t.worked() == 1 && t["230"]?.total.qsos == 4 && t["230"]?.name == "Fed. Rep. of Germany" && t["230"]?.detail == "DL")
        #expect(t["230"]?.cells.keys.sorted() == ["20m", "40m"], "one column whatever the case")
    }

    @Test func areasOnlyTheWaeListKnowsCountForTheirEntity() {
        let t = table(.dxcc, [qso("IT9ABC", country: "Sicily"), qso("I2ABC", country: "Italy")])
        #expect(t.worked() == 1 && t["248"]?.total.qsos == 2)
    }

    @Test func aDeletedEntityCountsButNotForTheChallenge() {
        let t = table(.dxcc, [qso("OK1ABC", country: "Czechoslovakia", confirmed: [.card]) { $0.dxcc = 218 },
                              qso("DL1ABC", country: "Germany", confirmed: [.card])])
        #expect(t.worked() == 2 && t["218"]?.standing == .unlisted && t["218"]?.name == "Czechoslovakia")
        #expect(t.challengeScore(by: .awardRules) == 1)
        #expect(t.target == 340 && t.rows.count == 341)
    }

    @Test func theChallengeCountsConfirmedBandSlots() {
        let bands = ["160m", "60m", "20m", "6m", "2m"]
        let t = table(.dxcc, bands.map { qso("DL1ABC", $0, country: "Germany", confirmed: [.lotw]) }
            + [qso("DL1ABC", "40m", country: "Germany", confirmed: [.eqsl]), qso("DL1ABC", "80m", country: "Germany")])
        #expect(t.challengeScore(by: .awardRules) == 3, "not 60 m or 2 m")
        #expect(t.challengeScore(by: .any) == 4)
    }

    @Test func aContinentNarrowsWhatIsNeededToo() {
        let t = table(.dxcc, [qso("DL1ABC", country: "Germany"), qso("JA1ABC", country: "Japan")], AwardFilter(continent: "EU"))
        #expect(t.workedIds == ["230"] && t.rows.allSatisfy { $0.group == "EU" } && t.target == t.rows.count)
    }

    @Test func datesAreWholeUtcDaysBothIncluded() {
        let days = [UtcTime.make(2026, 3, 1, 23, 59), UtcTime.make(2026, 3, 2), UtcTime.make(2026, 3, 3, 23, 59, 59), UtcTime.make(2026, 3, 4)]
        let log = days.map { day in qso("DL1ABC", country: "Germany") { $0.qsoDate = day } }
        let t = table(.dxcc, log, AwardFilter(from: UtcTime.make(2026, 3, 2, 15), to: UtcTime.make(2026, 3, 3)))
        #expect(t["230"]?.total.qsos == 2 && t["230"]?.total.first == days[1] && t["230"]?.total.last == days[2])
    }

    // Islands and parks

    @Test func islands() {
        func island(_ ref: String, _ confirmed: [ConfirmationSource] = []) -> Qso { AwardTest.qso("G1ABC", confirmed: confirmed, extra: ["iota": ref]) }
        let log = [island("eu-005", [.eqsl]), island("EU-005"), island("NA-001", [.card]), island(" "), qso("W1AW")]
        let t = table(.iota, log)
        #expect(t.workedIds == ["EU-005", "NA-001"] && t["EU-005"]?.group == "EU" && t.qsos() == 3)
        #expect(t.confirmed(by: .any) == 2 && t.confirmed(by: .awardRules) == 1)
        #expect(table(.iota, log, AwardFilter(continent: "NA")).workedIds == ["NA-001"])
    }

    @Test func parksHuntedAndActivated() {
        let t = table(.pota, [
            AwardTest.qso("W1AW", extra: ["pota_ref": "us-0001, US-0002"]),
            AwardTest.qso("W2AW", extra: ["POTA_REF": "US-0001", "MY_POTA_REF": "US-0003"]),
            AwardTest.qso("W3AW", extra: ["MY_POTA_REF": "US-0001,"]), qso("W4AW"),
        ])
        #expect(t.workedIds == ["US-0001", "US-0002", "US-0003"])
        #expect(t.worked(in: AwardLog.hunted) == 2 && t.worked(in: AwardLog.activated) == 2)
        #expect(t.qsos(in: AwardLog.hunted) == 3 && t.qsos(in: AwardLog.activated) == 2)
        #expect(t["US-0001"]?.total.qsos == 3)
    }

    // Whose contacts

    @Test func contactsUnderAnotherCallAreLeftOut() {
        func under(_ call: String?, _ band: String) -> Qso {
            qso("DL1ABC", band, country: "Germany") { $0.contest = ContestInfo(contestId: "CQ-WW-SSB", stationCallsign: call) }
        }
        let log = [under(nil, "20m"), under("n9bc", "15m"), under("W9CLUB", "40m")]
        for (myCall, bands) in [("N9BC", ["20m", "15m"]), (nil, ["20m"])] as [(String?, [String])] {
            let t = AwardTest.log(log, myCall: myCall).result(for: .dxcc).table
            #expect(t.columns == bands, "\(myCall ?? "no call")")
        }
    }
}

/// A small log whose every total was worked out by hand.
@Suite struct AwardTotalsTests {
    /// Nine contacts of my own, and one made under a club call.
    static let qsos: [Qso] = {
        let us = "United States"
        return [
            AwardTest.qso("W1AW", "20m", "CW", country: us, state: "CT", grid: "FN31", confirmed: [.lotw]),
            AwardTest.qso("W1AW", "6m", "FT8", country: us, state: "CT", grid: "FN31pr", confirmed: [.eqsl]),
            AwardTest.qso("K5ABC", "6m", "FT8", country: us, state: "TX", grid: "EM12", confirmed: [.lotw]) { $0.station?.cqZone = 4 },
            AwardTest.qso("K5ABC", "20m", "SSB", country: us, state: "TX", confirmed: [.card], extra: ["CNTY": "TX,Dallas"]),
            AwardTest.qso("DL1ABC", "20m", "SSB", country: "Germany", confirmed: [.qrz]),
            AwardTest.qso("DL1ABC", "40m", "CW", country: "Germany", confirmed: [.lotw, .eqsl]),
            AwardTest.qso("JA1ABC", "15m", "FT8", country: "Japan", extra: ["IOTA": "AS-007"]),
            AwardTest.qso("K9XYZ", "70cm", "SSB", country: us, state: "IL", grid: "EN52", confirmed: [.lotw],
                          extra: ["PROP_MODE": "SAT", "SAT_NAME": "RS-44", "CNTY": "IL,Cook"]),
            AwardTest.qso("KH6ABC", "20m", "SSB", country: "Hawaii", extra: ["POTA_REF": "US-0001"]),
            AwardTest.qso("PY2ABC", "20m", "SSB", country: "Brazil", confirmed: [.lotw]) { $0.contest = ContestInfo(stationCallsign: "W9CLUB") },
        ]
    }()

    //                      worked, any confirmation, LoTW or card
    static let expected: [(Award, Int, Int, Int)] = [
        (.dxcc, 4, 2, 2),      // US, Germany; Japan and Hawaii unconfirmed
        (.was, 4, 3, 3),       // CT TX IL; HI unconfirmed
        (.waz, 5, 3, 3),       // 5 (W1), 4 (K5, stored), 14 (DL); 25 and 31 unconfirmed.
                               // cty.dat puts every US call with no stored zone in 5
        (.wpx, 6, 4, 4),       // W1 K5 DL1 K9; JA1 KH6
        (.wac, 4, 2, 2),       // NA EU; AS OC
        (.vucc, 3, 3, 2),      // EM12 EN52; FN31 by eQSL only
        (.ffma, 2, 1, 1),      // FN31 worked, EM12 confirmed
        (.counties, 1, 1, 1),  // Dallas; the Cook county contact was by satellite
        (.iota, 1, 0, 0),
        (.pota, 1, 0, 0),
        (.sat, 1, 1, 1),
    ]

    @Test func everyAwardIsCovered() { #expect(Set(Self.expected.map(\.0)) == Set(Award.allCases)) }

    @Test(arguments: expected) func totals(award: Award, worked: Int, any: Int, awardRules: Int) {
        let t = AwardTest.log(Self.qsos, myCall: "N9BC").result(for: award).table
        #expect(t.worked() == worked && t.confirmed(by: .any) == any && t.confirmed(by: .awardRules) == awardRules,
                "worked \(t.workedIds.sorted()), any \(t.confirmed(by: .any)), rules \(t.confirmed(by: .awardRules))")
    }

    @Test func dxccByBandModeAndChallenge() {
        let t = AwardTest.log(Self.qsos, myCall: "N9BC").result(for: .dxcc).table
        #expect(t.columns == ["40m", "20m", "15m", "6m", "70cm"])
        #expect(t.columns.map { t.worked(in: $0) } == [1, 3, 1, 1, 1])
        #expect(t.columns.map { t.confirmed(in: $0, by: .any) } == [1, 2, 0, 1, 1])
        #expect(t.columns.map { t.confirmed(in: $0, by: .awardRules) } == [1, 1, 0, 1, 1])
        #expect(AwardModeGroup.allCases.map { t.worked(in: $0) } == [3, 2, 2])
        #expect(AwardModeGroup.allCases.map { t.confirmed(in: $0, by: .awardRules) } == [1, 2, 1])
        #expect(t.challengeScore(by: .awardRules) == 3 && t.challengeScore(by: .any) == 4)
    }
}
