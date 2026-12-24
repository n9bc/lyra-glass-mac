import Testing
@testable import Observatory

struct PsMathTests {
    @Test func feedbackZonesMatchTheQtThresholds() {
        #expect(PsMath.fbZone(feedback: 150, transmitting: false, live: true) == .idle)
        #expect(PsMath.fbZone(feedback: 150, transmitting: true, live: false) == .idle)
        #expect(PsMath.fbZone(feedback: 128, transmitting: true, live: true) == .low)
        #expect(PsMath.fbZone(feedback: 129, transmitting: true, live: true) == .ok)
        #expect(PsMath.fbZone(feedback: 181, transmitting: true, live: true) == .ok)
        #expect(PsMath.fbZone(feedback: 182, transmitting: true, live: true) == .hot)
    }

    @Test func lockedModesFollowTheFocusedReceiver() {
        #expect(PsMath.isLockedMode("digu"))
        #expect(PsMath.isLockedMode("FM"))
        #expect(!PsMath.isLockedMode("USB"))
        #expect(PsMath.focusedMode(rx1: "USB", rx2: "CWU", subEnabled: true, focusedRx: 2) == "CWU")
        #expect(PsMath.focusedMode(rx1: "USB", rx2: "CWU", subEnabled: false, focusedRx: 2) == "USB")
        #expect(PsMath.focusedMode(rx1: "USB", rx2: "CWU", subEnabled: true, focusedRx: 1) == "USB")
    }

    @Test func twoToneIsHeldOffWhileTuneHasTheKey() {
        #expect(!PsMath.twoToneAllowed(live: false, tune: false, twoTone: false))
        #expect(PsMath.twoToneAllowed(live: true, tune: false, twoTone: false))
        #expect(!PsMath.twoToneAllowed(live: true, tune: true, twoTone: false))
        #expect(PsMath.twoToneAllowed(live: true, tune: true, twoTone: true))
    }

    @Test func readouts() {
        #expect(PsMath.slot([1, 2, 3], 1) == 2)
        #expect(PsMath.slot([1, 2, 3], 13) == 0)
        #expect(PsMath.hex(255) == "0xff")
        #expect(PsMath.hex(-3) == "0x0")
        #expect(PsMath.ddcText(-12, feedSpr: 0) == "n/a")
        #expect(PsMath.ddcText(-999, feedSpr: 4) == "n/a")
        #expect(PsMath.ddcText(-12, feedSpr: 4) == "-12 dB")
    }

    @Test func plotAxesAndPoints() {
        #expect(PsMath.axis(1.15 * 0.5) == 0.5)
        #expect(PsMath.axis(2) == 1 / 1.15)
        #expect(PsMath.axis(-1) == 0)
        let pts = PsMath.points([0, 0.5, -1, .nan, 1], [0, 0.4, 0.2, 0.3])
        #expect(pts.map(\.x) == [0, 0.5])
    }
}
