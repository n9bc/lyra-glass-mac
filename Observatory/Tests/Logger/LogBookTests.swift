import Foundation
import Testing
@testable import Observatory

@Suite("Log book: logging and editing one contact")
struct LogBookTests {
    let clock = TestClock()
    let store: QsoStore
    let book: LogBook

    init() throws {
        store = try LoggerTest.store(now: clock.read)
        book = LogBook(store: store, now: clock.read)
    }

    // MARK: Duplicates (ported from QsoServiceDupeCheckTests)

    @Test func theDuplicateWindowIsThirtyMinutes() async throws {
        try await book.log(QsoDraft(callsign: "K1ABC", date: clock.now, band: "20m", mode: "FT8"))
        clock.advance(12 * 60)
        let dupe = try #require(try await book.recentDuplicate(callsign: "k1abc", band: "20m", mode: "FT8"))
        #expect(dupe.callsign == "K1ABC")
        #expect(LogBook.duplicateWarning(dupe, now: clock.now) == "K1ABC already logged 12 min ago on 20m FT8")
        clock.advance(18 * 60)
        #expect(try await book.recentDuplicate(callsign: "K1ABC", band: "20m", mode: "FT8") != nil)
        clock.advance(1)
        #expect(try await book.recentDuplicate(callsign: "K1ABC", band: "20m", mode: "FT8") == nil)
    }

    @Test func anotherBandOrModeIsNoDuplicate() async throws {
        try await book.log(QsoDraft(callsign: "K1ABC", date: clock.now, band: "20m", mode: "FT8"))
        #expect(try await book.recentDuplicate(callsign: "K1ABC", band: "40m", mode: "FT8") == nil)
        #expect(try await book.recentDuplicate(callsign: "K1ABC", band: "20m", mode: "CW") == nil)
    }

    @Test(arguments: [("", "20m", "FT8"), ("K1ABC", "", "FT8"), ("K1ABC", "20m", ""), ("   ", "20m", "FT8")])
    func aBlankPartIsNoDuplicate(call: String, band: String, mode: String) async throws {
        try await store.create(LoggerTest.qso(call, band: band, mode: mode))
        #expect(try await book.recentDuplicate(callsign: call, band: band, mode: mode) == nil)
    }

    @Test(arguments: [(20.0, "just now"), (90, "1 min ago"), (12 * 60, "12 min ago"), (-5, "just now")] as [(Double, String)])
    func theAgeIsInWholeMinutes(seconds: Double, text: String) {
        var q = LoggerTest.qso("K1ABC", mode: "FT8")
        q.createdAt = clock.now
        #expect(LogBook.duplicateWarning(q, now: clock.now + seconds) == "K1ABC already logged \(text) on 20m FT8")
    }

    // MARK: Location (ported from QsoServiceLocationCaptureTests)

    func draft(state: String? = nil, county: String? = nil) -> QsoDraft {
        var d = QsoDraft(callsign: "w1aw ", date: UtcTime.make(2026, 7, 22, 12), band: "20m", mode: "CW")
        (d.country, d.state, d.county) = ("United States", state, county)
        return d
    }

    @Test(arguments: [("Hennepin", "Hennepin"), ("MN,Hennepin", "Hennepin"), (nil, nil), ("", nil), ("   ", nil)] as [(String?, String?)])
    func countyIsStoredAsItsBareName(sent: String?, stored: String?) async throws {
        let q = try await book.log(draft(state: "MN", county: sent))
        #expect(q.callsign == "W1AW")
        #expect(q.timeOn == "120000")
        #expect(q.station?.state == "MN")
        #expect(q.station?.county == stored)
        #expect(q.country == "United States" && q.station?.country == "United States")
        #expect(try await store.get(q.id) == q, "on disk before it counts as logged")
    }

    @Test func aContactWithStateAndCountyCountsForUsaCa() async throws {
        let q = try await book.log(draft(state: "MN", county: "Hennepin"))
        let counties = CountyDatabase(text: "MN,Hennepin")
        #expect(counties.placement(q, state: "MN") == .init(state: "MN", county: "Hennepin"))
    }

    @Test func parksAndSatellitesBecomeTheirAdifFields() throws {
        var d = draft()
        (d.myPark, d.park, d.submode) = ("us-0001", " us-0002 ", "USB")
        var q = d.qso()
        #expect(q.adifExtra["MY_POTA_REF"] == "US-0001")
        #expect(q.adifExtra["POTA_REF"] == "US-0002")
        #expect(q.adifExtra["PROP_MODE"] == nil)

        d = QsoDraft(callsign: "K1ABC", date: clock.now)
        d.satellite = .init(name: "ao-91", uplinkMhz: 435.25, downlinkMhz: 145.96, upMode: "FM", downMode: "FM")
        q = d.qso()
        #expect(q.frequency == 435_250)
        #expect(q.band == "70cm", "taken from the uplink when nothing else gave a band")
        #expect(q.mode == "FM")
        #expect(q.adifExtra["PROP_MODE"] == "SAT")
        #expect(q.adifExtra["SAT_NAME"] == "AO-91")
        #expect(q.adifExtra["FREQ_RX"] == "145.960000")
        #expect(q.adifExtra["DOWN_MODE"] == "FM")
    }

