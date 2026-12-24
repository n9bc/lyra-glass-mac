import Foundation
import Testing
@testable import Observatory

private let march15 = UtcTime.make(2026, 3, 15, 14, 30)
private func qso(_ call: String = "W1AW", band: String = "20m", mode: String = "FT8", date: Date = march15,
                 _ setup: (inout Qso) -> Void = { _ in }) -> Qso {
    LoggerTest.qso(call, band: band, mode: mode, date: date, setup)
}

/// Ported from logHistoryFilter.test.ts. Its unreadable-date case has no equivalent: a Swift Date
/// is always a date.
@Suite struct LogFilterTests {
    @Test(arguments: [("w1a", true), ("W1AW", true), (" w1aw ", true), ("K5", false), ("   ", true)])
    func aCallMatchesAnywhereInAnyCase(text: String, found: Bool) {
        #expect(LogFilter(callsign: text).matches(qso()) == found)
    }

    @Test(arguments: ["40m", "40M", " 40m "]) func aBandMatchesHoweverItIsSpelled(stored: String) {
        #expect(LogFilter(band: "40m").matches(qso(band: stored)))
        #expect(LogFilter(band: "40M").matches(qso(band: stored)))
        #expect(!LogFilter(band: "20m").matches(qso(band: stored)))
    }

    @Test func bandAndModeMatchWhole() {
        #expect(!LogFilter(band: "0m").matches(qso()))
        #expect(!LogFilter(band: "20m").matches(qso(band: "")))
        #expect(LogFilter(mode: "MSK144").matches(qso(mode: "msk144")))
        #expect(!LogFilter(mode: "FT4").matches(qso()))
    }

    /// The name searched is the name shown, which in Lyra is the contact's own before the station's.
    @Test func theNameShownIsTheNameSearched() {
        let both = qso { $0.name = "Hiram"; $0.station = StationInfo(name: "stale") }
        #expect(LogFilter(name: "hir").matches(both))
        #expect(!LogFilter(name: "stale").matches(both))
        #expect(LogFilter(name: "hiram").matches(qso { $0.station = StationInfo(name: "Hiram") }))
        #expect(!LogFilter(name: "hiram").matches(qso()))
    }

    @Test func datesAreWholeUtcDaysWithBothEndsIncluded() {
        let day = UtcTime.make(2026, 3, 15)
        for time in [march15, day, UtcTime.make(2026, 3, 15, 23, 59, 59)] {
            #expect(LogFilter(fromDate: day, toDate: day).matches(qso(date: time)))
        }
        #expect(!LogFilter(fromDate: day + 86_400).matches(qso()))
        #expect(!LogFilter(toDate: day - 86_400).matches(qso()))
    }

    @Test func everyPartMustMatch() {
        let q = qso(band: "6m", mode: "MSK144")
        #expect(LogFilter(band: "6m", mode: "MSK144").matches(q))
        #expect(!LogFilter(band: "6m", mode: "FT8").matches(q))
    }

    @Test func emptinessIgnoresBlanks() {
        #expect(LogFilter().isEmpty)
        #expect(LogFilter(name: "   ", columns: [.grid: " "]).isEmpty)
        #expect(!LogFilter(callsign: "W1").isEmpty)
        #expect(!LogFilter(fromDate: march15).isEmpty)
        #expect(!LogFilter(confirmation: .unconfirmed).isEmpty)
        #expect(!LogFilter(uploadService: .qrz).isEmpty)
    }

    @Test func confirmationsFilterByChannel() {
        let lotw = qso { $0.qsl = QslStatus(lotw: .init(rcvd: "Y")) }, qrz = qso { $0.qsl = QslStatus(qrz: .init(rcvd: "y")) }
        let no = qso { $0.qsl = QslStatus(rcvd: "N") }
        func found(_ c: LogFilter.Confirmation) -> [Bool] { [lotw, qrz, no].map { LogFilter(confirmation: c).matches($0) } }
        #expect(found(.confirmed) == [true, true, false])
        #expect(found(.unconfirmed) == [false, false, true])
        #expect(found(.by(.lotw)) == [true, false, false])
        #expect(found(.by(.qrz)) == [false, true, false])
        #expect(found(.by(.card)) == [false, false, false])
    }

    @Test func uploadsFilterByStateAndService() {
        let q = qso { $0.qslSync = QslSyncLedger(clubLog: .init(status: .synced), eqsl: .init(failureKind: .auth)) }
        #expect(LogFilter(upload: .state(.blocked)).matches(q))
        #expect(!LogFilter(upload: .state(.blocked), uploadService: .clubLog).matches(q))
        #expect(LogFilter(uploadService: .clubLog).matches(q))
        #expect(!LogFilter(uploadService: .qrz).matches(q))
        #expect(!LogFilter(upload: .untracked).matches(q))
        #expect(LogFilter(upload: .untracked).matches(qso()))
    }

