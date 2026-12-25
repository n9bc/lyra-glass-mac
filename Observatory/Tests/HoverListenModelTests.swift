import CoreGraphics
import Testing
@testable import Observatory

/// The dwell, follow and cancel rules of hover to listen.
struct HoverListenModelTests {
    private typealias M = HoverListenModel
    private func at(_ x: Double, _ y: Double = 50) -> CGPoint { CGPoint(x: x, y: y) }

    /// A pointer that rested at x = 100 over 7.100 MHz from t = 10, and plays.
    private func playing(answered: Bool = true, run: UInt32 = 1) -> M {
        var m = M()
        m.run = run
        #expect(m.pointer(at: at(100), hz: 7_100_000, now: 10) == nil)
        #expect(m.tick(now: 10 + M.dwell) == .start(7_100_000))
        if answered { #expect(m.engine(heard: run) == nil) }
        return m
    }

    @Test func startsOnlyAfterTheRest() {
        var m = M()
        #expect(m.deadline == nil)
        #expect(m.pointer(at: at(100), hz: 7_100_000, now: 10) == nil)
        #expect(m.deadline == 10 + M.dwell)
        #expect(m.tick(now: 10 + M.dwell - 0.01) == nil)
        #expect(!m.isPlaying)
        #expect(m.tick(now: 10 + M.dwell) == .start(7_100_000))
        #expect(m.isPlaying && m.hz == 7_100_000)
        #expect(m.tick(now: 10 + M.dwell + 0.1) == nil)
    }

    /// Wanted from the first rest to the end: while it is, the surface keeps looking for the pointer.
    @Test func itIsWantedWhileItRestsAndPlays() {
        var m = M()
        #expect(!m.isWanted)
        _ = m.pointer(at: at(100), hz: 7_100_000, now: 10)
        #expect(m.isWanted)
        _ = m.tick(now: 10 + M.dwell)
        #expect(m.isWanted)
        _ = m.cancel()
        #expect(!m.isWanted)
        _ = m.pointer(at: at(200), hz: 7_110_000, now: 12)
        #expect(m.isWanted)
        _ = m.leave()
        #expect(!m.isWanted)
    }

    @Test func aMoveBeginsTheRestAgainAndAJitterDoesNot() {
        var m = M()
        _ = m.pointer(at: at(100), hz: 7_100_000, now: 10)
        #expect(m.pointer(at: at(102, 51), hz: 7_100_200, now: 10.1) == nil)
        #expect(m.deadline == 10 + M.dwell)
        #expect(m.pointer(at: at(120), hz: 7_102_000, now: 10.2) == nil)
        #expect(m.deadline == 10.2 + M.dwell)
        #expect(m.tick(now: 10.2 + M.dwell) == .start(7_102_000))
    }

    /// The pointer may rest a point or two from where it first stopped: it plays what it is over.
    @Test func itPlaysWhatThePointerIsOverThen() {
        var m = M()
        _ = m.pointer(at: at(100), hz: 7_100_000, now: 10)
        _ = m.pointer(at: at(102), hz: 7_100_200, now: 10.1)
        #expect(m.tick(now: 10 + M.dwell) == .start(7_100_200))
    }

    @Test func aSweepAcrossTheBandNeverStarts() {
        var m = M()
        for i in 0..<100 {
            #expect(m.pointer(at: at(Double(i) * 10), hz: 7_000_000 + Int64(i) * 1000, now: 10 + Double(i) * 0.05) == nil)
        }
        #expect(!m.isPlaying)
    }

    @Test func jittersWhilePlayingChangeNothing() {
        var m = playing()
        for (i, x) in [101.0, 98, 103, 97, 100].enumerated() {
            #expect(m.pointer(at: at(x), hz: 7_100_000 + Int64(x * 100), now: 11 + Double(i) * 0.05) == nil)
        }
        #expect(m.isPlaying && m.hz == 7_100_000 && m.deadline == nil)
    }

    @Test func itFollowsToAnotherSignalWithoutStopping() {
        var m = playing()
        #expect(m.pointer(at: at(110), hz: 7_101_000, now: 12) == .move(7_101_000))
        // On the move every point counts, no oftener than the throttle lets through.
        #expect(m.pointer(at: at(111), hz: 7_101_100, now: 12.01) == nil)
        #expect(m.pointer(at: at(112), hz: 7_101_200, now: 12.02) == nil)
        #expect(m.deadline == 12 + M.moveInterval)
        #expect(m.tick(now: 12.04) == .move(7_101_200))
        // At rest there, a jitter is a jitter again.
        #expect(m.pointer(at: at(113), hz: 7_101_300, now: 12.5) == nil)
        #expect(m.hz == 7_101_200 && m.deadline == nil)
    }

    /// Clicks land on the step grid, and so does this: most moves of the pointer are none here.
    @Test func theSameFrequencyIsNotSentAgain() {
        var m = playing()
        #expect(m.pointer(at: at(110), hz: 7_100_000, now: 12) == nil)
        #expect(m.deadline == nil)
    }

    @Test func leavingEndsItAndTheNextRestBeginsAfresh() {
        var m = playing()
        #expect(m.leave() == .stop(run: 1))
        #expect(m.leave() == nil)
        #expect(m.pointer(at: at(100), hz: 7_100_000, now: 20) == nil)
        #expect(m.tick(now: 20.5) == .start(7_100_000))
    }

    @Test func aNotchEdgeOrScaleNeverStartsItAndEndsIt() {
        var m = M()
        #expect(m.pointer(at: at(100), hz: nil, now: 10) == nil)
        #expect(m.deadline == nil)
        m = playing()
        #expect(m.pointer(at: at(130), hz: nil, now: 12) == .stop(run: 1))
        #expect(!m.isPlaying)
    }

    @Test func aCancelHoldsUntilThePointerMovesOn() {
        var m = playing()
        #expect(m.cancel() == .stop(run: 1))
        #expect(m.cancel() == nil)
        #expect(m.pointer(at: at(102), hz: 7_100_200, now: 13) == nil)
        #expect(m.deadline == nil)
        _ = m.pointer(at: at(110), hz: 7_101_000, now: 14)
        #expect(m.tick(now: 14.5) == .start(7_101_000))
    }

    @Test func aCancelDuringTheRestStopsItFromStarting() {
        var m = M()
        _ = m.pointer(at: at(100), hz: 7_100_000, now: 10)
        #expect(m.cancel() == nil)
        #expect(m.deadline == nil)
        #expect(m.tick(now: 11) == nil)
    }

    /// Transmit and mute end it in the engine; a pointer still resting there starts nothing.
    @Test func theEngineEndingItHoldsToo() {
        var m = playing()
        // The stop goes out all the same: what the engine says may be old by now.
        #expect(m.engine(heard: 0) == .stop(run: 1))
        #expect(!m.isPlaying && m.deadline == nil)
        #expect(m.pointer(at: at(101), hz: 7_100_100, now: 13) == nil)
        #expect(m.deadline == nil)
    }

    /// A state read before the start was answered says "not playing" and means nothing.
    @Test func anUnansweredStartWaitsAndThenGivesUp() {
        var m = playing(answered: false)
        #expect(m.engine(heard: 0) == nil)
        #expect(m.isPlaying)
        #expect(m.deadline == 10 + M.dwell + M.answer)
        #expect(m.tick(now: 10 + M.dwell + M.answer) == .stop(run: 1))
        #expect(!m.isPlaying && m.deadline == nil)
    }

    /// The pointer goes from one pane to another, and what the engine says of the first comes late.
    @Test func whatIsSaidOfAnotherRunIsNoAnswer() {
        var m = playing(answered: false, run: 2)
        #expect(m.engine(heard: 1) == nil)
        #expect(m.deadline == 10 + M.dwell + M.answer)      // it still waits for its own
        #expect(m.engine(heard: 0) == nil)
        #expect(m.isPlaying)
        #expect(m.engine(heard: 2) == nil)
        #expect(m.isPlaying && m.deadline == nil)
    }

    /// The other way: this one plays, and the engine has gone on to another.
    @Test func anotherRunEndsThisOne() {
        var m = playing()
        #expect(m.engine(heard: 2) == .stop(run: 1))
        #expect(!m.isPlaying)
        #expect(m.engine(heard: 1) == nil)
        #expect(!m.isPlaying)
    }
}
