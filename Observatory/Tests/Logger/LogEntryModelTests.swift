import Foundation
import Observation
import Testing
@testable import Observatory

@Observable @MainActor
final class FakeRadio: RadioLink {
    var reading = RadioReading(connected: true, frequencyHz: 14_237_500, mode: "USB", transmitting: false)
    private(set) var tuned: [(hz: Int64, mode: String?)] = []
    /// Called before it tunes.
    @ObservationIgnored var onTune: () -> Void = {}
    func tune(hz: Int64, mode: String?) {
        onTune()
        tuned.append((hz, mode))
        reading.frequencyHz = hz
        if let mode { reading.mode = mode }
    }
    func setMode(_ mode: String) { reading.mode = mode }
}

struct FakeLookup: CallsignLookup {
    var answers: [String: CallsignInfo] = [:]
    /// Calls whose answer waits until the gate opens.
    var slow: [String: AsyncStream<Void>] = [:]
    func lookup(_ callsign: String) async -> CallsignInfo? {
        if let gate = slow[callsign] { for await _ in gate { break } }
        return answers[callsign]
    }
}

@Suite("Log Entry") @MainActor
struct LogEntryModelTests {
    let clock = TestClock()
    let radio = FakeRadio()
    let store: QsoStore
    let settings = LoggerSettingsStore(url: nil)

    init() throws { store = try LoggerTest.store(now: clock.read) }

    func model(_ lookup: FakeLookup? = nil) -> LogEntryModel {
        LogEntryModel(book: LogBook(store: store, now: clock.read), radio: radio, settings: settings, lookup: lookup, pause: .zero)
    }

    static func info(_ call: String, _ name: String) -> CallsignInfo {
        var i = CallsignInfo(callsign: call)
        (i.name, i.city, i.state, i.county, i.grid, i.country, i.dxcc) = (name, "Newington", "CT", "Hartford", "FN31", "United States", 291)
        return i
    }

    @Test func logsWithTheRadiosBandModeAndFrequency() async throws {
        let m = model()
        m.type(call: "k1abc")
        // The dial moves after the call is typed: the contact must have where it is now.
        radio.reading.frequencyHz = 7_151_200
        radio.reading.mode = "LSB"
        #expect(await m.log())
        let q = try #require(try await store.recent().first)
        #expect(q.callsign == "K1ABC" && q.band == "40m" && q.mode == "SSB" && q.adifExtra["SUBMODE"] == "LSB")
        #expect(q.frequency == 7151.2)
        #expect(q.qsoDate == clock.now)
        #expect(m.call.isEmpty && m.lastLogged?.id == q.id)
    }

    @Test func typedValuesAreUsedWhenNotFollowingOrWithNoRadio() async throws {
        let m = model()
        m.setFollowsRadio(false)
        #expect(m.typedMhz == "14.2375" && m.typedMode == "USB", "starts from where the radio was")
        m.typedMhz = "7,150"
        #expect(m.frequencyKhz == 7150 && m.band == "40m")
        m.setFollowsRadio(true)
        #expect(m.frequencyKhz == 14237.5)
        radio.reading.connected = false
        #expect(m.frequencyKhz == 7150)
        radio.reading = RadioReading(connected: true, frequencyHz: 0, mode: "USB", transmitting: false)
        #expect(m.frequencyKhz == 7150)
    }

    @Test func outOfBandIsAWarningOnly() async throws {
        let m = model()
        #expect(m.outOfBand == nil)
        radio.reading.frequencyHz = 14_351_000
        #expect(m.outOfBand?.band == "20m")
        m.type(call: "K1ABC")
        #expect(await m.log())
    }

    @Test func theCallbookFillsTheForm() async throws {
        let m = model(FakeLookup(answers: ["W1AW": Self.info("W1AW", "Hiram")]))
        m.fields.grid = "FN20"
        m.type(call: "W1AW")
        #expect(try await LoggerTest.eventually { m.info != nil })
        #expect(m.fields.name == "Hiram" && m.fields.qth == "Newington, CT" && m.fields.county == "Hartford")
        #expect(m.fields.grid == "FN20", "what the operator typed stays")
        #expect(await m.log())
        let q = try #require(try await store.recent().first)
        #expect(q.dxcc == 291 && q.station?.state == "CT" && q.grid == "FN20" && q.country == "United States")
    }

