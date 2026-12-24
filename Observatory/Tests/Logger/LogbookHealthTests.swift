import Foundation
import Testing
@testable import Observatory

/// Ported from LogbookHealthServiceTests, LogbookHealthBulkRepairTests and the LiteDB
/// LogbookHealthRepair/Duplicate/Country tests, against the real store.
struct LogbookHealthTests {
    static let t = UtcTime.make(2026, 3, 10, 14, 30)
    static let midnight = UtcTime.make(2026, 3, 10)

    /// The store, the health tools, and how many safety copies they asked for.
    final class Bench: Sendable {
        let store: QsoStore
        let backups = Locked(0)
        let failBackup: Bool
        init(failBackup: Bool = false) throws {
            store = try LoggerTest.store()
            self.failBackup = failBackup
        }
        var health: LogbookHealth {
            LogbookHealth(store: store, backup: { [self] in
                if failBackup { throw CocoaError(.fileWriteOutOfSpace) }
                backups.withLock { $0 += 1 }
            }, countryName: { call in call.hasPrefix("W") || call.hasPrefix("K") || call.hasPrefix("N") ? "United States" : nil })
        }
        var backupCount: Int { backups.withLock { $0 } }
        @discardableResult func add(_ q: Qso) async throws -> Qso { try await store.create(q) }
    }

    static func q(_ call: String = "W1AW", _ date: Date = t, _ timeOn: String = "1430", band: String = "20m", mode: String = "SSB",
                  _ setup: (inout Qso) -> Void = { _ in }) -> Qso {
        LoggerTest.qso(call, band: band, mode: mode, date: date, timeOn: timeOn, setup)
    }

    // MARK: Times

    @Test(arguments: [
        (t, "1430", LogbookHealth.TimeCheck.consistent),
        (midnight, "1430", .fixable(t)),
        (midnight, "0000", .consistent),         // a real midnight contact
        (t, "1200", .ambiguous),                 // disagrees, but nothing says which is right
        (UtcTime.make(2026, 3, 10, 14, 30, 45), "143045", .consistent),
        (t, "", .consistent),                    // no TimeOn to compare against
        (midnight, "", .ambiguous),
    ])
    func timeCheck(date: Date, timeOn: String, expected: LogbookHealth.TimeCheck) {
        #expect(LogbookHealth.checkTime(Self.q("W1AW", date, timeOn)) == expected)
    }

    @Test func timeOnTextIsReadWithOrWithoutColonsAndSeconds() {
        #expect(LogbookHealth.timeOnMinutes("14:30") == 870)
        #expect(LogbookHealth.timeOnMinutes("143059") == 870)
        #expect(LogbookHealth.timeOnMinutes("930") == 570)
        #expect(LogbookHealth.timeOnMinutes("2460") == nil)
        #expect(LogbookHealth.timeOnMinutes(nil) == nil)
    }

    @Test func auditCountsEachBucketWithSamples() async throws {
        let b = try Bench()
        try await b.add(Self.q("W1AW", Self.t))
        try await b.add(Self.q("K1ABC", Self.midnight))
        try await b.add(Self.q("N1XYZ", Self.t, "1200"))
        let a = try await b.health.auditTimes()
        #expect((a.total, a.consistent, a.fixable, a.ambiguous) == (3, 1, 1, 1))
        #expect(a.fixableSamples.map(\.callsign) == ["K1ABC"])
        #expect(a.fixableSamples.first?.proposed == Self.t)
        #expect(a.ambiguousSamples.map(\.callsign) == ["N1XYZ"])
    }

    @Test func repairFixesTheTimeKeepsSyncStateAndBacksUpOnce() async throws {
        let b = try Bench()
        let synced = try await b.add(Self.q("W1AW", Self.midnight) { $0.qrzSyncStatus = .synced; $0.qrzLogId = "qrz-123" })
        let other = try await b.add(Self.q("K1ABC", Self.midnight))
        let consistent = try await b.add(Self.q("N9BC", Self.t, mode: "CW"))

        let r = try await b.health.repairTimes(ids: [synced.id, other.id, "gone", consistent.id, synced.id])

        #expect(r == .init(requested: 5, changed: 2, skipped: 2))
        #expect(b.backupCount == 1)
        let after = try #require(try await b.store.get(synced.id))
        #expect(after.qsoDate == Self.t)
        #expect(after.qrzSyncStatus == .synced && after.qrzLogId == "qrz-123")
        #expect(after.updatedAt == synced.updatedAt, "a repair is not an edit to upload again")
        #expect(try await b.store.get(consistent.id) == consistent)
    }

    @Test func nothingToRepairTakesNoBackup() async throws {
        let b = try Bench()
        let consistent = try await b.add(Self.q())
        let r = try await b.health.repairTimes(ids: [consistent.id, "x"])
        #expect(r.changed == 0 && r.skipped == 2)
        #expect(b.backupCount == 0)
    }