    @Test func anyColumnCanBeSearched() {
        let q = qso {
            $0.frequency = 14074
            $0.country = "Fiji"
            $0.comment = "POTA hunt"
            $0.contest = ContestInfo(contestId: "ARRL-FD", stationCallsign: "W1XX")
        }
        for (column, text) in [(LogColumn.frequency, "14.07"), (.country, "fij"), (.remarks, "pota"), (.contest, "fd"), (.op, "w1x"), (.date, "2026-03")] {
            #expect(LogFilter(columns: [column: text]).matches(q, myCall: "K1ABC"))
        }
        #expect(!LogFilter(columns: [.op: "w1x"]).matches(q, myCall: "w1xx"))
        #expect(!LogFilter(columns: [.country: "fiji", .remarks: "sota"]).matches(q))
    }
}

@Suite struct LogQueryTests {
    let log = [qso("W1AW"), qso("K5ZZ", band: "6m", mode: "MSK144"), qso("N8SDR", band: "6M", mode: "msk144")]

    @Test func filteringKeepsTheOrder() {
        #expect(LogQuery().run(log) == log)
        #expect(LogQuery(filter: LogFilter(band: "6m", mode: "MSK144")).run(log).map(\.callsign) == ["K5ZZ", "N8SDR"])
        #expect(LogQuery(filter: LogFilter(band: "160m")).run(log).isEmpty)
    }

    @Test func bandsSortByWavelengthAndTiesKeepTheOrder() {
        let log = ["2m", "160m", "20M", "odd", "20m"].enumerated().map { qso("K\($0)A", band: $1) }
        #expect(LogQuery(sort: [LogSort(column: .band)]).run(log).map(\.callsign) == ["K1A", "K2A", "K4A", "K0A", "K3A"])
        #expect(LogQuery(sort: [LogSort(column: .band, order: .reverse)]).run(log).map(\.callsign) == ["K3A", "K0A", "K2A", "K4A", "K1A"])
        #expect(LogQuery(sort: [LogSort(column: .date)]).run(log).map(\.callsign) == log.map(\.callsign))
    }

    @Test func aSecondColumnBreaksTies() {
        let log = [qso("B1B", mode: "CW"), qso("A1A", mode: "SSB"), qso("A1A", mode: "CW")]
        let sorted = LogQuery(sort: [LogSort(column: .call), LogSort(column: .mode)]).run(log)
        #expect(sorted.map { $0.callsign + $0.mode } == ["A1ACW", "A1ASSB", "B1BCW"])
    }
}

/// Ported from logHistoryFilter.test.ts and the options half of qsoFieldOptions.
@Suite struct LogFieldOptionsTests {
    @Test func bandsInTheLogLongestFirst() {
        func bands(_ b: String...) -> [String] { LogFieldOptions.bands(in: b.map { qso(band: $0) }) }
        #expect(bands("6m", "160m", "20m") == ["160m", "20m", "6m"])
        #expect(bands("40m", "40M", " 40m ") == ["40m"])
        #expect(bands("60m", "70cm") == ["60m", "70cm"])
        #expect(bands("satellite", "20m") == ["20m", "satellite"])
        #expect(bands("", "  ").isEmpty)
    }

    @Test func modesInTheLogInTheUsualOrder() {
        #expect(LogFieldOptions.modes(in: ["msk144", "CW", "FT8", "VARA HF"].map { qso(mode: $0) }) == ["CW", "FT8", "MSK144", "VARA HF"])
    }

    @Test func aMenuNeverLosesTheStoredValue() {
        #expect(LogFieldOptions.choices(["40m", "20m"], stored: "40M").value == "40m")
        let odd = LogFieldOptions.choices(["CW"], stored: "VARA HF")
        #expect(odd.value == "VARA HF" && odd.options == ["VARA HF", "CW"])
        #expect(LogFieldOptions.choices(["CW"], stored: " ").value == "")
    }
}

/// Ported from qslSyncBadges.test.ts. Its text-date cases have no equivalent.
@Suite struct UploadBadgeTests {
    static let synced = QslServiceSync(status: .synced, syncedAt: UtcTime.make(2026, 7, 21, 14, 30))
    static func failed(_ kind: QslFailureKind = .temporary, attempts: Int = 1, error: String? = "server error") -> QslServiceSync {
        QslServiceSync(lastError: error, failureKind: kind, attempts: attempts)
    }
    private func badge(_ entry: QslServiceSync, next: Date? = nil) throws -> UploadBadge {
        try #require(UploadBadge.badges(QslSyncLedger(clubLog: entry), nextAttempt: { _ in next }).first)
    }

