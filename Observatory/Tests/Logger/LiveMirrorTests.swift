import Foundation
import Testing
@testable import Observatory

/// Ported from LiveMirrorServiceTests, against the real store. The outcomes stand in for the
/// original's counts of full writes and appends.
struct LiveMirrorTests {
    let folder = LoggerTest.temporaryFolder().appending(path: "drive")
    let store: QsoStore
    let call = Locked<String?>("N0CALL")
    let mirror: LiveMirror
    var file: URL { folder.appending(path: LiveMirror.fileName) }

    init() throws {
        store = try LoggerTest.store()
        let (folder, call) = (folder, call)
        mirror = LiveMirror(store: store, config: { LiveMirror.Config(folder: folder.path, stationCallsign: call.withLock { $0 }) })
    }

    @discardableResult func add(_ range: Range<Int>) async throws -> [Qso] {
        try await store.createBulk(range.map { LoggerTest.qso("K\($0)ABC", date: UtcTime.make(2025, 1, 1, 0, $0)) })
    }

    func calls() throws -> [String] {
        let text = try String(contentsOf: file, encoding: .utf8)
        return text.matches(of: /<CALL:\d+>(\w+)/).map { String($0.1) }.sorted()
    }

    func expected() async throws -> [String] { try await store.all().map(\.callsign).sorted() }

    @Test func theFirstCycleWritesTheWholeLogAndAQuietOneWritesNothing() async throws {
        try await add(0..<5)
        #expect(await mirror.mirrorOnce() == .rewrote(5))
        let stamp = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(await mirror.mirrorOnce() == .unchanged)
        #expect(try calls() == (try await expected()))
        #expect(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == stamp)
        #expect(await mirror.status.contacts == 5)
    }

    @Test func newContactsAreAddedToTheEndLeavingTheRestAsItWas() async throws {
        try await add(0..<5)
        await mirror.mirrorOnce()
        let before = try Data(contentsOf: file)
        try await add(5..<8)
        #expect(await mirror.mirrorOnce() == .appended(3))
        let after = try Data(contentsOf: file)
        #expect(after.prefix(before.count) == before)
        #expect(try calls() == (try await expected()))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [LiveMirror.fileName], "no temporary file left")
        try await add(99..<100)
        #expect(await mirror.mirrorOnce() == .appended(1))
        #expect(try calls() == (try await expected()))
    }

    @Test func anEditRewritesTheFileWithTheEdit() async throws {
        let qsos = try await add(0..<5)
        await mirror.mirrorOnce()
        try await store.mutate(qsos[2].id) { $0.name = "Edited Name"; return true }
        try await add(50..<51)
        #expect(await mirror.mirrorOnce() == .rewrote(6))
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Edited Name"))
        #expect(try calls() == (try await expected()))
    }

    @Test func aDeleteRewritesEvenWhenTheCountIsTheSame() async throws {
        let qsos = try await add(0..<3)
        await mirror.mirrorOnce()
        try await store.delete(qsos[0].id)
        try await add(7..<8)
        #expect(await mirror.mirrorOnce() == .rewrote(3))
        #expect(try calls() == (try await expected()))
        #expect(!(try calls()).contains("K0ABC"))
    }

    @Test func aFileThatWasTouchedOrRemovedIsRewritten() async throws {
        try await add(0..<5)
        await mirror.mirrorOnce()
        let h = try FileHandle(forWritingTo: file)
        try h.seekToEnd()
        try h.write(contentsOf: Data("junk".utf8))
        try h.close()
        try await add(70..<71)
        #expect(await mirror.mirrorOnce() == .rewrote(6))
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("junk"))
        try FileManager.default.removeItem(at: file)
        try await add(71..<72)
        #expect(await mirror.mirrorOnce() == .rewrote(7))
        #expect(try calls() == (try await expected()))
    }

    @Test func aNewStationCallRewritesSoEveryRecordCarriesIt() async throws {
        try await add(0..<3)
        await mirror.mirrorOnce()
        call.withLock { $0 = "W9NEW" }
        try await add(80..<81)
        #expect(await mirror.mirrorOnce() == .rewrote(4))
        #expect(try String(contentsOf: file, encoding: .utf8).matches(of: /<STATION_CALLSIGN:5>W9NEW/).count == 4)
    }

    @Test func noFolderMeansOff() async throws {
        let off = LiveMirror(store: store, config: { .init(folder: " ", stationCallsign: nil) })
        #expect(await off.mirrorOnce() == .off)
        #expect(await off.status == .init())
    }

    @Test func aFolderThatCannotBeWrittenIsReported() async throws {
        let blocker = LoggerTest.temporaryFolder().appending(path: "file")
        try Data("x".utf8).write(to: blocker)
        let bad = LiveMirror(store: store, config: { .init(folder: blocker.appending(path: "sub").path, stationCallsign: nil) })
        if case .failed = await bad.mirrorOnce() {} else { Issue.record("expected a failure") }
        #expect(await bad.status.problem != nil)
    }
}
