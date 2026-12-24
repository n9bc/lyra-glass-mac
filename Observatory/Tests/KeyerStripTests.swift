import AppKit
import Testing
@testable import Observatory

/// The transmit deck's keyer strip runs on the operator's own clips and macros, by mode.
@MainActor
struct KeyerStripTests {
    private static func clip(_ id: String, _ label: String, fkey: Int = 0) -> SettingValue {
        .map(["id": .string(id), "label": .string(label), "kind": .int(0), "fkey": .int(fkey),
              "gainDb": .double(0), "durationMs": .int(7_400)])
    }

    private static func macro(_ i: Int, _ name: String, fkey: Int) -> SettingValue {
        .map(["index": .int(i), "name": .string(name), "text": .string("CQ"),
              "preview": .string("CQ DE N9BC"), "fkey": .int(fkey), "user": .bool(false)])
    }

    private static func make(mode: String = "USB", keyerOn: Bool = true, txLive: Bool = true,
                             running: Bool = true) -> (KeyerStripModel, MockPanelObjectBackend) {
        let b = MockPanelObjectBackend(values: [
            "voicekeyer": ["live": .bool(keyerOn), "playingId": .string(""), "recording": .bool(false),
                           "counting": .bool(false), "countdownSec": .int(0), "recordMs": .int(0)],
            "clips": ["clips": .list([clip("a", "Unassigned"), clip("b", "CQ DX", fkey: 2),
                                      clip("c", "CQ", fkey: 1)])],
            "cwmacros": ["macros": .list([macro(0, "CQ", fkey: 1), macro(1, "73", fkey: 0),
                                          macro(2, "AGN", fkey: 12)]),
                         "sendingIndex": .int(-1)],
            "stream": ["cwKeyerSpeedWpm": .int(22), "running": .bool(running)],
            "engine": ["mode": .string(mode)]])
        func store(_ n: String) -> PanelObjectStore { PanelObjectStore(object: n, backend: b) }
        let cw = CwConsoleModel(macros: store("cwmacros"), stream: store("stream"), engine: store("engine"))
        return (KeyerStripModel(voice: store("voicekeyer"), clips: store("clips"), cw: cw,
                                txLive: { txLive }), b)
    }

    private static func calls(_ b: MockPanelObjectBackend, _ method: String) -> [[SettingValue]] {
        b.calls.filter { $0.method == method }.map(\.args)
    }

    /// The strip exists before the engine does. Its stores must follow the engine once it is there,
    /// or a finished clip stays lit and a new one never shows.
    @Test func stripFollowsAnEngineAttachedAfterInstall() throws {
        let (_, b) = Self.make()
        let late = MockPanelObjectBackend(values: b.values)
        late.attached = false
        let panels = NativePanels()
        panels.install(eq: MockEqBackend(), objects: late)
        let strip = try #require(panels.keyerStrip)
        #expect(late.watched.isEmpty)
        late.attached = true
        let before = strip.voice.revision
        panels.engineAttached()
        #expect(late.watched == ["voicekeyer", "clips", "cwmacros"])
        #expect(strip.voice.revision > before)
    }

    @Test func voiceModeShowsTheWholeBankWithFKeysFirst() {
        let (m, _) = Self.make()
        #expect(m.title == "Voice keyer")
        #expect(m.clips.map(\.name) == ["CQ", "CQ DX", "Unassigned"])
        #expect(m.clips.map(\.key) == ["F1", "F2", ""])
    }

    @Test func cwModeShowsTheMacros() {
        let (m, _) = Self.make(mode: "CWL")
        #expect(m.title == "CW keyer")
        #expect(m.clips.map(\.name) == ["CQ", "AGN", "73"])
        #expect(m.clips.map(\.key) == ["F1", "F12", ""])
        #expect(m.clips[0].detail == "CQ DE N9BC")
    }

    @Test func pressingAVoiceClipSendsThatClip() {
        let (m, b) = Self.make()
        m.press(m.clips[2])
        #expect(Self.calls(b, "playOta") == [[.string("a")]])
        #expect(Self.calls(b, "sendIndex").isEmpty)
    }