    // MARK: Editing (ported from QsoEditPersistenceTests)

    /// As an import leaves it: name, grid and country on the QSO and again on its station.
    func imported(_ setup: (inout Qso) -> Void = { _ in }) async throws -> String {
        try await store.create(LoggerTest.qso("N9GRID", date: UtcTime.make(2026, 7, 26, 12), timeOn: "120000") {
            ($0.name, $0.grid, $0.country) = ("OrigName", "AA00", "United States")
            $0.station = StationInfo(name: "OrigName", grid: "AA00", country: "United States")
            $0.qrzSyncStatus = .synced
            setup(&$0)
        }).id
    }

    func edit(_ id: String, _ setup: (inout QsoEdit) -> Void) async throws -> Qso {
        var e = QsoEdit()
        setup(&e)
        _ = try await book.edit(id, e)
        return try #require(try await store.get(id))
    }

    @Test func anEditedNameGridAndCountryStick() async throws {
        let id = try await imported()
        let q = try await edit(id) { ($0.name, $0.grid, $0.country) = ("NewName", "BB11", "Canada") }
        #expect(q.grid == "BB11" && q.station?.grid == "BB11")
        #expect(q.name == "NewName" && q.station?.name == "NewName")
        #expect(q.country == "Canada" && q.station?.country == "Canada")
        #expect(q.qrzSyncStatus == .modified, "the correction must go up again")
    }

    @Test func aFieldThatWasNotEditedIsLeftAlone() async throws {
        let id = try await imported { $0.station = StationInfo(name: "OrigName", state: "CT", county: "Hartford") }
        let q = try await edit(id) { $0.grid = "BB11" }
        #expect(q.name == "OrigName" && q.station?.name == "OrigName" && q.country == "United States")
        #expect(q.station?.state == "CT" && q.station?.county == "Hartford")
    }

    @Test func aContactWithOnlyTheStationFieldsCanBeEdited() async throws {
        let id = try await imported { ($0.name, $0.grid, $0.country) = (nil, nil, nil) }
        let q = try await edit(id) { ($0.grid, $0.state, $0.county) = ("CC22", "MN", "MN,Hennepin") }
        #expect(q.grid == "CC22" && q.station?.grid == "CC22")
        #expect(q.station?.state == "MN" && q.station?.county == "Hennepin")
    }

    @Test func markingLotwLeavesSentAlone() async throws {
        let q = try await edit(imported()) { $0.lotwRcvd = true }
        #expect(q.qsl?.lotw?.rcvd == "Y")
        #expect(q.qsl?.lotw?.rcvdDate == clock.now)
        #expect(q.qsl?.lotw?.sent == nil, "a confirmation is not an upload")
    }

    @Test func clearingLotwRemovesTheFlagAndItsDate() async throws {
        let id = try await imported { $0.qsl = QslStatus(lotw: .init(rcvd: "Y", rcvdDate: UtcTime.make(2026, 1, 2))) }
        let q = try await edit(id) { $0.lotwRcvd = false }
        #expect(q.qsl?.lotw?.rcvd == nil && q.qsl?.lotw?.rcvdDate == nil)
    }

    @Test func anExplicitNoSurvivesOtherEdits() async throws {
        let id = try await imported { $0.qsl = QslStatus(lotw: .init(rcvd: "N")) }
        let q = try await edit(id) { ($0.grid, $0.lotwRcvd) = ("BB11", false) }
        #expect(q.qsl?.lotw?.rcvd == "N")
    }

    @Test func savingTheSameYesKeepsItsDate() async throws {
        let date = UtcTime.make(2024, 5, 1)
        let id = try await imported { $0.qsl = QslStatus(lotw: .init(rcvd: "Y", rcvdDate: date)) }
        #expect(try await edit(id) { $0.lotwRcvd = true }.qsl?.lotw?.rcvdDate == date)
    }

    @Test func cardSentAndReceivedAreIndependent() async throws {
        let id = try await imported()
        var q = try await edit(id) { $0.cardSent = true }
        #expect(q.qsl?.sent == "Y" && q.qsl?.sentDate != nil && q.qsl?.rcvd == nil)
        q = try await edit(id) { $0.cardRcvd = true }
        #expect(q.qsl?.rcvd == "Y" && q.qsl?.rcvdDate != nil)
    }

    @Test func eqslAndQrzRoundTripWithTheAdifField() async throws {
        let id = try await imported()
        var q = try await edit(id) { ($0.eqslRcvd, $0.qrzRcvd) = (true, true) }
        #expect(q.qsl?.eqsl?.rcvd == "Y" && q.qsl?.qrz?.rcvd == "Y")
        #expect(q.adifExtra["app_qrzlog_status"] == "C")
        q = try await edit(id) { $0.qrzRcvd = false }
        #expect(q.qsl?.qrz?.rcvd == nil && q.adifExtra.isEmpty)
    }