    @Test func aFailedBackupRefusesTheRepair() async throws {
        let b = try Bench(failBackup: true)
        let flat = try await b.add(Self.q("W1AW", Self.midnight))
        await #expect(throws: CocoaError.self) { try await b.health.repairTimes(ids: [flat.id]) }
        #expect(try await b.store.get(flat.id)?.qsoDate == Self.midnight)
    }

    @Test func repairAllFixesEveryLostTimeInBatchesWithOneBackup() async throws {
        let b = try Bench()
        let flat = (0..<450).map { Self.q("K\($0)AB", Self.midnight) }
        try await b.store.createBulk(flat + [Self.q("N9BC", Self.t)])
        let seen = Locked<[[Int]]>([])

        let r = try await b.health.repairAllTimes(batchSize: 200) { done, total in seen.withLock { $0.append([done, total]) } }

        #expect(r == .init(requested: 450, changed: 450, skipped: 0))
        #expect(b.backupCount == 1, "one safety copy before the first batch")
        #expect(seen.withLock { $0 } == [[0, 450], [200, 450], [400, 450], [450, 450]])
        #expect(try await b.health.auditTimes().fixable == 0)
    }

    @Test func repairAllWithNothingToFixTakesNoBackup() async throws {
        let b = try Bench()
        try await b.add(Self.q())
        let r = try await b.health.repairAllTimes { _, _ in }
        #expect(r == .init())
        #expect(b.backupCount == 0)
    }

    @Test func repairAllRefusedByAFailedBackupChangesNothing() async throws {
        let b = try Bench(failBackup: true)
        let flat = try await b.add(Self.q("W1AW", Self.midnight))
        await #expect(throws: CocoaError.self) { try await b.health.repairAllTimes { _, _ in } }
        #expect(try await b.store.get(flat.id)?.qsoDate == Self.midnight)
    }

    // MARK: Duplicates

    @Test func modeIsNotPartOfTheIdentityAndPhoneSpellingsAreOneMode() async throws {
        let b = try Bench()
        try await b.add(Self.q(mode: "SSB"))
        try await b.add(Self.q(mode: "PH"))
        let scan = try await b.health.findDuplicates()
        #expect(scan.groupCount == 1 && scan.redundant == 1)
        #expect(scan.groups.first?.modeMismatch == false)
    }

    @Test func anotherBandIsAnotherContact() async throws {
        let b = try Bench()
        try await b.add(Self.q(band: "20m"))
        try await b.add(Self.q(band: "40m"))
        #expect(try await b.health.findDuplicates().groupCount == 0)
    }

    @Test func theSyncedCopyIsKept() async throws {
        let b = try Bench()
        let plain = try await b.add(Self.q())
        let synced = try await b.add(Self.q { $0.qrzSyncStatus = .synced })
        let g = try #require(try await b.health.findDuplicates().groups.first)
        let kept = try #require(g.members.first { $0.keep })
        #expect(kept.id == synced.id)
        #expect(kept.keepReason?.contains("QRZ") == true)
        #expect(g.members.first { !$0.keep }?.id == plain.id)
    }

    @Test func theFullestThenTheOldestCopyIsKept() async throws {
        let clock = TestClock()
        let store = try LoggerTest.store(now: clock.read)
        let b = LogbookHealth(store: store, backup: {})
        let older = try await store.create(Self.q())
        clock.advance(60)
        _ = try await store.create(Self.q())
        #expect(try await b.findDuplicates().groups.first?.members.first?.id == older.id)
        clock.advance(60)
        let fuller = try await store.create(Self.q { $0.name = "Hiram"; $0.rstSent = "59" })
        let g = try #require(try await b.findDuplicates().groups.first)
        #expect(g.members.first?.id == fuller.id)
        #expect(g.members.first?.keepReason == "most complete record")
    }

    @Test func mergingRemovesOnlyTheChosenCopyAfterFoldingItIn() async throws {
        let b = try Bench()
        let kept = try await b.add(Self.q { $0.name = "Hiram"; $0.rstSent = "59" })
        let extra = try await b.add(Self.q { $0.grid = "FN31"; $0.qsl = QslStatus(lotw: .init(rcvd: "Y")) })
        let scan = try await b.health.findDuplicates()
        #expect(scan.groups.first?.members.first { !$0.keep }?.id == extra.id)

        let r = try await b.health.mergeDuplicates(removing: [extra.id])

        #expect(r.changed == 1)
        #expect(b.backupCount == 1)
        let all = try await b.store.all()
        #expect(all.map(\.id) == [kept.id])
        #expect(all.first?.grid == "FN31", "what the removed copy knew is kept")
        #expect(ConfirmationPolicy.lotw(try #require(all.first)), "and so is its confirmation")
    }

    @Test func aGroupIsNeverEmptied() async throws {
        let b = try Bench()
        let a = try await b.add(Self.q())
        let c = try await b.add(Self.q())
        let r = try await b.health.mergeDuplicates(removing: [a.id, c.id])
        #expect(r.changed == 1)
        #expect(try await b.store.count() == 1)
    }