    @Test func pressingAMacroSendsThatMacro() {
        let (m, b) = Self.make(mode: "CWU")
        m.press(m.clips[1])
        #expect(Self.calls(b, "sendIndex") == [[.int(2)]])
        #expect(Self.calls(b, "playOta").isEmpty)
    }

    @Test func aClipFromTheOtherModeIsNotSent() {
        let (voice, _) = Self.make()
        let (cw, b) = Self.make(mode: "CWU")
        cw.press(voice.clips[0])
        #expect(b.calls.isEmpty)
    }

    @Test func nothingSendsWhileItIsRefusedAndTheReasonIsGiven() {
        let cases = [(Self.make(txLive: false), "Console TX is off"),
                     (Self.make(mode: "CWU", txLive: false), "Console TX is off"),
                     (Self.make(keyerOn: false), "Turn on TX enabled"),
                     (Self.make(mode: "DIGU"), "Switch to a voice")]
        for ((m, b), reason) in cases {
            guard case .unavailable(let why) = m.sendStatus else {
                Issue.record("expected a refusal: \(reason)")
                continue
            }
            #expect(why.hasPrefix(reason))
            m.press(m.clips[0])
            #expect(!m.fire(fkey: 1))
            #expect(b.calls.isEmpty)
        }
        #expect(Self.make().0.sendStatus == .available)
        // The voice keyer's own switch has no say over CW.
        #expect(Self.make(mode: "CWU", keyerOn: false).0.sendStatus == .available)
    }

    // MARK: Why nothing was sent (Lyra Glass)

    /// What the engine says, as a test sets it.
    final class Engine {
        var gate = "TX is off. Turn it on to transmit."
        var problem: String?
    }

    static func telling(mode: String = "USB", txLive: Bool = true, keyerOn: Bool = true) -> (KeyerStripModel, MockPanelObjectBackend, Engine) {
        let (m, b) = make(mode: mode, keyerOn: keyerOn, txLive: txLive), e = Engine()
        m.reasons = .init(gate: { e.gate }, problem: { e.problem })
        return (m, b, e)
    }

    @Test func aPressThatIsHeldBackSaysWhyInTheEnginesWords() {
        for mode in ["USB", "CWU"] {
            let (m, b, _) = Self.telling(mode: mode, txLive: false)
            #expect(m.problem == nil, "nothing was pressed yet")
            m.press(m.clips[0])
            #expect(m.problem == "TX is off. Turn it on to transmit." && m.blocked == m.problem && b.calls.isEmpty)
        }
        let (m, b, _) = Self.telling(txLive: false)
        #expect(!m.fire(fkey: 9) && m.problem == nil, "no clip has that key")
        #expect(!m.fire(fkey: 1) && m.problem == "TX is off. Turn it on to transmit." && b.calls.isEmpty)
        // The switch has another name in Lyra Glass.
        let (off, _, _) = Self.telling(keyerOn: false)
        off.press(off.clips[0])
        #expect(off.problem == "Turn on Enable TX in the Voice Keyer first.")
    }

    @Test func aPressTheEngineRefusesSaysWhyForAsLongAsItIsSo() {
        for mode in ["USB", "CWU"] {
            let (m, b, e) = Self.telling(mode: mode)
            e.problem = "11 m is receive only."
            #expect(m.problem == nil, "its place is the speed's until something is pressed")
            m.press(m.clips[0])
            #expect(m.problem == "11 m is receive only." && m.blocked == nil && b.calls.count == 1)
            e.problem = nil
            #expect(m.problem == nil)
        }
    }

    /// Nothing reached the engine, so an old trip isn't why.
    @Test func aMacroThatCantBeFilledInSaysThatFirst() {
        let (m, _, e) = Self.telling(mode: "CWU")
        e.problem = "SWR 5.2:1"
        m.press(m.clips[0])
        m.cw.report("Fill in {ME} first")
        #expect(m.problem == "Fill in {ME} first")
    }

