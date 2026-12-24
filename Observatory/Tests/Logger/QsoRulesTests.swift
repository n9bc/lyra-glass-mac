import Foundation
import Testing
@testable import Observatory

/// Ported from QsoIdentityTests, M001FrequencyKhzRepairTests, BandHelperTests and the
/// AdifFieldNormalizer cases identity depends on.
@Suite struct QsoRulesTests {
    let at = UtcTime.make(2026, 11, 20, 23, 30)

    // Identity

    @Test func identityIgnoresSecondsCaseAndBandSpelling() {
        let key = QsoIdentity.key(callsign: "VO1AW", qsoDate: at, band: "40m")
        #expect(QsoIdentity.key(callsign: " vo1aw ", qsoDate: at + 59, band: " 40M") == key)
        #expect(QsoIdentity.key(callsign: "VO1AW", qsoDate: at + 60, band: "40m") != key)
        #expect(QsoIdentity.key(callsign: "VO1AW", qsoDate: at, band: "30m") != key)
        #expect(QsoIdentity.key(callsign: "VO1AW/P", qsoDate: at, band: "40m") != key)
    }

    @Test func identityIgnoresModeAndTheTimeOnText() {
        let udp = LoggerTest.qso("VO1AW", band: "40m", mode: "DATA", date: at, timeOn: "2330")
        let file = LoggerTest.qso("VO1AW", band: "40m", mode: "MFSK", date: at, timeOn: "233000")
        #expect(QsoIdentity.key(udp) == QsoIdentity.key(file))
    }

    @Test func anUnknownBandStillMatchesItself() {
        #expect(QsoIdentity.key(callsign: "A", qsoDate: at, band: "5m") == QsoIdentity.key(callsign: "a", qsoDate: at, band: "5M"))
        #expect(QsoIdentity.key(callsign: "A", qsoDate: at, band: nil) == QsoIdentity.key(callsign: "A", qsoDate: at, band: ""))
    }

    // Ownership

    @Test(arguments: [(nil, true), ("", true), ("  ", true), ("n9bc", true), (" N9BC ", true), ("W1AW", false)] as [(String?, Bool)])
    func aContactIsPersonalUnlessMadeUnderAnotherCall(call: String?, personal: Bool) {
        let q = LoggerTest.qso { $0.contest = ContestInfo(stationCallsign: call) }
        #expect(QsoOwnership.isPersonal(q, myCall: "N9BC") == personal)
    }

    @Test func withNoStationCallOnlyUnmarkedContactsArePersonal() {
        #expect(QsoOwnership.isPersonal(LoggerTest.qso(), myCall: nil))
        #expect(!QsoOwnership.isPersonal(LoggerTest.qso { $0.contest = ContestInfo(stationCallsign: "W1AW") }, myCall: ""))
    }

    // Confirmation

    @Test func onlyLotwAndCardsCountForAwards() {
        let lotw = LoggerTest.qso { $0.qsl = QslStatus(lotw: .init(rcvd: "y")) }
        let card = LoggerTest.qso { $0.qsl = QslStatus(rcvd: "Y") }
        let eqsl = LoggerTest.qso { $0.qsl = QslStatus(eqsl: .init(rcvd: "Y")) }
        let qrz = LoggerTest.qso { $0.qsl = QslStatus(qrz: .init(rcvd: "Y")) }
        let sent = LoggerTest.qso { $0.qsl = QslStatus(sent: "Y", lotw: .init(sent: "Y")) }
        #expect([lotw, card, eqsl, qrz, sent].map(ConfirmationPolicy.any) == [true, true, true, true, false])
        #expect([lotw, card, eqsl, qrz, sent].map(ConfirmationPolicy.awardRules) == [true, true, false, false, false])
    }

    @Test func recordingAConfirmationTwiceKeepsTheFirstDate() {
        var q = LoggerTest.qso()
        for source in [ConfirmationSource.lotw, .eqsl, .qrz, .card] {
            #expect(ConfirmationPolicy.record(&q, source: source, rcvdDate: at))
            #expect(!ConfirmationPolicy.record(&q, source: source, rcvdDate: at + 86400))
        }
        #expect(q.qsl?.lotw?.rcvdDate == at && q.qsl?.rcvdDate == at && q.lotwSyncStatus == .synced)
    }

    // Frequency repair

    @Test(arguments: [("20m", 14.075287), ("20m", 14.074), ("17m", 18.1), ("6m", 50.125), ("40m", 7.074), ("2m", 144.174),
                      ("630m", 0.474), ("2200m", 0.137), ("20M", 14.074), (" 20m ", 14.074)])
    func megahertzInTheKilohertzFieldNeedsRepair(band: String, stored: Double) {
        #expect(FrequencyRepair.needsRepair(band: band, frequencyKhz: stored))
        #expect(!FrequencyRepair.needsRepair(band: band, frequencyKhz: FrequencyRepair.repaired(stored)))
    }

