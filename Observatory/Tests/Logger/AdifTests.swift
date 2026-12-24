import Foundation
import Testing
@testable import Observatory

private func f(_ name: String, _ value: String) -> String { AdifRecord.text(name, value) }
private func rec(_ fields: String...) -> String {
    f("CALL", "DL1ABC") + f("QSO_DATE", "20250314") + f("TIME_ON", "1402") + f("BAND", "20m") + fields.joined() + "<EOR>\n"
}
private func one(_ call: String, _ rest: String = "") -> String {
    f("CALL", call) + f("QSO_DATE", "20260301") + f("TIME_ON", "1200") + f("BAND", "20m") + f("MODE", "FT8") + rest + "<EOR>\n"
}
private func parse(_ adif: String, entity: AdifEntityLookup = { _ in nil }) -> [Qso] {
    var issues: [AdifFieldIssue] = []
    return AdifParser(adif).compactMap { try? AdifMapper.qso(from: $0, entity: entity, issues: &issues) }
}
private func field(_ adif: String, _ name: String) -> String? { AdifParser(adif).first { _ in true }?[name] }
private let golden = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/varied-export.adi")
private let day2024 = UtcTime.make(2024, 1, 15, 14, 30)

private let oddFiles: [(String, String, [String])] = [
    ("no header", one("K1A") + one("K2A"), ["K1A", "K2A"]),
    ("mixed case markers", "<eoh>\n" + one("K1A").replacingOccurrences(of: "<EOR>", with: "<eor>") + one("K2A"), ["K1A", "K2A"]),
    ("no EOR at the end", "<EOH>\n" + one("K1A") + f("CALL", "N0END") + f("QSO_DATE", "20250101") + f("BAND", "40m"), ["K1A", "N0END"]),
    ("empty records", "<EOH>\n<EOR><EOR>\n  \n<EOR>" + one("K1A") + "<EOR>", ["K1A"]),
    ("CRLF", ("<EOH>\n" + one("K1A") + one("K2A")).replacingOccurrences(of: "\n", with: "\r\n"), ["K1A", "K2A"]),
    ("cut at the stated length", "<EOH><CALL:3>K1ABCDEF<QSO_DATE:8>20250101<BAND:3>20m<EOR>", ["K1A"]),
    ("typed fields", "<EOH><CALL:5:S>K1ABC<QSO_DATE:8:D>20250101<BAND:3>20m<EOR>", ["K1ABC"]),
    ("lower case names", "<EOH><call:5>K1ABC<qso_date:8>20250101<Band:3>20m<EOR>", ["K1ABC"]),
    ("not markers", "<EOH>\n<<EOR>" + one("K1A") + one("K2A"), ["K1A", "K2A"]),
]

// MARK: Reading