    /// Lyra Mac Edition's strip greys its buttons and says why in their help.
    @Test func withoutTheEnginesWordsNothingIsSaid() {
        let (m, _) = Self.make(txLive: false)
        m.press(m.clips[0])
        #expect(!m.fire(fkey: 1) && m.problem == nil && m.blocked == nil)
    }

    @Test func functionKeysFireWhatTheirBadgeShows() {
        let (voice, vb) = Self.make()
        #expect(voice.fire(fkey: 2))
        #expect(!voice.fire(fkey: 9))
        #expect(Self.calls(vb, "playOta") == [[.string("b")]])
        let (cw, cb) = Self.make(mode: "CWU")
        #expect(cw.fire(fkey: 12))
        #expect(Self.calls(cb, "sendIndex") == [[.int(2)]])
    }

    @Test func theClipOnTheAirIsLit() {
        let (voice, vb) = Self.make()
        vb.values["voicekeyer"]?["playingId"] = .string("b")
        #expect(voice.clips.filter(\.active).map(\.name) == ["CQ DX"])
        let (cw, cb) = Self.make(mode: "CWU")
        cb.values["cwmacros"]?["sendingIndex"] = .int(2)
        #expect(cw.clips.filter(\.active).map(\.name) == ["AGN"])
    }

    @Test func stopEndsTheKeyerInUseAndCwRepeat() {
        let (voice, vb) = Self.make()
        voice.stop()
        #expect(vb.calls.map(\.object) == ["voicekeyer"])
        #expect(vb.calls.map(\.method) == ["stop"])
        let (cw, cb) = Self.make(mode: "CWU")
        cw.cw.setRepeat(true)
        cw.stop()
        #expect(cb.calls.map(\.object) == ["cwmacros"])
        #expect(!cw.cw.repeatOn)
    }

    @Test func recStartsCancelsAndSaves() {
        let (m, b) = Self.make()
        m.toggleRecord()
        b.values["voicekeyer"]?["counting"] = .bool(true)
        m.toggleRecord()
        b.values["voicekeyer"]?["counting"] = .bool(false)
        b.values["voicekeyer"]?["recording"] = .bool(true)
        m.toggleRecord()
        #expect(b.calls.map(\.method) == ["startRecord", "cancelCountdown", "stopRecord"])
        #expect(b.calls[0].args == [.int(0)])
        #expect(ConsoleAvailability.isDisabled(Self.make(running: false).0.recordStatus))
    }

    @Test func txEnabledIsTheKeyersOwnSwitch() {
        let (m, b) = Self.make(keyerOn: false)
        m.toggleTxEnabled()
        #expect(m.txEnabled)
        #expect(b.values["voicekeyer"]?["live"] == .bool(true))
    }

    @Test func wpmStaysInTheKeyersRange() {
        let (m, b) = Self.make(mode: "CWU")
        m.nudgeWpm(1)
        #expect(m.wpm == 23)
        b.values["stream"]?["cwKeyerSpeedWpm"] = .int(60)
        m.nudgeWpm(1)
        #expect(m.wpm == 60)
        b.values["stream"]?["cwKeyerSpeedWpm"] = .int(5)
        m.nudgeWpm(-1)
        #expect(m.wpm == 5)
    }

    @Test func functionKeyCodes() {
        let codes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        #expect(codes.map { ConsoleKeyMap.functionKey(keyCode: $0, modifiers: .function, textInputActive: false) }
                == Array(1...12))
        #expect(ConsoleKeyMap.functionKey(keyCode: 49, modifiers: [], textInputActive: false) == nil)
        #expect(ConsoleKeyMap.functionKey(keyCode: 122, modifiers: .command, textInputActive: false) == nil)
        #expect(ConsoleKeyMap.functionKey(keyCode: 122, modifiers: [], textInputActive: true) == nil)
    }

    @Test func theLiveConsoleHasNoSampleFeatures() {
        #expect(BackendCapabilities.live(nnrAvailable: true, isP2: false).mockedFeatures.isEmpty)
    }
}