    @Test func aNewCallDropsTheOldOnesDetails() async throws {
        let m = model(FakeLookup(answers: ["W1AW": Self.info("W1AW", "Hiram")]))
        m.type(call: "W1AW")
        #expect(try await LoggerTest.eventually { m.info != nil })
        m.fields.remarks = "Nice signal"
        m.fields.name = "Percy"
        m.type(call: "K1AB")
        #expect(m.info == nil && m.fields.qth.isEmpty && m.fields.county.isEmpty)
        #expect(m.fields.remarks == "Nice signal" && m.fields.name == "Percy")
    }

    @Test func aLateAnswerForAnEarlierCallIsIgnored() async throws {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let m = model(FakeLookup(answers: ["W1AW": Self.info("W1AW", "Hiram"), "K1ABC": Self.info("K1ABC", "Kim")], slow: ["W1AW": gate]))
        m.type(call: "W1AW")
        try await Task.sleep(for: .milliseconds(20))
        m.type(call: "K1ABC")
        #expect(try await LoggerTest.eventually { m.fields.name == "Kim" })
        open.yield()
        try await Task.sleep(for: .milliseconds(20))
        #expect(m.fields.name == "Kim" && m.info?.callsign == "K1ABC")
    }

    @Test func aDuplicateIsShownAndCanStillBeLogged() async throws {
        let m = model()
        m.type(call: "K1ABC")
        #expect(await m.log())
        clock.advance(12 * 60)
        m.type(call: "K1ABC")
        #expect(try await LoggerTest.eventually { m.duplicate != nil })
        #expect(m.duplicateWarning == "K1ABC already logged 12 min ago on 20m SSB")
        #expect(await m.log())
        #expect(try await store.count() == 2 && m.duplicate == nil)
    }

    @Test func aFailedSaveKeepsTheForm() async throws {
        let m = model()
        m.type(call: "K1ABC")
        m.fields.name = "Kim"
        await store.close()
        #expect(await m.log() == false)
        #expect(m.call == "K1ABC" && m.fields.name == "Kim")
        #expect(m.problem?.hasPrefix("QSO NOT saved") == true)
    }