@Suite struct AdifReadTests {
    @Test func readsBasicOptionalAndQslFields() throws {
        let q = try #require(parse("<ADIF_VER:5>3.1.4\n<EOH>\n<CALL:5>w1aw <QSO_DATE:8>20240101 <TIME_ON:4>1234 <BAND:3>20m <MODE:3>SSB "
            + "<FREQ:8>14.20000 <RST_SENT:2>59 <RST_RCVD:2>57 <NAME:4>John <GRIDSQUARE:6>FN31pr <COUNTRY:13>United States "
            + "<COMMENT:10>Good chat! <DXCC:3>291 <QSL_SENT:1>Y <QSL_RCVD:1>N <LOTW_QSL_SENT:1>Y <EQSL_QSL_RCVD:1>Y <EOR>").first)
        #expect(q.callsign == "W1AW")
        #expect(q.qsoDate == UtcTime.make(2024, 1, 1, 12, 34))
        #expect(q.timeOn == "1234")
        #expect(abs((q.frequency ?? 0) - 14200) < 0.001)
        #expect((q.rstSent, q.rstRcvd) == ("59", "57"))
        #expect((q.name, q.grid, q.country, q.dxcc) == ("John", "FN31pr", "United States", 291))
        #expect((q.station?.name, q.station?.grid, q.station?.country, q.station?.dxcc) == ("John", "FN31pr", "United States", 291))
        #expect(q.comment == "Good chat!")
        #expect((q.qsl?.sent, q.qsl?.rcvd, q.qsl?.lotw?.sent, q.qsl?.eqsl?.rcvd) == ("Y", "N", "Y", "Y"))
    }

    @Test func readsContestFieldsAndSeconds() throws {
        let q = try #require(parse(rec(f("MODE", "SSB"), f("CONTEST_ID", "CQ-WW-SSB"), f("STX", "001"), f("SRX", "042"))
            .replacingOccurrences(of: f("TIME_ON", "1402"), with: f("TIME_ON", "123456"))).first)
        #expect(q.qsoDate == UtcTime.make(2025, 3, 14, 12, 34, 56))
        #expect((q.contest?.contestId, q.contest?.serialSent, q.contest?.serialRcvd) == ("CQ-WW-SSB", "001", "042"))
    }

    @Test(arguments: [
        "", "<ADIF_VER:5>3.1.4 <EOH>", " \r\n\t ", "this is not an adif file at all\n",
        "<QSO_DATE:8>20240101 <TIME_ON:4>1234 <BAND:3>20m <MODE:3>SSB <EOR>",
        "<CALL:5>W1AW <TIME_ON:4>1234 <BAND:3>20m <MODE:3>SSB <EOR>",
        "<CALL:4>W1AW<QSO_DATE:8>99999999<EOR>",
    ])
    func findsNoContact(in adif: String) { #expect(parse(adif).isEmpty) }

    @Test func bandComesFromTheFrequencyThenAGuess() {
        #expect(parse("<CALL:4>W1AW<QSO_DATE:8>20240101<FREQ:8>14.20000<EOR>").first?.band == "20m")
        #expect(parse("<CALL:4>W1AW<QSO_DATE:8>20240101<EOR>").first?.band == "20m")
    }

    /// Everything the C# parser's comparison cases expect of odd files.
    @Test(arguments: oddFiles)
    func readsOddFiles(_ label: String, _ adif: String, _ calls: [String]) { #expect(parse(adif).map(\.callsign) == calls) }

    @Test func valuesMayHoldBracketsAndUnicode() {
        let q = parse("<EOH>" + one("K1A", f("COMMENT", "a < b and <c>") + f("NAME", "Zoë ☕"))).first
        #expect(q?.comment == "a < b and <c>")
        #expect(q?.name == "Zoë ☕")
    }

    @Test func unknownFieldsAreKeptAsTextInAnyCase() {
        let q = parse(rec(f("MODE", "SSB"), f("MY_ANTENNA", "Dipole"), f("DIGI", "Y"), f("POTA_REF", "K-0817"))).first
        #expect(q?.adifExtra["my_antenna"] == "Dipole")
        #expect(q?.adifExtra["Digi"] == "Y")
        #expect(q?.adifExtra["pota_ref"] == "K-0817")
    }

    @Test(arguments: [("W1AW", "NA"), ("VE3ABC", "NA"), ("JA1XX", "AS"), ("DL1XX", "EU")])
    func countryComesFromTheCallWhenTheFileHasNone(_ call: String, _ continent: String) throws {
        let cty = TestReference.data.cty
        let q = try #require(parse("<CALL:\(call.count)>\(call)<QSO_DATE:8>20240101<BAND:3>20m<EOR>", entity: cty.adifEntity).first)
        #expect(q.country == cty.lookup(call)?.name)
        #expect(q.continent == continent)
        #expect(q.station?.country == q.country)
        #expect(q.station?.cqZone == nil, "a zone from a prefix is a guess")
    }

    @Test func aStatedEntityIsNeverMixedWithAnother() throws {
        let cty = TestReference.data.cty
        let q = try #require(parse(rec(f("DXCC", "291")), entity: cty.adifEntity).first)
        #expect(q.dxcc == 291)
        #expect(q.country == nil, "DL1ABC looks German, the file says entity 291")
    }

    @Test(arguments: ["CNTY", "cnty", "Cnty"])
    func countyLosesItsStateAndLeavesTheExtras(_ name: String) {
        let q = parse(rec(f("STATE", "MN") + "<\(name):11>MN,Hennepin")).first
        #expect(q?.station?.county == "Hennepin")
        #expect(q?.station?.state == "MN")
        #expect(q?.adifExtra["cnty"] == nil)
        #expect(parse(rec(f("STATE", "MN"), f("CNTY", "Hennepin"))).first?.station?.county == "Hennepin")
        #expect(parse(rec(f("STATE", "MN"))).first?.station?.county == nil)
    }
}

// MARK: Writing

@Suite struct AdifWriteTests {
    @Test func writesAFile() {
        let qsos = [LoggerTest.qso(date: day2024) { $0.frequency = 14200 }, LoggerTest.qso("VE3ABC", band: "40m", mode: "CW", date: day2024)]
        let s = AdifWriter.file(for: qsos, stationCallsign: "EI2KK")
        for part in ["ADIF_VER", "PROGRAMID", "<EOH>", "<CALL:4>W1AW", "<BAND:3>20M", "<MODE:3>SSB", "<QSO_DATE:8>20240115", "14.2000000",
                     "<CALL:6>VE3ABC", "<STATION_CALLSIGN:5>EI2KK"] { #expect(s.contains(part)) }
        #expect(s.components(separatedBy: "<EOR>").count == 3)
        #expect(!AdifWriter.file(for: []).contains("<EOR>"))
    }

    @Test(arguments: [("CWU", "CW"), ("CWL", "CW"), ("cwl", "CW"), ("CWR", "CW"), ("CW", "CW"), ("SSB", "SSB"), ("USB", "USB"), ("LSB", "LSB"), ("FT8", "FT8")])
    func cwSidebandsAreWrittenAsCw(_ mode: String, _ written: String) { #expect(AdifMapper.exportMode(mode) == written) }

    @Test(arguments: [(14074.1234, "14.0741234"), (7074.56789, "7.0745679")])
    func frequencyHasSevenDecimals(_ khz: Double, _ mhz: String) {
        #expect(field(AdifWriter.record(for: LoggerTest.qso { $0.frequency = khz }), "FREQ") == mhz)
    }

    @Test func timeAndDateComeFromTheInstant() {
        let s = AdifWriter.record(for: LoggerTest.qso(date: UtcTime.make(2026, 6, 27, 4, 52, 33), timeOn: "0000"))
        #expect(field(s, "TIME_ON") == "045233")
        #expect(field(s, "QSO_DATE") == "20260627")
    }

    @Test func aConfirmationFromQrzIsWrittenOnce() {
        let s = AdifWriter.record(for: LoggerTest.qso { $0.qsl = .init(qrz: .init(rcvd: "Y")); $0.adifExtra["app_qrzlog_status"] = "C" })
        #expect(s.components(separatedBy: "<APP_QRZLOG_STATUS:").count == 2)
    }

    @Test func countyGoesOutWithItsStateAndOnlyOnce() {
        func written(state: String?, county: String?, extra: String? = nil) -> String {
            AdifWriter.record(for: LoggerTest.qso { $0.station = StationInfo(state: state, county: county); $0.adifExtra["cnty"] = extra })
        }
        #expect(written(state: "MN", county: "Hennepin").contains("<CNTY:11>MN,Hennepin"))
        #expect(!written(state: nil, county: "Hennepin").contains("<CNTY:"))
        #expect(parse(written(state: nil, county: "Hennepin")).first?.station?.county == "Hennepin")
        #expect(written(state: "MN", county: nil, extra: "MN,Hennepin").contains("<CNTY:11>MN,Hennepin"))
        let both = written(state: "MN", county: "Ramsey", extra: "MN,Hennepin")
        #expect(both.contains("MN,Ramsey") && !both.contains("Hennepin"))
    }

    @Test(arguments: [(SyncStatus.synced, "Y"), (.modified, "M"), (.notSynced, "N")])
    func theQrzStateIsWritten(_ status: SyncStatus, _ flag: String) {
        let s = AdifWriter.record(for: LoggerTest.qso {
            ($0.qrzSyncStatus, $0.qrzLogId, $0.qrzSyncedAt) = (status, "777", UtcTime.make(2026, 3, 4, 10))
            $0.adifExtra["qrzcom_qso_upload_status"] = "X"
            $0.adifExtra["app_qrzlog_logid"] = "1"
        })
        #expect(field(s, "QRZCOM_QSO_UPLOAD_STATUS") == flag)
        #expect(field(s, "APP_QRZLOG_LOGID") == "777")
        #expect(field(s, "QRZCOM_QSO_UPLOAD_DATE") == (status == .notSynced ? nil : "20260304"))
        #expect(!AdifWriter.record(for: LoggerTest.qso { $0.qrzLogId = "imported-2026" }).contains("APP_QRZLOG_LOGID"))
    }

    /// SDRLoggerPlus's own reference export, read by Lyra and written again.
    @Test func theReferenceExportComesBackWithEveryField() throws {
        let records = Array(AdifParser(try Data(contentsOf: golden)))
        #expect(records.count == 63)
        for r in records {
            var issues: [AdifFieldIssue] = []
            let back = AdifMapper.record(from: try AdifMapper.qso(from: r, issues: &issues))
            for x in r.fields {
                #expect(back[x.name] == x.value, "\(x.name) of \(r["CALL"] ?? "")")
            }
        }
    }

    @Test func aContactSurvivesExportAndImport() throws {
        let original = LoggerTest.qso("K1TTT", date: UtcTime.make(2025, 3, 15, 23, 52, 30), timeOn: "235230") {
            $0.frequency = 14025.5; $0.rstSent = "599"; $0.rstRcvd = "579"; $0.timeOff = "2355"
            $0.name = "Hiram"; $0.grid = "FN31pr"; $0.country = "United States"; $0.dxcc = 291; $0.continent = "NA"
            $0.station = StationInfo(name: "Hiram", grid: "FN31pr", country: "United States", dxcc: 291, cqZone: 5, ituZone: 8,
                                     state: "CT", county: "Hartford", continent: "NA", latitude: 41.7, longitude: -72.7)
            $0.comment = "a <b> & c"; $0.notes = "naïve ☕"
            $0.qsl = .init(sent: "Y", sentDate: UtcTime.make(2025, 4, 1), lotw: .init(rcvd: "Y", rcvdDate: UtcTime.make(2025, 4, 4)),
                           eqsl: .init(sent: "Y", rcvd: "N"), qrz: .init(sent: "Y", rcvd: "Y"))
            $0.lotwSyncStatus = .synced
            $0.contest = ContestInfo(contestId: "CQ-WW-CW", stationCallsign: "W1AW", serialSent: "001", serialRcvd: "042", exchange: "05 CT")
            $0.adifExtra["MY_GRIDSQUARE"] = "JN58"
        }
        var back = try #require(parse(AdifWriter.file(for: [original])).first)
        (back.id, back.createdAt, back.updatedAt) = (original.id, original.createdAt, original.updatedAt)
        #expect(back.adifExtra["MY_GRIDSQUARE"] == "JN58")
        #expect(back.contest == original.contest)
        #expect(back.station == original.station)
        #expect(back.qsl == original.qsl)
        #expect((back.frequency, back.timeOff, back.notes, back.comment) == (original.frequency, original.timeOff, original.notes, original.comment))
    }

    @Test func anExportIsNeverCutShort() async throws {
        let store = try LoggerTest.store()
        try await store.createBulk((0..<12_000).map { LoggerTest.qso("K\($0)A", date: day2024) })
        let e = try await AdifExporter(store: store).export(QsoSearch(limit: 10), stationCallsign: nil)
        #expect(e.count == 12_000)
        #expect(e.text.components(separatedBy: "<EOR>").count == 12_001)
    }

    @Test func theSelectionAloneIsExported() async throws {
        let store = try LoggerTest.store()
        let all = try await store.createBulk(["K1A", "K2A", "K3A"].map { LoggerTest.qso($0) })
        let e = try await AdifExporter(store: store).export(ids: [all[0].id, all[2].id], stationCallsign: nil)
        #expect(Set(parse(e.text).map(\.callsign)) == ["K1A", "K3A"])
    }
}

// MARK: Importing

@Suite struct AdifImportTests {
    let store: QsoStore
    let folder = LoggerTest.temporaryFolder()
    init() throws { store = try LoggerTest.store() }

    func run(_ adif: String, _ options: AdifImporter.Options = .init(), progress: @Sendable (AdifImporter.Progress) -> Void = { _ in }) async throws -> AdifImporter.Report {
        let r = try await AdifImporter(store: store, backupFolder: folder).run(Data(adif.utf8), options: options, progress: progress)
        #expect(r.total == r.imported + r.duplicates + r.failed + r.notReached || options.replaceLog && r.imported == 0)
        return r
    }
    func only() async throws -> Qso {
        let all = try await store.all()
        #expect(all.count == 1)
        return try #require(all.first)
    }

    @Test func everyRecordIsAccountedFor() async throws {
        let bad = f("BAND", "20m") + "<EOR>\n"
        let r = try await run("<EOH>" + one("K1A") + bad + one("K2A") + one("K1A"))
        #expect((r.total, r.imported, r.duplicates, r.failed, r.unusable) == (4, 2, 1, 1, 1))
        #expect(r.errors == ["Record 2: skipped, missing CALL field"])
    }

    @Test func onlyTheFirstErrorsAreListedButAllAreCounted() async throws {
        let r = try await run("<EOH>" + String(repeating: f("CALL", "K1A") + "<EOR>", count: 250))
        #expect(r.failed == 250)
        #expect(r.errors.count == AdifImporter.maxErrors)
        #expect(r.errors.first == "Record 1: skipped, missing QSO_DATE field (call K1A)")
    }

    @Test func sameProblemsAreCountedTogetherMostFrequentFirst() async throws {
        func bands(_ b: String, _ n: Int) -> String {
            (0..<n).map { one("K\($0)\(b.prefix(1))").replacingOccurrences(of: f("BAND", "20m"), with: f("BAND", b)) }.joined()
        }
        let r = try await run(bands("99m", 2) + bands("40M", 5))
        #expect(r.issues.map(\.count) == [5, 2])
        #expect(r.issues.map(\.issue.original) == ["40M", "99m"])
    }

    @Test func progressAddsUpAtTheEnd() async throws {
        let seen = Locked<[AdifImporter.Progress]>([])
        _ = try await run((0..<2500).map { one("K\($0)A") }.joined() + f("CALL", "X") + "<EOR>") { p in seen.withLock { $0.append(p) } }
        let all = seen.withLock { $0 }
        #expect(all.first == .init(total: 2501, failed: 1))
        #expect(all.last?.done == 2501)
        #expect(all.map(\.done) == all.map(\.done).sorted())
    }

    @Test func stoppingKeepsWhatIsInAndSaysHowMuchIsNot() async throws {
        let task = Locked<Task<AdifImporter.Report, any Error>?>(nil)
        let data = Data((0..<3000).map { one("K\($0)A") }.joined().utf8), importer = AdifImporter(store: store)
        let started = AsyncStream<Void>.makeStream()
        let t = Task {
            for await _ in started.stream { break }
            return try await importer.run(data) { p in if p.imported == 1000 { task.withLock { $0?.cancel() } } }
        }
        task.withLock { $0 = t }
        started.continuation.yield()
        let r = try await t.value
        #expect(r.stopped)
        #expect((r.imported, r.notReached) == (1000, 2000))
        #expect(try await store.all().count == 1000)
    }

    // Copies in one file

    @Test func theSpecificModeWinsAndTheConfirmationIsKept() async throws {
        let r = try await run(rec(f("MODE", "PH"), f("NAME", "Hans")) + rec(f("MODE", "SSB"), f("LOTW_QSL_RCVD", "Y"), f("LOTW_QSLRDATE", "20250401")))
        let q = try await only()
        #expect((q.mode, q.name) == ("SSB", "Hans"))
        #expect(q.qsl?.lotw?.rcvd == "Y")
        #expect(q.qsl?.lotw?.rcvdDate == UtcTime.make(2025, 4, 1))
        #expect((r.total, r.imported, r.duplicates) == (2, 1, 1))
    }

    @Test func aSubmodeBeatsDataEvenWhenDataIsConfirmed() async throws {
        _ = try await run(rec(f("MODE", "DATA"), f("LOTW_QSL_RCVD", "Y")) + rec(f("MODE", "MFSK"), f("SUBMODE", "FT4")))
        let q = try await only()
        #expect(q.mode == "MFSK")
        #expect(q.adifExtra["SUBMODE"] == "FT4")
        #expect(ConfirmationPolicy.lotw(q))
    }

    @Test func aDroppedCopyGivesNoSubmodeAndOverwritesNothing() async throws {
        _ = try await run(rec(f("MODE", "SSB"), f("NAME", "Hans"), f("RST_SENT", "59"))
            + rec(f("MODE", "DATA"), f("SUBMODE", "FT4"), f("NAME", "H. Mueller"), f("RST_SENT", "57"), f("GRIDSQUARE", "JO62"), f("MY_RIG", "IC-7610")))
        let q = try await only()
        #expect((q.mode, q.name, q.rstSent, q.grid) == ("SSB", "Hans", "59", "JO62"))
        #expect(q.adifExtra["my_rig"] == "IC-7610")
        #expect(q.adifExtra["submode"] == nil)
    }

    @Test func theDroppedCopysQrzStateIsKept() async throws {
        _ = try await run(rec(f("MODE", "SSB")) + rec(f("MODE", "PH"), f("APP_QRZLOG_LOGID", "123456")))
        let q = try await only()
        #expect((q.mode, q.qrzSyncStatus, q.qrzLogId) == ("SSB", .synced, "123456"))
    }

    @Test func aTimeSpelledDifferentlyIsTheSameContactAnotherBandOrMinuteIsNot() async throws {
        _ = try await run(rec(f("MODE", "SSB")) + rec(f("MODE", "SSB")).replacingOccurrences(of: f("TIME_ON", "1402"), with: f("TIME_ON", "140200")))
        _ = try await only()
        _ = try await run(rec(f("MODE", "SSB")).replacingOccurrences(of: "20m", with: "40m")
            + rec(f("MODE", "SSB")).replacingOccurrences(of: f("TIME_ON", "1402"), with: f("TIME_ON", "1403")))
        #expect(try await store.all().count == 3)
    }

    @Test func contactsAlreadyInTheLogAreSkipped() async throws {
        _ = try await run(rec(f("MODE", "SSB")))
        let r = try await run(rec(f("MODE", "PH")) + rec(f("MODE", "SSB")))
        #expect((r.imported, r.duplicates) == (0, 2))
        var keep = AdifImporter.Options()
        keep.skipDuplicates = false
        #expect(try await run(rec(f("MODE", "SSB")), keep).imported == 1)
    }

    // QRZ state

    @Test func eachRecordKeepsItsOwnQrzState() async throws {
        _ = try await run(one("K1UP", f("QRZCOM_QSO_UPLOAD_STATUS", "Y") + f("QRZCOM_QSO_UPLOAD_DATE", "20260302"))
            + one("K2MOD", f("QRZCOM_QSO_UPLOAD_STATUS", "M")) + one("K3NO", f("QRZCOM_QSO_UPLOAD_STATUS", "N"))
            + one("K4QRZ", f("APP_QRZLOG_LOGID", "123456789")) + one("K5NONE") + one("K6X", f("APP_QRZLOG_LOGID", "abc")))
        let by = Dictionary(uniqueKeysWithValues: try await store.all().map { ($0.callsign, $0) })
        #expect(by.mapValues(\.qrzSyncStatus) == ["K1UP": .synced, "K2MOD": .modified, "K3NO": .notSynced, "K4QRZ": .synced, "K5NONE": .notSynced, "K6X": .notSynced])
        #expect(by["K1UP"]?.qrzSyncedAt == UtcTime.make(2026, 3, 2))
        #expect(by["K4QRZ"]?.qrzLogId == "123456789")
        #expect(by["K1UP"]?.adifExtra["qrzcom_qso_upload_status"] == nil)
        #expect(by["K4QRZ"]?.adifExtra["app_qrzlog_logid"] == nil)
    }

    @Test func alreadyOnQrzMarksEverythingAndKeepsARealLogId() async throws {
        _ = try await run(one("K3NO", f("QRZCOM_QSO_UPLOAD_STATUS", "N")) + one("K4QRZ", f("APP_QRZLOG_LOGID", "987")), .init(alreadyOnQrz: true))
        let by = Dictionary(uniqueKeysWithValues: try await store.all().map { ($0.callsign, $0) })
        #expect(by.values.allSatisfy { $0.qrzSyncStatus == .synced && $0.qrzSyncedAt != nil })
        #expect(by["K3NO"]?.qrzLogId == AdifMapper.unknownQrzLogId)
        #expect(by["K4QRZ"]?.qrzLogId == "987")
    }

    // Replacing the log

    private func seed(_ n: Int = 25) async throws { try await store.createBulk((0..<n).map { LoggerTest.qso("W\($0)ABC") }) }

    @Test(arguments: [
        "ADIF Export\n<ADIF_VER:5>3.1.4\n<EOH>\n",
        "<?xml version=\"1.0\"?><ADX><RECORDS><RECORD><CALL>W1AW</CALL><QSO_DATE>20260101</QSO_DATE></RECORD></RECORDS></ADX>",
        "<EOH>\n<QSO_DATE:8>20260101 <BAND:3>20M <EOR>\n", "<EOH>\n<CALL:4>W1AW <BAND:3>20M <EOR>\n", "this is not an adif file at all\n",
    ])
    func aFileWithoutContactsNeverEmptiesTheLog(_ adif: String) async throws {
        try await seed()
        let r = try await run(adif, .init(replaceLog: true))
        #expect(try await store.all().count == 25)
        #expect(r.failed == 1)
        #expect(r.errors.first?.hasPrefix("Refused to replace the log") == true)
        #expect(r.backup == nil)
    }

    @Test func replacingBacksUpFirstAndMergesCopies() async throws {
        try await seed()
        let r = try await run(rec(f("MODE", "PH")) + rec(f("MODE", "SSB"), f("EQSL_QSL_RCVD", "Y")), .init(replaceLog: true))
        #expect(try await only().qsl?.eqsl?.rcvd == "Y")
        #expect(r.imported + r.duplicates == r.total)
        #expect(try await QsoStore(path: #require(r.backup).path).all().count == 25)
        let again = try await run(one("K1A"), .init(replaceLog: true))
        #expect(again.backup != r.backup, "two copies in one second must not overwrite each other")
    }

    @Test func aFailedBackupMeansNothingIsDeleted() async throws {
        try await seed()
        let blocked = folder.appending(path: "file")
        try Data().write(to: blocked)
        for place in [blocked, nil] as [URL?] {
            let r = try await AdifImporter(store: store, backupFolder: place).run(Data(one("K1A").utf8), options: .init(replaceLog: true))
            #expect(r.failed == 1)
            #expect(r.errors.first?.contains("Nothing was deleted") == true)
        }
        #expect(try await store.all().count == 25)
    }

    @Test func cancelledBeforeTheStartItThrowsAndDeletesNothing() async throws {
        try await seed()
        let importer = AdifImporter(store: store, backupFolder: folder)
        let t = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await importer.run(Data(one("K1A").utf8), options: .init(replaceLog: true))
        }
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(try await store.all().count == 25)
    }

    @Test func manyRecordsImportWithExactCounts() async throws {
        // Every 40th has no call, every 50th copies the one before it.
        let total = 20_000
        let text = (0..<total).map { i -> String in
            if i % 40 == 7 { return "<QSO_DATE:8>20250314<BAND:3>20m<EOR>\n" }
            let n = i % 50 == 3 ? i - 1 : i
            return f("CALL", "K\(n)ABC") + f("QSO_DATE", "20250114") + f("TIME_ON", "1200") + f("BAND", "20m") + f("MODE", "SSB") + "<EOR>\n"
        }.joined()
        let r = try await run(text)
        #expect((r.total, r.unusable, r.duplicates, r.imported) == (total, 500, 400, total - 900))
        #expect(try await store.all().count == r.imported)
    }
}

// MARK: Confirmations

@Suite struct ConfirmationMergeTests {
    let store: QsoStore
    let day = UtcTime.make(2026, 7, 27)
    init() throws { store = try LoggerTest.store() }

    func merge(_ mode: String, submode: String? = nil, band: String = "6m", source: ConfirmationSource = .lotw) async throws -> ConfirmationMerge.Report {
        let text = f("CALL", "AA5HH") + f("QSO_DATE", "20260727") + f("TIME_ON", "1600") + f("BAND", band) + f("MODE", mode)
            + (submode.map { f("SUBMODE", $0) } ?? "") + "<QSL_RCVD:1>Y <EOR>"
        return try await ConfirmationMerge.run(Data(text.utf8), source: source, into: store)
    }
    func log(_ mode: String, band: String = "6m", date: Date? = nil, _ setup: (inout Qso) -> Void = { _ in }) async throws -> String {
        try await store.create(LoggerTest.qso("AA5HH", band: band, mode: mode, date: date ?? day, setup)).id
    }
    func confirmed(_ id: String) async throws -> Bool { try await store.all().first { $0.id == id }.map(ConfirmationPolicy.lotw) ?? false }

    @Test(arguments: [("MSK144", "MFSK"), ("FT4", "MFSK"), ("JS8", "MFSK"), ("Q65", "MFSK"), ("JT65B", "JT65"), ("USB", "SSB"), ("CWU", "CW"), ("PSK31", "PSK")])
    func aReportNamingTheParentModeConfirmsTheContact(_ logged: String, _ reported: String) async throws {
        let id = try await log(logged)
        let r = try await merge(reported)
        #expect(try await confirmed(id))
        #expect((r.records, r.matched, r.updated, r.unmatched) == (1, 1, 1, 0))
        #expect(try await merge(reported) == .init(records: 1, matched: 1, already: 1))
    }

    @Test func aConfirmationIsNotAnEdit() async throws {
        let id = try await log("FT8") { $0.qrzSyncStatus = .synced }
        let before = try #require(try await store.all().first)
        _ = try await merge("FT8")
        let after = try #require(try await store.all().first { $0.id == id })
        #expect(after.qrzSyncStatus == .synced)
        #expect(after.updatedAt == before.updatedAt)
    }

    @Test func theSubmodePicksTheRightContact() async throws {
        let msk = try await log("MSK144"), ft4 = try await log("FT4")
        _ = try await merge("MFSK", submode: "FT4")
        #expect(try await confirmed(ft4))
        #expect(try await !confirmed(msk))
    }

    @Test func theExactModeBeatsTheFamily() async throws {
        let msk = try await log("MSK144"), literal = try await log("MFSK")
        _ = try await merge("MFSK")
        #expect(try await confirmed(literal))
        #expect(try await !confirmed(msk))
    }

    @Test(arguments: [("FT4", "MSK144", false), ("MFSK", "MSK144", true), ("MSK144", "FUTUREMODE", true)])
    func aKnownSubmodeNamesTheContact(_ logged: String, _ submode: String, _ matches: Bool) async throws {
        let id = try await log(logged)
        let r = try await merge("MFSK", submode: submode)
        #expect(try await confirmed(id) == matches)
        #expect(r.unmatched == (matches ? 0 : 1))
    }

    @Test func anotherModeOrDayStaysUnconfirmed() async throws {
        let ft8 = try await log("FT8"), old = try await log("MSK144", date: day.addingTimeInterval(-5 * 86400))
        #expect(try await merge("MFSK").unmatched == 1)
        #expect(try await !confirmed(ft8))
        #expect(try await !confirmed(old))
    }

    @Test func onlyWhatQrzMarksConfirmedCounts() async throws {
        _ = try await log("FT8")
        #expect(try await merge("FT8", source: .qrz) == .init(records: 1))
    }
}

// MARK: Following other programs

@Suite struct AdifFeedTests {
    let folder = LoggerTest.temporaryFolder()
    func write(_ text: String, to name: String = "a.adi") throws -> String {
        let u = folder.appending(path: name)
        try Data(text.utf8).write(to: u)
        return u.path
    }
    func append(_ text: String, to path: String) throws {
        let h = try FileHandle(forWritingTo: URL(filePath: path))
        try h.seekToEnd()
        try h.write(contentsOf: Data(text.utf8))
        try h.close()
    }

    @Test func onlyWhatIsNewIsRead() throws {
        let path = try write("<CALL:5>K5XYZ<EOR>\n")
        let first = try #require(try AdifFileMonitor.appended(to: path, since: 0))
        #expect(String(decoding: first.data, as: UTF8.self).contains("K5XYZ"))
        #expect(try AdifFileMonitor.appended(to: path, since: first.end) == nil)
        try append("<CALL:4>W9AB<eor>\n", to: path)
        let next = try #require(try AdifFileMonitor.appended(to: path, since: first.end))
        #expect(String(decoding: next.data, as: UTF8.self).contains("W9AB"))
        #expect(!String(decoding: next.data, as: UTF8.self).contains("K5XYZ"))
        _ = try write("<CALL:3>K1A<EOR>")
        #expect(try AdifFileMonitor.appended(to: path, since: next.end)?.end == 16)
        #expect(try AdifFileMonitor.appended(to: folder.path + "/missing.adi", since: 0) == nil)
    }

    @Test func aRecordHalfWrittenWaitsAndNothingIsReadTwice() async throws {
        let store = try LoggerTest.store(), state = folder.appending(path: "state.json")
        let monitor = AdifFileMonitor(importer: AdifImporter(store: store), state: state)
        let second = one("K2A")
        let path = try write("Log\n<EOH>\n" + one("K1A") + second.prefix(20))
        #expect(await monitor.check([path, ""]) == [.init(source: "a.adi", imported: 1, duplicates: 0)])
        #expect(await monitor.check([path]) == [])
        try append(String(second.dropFirst(20)), to: path)
        #expect(await monitor.check([path]).first?.imported == 1)
        #expect(Set(try await store.all().map(\.callsign)) == ["K1A", "K2A"])
        #expect(try await store.all().allSatisfy { $0.qrzSyncStatus == .notSynced })

        let reopened = AdifFileMonitor(importer: AdifImporter(store: store), state: state)
        #expect(await reopened.offset(of: path) == monitor.offset(of: path))
        #expect(await reopened.check([path]) == [])
    }

    @Test func aContactByUdpIsAddedOnce() async throws {
        let store = try LoggerTest.store()
        let settings = LoggerSettingsStore(url: nil)
        let probe = try await UdpListener.start(port: 0)
        let port = probe.port
        probe.stop()
        try settings.update { $0.adif.udpEnabled = true; $0.adif.udpPort = port }
        let feeds = await AdifFeeds(settings: settings, importer: AdifImporter(store: store), state: nil)
        await feeds.start()
        let sender = try UdpSender(host: "127.0.0.1", port: port)
        // The port opens a moment after the start; sending again must not log the contact again.
        #expect(try await LoggerTest.eventually {
            try? await sender.send(Data(one("K1UDP").utf8))
            return try await !store.all().isEmpty
        })
        try await sender.send(Data(one("K1UDP").utf8))
        try await sender.send(Data(one("K2UDP").utf8))
        #expect(try await LoggerTest.eventually { try await store.all().count == 2 })
        await feeds.stop()
    }

    @Test func aWatchedFileCannotConfirmOrMarkUploaded() async throws {
        let store = try LoggerTest.store()
        let path = try write(one("K1A", f("LOTW_QSL_RCVD", "Y") + f("QSL_RCVD", "Y") + f("APP_QRZLOG_LOGID", "123") + f("QRZCOM_QSO_UPLOAD_STATUS", "Y")
            + f("LOTW_QSLRDATE", "2026-13") + f("APP_QRZLOG_STATUS", "X") + f("CLUBLOG_QSO_UPLOAD_STATUS", "Y") + f("QSL_RCVD_VIA", "B")
            + f("DCL_QSL_RCVD", "Y") + f("EQSL_AG", "Y") + f("MY_RIG", "IC-7610")))
        _ = await AdifFileMonitor(importer: AdifImporter(store: store), state: nil).check([path])
        let q = try #require(try await store.all().first)
        #expect(q.qsl == nil && !ConfirmationPolicy.any(q))
        #expect((q.qrzSyncStatus, q.lotwSyncStatus, q.qrzLogId) == (.notSynced, .notSynced, nil))
        let out = AdifMapper.record(from: q).fields.map { $0.name.uppercased() }
        #expect(Set(out).subtracting(["CALL", "QSO_DATE", "TIME_ON", "BAND", "MODE", "QRZCOM_QSO_UPLOAD_STATUS", "MY_RIG"]).isEmpty)
        #expect(AdifMapper.record(from: q)["QRZCOM_QSO_UPLOAD_STATUS"] == "N")
    }

    @Test func twoProgramsReportingOneContactAddItOnce() async throws {
        let store = try LoggerTest.store(), importer = AdifImporter(store: store), data = Data(one("K1A").utf8)
        let added = try await withThrowingTaskGroup(of: Int.self) { g in
            for _ in 0..<20 { g.addTask { try await importer.run(data).imported } }
            return try await g.reduce(0, +)
        }
        #expect(added == 1)
        #expect(try await store.all().count == 1)
    }
}

@MainActor @Suite struct AdifModelTests {
    @Test func importsThenExportsAndNeverKeepsReplaceTicked() async throws {
        let store = try LoggerTest.store(), folder = LoggerTest.temporaryFolder(), file = folder.appending(path: "in.adi")
        try Data(one("K1A").utf8).write(to: file)
        let model = AdifModel(importer: AdifImporter(store: store, backupFolder: folder), settings: LoggerSettingsStore(url: nil), feedState: nil)
        model.stationCallsign = { "W1AW/P" }
        model.options.replaceLog = true
        await model.importFile(file).value
        #expect(model.report?.imported == 1)
        #expect(!model.isImporting)
        #expect(!model.options.replaceLog)
        let out = folder.appending(path: model.exportName(at: UtcTime.make(2026, 12, 21)))
        #expect(out.lastPathComponent == "Lyra-W1AW-P-20261221.adi")
        await model.export(to: out)
        #expect(model.message?.good == true)
        #expect(try String(contentsOf: out, encoding: .utf8).contains("<STATION_CALLSIGN:6>W1AW/P"))
        await model.importFile(folder.appending(path: "none.adi")).value
        #expect(model.message?.good == false)
    }
}
