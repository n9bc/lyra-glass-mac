import XCTest
import AppKit
@testable import Observatory

@MainActor final class ConsoleKeyMapTests: XCTestCase {
    let s = RadioSnapshot.sample
    func testKeyCodes() {
        XCTAssertEqual(ConsoleKey(keyCode: 123), .left); XCTAssertEqual(ConsoleKey(keyCode: 126), .up); XCTAssertNil(ConsoleKey(keyCode: 49))
    }
    func testSteps() {
        XCTAssertEqual(ConsoleKeyMap.command(for: .left, modifiers: [], snapshot: s, textInputActive: false), .tune(.main, deltaHz: -1_000))
        XCTAssertEqual(ConsoleKeyMap.command(for: .right, modifiers: [], snapshot: s, textInputActive: false), .tune(.main, deltaHz: 1_000))
        XCTAssertEqual(ConsoleKeyMap.command(for: .down, modifiers: [], snapshot: s, textInputActive: false), .tune(.main, deltaHz: -10))
        XCTAssertEqual(ConsoleKeyMap.command(for: .up, modifiers: [], snapshot: s, textInputActive: false), .tune(.main, deltaHz: 10))
    }
    func testArrowFlagsStillTune() {
        XCTAssertEqual(ConsoleKeyMap.command(for: .up, modifiers: [.function, .numericPad], snapshot: s, textInputActive: false), .tune(.main, deltaHz: 10))
    }
    func testTunesFocusedSub() {
        var t = s; t.sub.enabled = true; t.session.focused = .sub
        XCTAssertEqual(ConsoleKeyMap.command(for: .right, modifiers: [], snapshot: t, textInputActive: false), .tune(.sub, deltaHz: 1_000))
    }
    func testPassesThrough() {
        XCTAssertNil(ConsoleKeyMap.command(for: .left, modifiers: [], snapshot: s, textInputActive: true))
        for m: NSEvent.ModifierFlags in [.command, .option, .control, .shift] {
            XCTAssertNil(ConsoleKeyMap.command(for: .left, modifiers: m, snapshot: s, textInputActive: false))
        }
        var locked = s; locked.session.vfoLocked = true
        XCTAssertNil(ConsoleKeyMap.command(for: .left, modifiers: [], snapshot: locked, textInputActive: false))
    }

    // MARK: Space-bar PTT

    private func space(down: Bool = true, repeat r: Bool = false, latched: Bool = false,
                       modifiers: NSEvent.ModifierFlags = [], state: TransmitState = .idle,
                       ptt: Bool = true, typing: Bool = false) -> SpaceKeyAction {
        var t = s.transmit; t.spaceBarPtt = ptt; t.state = state
        return ConsoleKeyMap.space(isDown: down, isRepeat: r, latched: latched, modifiers: modifiers,
                                   transmit: t, textInputActive: typing)
    }

    func testSpaceIsMomentary() {
        XCTAssertEqual(space(), SpaceKeyAction(consume: true, press: .pttDown, latch: true))
        // Held: repeats are swallowed and send nothing.
        XCTAssertEqual(space(repeat: true, latched: true), SpaceKeyAction(consume: true, press: nil, latch: true))
        // Let go: PTT up, whatever the snapshot says (a quick tap may not show keyed yet).
        XCTAssertEqual(space(down: false, latched: true), SpaceKeyAction(consume: true, press: .pttUp, latch: false))
        XCTAssertEqual(space(down: false, latched: true, state: .idle).press, .pttUp)
    }
    func testSpaceWhileKeyedStillSendsPttDown() {
        // TxController turns a PTT down while keyed into an un-key.
        XCTAssertEqual(space(state: .onAir), SpaceKeyAction(consume: true, press: .pttDown, latch: true))
    }
    func testUnlatchedRepeatsAndReleasePassThrough() {
        XCTAssertEqual(space(repeat: true), SpaceKeyAction(consume: false, press: nil, latch: false))
        XCTAssertEqual(space(down: false), SpaceKeyAction(consume: false, press: nil, latch: false))
    }
    func testSpaceTypesWhileTypingUnlessKeyed() {
        XCTAssertFalse(space(typing: true).consume)
        XCTAssertNil(space(typing: true).press)
        // Un-keying is always allowed.
        XCTAssertEqual(space(state: .onAir, typing: true).press, .pttDown)
        XCTAssertEqual(space(state: .requested, typing: true).press, .pttDown)
    }
    func testSpaceOffOrWithModifiersPassesThrough() {
        XCTAssertEqual(space(ptt: false), SpaceKeyAction(consume: false, press: nil, latch: false))
        for m: NSEvent.ModifierFlags in [.command, .option, .control] {
            XCTAssertNil(space(modifiers: m).press)
        }
        XCTAssertEqual(space(modifiers: .shift).press, .pttDown)
    }
}