    @Test func aConfirmationDoesNotQueueTheContactForQrzAgain() async throws {
        let id = try await imported()
        #expect(try await edit(id) { $0.lotwRcvd = true }.qrzSyncStatus == .synced)
        let resent = try await edit(id) {
            ($0.callsign, $0.band, $0.mode, $0.grid) = ("N9GRID", "20m", "SSB", "AA00")
            ($0.name, $0.country, $0.cardRcvd) = ("OrigName", "United States", true)
        }
        #expect(resent.qrzSyncStatus == .synced, "the edit form sends every field, changed or not")
    }

    @Test func anEditOfADeletedContactDoesNothing() async throws {
        #expect(try await book.edit("gone", QsoEdit(grid: "BB11")) == nil)
        #expect(try await store.count() == 0)
    }

    // MARK: Uploads as you log

    final class FakeUploads: UploadOnLog {
        let started = Locked<[(id: String, services: [QslService], pendingOnDisk: Bool)]>([])
        func services(for qso: Qso) async -> [QslService] { [.clubLog, .qrz] }
        func start(_ qso: Qso, services: [QslService]) {
            started.withLock { $0.append((qso.id, services, qso.qslSync?.clubLog?.isPending == true)) }
        }
    }

    @Test func uploadsStartAfterTheirMarkIsOnDisk() async throws {
        let uploads = FakeUploads()
        let book = LogBook(store: store, uploads: uploads, now: clock.read)
        let q = try await book.log(draft())
        let started = uploads.started.withLock { $0 }
        #expect(started.map(\.id) == [q.id] && started.first?.pendingOnDisk == true)
        let stored = try #require(try await store.get(q.id)?.qslSync)
        #expect(stored.clubLog?.isPending == true && stored.qrz?.isPending == true && stored.eqsl == nil)
    }

    @Test func aContactUnderAnotherCallIsNotUploaded() async throws {
        let uploads = FakeUploads()
        let book = LogBook(store: store, uploads: uploads, now: clock.read)
        var q = draft().qso()
        q.contest = ContestInfo(stationCallsign: "W1XYZ")
        let stored = try await book.log(q)
        #expect(uploads.started.withLock { $0.isEmpty } && stored.qslSync == nil)
    }

    @Test func liveContactsAreAnnounced() async throws {
        var heard = book.logged.stream().makeAsyncIterator()
        let q = try await book.log(draft())
        #expect(await heard.next() == q)
    }
}

/// Ported from frequency.test.ts and smeter use in Log Entry.
struct LogFrequencyTests {
    @Test(arguments: [(50.125, 50125.0), (14.074, 14074), (7.268, 7268), (28.4, 28400), (14.075287, 14075.287), (0.474, 474), (144.174, 144174)])
    func mhzRoundTripsWithoutBinaryNoise(mhz: Double, khz: Double) {
        #expect(LogFrequency.khz(mhz: mhz) == khz)
        #expect(LogFrequency.mhz(khz: khz) == mhz)
    }

    @Test func hertzBecomeKilohertz() { #expect(LogFrequency.khz(hz: 14_074_000) == 14074) }

    @Test(arguments: [(14074, "14.074"), (14225.5, "14.2255"), (7030.05, "7.03005"), (144_000, "144.000"), (0, ""), (nil, "")] as [(Double?, String)])
    func textIsFinerOnlyWhenTheValueIs(khz: Double?, text: String) { #expect(LogFrequency.text(khz: khz) == text) }

    @Test func aFilledFrequencyMustBeInTheLoggedBand() throws {
        #expect(try LogFrequency.fill("14.074", band: "20m") == 14074)
        #expect(try LogFrequency.fill(" 7.0305 ", band: "40M") == 7030.5)
        #expect(try LogFrequency.fill("3.330", band: "SW") == 3330)
        #expect(throws: LogFrequency.FillError.outsideBand("20m", lowMhz: 14, highMhz: 14.35)) { try LogFrequency.fill("7.074", band: "20m") }
        for junk in ["", "abc", "0"] {
            #expect(throws: LogFrequency.FillError.notANumber) { try LogFrequency.fill(junk, band: "20m") }
        }
    }

    @Test(arguments: [(-73, "SSB", "59"), (-79, "SSB", "58"), (-58, "SSB", "59+15"), (-71, "SSB", "59"), (-140, "SSB", "51"),
                      (-58, "CW", "599"), (-91, "CW", "569")] as [(Double, String, String)])
    func reportsFollowTheMeter(dbm: Double, mode: String, report: String) {
        #expect(SignalReport.measured(dbm: dbm, mode: mode) == report)
    }

    @Test func suggestionsPutWorkedCallsFirst() {
        let s = CallSuggester(worked: ["w1aw", "K1AW"], known: ["AW1A", "W1AW", "WAW2", "ZZ1ZZ"])
        #expect(s.matches("aw").map(\.call) == ["K1AW", "W1AW", "AW1A", "WAW2"])
        #expect(s.matches("aw").map(\.worked) == [true, true, false, false])
        #expect(s.matches("a").isEmpty)
        #expect(s.matches("W1AW").isEmpty)
        #expect(CallSuggester(worked: [], known: (0..<20).map { "K1A\($0)" }).matches("K1").count == 8)
    }
}
