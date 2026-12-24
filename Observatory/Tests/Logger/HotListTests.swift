import Foundation
import Testing
@testable import Observatory

/// Ported from HotListServiceTests and the web app's hotSpotAnnouncer tests. Saving the settings
/// is what tells the other windows, so "broadcasts" is the settings' own change stream.
@Suite("Hot List") @MainActor
struct HotListTests {
    let settings = LoggerSettingsStore(url: nil)
    let clock = TestClock()
    let announcer = FakeAnnouncer()
    nonisolated static let reference = try! ReferenceData.load(from: ReferenceData.bundledFolder)

    private func model() -> HotListModel {
        HotListModel(settings: settings, cty: { Self.reference.cty }, announcer: announcer, now: clock.read)
    }
    private func listed(_ calls: [String], enabled: Bool = true) throws {
        try settings.update { ($0.hotList.callsigns, $0.hotList.enabled) = (calls, enabled) }
    }

    @Test func aListedCallIsHotWhenTheListIsOn() throws {
        try listed(["K5P", "VP8XYZ"])
        let m = model()
        #expect(m.isHot("K5P") && m.isHot("k5p") && m.isHot(" K5P "))
        #expect(!m.isHot("W1AW"))
    }

    @Test func nothingIsHotWhenTheListIsOff() throws {
        try listed(["K5P"], enabled: false)
        #expect(!model().isHot("K5P"))
    }

    @Test func noCallIsNeverHot() {
        let m = model()
        #expect(!m.isHot(nil) && !m.isHot(""))
    }

    @Test func addingSavesUpperCaseOnceAndTellsTheOtherWindows() async throws {
        try listed([])
        let m = model()
        let changes = settings.changes.stream()
        try m.add(["k5p", "K5P", " vp8xyz ", ""])
        #expect(settings.current.hotList.callsigns == ["K5P", "VP8XYZ"])
        var it = changes.makeAsyncIterator()
        #expect(await it.next()?.hotList.callsigns == ["K5P", "VP8XYZ"])
        #expect(m.isHot("K5P"))
    }

    @Test func removeAndClear() throws {
        try listed(["K5P", "VP8XYZ"])
        let m = model()
        try m.remove("k5p")
        #expect(settings.current.hotList.callsigns == ["VP8XYZ"] && !m.isHot("K5P"))
        try m.toggle("3Y0J")
        #expect(m.isHot("3Y0J"))
        try m.toggle("3y0j")
        #expect(!m.isHot("3Y0J"))
        try m.clear()
        #expect(settings.current.hotList.callsigns.isEmpty)
    }

    @Test func setFlagsChangesOnlyWhatIsGiven() throws {
        let m = model()
        try m.setFlags(enabled: true)
        #expect(settings.current.hotList.enabled && !settings.current.hotList.speak)
        try m.setFlags(speak: true)
        #expect(settings.current.hotList.enabled && settings.current.hotList.speak)
    }

    @Test func anotherWindowsChangeIsFollowed() async throws {
        let m = model()
        try listed(["K5P"])
        #expect(try await LoggerTest.eventually { m.isHot("K5P") })
    }

    @Test func entitiesMatchWhateverTheyAreCalled() throws {
        try listed([])
        let m = model()
        try m.addEntity("Fed. Rep. of Germany")
        try m.addEntity("fed. rep. of germany")
        #expect(settings.current.hotList.entities.count == 1, "one entity, however it is spelled")
        #expect(m.isHot(callsign: "DL1ABC", entity: Self.reference.cty.lookup("DL1ABC")?.name))
        #expect(!m.isHot(callsign: "W1AW", entity: "United States"))
        try m.removeEntity("FED. REP. OF GERMANY")
        #expect(settings.current.hotList.entities.isEmpty)
    }

    // MARK: Speaking

    @Test func spellsCallsigns() {
        #expect(spelledCallsign("K5P") == "K 5 P")
        #expect(spelledCallsign("vp8xyz") == "V P 8 X Y Z")
    }

    @Test func announcesOnceThenWaitsOutTheCooldownCallByCall() throws {
        let m = model()
        #expect(m.shouldAnnounce("K5P"))
        #expect(m.shouldAnnounce("VP8XYZ"), "another call has its own cooldown")
        clock.advance(1)
        #expect(!m.shouldAnnounce("k5p"))
        clock.advance(5 * 60)
        #expect(!m.shouldAnnounce("K5P"))
        clock.advance(11 * 60)
        #expect(m.shouldAnnounce("K5P"))
    }

    @Test func remembersAtMostItsLimit() throws {
        let m = model()
        for i in 0..<(HotListModel.memoryLimit + 50) {
            clock.advance(0.1)
            #expect(m.shouldAnnounce("CALL\(i)"))
        }
        // The oldest were forgotten to stay under the limit, so they may be said again.
        #expect(m.shouldAnnounce("CALL0"))
        #expect(!m.shouldAnnounce("CALL\(HotListModel.memoryLimit + 49)"))
    }

    @Test func aHotSpotIsSaidOnlyWithSpeechOn() throws {
        try listed(["K5P"])
        let m = model()
        m.heard(callsign: "K5P", frequencyHz: 14_025_000, mode: "CW")
        #expect(announcer.said.isEmpty)
        try m.setFlags(speak: true)
        m.heard(callsign: "K5P", frequencyHz: 14_025_000, mode: "CW")
        m.heard(callsign: "K5P", frequencyHz: 14_025_000, mode: "CW")
        #expect(announcer.said == ["Hot spot. K 5 P. 14.025 CW"])
    }
}