    @Test func aUniqueContactCannotBeRemoved() async throws {
        let b = try Bench()
        let solo = try await b.add(Self.q("K1ABC", band: "15m"))
        let r = try await b.health.mergeDuplicates(removing: [solo.id])
        #expect(r == .init(requested: 1, changed: 0, skipped: 1))
        #expect(b.backupCount == 0)
        #expect(try await b.store.count() == 1)
    }

    @Test func differentModesProposeKeepingEverything() async throws {
        let b = try Bench()
        try await b.add(Self.q("K2B", band: "40m", mode: "CW"))
        try await b.add(Self.q("K2B", band: "40m", mode: "FT8"))
        let scan = try await b.health.findDuplicates()
        let g = try #require(scan.groups.first)
        #expect(g.modeMismatch)
        #expect(g.members.allSatisfy { $0.keep })
        #expect(scan.redundant == 0)
    }

    // MARK: Missing frequency

    @Test func missingFrequencyListsBlankAndZeroNewestFirstAndWritesNothing() async throws {
        let b = try Bench()
        func f(_ call: String, _ freq: Double?, day: Int) -> Qso {
            Self.q(call, UtcTime.make(2026, 11, day, 12), "1200", mode: "FT8") { $0.frequency = freq }
        }
        try await b.add(f("K1A", 14074, day: 1))
        try await b.add(f("K2A", nil, day: 2))
        try await b.add(f("K3A", 0, day: 5))
        try await b.add(f("K4A", 7074, day: 3))
        let changes = b.store.changes.stream()
        let m = try await b.health.auditMissingFrequency()
        #expect((m.total, m.missing) == (4, 2))
        #expect(m.qsos.map(\.callsign) == ["K3A", "K2A"])
        #expect(m.qsos.first?.band == "20m")
        b.store.changes.send(.reset)
        var it = changes.makeAsyncIterator()
        if case .reset = await it.next() {} else { Issue.record("the scan wrote to the log") }
    }

    // MARK: Country names

    static func usa(_ call: String, _ country: String, _ setup: (inout Qso) -> Void = { _ in }) -> Qso {
        q(call) { $0.dxcc = 291; $0.country = country; setup(&$0) }
    }

    @Test func countrySpellingsAreUnifiedWithoutTouchingSyncState() async throws {
        let b = try Bench()
        try await b.add(Self.usa("W1AW", "United States"))
        try await b.add(Self.usa("K2ABC", "United States"))
        let synced = try await b.add(Self.usa("N3DEF", "USA") { $0.qrzSyncStatus = .synced; $0.qrzLogId = "qrz-1" })
        try await b.add(Self.usa("W4GHI", "UNITED STATES OF AMERICA"))

        let audit = try await b.health.auditCountries()
        #expect(audit.groups.count == 1)
        let g = try #require(audit.groups.first)
        #expect((g.dxcc, g.canonical, g.changeCount) == (291, "United States", 2))
        #expect(g.variants.first == .init(name: "United States", count: 2))

        let r = try await b.health.normalizeCountries(dxccs: [291])
        #expect(r == .init(requested: 2, changed: 2, skipped: 0))
        #expect(b.backupCount == 1)
        #expect(Set(try await b.store.all().map(\.country)) == ["United States"])
        let after = try #require(try await b.store.get(synced.id))
        #expect(after.qrzSyncStatus == .synced && after.qrzLogId == "qrz-1" && after.updatedAt == synced.updatedAt)
    }

    @Test func oneSpellingIsLeftAloneAndContactsWithoutDxccAreSkipped() async throws {
        let b = try Bench()
        try await b.add(Self.usa("W1AW", "United States"))
        try await b.add(Self.usa("K2ABC", "United States"))
        try await b.add(Self.q("XX0X", mode: "CW") { $0.country = "USA" })
        let audit = try await b.health.auditCountries()
        #expect(audit.groups.isEmpty)
        #expect(audit.withoutDxcc == 1)
        #expect(try await b.health.normalizeCountries() == .init())
        #expect(b.backupCount == 0)
    }

    @Test func withoutACountryFileTheMostUsedSpellingWins() async throws {
        let store = try LoggerTest.store()
        let health = LogbookHealth(store: store, backup: {})
        for (call, name) in [("ZS1A", "South Africa"), ("ZS2B", "South Africa"), ("ZS3C", "Rep. of South Africa")] {
            try await store.create(Self.q(call) { $0.dxcc = 462; $0.country = name })
        }
        #expect(try await health.auditCountries().groups.first?.canonical == "South Africa")
    }

    @Test func theCountryFileNamesTheEntity() async throws {
        let reference = try ReferenceData.load(from: ReferenceData.bundledFolder)
        let store = try LoggerTest.store()
        let health = LogbookHealth(store: store, backup: {}, countryName: { reference.cty.lookup($0)?.name })
        try await store.create(Self.usa("W1AW", "USA"))
        try await store.create(Self.usa("K2ABC", "U.S.A."))
        #expect(try await health.auditCountries().groups.first?.canonical == "United States")
    }
}
