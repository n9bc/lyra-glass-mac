import Foundation
import Testing
@testable import Observatory

@Suite("Band activity") @MainActor
struct BandActivityTests {
    let home = Maidenhead.center(of: "JJ00")!
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func report(_ call: String, from: String, at receiver: String = "JJ00", mhz: Double = 7.074) -> PskReception {
        PskReception(receiver: "RX", receiverLocator: receiver, sender: call, senderLocator: from, frequencyHz: Int64(mhz * 1_000_000), mode: "FT8", snr: -5, time: t0)
    }

    @Test func nearbyAndDistantAreRatedApart() {
        let far = (0..<12).map { report("F\($0)", from: "PM00") }
        let s = BandActivityRules.sample(far + [report("N1", from: "JJ01")], home: home, at: t0)
        let h = BandActivityRules.hearing([s])["40m"]
        #expect(h?.near == .poor && h?.far == .good)
    }

    @Test func onlyReceiversNearTheStationCountAndAStationCountsOnce() {
        let s = BandActivityRules.sample([report("A", from: "PM00", at: "PM01"), report("B", from: "PM00"), report("B", from: "PM00")], home: home, at: t0)
        #expect(s.far == ["40m": ["B"]] && s.near.isEmpty)
    }

    @Test func tooFewStationsGiveNoRating() {
        let s = BandActivityRules.sample([report("A", from: "PM00"), report("B", from: "PM00")], home: home, at: t0)
        #expect(BandActivityRules.hearing([s]).isEmpty && BandActivityRules.hearing([]).isEmpty)
    }

    @Test func levels() {
        #expect([0, 0.5, 2.9, 3, 9.9, 10].map(BandHearing.level) == [.none, .poor, .poor, .fair, .fair, .good])
    }

    @Test func oldSamplesAreForgottenWhenNothingNewArrives() async {
        let clock = Locked(t0), answers = Locked<[PskReporterClient.Answer]>([.reports((0..<4).map { report("F\($0)", from: "PM00") })])
        let m = BandActivityModel(ask: { answers.withLock { $0.isEmpty ? .failed("down") : $0.removeFirst() } }, home: { [home] in home }, now: { clock.withLock { $0 } })
        await m.poll()
        #expect(m.hearing["40m"]?.far == .fair && m.heardAt == t0)
        clock.withLock { $0 += 10 * 60 }
        await m.poll()
        #expect(m.hearing["40m"] != nil)
        clock.withLock { $0 += 11 * 60 }
        await m.poll()
        #expect(m.hearing.isEmpty && m.heardAt == nil)
    }

    @Test func theRequestSaysNothingAboutTheStationAndKeepsToOneInFiveMinutes() async throws {
        let settings = LoggerSettingsStore(url: nil), clock = Locked(t0)
        let http = FakeHttpTransport("<receptionReports></receptionReports>")
        let client = PskReporterClient(http: http, settings: settings, now: { clock.withLock { $0 } })
        #expect(await client.pollEverywhere() == .reports([]))
        #expect(await client.pollEverywhere() == .waiting)
        let query = try #require(http.requests.first?.url?.query())
        #expect(!query.lowercased().contains("callsign") && !query.contains("grid"))
        // With "who hears me" on, the two take turns within the same limit.
        try settings.update { $0.rbn.pskReporter = true }
        clock.withLock { $0 += 301 }
        #expect(await client.pollEverywhere() == .waiting)
        #expect(await client.poll(callsign: "W1AW") == .reports([]))
        clock.withLock { $0 += 301 }
        #expect(await client.pollEverywhere() == .reports([]))
        #expect(await client.poll(callsign: "W1AW") == .waiting)
        #expect(http.requests.count == 3)
    }
}
