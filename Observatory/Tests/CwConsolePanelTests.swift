import Testing
@testable import Observatory

@MainActor
struct CwConsolePanelTests {
    private static func make(mode: String = "CWU") -> (CwConsoleModel, MockPanelObjectBackend) {
        let b = MockPanelObjectBackend(values: [
            "cwmacros": [
                "macros": .list([
                    .map(["index": .int(0), "name": .string("CQ"), "text": .string("CQ CQ DE {MYCALL}"),
                          "preview": .string("CQ CQ DE N9BC"), "fkey": .int(1), "user": .bool(false)]),
                    .map(["index": .int(1), "name": .string("Mine"), "text": .string("TU {NAME}"),
                          "preview": .string(""), "fkey": .int(0), "user": .bool(true)])]),
                "tokens": .list([.map(["index": .int(0), "name": .string("QTH"), "value": .string("Ohio")]),
                                 .map(["index": .int(1), "name": .string(""), "value": .string("x")])]),
                "typeAhead": .bool(false), "sendingIndex": .int(-1)],
            "stream": ["cwKeyerSpeedWpm": .double(22)],
            "engine": ["mode": .string(mode)]])
        let m = CwConsoleModel(macros: PanelObjectStore(object: "cwmacros", backend: b),
                               stream: PanelObjectStore(object: "stream", backend: b, watch: false),
                               engine: PanelObjectStore(object: "engine", backend: b, watch: false))
        return (m, b)
    }

    private static func calls(_ b: MockPanelObjectBackend, _ method: String) -> [[SettingValue]] {
        b.calls.filter { $0.method == method }.map(\.args)
    }

    @Test func bankAndTokensParse() {
        let (m, _) = Self.make()
        #expect(m.bank.map(\.name) == ["CQ", "Mine"])
        #expect(CwConsoleMath.line(m.bank[0]) == "CQ CQ DE N9BC")
        #expect(CwConsoleMath.line(m.bank[1]) == "TU {NAME}")
        #expect(CwConsoleMath.palette(m.tokens) == ["{CALL}", "{RST}", "{#}", "{MYCALL}", "{NAME}", "{QTH}"])
    }

    @Test func cwModeGatesTheFreeHandLine() {
        let (ssb, b) = Self.make(mode: "USB")
        #expect(!ssb.cwActive)
        ssb.line = "TEST"
        ssb.sendLine()
        ssb.typeAhead("E")
        ssb.backspace()
        #expect(b.calls.isEmpty)
        let (cw, b2) = Self.make(mode: "cwl")
        cw.line = "TEST"
        cw.sendLine()
        #expect(Self.calls(b2, "sendCw") == [[.string("TEST")]])
        #expect(cw.line.isEmpty)
        cw.typeAhead("E")
        cw.backspace()
        #expect(Self.calls(b2, "cwTypeAhead") == [[.string("E")]])
        #expect(Self.calls(b2, "cwBackspaceTypeAhead").count == 1)
    }

    /// It stays in the box, and goes out once: only at the next Enter.
    @Test func theLineTheEngineRefusedIsKept() {
        let (m, b) = Self.make()
        var takes = false
        b.methods["cwmacros.cwTaken"] = { _ in .bool(takes) }
        m.line = "TU 73"
        m.sendLine()
        #expect(Self.calls(b, "sendCw").count == 1 && m.line == "TU 73")
        takes = true
        #expect(Self.calls(b, "sendCw").count == 1)
        m.sendLine()
        #expect(Self.calls(b, "sendCw").count == 2 && m.line.isEmpty)
        m.sendLine()
        #expect(Self.calls(b, "sendCw").count == 2)
    }

    @Test func repeatResendsTheLastMacroOnlyInCw() {
        let (m, b) = Self.make()
        m.repeatTick()
        #expect(Self.calls(b, "sendIndex").isEmpty)
        m.send(1)
        m.setRepeat(true)
        m.repeatTick()
        #expect(Self.calls(b, "sendIndex") == [[.int(1)], [.int(1)]])
        m.stop()
        #expect(!m.repeatOn)
        m.repeatTick()
        #expect(Self.calls(b, "sendIndex").count == 2)
        #expect(Self.calls(b, "stop").count == 1)
    }