    @Test func anUnknownStateIsNotShownAsUnsent() {
        #expect(UploadBadge.badges(nil).isEmpty)
        #expect(UploadBadge.badges(QslSyncLedger()).isEmpty)
    }

    @Test func eachServiceReportsForItself() {
        let badges = UploadBadge.badges(QslSyncLedger(clubLog: Self.synced, eqsl: Self.failed(.auth), qrz: Self.failed()))
        #expect(badges.map(\.letter) == ["C", "E", "Q"])
        #expect(badges.map(\.state) == [.synced, .blocked, .retryable])
        #expect(badges.map(\.service) == [.clubLog, .eqsl, .qrz])
        #expect(badges.map(\.canRetry) == [false, true, true])
    }

    @Test func anUploadNamesItsTimeWhenKnown() throws {
        #expect(try badge(Self.synced).title == "Club Log: uploaded 2026-07-21 14:30 UTC")
        #expect(try badge(QslServiceSync(status: .synced)).title == "Club Log: uploaded")
    }

    @Test func aTemporaryFailureWillRetry() throws {
        let b = try badge(Self.failed(attempts: 3), next: UtcTime.make(2026, 7, 21, 15, 30))
        #expect(b.state == .retryable)
        for part in ["will retry", "server error", "after 3 attempts", "next retry 2026-07-21 15:30 UTC"] { #expect(b.title.contains(part)) }
        #expect(try !badge(Self.failed()).title.contains("attempts"))
    }

    @Test(arguments: [(QslFailureKind.auth, "check credentials"), (.rejected, "needs attention"), (.exhausted, "gave up after 8 attempts")])
    func aFailureThatNeedsAPersonSaysSo(kind: QslFailureKind, text: String) throws {
        let b = try badge(Self.failed(kind, attempts: 8))
        #expect(b.state == .blocked)
        #expect(b.title.contains(text))
        #expect(!b.title.contains("will retry"))
    }

    @Test func anUploadWithNoResultIsPending() throws {
        let b = try badge(Self.failed(.pending, attempts: 0, error: nil), next: UtcTime.make(2026, 7, 21, 14, 40))
        #expect(b.state == .pending)
        #expect(b.title.contains("no result yet") && b.title.contains("2026-07-21 14:40"))
    }

    @Test func theWorstServiceDecidesTheOrder() {
        func key(_ e: QslServiceSync) -> Int { UploadBadge.sortKey(QslSyncLedger(clubLog: e)) }
        #expect(key(Self.failed(.auth)) > key(Self.failed()))
        #expect(key(Self.failed()) > key(Self.synced))
        #expect(key(Self.synced) > UploadBadge.sortKey(nil))
        #expect(UploadBadge.sortKey(QslSyncLedger(clubLog: Self.synced, eqsl: Self.failed(.auth))) == key(Self.failed(.auth)))
    }

    @Test func confirmationsShowOneLetterEach() {
        let q = qso { $0.qsl = QslStatus(rcvd: "Y", lotw: .init(rcvd: "Y"), eqsl: .init(rcvd: "N"), qrz: .init(rcvd: "Y")) }
        #expect(ConfirmationBadge.badges(q).map(\.letter) == ["L", "Q", "C"])
        #expect(ConfirmationBadge.sortKey(q) == 11)
    }
}

@Suite struct ContactFormTests {
    let stored = qso(band: "20M") {
        $0.frequency = 14074
        $0.station = StationInfo(name: "Hiram", state: "CT")
    }

    @Test func anUntouchedFormChangesNothing() throws {
        let form = ContactForm(stored)
        #expect(form.band == "20m" && form.name == "Hiram")
        #expect(try form.edit(from: form) == QsoEdit())
    }

    @Test func onlyTouchedFieldsAreSent() throws {
        var form = ContactForm(stored)
        form.state = "MA"
        form.cardRcvd = true
        #expect(try form.edit(from: ContactForm(stored)) == QsoEdit(state: "MA", cardRcvd: true))
    }

    @Test func badEntriesAreRefused() throws {
        func edit(_ change: (inout ContactForm) -> Void) throws -> QsoEdit {
            var form = ContactForm(stored)
            change(&form)
            return try form.edit(from: ContactForm(stored))
        }
        #expect(throws: ContactEditProblem.self) { try edit { $0.callsign = " " } }
        #expect(throws: LogFrequency.FillError.self) { try edit { $0.mhz = "7.074" } }
        #expect(throws: LogFrequency.FillError.self) { try edit { $0.band = "40m" } }
        let moved = try edit { ($0.band, $0.mhz) = ("40m", "7,074") }
        #expect(moved == QsoEdit(band: "40m", frequencyKhz: 7074))
    }
}
