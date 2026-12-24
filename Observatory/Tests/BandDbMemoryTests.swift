import Foundation
import Testing
@testable import Observatory

/// The spectrum's manual dB range, remembered per band (main receiver).
struct BandDbMemoryTests {
    private typealias R = BandDbMemory.Range
    private let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func firstVisitSeedsTheBandWithTheRangeShown() {
        var m = BandDbMemory()
        #expect(m.observe(band: "40m", range: R(floor: -120, ceiling: -30), auto: false, transmitting: false, now: t0) == nil)
        #expect(m.ranges["40m"] == R(floor: -120, ceiling: -30))
    }

    @Test func changingTheRangeOnABandRemembersIt() {
        var m = BandDbMemory()
        _ = m.observe(band: "40m", range: R(floor: -120, ceiling: -30), auto: false, transmitting: false, now: t0)
        _ = m.observe(band: "40m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        #expect(m.ranges["40m"] == R(floor: -110, ceiling: -20))
    }

    @Test func returningToABandRestoresItsRange() {
        var m = BandDbMemory(ranges: ["40m": R(floor: -110, ceiling: -20), "10m": R(floor: -140, ceiling: -60)])
        _ = m.observe(band: "40m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        let restore = m.observe(band: "10m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        #expect(restore == R(floor: -140, ceiling: -60))
        // 10 m's range is not overwritten by 40 m's, which is still showing.
        #expect(m.ranges["10m"] == R(floor: -140, ceiling: -60))
    }

    @Test func staleRangeBeforeTheRestoreLandsIsNotRecorded() {
        var m = BandDbMemory(ranges: ["40m": R(floor: -110, ceiling: -20), "10m": R(floor: -140, ceiling: -60)])
        _ = m.observe(band: "40m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        _ = m.observe(band: "10m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        // Another engine change on 10 m arrives before the restore does.
        #expect(m.observe(band: "10m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false,
                          now: t0.addingTimeInterval(0.1)) == nil)
        #expect(m.ranges["10m"] == R(floor: -140, ceiling: -60))
        // The restore lands; after it, changes are recorded again.
        _ = m.observe(band: "10m", range: R(floor: -140, ceiling: -60), auto: false, transmitting: false, now: t0.addingTimeInterval(0.2))
        _ = m.observe(band: "10m", range: R(floor: -135, ceiling: -55), auto: false, transmitting: false, now: t0.addingTimeInterval(0.3))
        #expect(m.ranges["10m"] == R(floor: -135, ceiling: -55))
    }

    @Test func aRestoreThatNeverLandsStopsBlockingAfterASecond() {
        var m = BandDbMemory(ranges: ["10m": R(floor: -140, ceiling: -60)])
        _ = m.observe(band: "40m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        _ = m.observe(band: "10m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        _ = m.observe(band: "10m", range: R(floor: -100, ceiling: -10), auto: false, transmitting: false,
                      now: t0.addingTimeInterval(BandDbMemory.restoreTimeout + 0.1))
        #expect(m.ranges["10m"] == R(floor: -100, ceiling: -10))
    }

    @Test func transmitNeverRecordsOrRestores() {
        // While transmitting the engine shows its TX range, which is not a receive range.
        var m = BandDbMemory(ranges: ["10m": R(floor: -140, ceiling: -60)])
        _ = m.observe(band: "40m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        #expect(m.observe(band: "40m", range: R(floor: -80, ceiling: 10), auto: false, transmitting: true, now: t0) == nil)
        #expect(m.ranges["40m"] == R(floor: -110, ceiling: -20))
        #expect(m.observe(band: "10m", range: R(floor: -80, ceiling: 10), auto: false, transmitting: true, now: t0) == nil)
        // Back on receive on the new band: restore it then.
        #expect(m.observe(band: "10m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
                == R(floor: -140, ceiling: -60))
    }

    @Test func autoNeitherRecordsNorRestores() {
        var m = BandDbMemory(ranges: ["10m": R(floor: -140, ceiling: -60)])
        _ = m.observe(band: "40m", range: R(floor: -110, ceiling: -20), auto: true, transmitting: false, now: t0)
        #expect(m.ranges["40m"] == nil)
        #expect(m.observe(band: "10m", range: R(floor: -110, ceiling: -20), auto: true, transmitting: false, now: t0) == nil)
    }

    @Test func outsideTheBandsNothingIsRecorded() {
        var m = BandDbMemory()
        _ = m.observe(band: "", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        #expect(m.ranges.isEmpty)
    }

    @Test func aRangeIsOnlyRestoredWhenItDiffers() {
        var m = BandDbMemory(ranges: ["10m": R(floor: -110, ceiling: -20)])
        _ = m.observe(band: "40m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        #expect(m.observe(band: "10m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0) == nil)
    }

    @Test func storedRangesAreClampedToTheEngineLimits() {
        var m = BandDbMemory(ranges: ["10m": R(floor: -400, ceiling: 90)])
        _ = m.observe(band: "40m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
        #expect(m.observe(band: "10m", range: R(floor: -110, ceiling: -20), auto: false, transmitting: false, now: t0)
                == R(floor: -150, ceiling: 30))
    }

    @Test func rangesRoundTripThroughUserDefaults() throws {
        let suite = "BandDbMemoryTests-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        BandDbMemory.save(["40m": R(floor: -110, ceiling: -20)], to: d)
        #expect(BandDbMemory.load(from: d) == ["40m": R(floor: -110, ceiling: -20)])
        #expect(BandDbMemory.load(from: UserDefaults(suiteName: suite + "-empty")!).isEmpty)
    }
}

/// The toolbar's dB scale controls.
struct DbScaleControlTests {
    private func display(floor: Double, ceiling: Double, auto: Bool = false) -> DisplaySnapshot {
        var d = RadioSnapshot.sample.display
        d.dbRange = DbRange(floor: floor, ceiling: ceiling, auto: auto)
        return d
    }

    @Test func shiftMovesBothEdgesTogether() {
        #expect(DisplayToolbarView.dbShift(display(floor: -120, ceiling: -30), by: 5)
                == .setDbRange(floor: -115, ceiling: -25))
        #expect(DisplayToolbarView.dbShift(display(floor: -120, ceiling: -30), by: -5)
                == .setDbRange(floor: -125, ceiling: -35))
    }

    @Test func shiftStopsAtTheEngineLimitsWithoutSquashingTheSpan() {
        // The ceiling tops out at +30; the floor keeps the 90 dB span.
        #expect(DisplayToolbarView.dbShift(display(floor: -62, ceiling: 28), by: 5)
                == .setDbRange(floor: -60, ceiling: 30))
        #expect(DisplayToolbarView.dbShift(display(floor: -148, ceiling: -58), by: -5)
                == .setDbRange(floor: -150, ceiling: -60))
    }

    @Test func spanKeepsTheTopAndMovesTheFloor() {
        #expect(DisplayToolbarView.dbSpan(display(floor: -120, ceiling: -30), spanDb: 60)
                == .setDbRange(floor: -90, ceiling: -30))
        #expect(DisplayToolbarView.dbSpanLabel(display(floor: -120, ceiling: -30)) == "90 dB")
        #expect(DisplayToolbarView.dbSpanDb(option: "120 dB") == 120)
        #expect(DisplayToolbarView.dbSpanDb(option: "x") == nil)
    }
}