    /// A removal moves the macros after it, so the place Repeat knows may hold another one.
    @Test func removingAnyMacroEndsRepeat() {
        for (repeated, removed) in [(1, 0), (0, 0), (0, 1)] {
            let (m, b) = Self.make()
            m.send(repeated)
            m.setRepeat(true)
            m.removeMacro(removed)
            #expect(!m.repeatOn && m.lastIndex == nil)
            m.setRepeat(true)
            m.repeatTick()
            m.setRepeat(false)
            #expect(Self.calls(b, "sendIndex") == [[.int(repeated)]])
        }
    }

    @Test func changingTheTextOnRepeatEndsRepeat() {
        func repeating(_ change: (CwConsoleModel) -> Void) -> Bool {
            let (m, _) = Self.make()
            m.send(1)
            m.setRepeat(true)
            change(m)
            defer { m.setRepeat(false) }
            return m.repeatOn
        }
        #expect(!repeating { $0.editDraft($0.bank[1], text: "TU"); $0.commitDraft(1) })
        #expect(!repeating { $0.insertTarget = .macro(1); $0.insert("{QTH}") })
        #expect(!repeating { $0.editing = true; $0.editDraft($0.bank[1], text: "TU"); $0.editing = false })
        // Its name, and the other macros, are not what it sends.
        #expect(repeating { $0.editDraft($0.bank[1], name: "Thanks"); $0.commitDraft(1) })
        #expect(repeating { $0.insertTarget = .macro(0); $0.insert("{QTH}") })
    }

    @Test func closingTheConsoleEndsRepeat() {
        let (m, _) = Self.make()
        m.send(0)
        m.setRepeat(true)
        m.closed()
        #expect(!m.repeatOn)
    }

    @Test func repeatPeriodIsClamped() {
        let (m, _) = Self.make()
        m.setRepeatSec(0)
        #expect(m.repeatSec == 1)
        m.setRepeatSec(300)
        #expect(m.repeatSec == 60)
    }

    @Test func switchingAutoModeStopsAndClears() {
        let (m, b) = Self.make()
        m.typeAheadChanged(committed: "CQ ", pending: "TE")
        m.setAutoMode(true)
        #expect(b.values["cwmacros"]?["typeAhead"] == .bool(true))
        #expect(Self.calls(b, "stop").count == 1)
        #expect(m.committed.isEmpty && m.pending.isEmpty)
    }

    @Test func editsCommitOnlyWhenChanged() {
        let (m, b) = Self.make()
        let cq = m.bank[0]
        m.editing = true
        m.editDraft(cq, name: "CQ")
        m.commitDraft(cq.index)
        #expect(Self.calls(b, "setMacro").isEmpty)
        m.editDraft(cq, text: "CQ TEST")
        m.editing = false
        #expect(Self.calls(b, "setMacro") == [[.int(0), .string("CQ"), .string("CQ TEST")]])
    }

    /// The macros after a removed one move up, and the field last clicked with them.
    @Test func aTokenStaysWithItsMacroWhenAnotherIsRemoved() {
        for (clicked, removed, now) in [(1, 0, 0), (1, 2, 1), (1, 1, nil), (2, 0, 1)] as [(Int, Int, Int?)] {
            let (m, b) = Self.make()
            var texts = ["A", "B", "C"]
            func publish() {
                b.values["cwmacros"]?["macros"] = .list(texts.enumerated().map {
                    .map(["index": .int($0), "name": .string($1), "text": .string($1)])
                })
            }
            b.methods["cwmacros.removeMacro"] = { texts.remove(at: $0[0].intValue!); publish(); return nil }
            publish()
            let its = texts[clicked]
            m.insertTarget = .macro(clicked)
            m.removeMacro(removed)
            m.insert("{QTH}")
            #expect(m.insertTarget == now.map { .macro($0) })
            #expect(Self.calls(b, "setMacro") == (now.map { [[.int($0), .string(its), .string(its + "{QTH}")]] } ?? []))
        }
        let (m, _) = Self.make()
        m.insertTarget = .line
        m.removeMacro(0)
        #expect(m.insertTarget == .line)
        m.insertTarget = .macro(1)
        m.addMacro()
        #expect(m.insertTarget == .macro(1))
    }

    @Test func tokenInsertGoesToTheLastField() {
        let (m, b) = Self.make()
        m.insert("{CALL}")
        #expect(m.line.isEmpty)
        m.insertTarget = .line
        m.insert("{CALL}")
        #expect(m.line == "{CALL}")
        m.insertTarget = .macro(1)
        m.insert("{QTH}")
        #expect(Self.calls(b, "setMacro") == [[.int(1), .string("Mine"), .string("TU {NAME}{QTH}")]])
    }
}