    @Test(arguments: [("20m", 14075.287), ("40m", 7074), ("6m", 50313), ("160m", 1810), ("630m", 474), ("630m", 472), ("630m", 479),
                      ("2200m", 137), ("2200m", 135.7), ("2200m", 137.8), (nil, 14.074), ("", 14.074), ("   ", 14.074),
                      ("Unknown", 14.074), ("11m", 27.005), ("20m", nil), ("20m", 0), ("20m", -14.074), ("20m", 7074), ("20m", 999_999)]
          as [(String?, Double?)])
    func everythingElseIsLeftAlone(band: String?, stored: Double?) {
        #expect(!FrequencyRepair.needsRepair(band: band, frequencyKhz: stored))
    }

    @Test func theRepairFixesOnlyBrokenRowsAndQueuesNothing() async throws {
        let store = try LoggerTest.store()
        let broken = try await store.create(LoggerTest.qso("W1AW") { $0.frequency = 14.075287; $0.qrzSyncStatus = .synced })
        let fine = try await store.create(LoggerTest.qso("K2ABC") { $0.frequency = 14074 })
        let low = try await store.create(LoggerTest.qso("N9BC", band: "630m") { $0.frequency = 474 })
        let report = try await store.repairFrequencies()
        #expect(report.examined == 3 && report.changed == 1)
        #expect(report.details[0].contains("W1AW") && report.details[0].contains("14.075287") && report.details[0].contains("14075.287"))
        let after = try #require(try await store.get(broken.id))
        #expect(after.frequency == 14075.287 && after.qrzSyncStatus == .synced && after.updatedAt == broken.updatedAt)
        #expect(try await store.get(fine.id)?.frequency == 14074)
        #expect(try await store.get(low.id)?.frequency == 474)
        #expect(try await store.repairFrequencies().changed == 0)
    }

    // Bands

    @Test(arguments: [(135_700, "2200m"), (137_800, "2200m"), (472_000, "630m"), (479_000, "630m"), (1_800_000, "160m"), (2_000_000, "160m"),
                      (3_500_000, "80m"), (3_999_999, "80m"), (5_330_500, "60m"), (5_400_000, "60m"), (7_000_000, "40m"), (7_299_999, "40m"),
                      (10_100_000, "30m"), (10_150_000, "30m"), (14_000_000, "20m"), (14_350_000, "20m"), (18_068_000, "17m"), (18_168_000, "17m"),
                      (21_000_000, "15m"), (21_450_000, "15m"), (24_890_000, "12m"), (24_990_000, "12m"), (28_000_000, "10m"), (29_700_000, "10m"),
                      (50_000_000, "6m"), (54_000_000, "6m"), (144_000_000, "2m"), (148_000_000, "2m"), (222_000_000, "1.25m"), (225_000_000, "1.25m"),
                      (420_000_000, "70cm"), (450_000_000, "70cm"), (902_000_000, "33cm"), (928_000_000, "33cm"), (1_240_000_000, "23cm"), (1_300_000_000, "23cm")])
    func aFrequencyNamesItsBand(hz: Int64, band: String) { #expect(BandHelper.band(hz: hz) == band) }

    @Test(arguments: [0, 135_699, 137_801, 300_000, 471_999, 479_001, 500_000, 1_799_999, 2_000_001, 2_500_000, 5_000_000,
                      100_000_000, 500_000_000, 1_000_000_000, -14_000_000])
    func anythingElseIsUnknown(hz: Int64) { #expect(BandHelper.band(hz: hz) == "Unknown") }

    @Test(arguments: [(14.2, "20m"), (7.1, "40m"), (3.7, "80m"), (21.3, "15m"), (28.5, "10m"), (144.3, "2m")])
    func megahertzNameTheirBand(mhz: Double, band: String) { #expect(BandHelper.band(mhz: mhz) == band) }

    // Times

    @Test func timesAreParsedStrictlyInUtc() {
        #expect(UtcTime.parse(day: "20261120", time: "2330") == at)
        #expect(UtcTime.parse(day: "20261120", time: "233059") == at + 59)
        for (d, t) in [("20260230", "0000"), ("2026112", "0000"), ("20261120", "2460"), ("20261120", "12"), ("20261320", nil), ("2026112x", nil)] {
            #expect(UtcTime.parse(day: d, time: t) == nil, "\(d) \(t ?? "")")
        }
        #expect(UtcTime.yyyyMMdd(at) == "20261120" && UtcTime.hhmmss(at + 59) == "233059" && UtcTime.startOfDay(at) == UtcTime.make(2026, 11, 20))
    }
}