    @Test func aHalfTypedContactComesBackAfterARestartAndIsNotLogged() async throws {
        let m = model()
        #expect(m.unfinished == nil)
        m.type(call: "K1ABC")
        m.setReport(received: "57")
        m.fields.remarks = "Nice signal"
        m.manualDate = Date(timeIntervalSince1970: 1_000_000)
        let saved = try JSONDecoder().decode(LogEntryModel.Unfinished.self, from: JSONEncoder().encode(#require(m.unfinished)))
        let next = model()
        next.putBack(saved)
        #expect(next.unfinished == m.unfinished && next.call == "K1ABC" && next.rstRcvd == "57")
        #expect(try await store.recent().isEmpty)
        // It never replaces what is being typed, and an emptied form keeps nothing.
        let busy = model()
        busy.type(call: "K1XYZ")
        busy.putBack(saved)
        #expect(busy.call == "K1XYZ")
        next.clear()
        #expect(next.unfinished == nil)
    }

    @Test func theActivatedParkStaysAndIsRemembered() async throws {
        let m = model()
        m.kind = .pota
        m.activatingPark = "US-0001"
        m.fields.park = "US-0002"
        m.type(call: "K1ABC")
        #expect(await m.log())
        #expect(m.activatingPark == "US-0001" && m.fields.park.isEmpty)
        let q = try #require(try await store.recent().first)
        #expect(q.adifExtra["MY_POTA_REF"] == "US-0001" && q.adifExtra["POTA_REF"] == "US-0002")
        let next = model()
        #expect(next.kind == .pota && next.activatingPark == "US-0001")
        next.kind = .general
        next.type(call: "K1XYZ")
        #expect(next.draft().myPark == nil, "a contact outside POTA mode carries no leftover park")
    }

    @Test func aSatelliteContactKeepsItsTransponder() async throws {
        let m = model()
        m.kind = .sat
        m.satellite = .init(name: "RS-44", uplinkMhz: 145.965, downlinkMhz: 435.64, upMode: "LSB", downMode: "USB")
        m.type(call: "K1ABC")
        #expect(m.frequencyKhz == 145_965 && m.band == "2m", "the radio's frequency is not used")
        #expect(await m.log())
        #expect(m.satellite.name == "RS-44")
    }

    @Test func aSpotFillsTheForm() {
        let m = model()
        radio.reading.connected = false
        m.take(.init(callsign: "3y0j", frequencyHz: 7_145_000, mode: "SSB", park: nil))
        #expect(m.call == "3Y0J" && m.typedMhz == "7.145" && m.typedMode == "LSB")
        m.take(.init(callsign: "K1ABC", frequencyHz: 14_250_000, mode: nil, park: "US-0002"))
        #expect(m.fields.remarks == "POTA US-0002" && m.typedMhz == "14.250")
        m.kind = .pota
        m.take(.init(callsign: "K1ABC", frequencyHz: nil, mode: nil, park: "US-0003"))
        #expect(m.fields.park == "US-0003")
    }

    @Test func returnTakesAChosenSuggestionAndOtherwiseLogs() async throws {
        let m = model()
        m.suggester = CallSuggester(worked: ["K1ABC"], known: ["K1ABX"])
        m.type(call: "K1AB")
        #expect(m.suggestions.map(\.call) == ["K1ABC", "K1ABX"] && m.chosenSuggestion == nil)
        m.chooseSuggestion(step: 1)
        m.chooseSuggestion(step: 1)
        m.chooseSuggestion(step: 1)
        await m.submit()
        #expect(m.call == "K1ABX" && m.suggestions.isEmpty)
        #expect(try await store.count() == 0)
        await m.submit()
        #expect(try await store.count() == 1)
    }

    @Test func theReceivedReportHoldsTheStrongestSignal() {
        let m = model()
        func hear(_ dbm: Double, snr: Double = 20, transmitting: Bool = false) {
            (radio.reading.signalDbm, radio.reading.snrDb, radio.reading.transmitting) = (dbm, snr, transmitting)
            m.radioChanged()
        }
        hear(-60)
        #expect(m.rstRcvd == "59", "nobody is being worked yet")
        m.type(call: "K1ABC")
        hear(-85)
        #expect(m.rstRcvd == "57")
        hear(-97)
        #expect(m.rstRcvd == "57")
        hear(-50, snr: 2)
        hear(-50, transmitting: true)
        #expect(m.rstRcvd == "57", "noise and my own signal do not count")
        hear(-63)
        #expect(m.rstRcvd == "59+10")
        m.setReport(received: "44")
        hear(-40)
        #expect(m.rstRcvd == "44", "a report the operator set stays")
        m.type(call: "K1ABD")
        #expect(m.rstRcvd == "59")
    }

    @Test func untouchedReportsFollowTheMode() {
        let m = model()
        #expect(m.rstSent == "59")
        radio.reading.mode = "CWU"
        m.radioChanged()
        #expect(m.rstSent == "599" && m.rstRcvd == "599")
    }

    @Test func anEmptyCallIsNotLogged() async throws {
        let m = model()
        #expect(await m.log() == false)
        #expect(try await store.count() == 0)
    }

    @Test func showsDistanceAndHeadingFromHome() async throws {
        var i = Self.info("DL1ABC", "Hans")
        (i.latitude, i.longitude) = (52.5, 13.4)
        let m = model(FakeLookup(answers: ["DL1ABC": i]))
        m.home = { StationIdentity(grid: "FN31pr") }
        m.type(call: "DL1ABC")
        #expect(try await LoggerTest.eventually { m.info != nil })
        #expect(m.pathText == "3,871 mi  ·  47°")
        try settings.update { $0.station.useMiles = false }
        #expect(m.pathText?.contains("km") == true)
    }
}
