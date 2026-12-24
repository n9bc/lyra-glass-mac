import Foundation
import Testing
@testable import Observatory

/// Why the radio won't transmit, or stopped CW: the engine's own words, from its reading to what a card shows.
@MainActor
struct TransmitProblemTests {
    static let held = "A key is held down at the radio. Release it or check its cable."
    static let off = "TX is off. Turn it on to transmit."
    static let stopped = "Stopped: SWR 5.2:1. Check the antenna, then key again."

    private func transmit(refused: String = "", stop: String = "", trip: String = "", inhibit: Bool = false) -> TransmitSnapshot {
        var e = EngineState()
        (e.controls.keyRefusedText, e.controls.cwStopText, e.controls.swrTripReason) = (refused, stop, trip)
        e.transmit.txInhibit = inhibit
        return LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false, now: Date(timeIntervalSince1970: 0), timeZone: .gmt).transmit
    }

    @Test func bothTextsReachTheSnapshotAndEmptyIsNone() {
        let t = transmit(refused: Self.held, stop: Self.stopped)
        #expect(t.keyRefusedText == Self.held && t.cwStopText == Self.stopped)
        let none = transmit()
        #expect(none.keyRefusedText == nil && none.cwStopText == nil && none.problem == nil)
    }

    @Test func aRefusalComesBeforeAStopAndAStopBeforeTheRest() {
        #expect(transmit(refused: Self.off, stop: Self.stopped).problem == Self.off)
        #expect(transmit(stop: Self.stopped).problem == Self.stopped)
        #expect(transmit(stop: Self.stopped, inhibit: true).problem == Self.stopped)
        #expect(transmit(trip: "SWR 3.4:1", inhibit: true).problem == "SWR 3.4:1")
        #expect(transmit(inhibit: true).problem == "TX inhibited")
    }

    /// The trip stays until the next key-down, and a refusal for as long as what is in the way does, so one can
    /// come on top of the other. The operator still has to hear about the antenna.
    @Test func aTripIsNeverHiddenByAnotherReason() {
        #expect(transmit(refused: Self.held, trip: "SWR 5.2:1").problem == "SWR 5.2:1. " + Self.held)
        #expect(transmit(stop: "CW is stopped and the key still reads as pressed. Release it or check its cable.", trip: "PWR 5.2 W").problem
                == "PWR 5.2 W. CW is stopped and the key still reads as pressed. Release it or check its cable.")
    }

    @Test func aStopThatNamesTheTripDoesNotSayItTwice() {
        #expect(transmit(stop: Self.stopped, trip: "SWR 5.2:1").problem == Self.stopped)
        let power = "Stopped: 5.2 W is over your Max cap. Lower the drive, then key again."
        #expect(transmit(stop: power, trip: "PWR 5.2 W").problem == power)
        // The engine's bare word, when it has no figure.
        #expect(transmit(stop: Self.stopped, trip: "SWR").problem == Self.stopped)
    }

    /// Lyra Mac Edition: more words where the trip already shows, and nothing else moves.
    @Test func theProtLampTellsWhatTheEngineSays() {
        let lamp = TransmitProtectionState(transmit(stop: Self.stopped, trip: "SWR 5.2:1")).swrChip
        #expect(lamp.title == "PROT" && lamp.help == "SWR protection cut TX (SWR 5.2:1). Clears on the next key-down. " + Self.stopped)
        let before = TransmitProtectionState(transmit(trip: "SWR 5.2:1")).swrChip
        #expect(before.help == "SWR protection cut TX (SWR 5.2:1). Clears on the next key-down.")
        #expect(TransmitProtectionState(transmit(trip: "SWR 5.2:1")).reason == nil)
        // Not tripped: its menu and its chip stay as they were.
        for idle in [transmit(refused: Self.off), transmit(stop: Self.stopped)].map(TransmitProtectionState.init) {
            #expect(idle.swrChip.title == "SWR prot" && idle.swrChip.help == "SWR protection" && idle.reason == nil)
        }
    }

    // MARK: How long it shows

    /// A lock is no news to someone who only listens, so it goes, and what was there comes back.
    @Test func aLockShowsOnlyJustAfterAPress() {
        var t = transmit(refused: Self.off)
        #expect(t.shownProblem == nil && t.problem == Self.off)
        t.refusedLately = true
        #expect(t.shownProblem == Self.off)
        t = transmit(refused: Self.off, stop: Self.stopped, trip: "SWR 5.2:1")
        #expect(t.shownProblem == Self.stopped)
        t = transmit(refused: Self.off, trip: "SWR 5.2:1")
        #expect(t.shownProblem == "SWR 5.2:1")
        t.refusedLately = true
        #expect(t.shownProblem == "SWR 5.2:1. " + Self.off)
    }

    @Test func aHeldKeyATripAndAStopStay() {
        var t = transmit(refused: Self.held)
        t.keyRefusedByKey = true
        #expect(t.shownProblem == Self.held)
        #expect(transmit(stop: Self.stopped).shownProblem == Self.stopped)
        #expect(transmit(trip: "SWR 5.2:1").shownProblem == "SWR 5.2:1")
    }

    /// The Transmit card alone keeps it.
    @Test func inhibitIsSaidByItself() {
        let t = transmit(inhibit: true)
        #expect(t.shownProblem == nil && t.inhibited == "TX inhibited" && transmit().inhibited == nil)
    }

    /// From a press to the words on a card, and again at the next press, with a clock.
    @Test func eachRefusedPressShowsItAgainForAFewSeconds() {
        let facade = FakeEngineFacade()
        var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let backend = LiveRadioBackend(facade: facade, now: { clock }, startTimer: false)
        func after(_ seconds: Double) -> String? {
            clock += seconds
            backend.tick()
            return backend.snapshot.transmit.shownProblem
        }
        facade.state.controls.keyRefusedText = Self.off
        facade.fire(.radio)
        #expect(backend.snapshot.transmit.shownProblem == Self.off)
        #expect(after(4) == Self.off && after(3) == nil && after(3600) == nil)
        // The engine has nothing new to say, but the press is counted.
        facade.state.controls.refusedPresses += 1
        facade.fire(.radio)
        #expect(backend.snapshot.transmit.shownProblem == Self.off && after(4) == Self.off)
        facade.state.controls.refusedPresses += 1
        facade.fire(.radio)
        #expect(after(4) == Self.off && after(3) == nil)
        // Another lock took its place without a press, as on tuning to 11 m.
        facade.state.controls.keyRefusedText = "11 m is receive only."
        facade.fire(.radio)
        #expect(backend.snapshot.transmit.shownProblem == nil)
        // Over, and refused anew.
        facade.state.controls.keyRefusedText = ""
        facade.fire(.radio)
        facade.state.controls.keyRefusedText = Self.off
        facade.fire(.radio)
        #expect(backend.snapshot.transmit.shownProblem == Self.off)
    }
}
