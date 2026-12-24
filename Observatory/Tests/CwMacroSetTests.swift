import AppKit
import SwiftUI
import Testing
@testable import Observatory

/// The sets of CW macros on the CW Console. The engine keeps them (src/CwMacroModel.cpp, tested by
/// scratch/test_cw_macro_sets.cpp); here a small stand-in answers as it does.
@MainActor
struct CwMacroSetTests {
    /// Two sets, the first in use: "Everyday" (CQ, 73) and "Contest" (TEST).
    @MainActor private final class Shack {
        let backend = MockPanelObjectBackend(values: [
            "cwmacros": ["sendingIndex": .int(-1), "tokens": .list([]), "setRefusal": .string("")],
            "stream": ["cwKeyerSpeedWpm": .double(22)], "engine": ["mode": .string("CWU")]])
        let model: CwConsoleModel
        var sets: [(id: String, name: String, texts: [String])] = [("a", "Everyday", ["CQ", "73"]), ("b", "Contest", ["TEST"])]
        var inUse = 0
        /// The engine is sending.
        var busy = false { didSet { publish() } }

        init() {
            let b = backend
            func store(_ name: String) -> PanelObjectStore { PanelObjectStore(object: name, backend: b) }
            model = CwConsoleModel(macros: store("cwmacros"), stream: store("stream"), engine: store("engine"))
            publish()
            func answer(_ method: String, _ body: @escaping ([SettingValue]) -> String) {
                b.methods["cwmacros.\(method)"] = { [unowned self] in
                    let why = body($0)
                    publish()
                    return .string(why)
                }
            }
            let wait = "Wait."
            answer("useSet") { [unowned self] in
                if busy { return wait }
                inUse = $0[0].intValue!
                return ""
            }
            answer("addSet") { [unowned self] in
                if busy { return wait }
                if $0[0].stringValue == "Contest" { return "Taken." }
                sets.append(("c", $0[0].stringValue!, $0[1].stringValue == "copy" ? sets[inUse].texts : []))
                inUse = sets.count - 1
                return ""
            }
            answer("renameSet") { [unowned self] in sets[$0[0].intValue!].name = $0[1].stringValue!; return "" }
            answer("removeSet") { [unowned self] in
                if busy { return wait }
                sets.remove(at: $0[0].intValue!)
                inUse = min(inUse, sets.count - 1)
                return ""
            }
            answer("setMacro") { [unowned self] in sets[inUse].texts[$0[0].intValue!] = $0[2].stringValue!; return "" }
            // The contact is K1ABC and has no name.
            b.methods["cwmacros.expand"] = { [unowned self] in
                .string(model.tokens.reduce($0[0].stringValue!.replacing("{CALL}", with: "K1ABC").replacing("{NAME}", with: "")) {
                    $0.replacing("{\($1.name)}", with: $1.value)
                })
            }
        }

        /// What was typed by hand and went to the keyer.
        var keyed: [String] { backend.calls.filter { $0.object == "stream" }.compactMap { $0.args.first?.stringValue } }

        func publish() {
            backend.values["cwmacros"]?["macroSets"] = .list(sets.enumerated().map { .map(["index": .int($0), "name": .string($1.name)]) })
            backend.values["cwmacros"]?["setIndex"] = .int(inUse)
            backend.values["cwmacros"]?["setId"] = .string(sets[inUse].id)
            backend.values["cwmacros"]?["setRefusal"] = .string(busy ? "Wait." : "")
            backend.values["cwmacros"]?["macros"] = .list(sets[inUse].texts.enumerated().map {
                .map(["index": .int($0), "name": .string($1), "text": .string($1), "fkey": .int($0 + 1)])
            })
        }

        func fill(_ tokens: KeyValuePairs<String, String>) {
            backend.values["cwmacros"]?["tokens"] = .list(tokens.enumerated().map {
                .map(["index": .int($0), "name": .string($1.key), "value": .string($1.value)])
            })
        }

        var strip: KeyerStripModel {
            KeyerStripModel(voice: PanelObjectStore(object: "voicekeyer", backend: backend),
                            clips: PanelObjectStore(object: "clips", backend: backend), cw: model, txLive: { true })
        }

        func calls(_ method: String) -> [[SettingValue]] { backend.calls.filter { $0.method == method }.map(\.args) }
    }

    @Test func theMenuListsTheSetsAndTheOneInUse() {
        let m = Shack().model
        #expect(m.sets.map(\.name) == ["Everyday", "Contest"])
        #expect(m.setIndex == 0)
        #expect(m.setName == "Everyday")
    }

    @Test func changingTheSetSendsNothing() {
        let s = Shack()
        #expect(s.model.useSet(1) == nil)
        #expect(s.model.bank.map(\.text) == ["TEST"])
        #expect(s.model.useSet(1) == nil)
        #expect(s.calls("useSet") == [[.int(1)]])
        #expect(s.calls("sendIndex").isEmpty && s.calls("stop").isEmpty && s.calls("sendCw").isEmpty)
    }

    @Test func aChangeEndsRepeatSoItNeverSendsTheOtherSetsMacro() {
        let s = Shack()
        s.model.send(0)
        s.model.setRepeat(true)
        s.model.useSet(1)
        #expect(!s.model.repeatOn)
        s.model.setRepeat(true)
        s.model.repeatTick()
        #expect(s.calls("sendIndex") == [[.int(0)]])
    }

    /// The set can also change without this card, as when a second window asks for it.
    @Test func repeatNoticesAChangeMadeElsewhere() {
        let s = Shack()
        s.model.send(0)
        s.model.setRepeat(true)
        s.inUse = 1
        s.publish()
        s.model.repeatTick()
        #expect(!s.model.repeatOn)
        #expect(s.calls("sendIndex").count == 1)
    }

    @Test func whileSendingTheSetStaysAndSoDoesRepeat() {
        let s = Shack()
        s.model.send(0)
        s.model.setRepeat(true)
        s.busy = true
        #expect(s.model.useSet(1) == "Wait.")
        #expect(s.model.setIndex == 0 && s.model.repeatOn)
        s.busy = false
        s.model.repeatTick()
        #expect(s.calls("sendIndex") == [[.int(0)], [.int(0)]])
        s.model.setRepeat(false)
    }

    @Test func aRenameLeavesRepeatAlone() {
        let s = Shack()
        s.model.send(0)
        s.model.setRepeat(true)
        #expect(s.model.renameSet("Home") == nil)
        #expect(s.model.setName == "Home" && s.model.repeatOn)
        s.model.setRepeat(false)
    }

    @Test func anUnsavedEditIsSavedInItsOwnSetFirst() {
        let s = Shack()
        s.model.editing = true
        s.model.editDraft(s.model.bank[0], text: "CQ CQ")
        s.model.insertTarget = .macro(0)
        s.model.useSet(1)
        #expect(s.sets[0].texts == ["CQ CQ", "73"])
        #expect(s.sets[1].texts == ["TEST"])
        #expect(s.model.drafts.isEmpty)
        #expect(s.model.insertTarget == nil)
    }

    @Test func nextGoesRoundTheSets() {
        let s = Shack()
        #expect(s.model.useNextSet() == nil)
        #expect(s.model.setName == "Contest")
        s.model.useNextSet()
        #expect(s.model.setName == "Everyday")
        s.sets.removeLast()
        s.publish()
        s.model.useNextSet()
        #expect(s.calls("useSet").count == 2)
    }

    @Test func addingOffersACopyOfTheOneInUse() {
        let s = Shack()
        #expect(s.model.addSet("Contest", from: .copy) == "Taken.")
        #expect(s.model.addSet("Field Day", from: .copy) == nil)
        #expect(s.model.setName == "Field Day")
        #expect(s.model.bank.map(\.text) == ["CQ", "73"])
        #expect(s.calls("addSet").last == [.string("Field Day"), .string("copy")])
    }

    @Test func deletingTakesTheSetInUseAndItsUnsavedEdits() {
        let s = Shack()
        s.model.editDraft(s.model.bank[0], text: "gone")
        #expect(s.model.removeSet() == nil)
        #expect(s.sets.map(\.name) == ["Contest"])
        #expect(s.sets[0].texts == ["TEST"])
        #expect(!s.model.canRemoveSet)
    }

    @Test func aDeleteThatIsRefusedKeepsTheEdits() {
        let s = Shack()
        s.model.editDraft(s.model.bank[0], text: "kept")
        s.busy = true
        #expect(s.model.removeSet() == "Wait.")
        #expect(s.model.drafts[0]?.text == "kept")
    }

    @Test func blankTokensThatThisSetUsesAreNamed() {
        let s = Shack()
        s.sets[1].texts = ["{call} {me} {CWOPS} {Me}"]
        s.model.useSet(1)
        s.backend.values["cwmacros"]?["tokens"] = .list(["ME", "CWOPS", "QTH", ""].enumerated().map {
            .map(["index": .int($0), "name": .string($1), "value": .string("")])
        })
        #expect(s.model.tokensToFill == ["{ME}", "{CWOPS}"])
        s.backend.values["cwmacros"]?["tokens"] = .list([.map(["index": .int(0), "name": .string("ME"), "value": .string("PAT")])])
        #expect(s.model.tokensToFill.isEmpty)
    }

    /// By a click in the console, a click on the Keyer card and an F-key.
    @Test func aMacroWithABlankTokenIsNotSentAndSaysWhy() {
        let ways: [(Shack) -> Void] = [{ $0.model.send(0) }, { $0.strip.press($0.strip.clips[0]) }, { $0.strip.fire(fkey: 1) }]
        for send in ways {
            let s = Shack()
            s.model.hasSets = true
            s.sets[0].texts = ["{CALL} {me} {CWOPS} {LOG}", "73"]
            s.publish()
            s.fill(["ME": " ", "CWOPS": "1234", "QTH": ""])
            send(s)
            #expect(s.calls("sendIndex").isEmpty && s.model.lastIndex == nil)
            #expect(s.model.problem == "Fill in {ME} first")
            #expect(CwConsolePanelView(model: s.model, hasSets: true).warning == "Fill in {ME} first")
            s.model.send(1)
            s.fill(["ME": "PAT", "CWOPS": "1234", "QTH": ""])
            send(s)
            #expect(s.calls("sendIndex") == [[.int(1)], [.int(0)]])
        }
    }

    @Test func aTokenClearedDuringRepeatEndsIt() {
        let s = Shack()
        s.model.hasSets = true
        s.sets[0].texts = ["{ME}"]
        s.publish()
        s.fill(["ME": "PAT"])
        s.model.send(0)
        s.model.setRepeat(true)
        s.fill(["ME": ""])
        s.model.repeatTick()
        #expect(!s.model.repeatOn && s.model.problem == "Fill in {ME} first")
        #expect(s.calls("sendIndex").count == 1)
    }

    /// Its letters would go on the air.
    @Test func aMacroWithATokenThatIsNotOneIsNotSentAndSaysWhy() {
        for (text, why) in [("{CAL} DE {MYCALL}", "{CAL} isn't a token"), ("{ME}", "{ME} isn't a token"), ("{QTH} { CALL }", "{ CALL } isn't a token"),
                            ("{INFO}", "{call} can't be inside a token")] {
            let s = Shack()
            s.model.hasSets = true
            s.sets[0].texts = [text, "{call} {rst} {#} {mycall} {name} {log} {qth}"]
            s.publish()
            s.fill(["QTH": "OHIO", "INFO": "{call}"])
            s.model.send(0)
            #expect(s.calls("sendIndex").isEmpty && s.model.problem == why)
            s.model.send(1)
            #expect(s.calls("sendIndex") == [[.int(1)]])
        }
    }

    @Test func aTokenRenamedDuringRepeatEndsIt() {
        let s = Shack()
        s.model.hasSets = true
        s.sets[0].texts = ["{ME}"]
        s.publish()
        s.fill(["ME": "PAT"])
        s.model.send(0)
        s.model.setRepeat(true)
        s.fill(["OP": "PAT"])
        s.model.repeatTick()
        #expect(!s.model.repeatOn && s.model.problem == "{ME} isn't a token")
        #expect(s.calls("sendIndex").count == 1)
    }

    @Test func theLineTypedByHandIsFilledInAsAMacroIs() {
        let s = Shack()
        s.model.hasSets = true
        s.fill(["ME": "PAT", "QTH": ""])
        s.model.line = "{CALL} DE {ME}"
        s.model.sendLine()
        #expect(s.keyed == ["K1ABC DE PAT"] && s.model.line.isEmpty)
        for (line, why) in [("{CAL} K", "{CAL} isn't a token"), ("IN {QTH}", "Fill in {QTH} first"),
                            ("TU {log}", "{LOG} only works in a macro"), ("{NAME}", nil)] {
            s.model.line = line
            s.model.sendLine()
            #expect(s.keyed.count == 1 && s.model.line == line)
            if let why { #expect(s.model.problem == why) }
        }
        s.model.line = "73"
        s.model.sendLine()
        #expect(s.keyed.last == "73")
    }

    /// Each key goes out as it is typed, but a token only once it is whole.
    @Test func aTokenTypedKeyByKeyWaitsForItsEnd() {
        let s = Shack()
        s.model.hasSets = true
        func type(_ text: String) { text.forEach { s.model.typeAhead(String($0)) } }
        s.model.typeAheadChanged(committed: "T", pending: "U ")
        type("E{CAL")
        #expect(s.keyed == ["E"])
        #expect(s.model.pending == "U {CAL")
        s.model.backspace()
        type("LL} K")
        #expect(s.keyed == ["E", "K1ABC", " ", "K"])
        #expect(s.model.pending == "U " && s.calls("cwBackspaceTypeAhead").isEmpty)
        s.model.backspace()
        #expect(s.calls("cwBackspaceTypeAhead").count == 1)
        type("{CAL}")
        #expect(s.keyed.count == 4 && s.model.problem == "{CAL} isn't a token")
        for end in [{ $0.stop() }, { $0.setAutoMode(true) }, { $0.closed() }] as [(CwConsoleModel) -> Void] {
            type("{CA")
            end(s.model)
            type("E")
            #expect(s.keyed.last == "E" && !s.model.pending.contains("{"))
        }
    }

    /// A token left open, or closed twice, would be keyed as its letters.
    @Test func aBraceLeftOverIsNotSent() {
        for text in ["{CALL DE {MYCALL}", "CALL} K", "{INFO} K", "{{CALL}"] {
            let s = Shack()
            s.model.hasSets = true
            s.sets[0].texts = [text]
            s.publish()
            s.fill(["INFO": "A{"])
            s.model.send(0)
            #expect(s.calls("sendIndex").isEmpty && s.model.problem == "There is an extra { or }")
            s.model.report("")
            s.model.line = text
            s.model.sendLine()
            #expect(s.keyed.isEmpty && s.model.line == text && s.model.problem == "There is an extra { or }")
        }
        // The contact row's own.
        let s = Shack()
        s.model.hasSets = true
        s.backend.values["cwmacros"]?["macros"] = .list([.map(["index": .int(0), "text": .string("{NAME}"), "preview": .string("{PAT}")])])
        s.model.send(0)
        #expect(s.calls("sendIndex").isEmpty && s.model.problem == "There is an extra { or }")
        s.model.report("")
        s.backend.methods["cwmacros.expand"] = { _ in .string("{PAT}") }
        s.model.line = "{NAME}"
        s.model.sendLine()
        #expect(s.keyed.isEmpty && s.model.problem == "There is an extra { or }")
        s.model.report("")
        s.model.typeAhead("}")
        #expect(s.keyed.isEmpty && s.model.problem == "There is an extra { or }")
    }

    /// Else its end, typed much later, would send it.
    @Test func aTokenLeftOpenGoesWhenTheRadioLeavesCwOrAutoEnds() throws {
        for (object, property, off, on) in [("engine", "mode", .string("USB"), .string("CWU")),
                                            ("cwmacros", "typeAhead", .bool(false), .bool(true))] as [(String, String, SettingValue, SettingValue)] {
            let b = MockPanelObjectBackend(values: ["engine": ["mode": .string("CWU")], "cwmacros": ["typeAhead": .bool(true)]])
            let panels = NativePanels()
            panels.hasCwMacroSets = true
            panels.install(eq: MockEqBackend(), objects: b)
            let cw = try #require(panels.keyerStrip).cw
            let key = object == "engine" ? "mode" : object
            cw.typeAhead("{CA")
            panels.panelChanged(key)
            #expect(cw.pending == "{CA")
            b.values[object]?[property] = off
            panels.panelChanged(key)
            #expect(cw.pending.isEmpty)
            b.values[object]?[property] = on
            panels.panelChanged(key)
            cw.typeAhead("E")
            #expect(b.calls.filter { $0.method == "cwTypeAhead" }.map(\.args) == [[.string("E")]])
        }
    }

    /// A restored backup waits for the CW to end: an edit would be lost. In both apps.
    @Test func anEditIsRefusedWhileARestoreWaits() {
        for hasSets in [true, false] {
            let s = Shack()
            s.model.hasSets = hasSets
            s.backend.values["cwmacros"]?["typeAhead"] = .bool(false)
            s.backend.values["cwmacros"]?["editRefusal"] = .string("Wait.")
            s.model.editDraft(s.model.bank[0], text: "LATE")
            s.model.insertTarget = .macro(1)
            for act in [{ $0.commitDrafts() }, { $0.addMacro() }, { $0.removeMacro(0) }, { $0.setAutoMode(true) },
                        { m in m.edit { m.macros.call("addToken", .string(""), .string("")) } }] as [(CwConsoleModel) -> Void] {
                s.model.report("")
                act(s.model)
                #expect(s.model.problem == "Wait.")
                #expect(CwConsolePanelView(model: s.model, hasSets: hasSets).warning == "Wait.")
            }
            #expect(s.backend.calls.isEmpty && !s.model.autoMode && !s.model.editing)
            #expect(s.model.draftText(s.model.bank[0]) == "LATE" && s.model.insertTarget == .macro(1))
            s.backend.values["cwmacros"]?["editRefusal"] = .string("")
            s.model.commitDrafts()
            #expect(s.calls("setMacro").count == 1 && s.sets[0].texts[0] == "LATE")
        }
    }

    /// Lyra Mac Edition sends what is typed as it is, as it always has.
    @Test func withoutTheSetsNothingTypedIsFilledIn() {
        let s = Shack()
        s.sets[0].texts = ["{CAL}"]
        s.publish()
        s.model.send(0)
        s.model.line = "{CALL}"
        s.model.sendLine()
        s.model.typeAhead("{")
        #expect(s.calls("sendIndex") == [[.int(0)]] && s.keyed == ["{CALL}", "{"] && s.model.problem == nil)
    }

    /// A restored backup can hold other macros in a set of the same name and id.
    @Test func aRestoredBackupIsNotOverwrittenByAnUnsavedEdit() {
        let s = Shack()
        s.model.send(0)
        s.model.setRepeat(true)
        s.model.editing = true
        s.model.editDraft(s.model.bank[0], text: "OLD EDIT")
        s.model.insertTarget = .macro(0)
        s.sets[0].texts = ["RESTORED", "73"]
        s.backend.values["cwmacros"]?["loads"] = .int(1)
        s.publish()
        #expect(s.model.draftText(s.model.bank[0]) == "RESTORED")
        s.model.insert("{CALL}")
        #expect(s.model.insertTarget == nil)
        s.model.editing = false
        s.model.repeatTick()
        #expect(s.sets[0].texts == ["RESTORED", "73"] && s.calls("setMacro").isEmpty)
        #expect(!s.model.repeatOn && s.calls("sendIndex").count == 1)
        s.model.editDraft(s.model.bank[0], text: "NEW EDIT")
        s.model.commitDrafts()
        #expect(s.sets[0].texts[0] == "NEW EDIT")
    }

    /// As the engine fills them in: its own names win, then the first of two with one name; and a value may hold a later token.
    @Test func blankTokensAreFoundAsTheEngineFillsThemIn() {
        func blank(_ text: String, _ tokens: KeyValuePairs<String, String>) -> [String] {
            let s = Shack()
            s.fill(tokens)
            return CwConsoleMath.blankTokens(in: text, s.model.tokens)
        }
        #expect(blank("{CALL} {NAME} {LOG}", ["CALL": "", "NAME": "", "LOG": "", "": ""]).isEmpty)
        #expect(blank("{ME}", ["ME": "PAT", "ME": ""]).isEmpty)
        #expect(blank("{ME} {me}", ["ME": "", "ME": "PAT"]) == ["{ME}"])
        #expect(blank("{INFO}", ["INFO": "{ME} {RIG}", "ME": "", "RIG": "HL2"]) == ["{ME}"])
        #expect(blank("{B} {A}", ["A": "", "B": ""]) == ["{A}", "{B}"])
    }

    /// Lyra Mac Edition sends such a macro without the token, as it always has.
    @Test func withoutTheSetsABlankTokenIsLeftOut() {
        let s = Shack()
        s.sets[0].texts = ["{ME}"]
        s.publish()
        s.fill(["ME": ""])
        s.model.send(0)
        #expect(s.calls("sendIndex") == [[.int(0)]] && s.model.problem == nil)
    }

    @Test func thePanelsTellTheConsoleThatThereAreSets() throws {
        for before in [true, false] {
            let panels = NativePanels()
            if before { panels.hasCwMacroSets = true }
            panels.install(eq: MockEqBackend(), objects: MockPanelObjectBackend())
            let cw = try #require(panels.keyerStrip).cw
            #expect(cw.hasSets == before)
            panels.hasCwMacroSets = true
            #expect(cw.hasSets)
        }
    }

    /// The transmit deck's strip, the Keyer card and F1 to F12 all read the same bank.
    @Test func theKeyerStripAndTheFKeysFollowTheSet() {
        let s = Shack()
        let strip = s.strip
        #expect(strip.clips.map(\.name) == ["CQ", "73"])
        s.model.useSet(1)
        #expect(strip.clips.map(\.name) == ["TEST"])
        #expect(!strip.fire(fkey: 2))
        #expect(strip.fire(fkey: 1))
        #expect(s.calls("sendIndex") == [[.int(0)]])
    }

    /// Lyra Mac Edition does not ask for the menu.
    @Test func theMenuIsOnlyThereWhenAskedFor() {
        #expect(!NativePanels().hasCwMacroSets)
        #expect(!CwConsolePanelView(model: Shack().model).hasSets)
    }

    /// The header stays one line in the narrowest card, with the longest name.
    @Test func theHeaderFitsTheNarrowestCard() {
        let s = Shack()
        s.sets[0].name = String(repeating: "W", count: 24)
        s.publish()
        let skim = CwSkimModel(backend: MockCwSkimBackend(nil))
        func size(_ hasSets: Bool) -> CGSize {
            NSHostingView(rootView: CwConsolePanelView(model: s.model, skim: skim, hasSets: hasSets).header
                .environment(\.showsPanelTitles, false).frame(width: 532)).fittingSize
        }
        // The menu's arrow may add a point; a second line would add eight.
        #expect(size(true).height <= size(false).height + 1)
        s.model.report("Wait for the CW to end.")
        #expect(size(true).height <= size(false).height + 1)
    }

    /// Draws the card with and without the menu; only when CW_PICTURES names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CW_PICTURES"] != nil)) func pictures() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["CW_PICTURES"]!)
        let s = Shack()
        let skim = CwSkimModel(backend: MockCwSkimBackend(nil))
        func draw(_ name: String, hasSets: Bool = true) throws {
            let host = NSHostingView(rootView: CwConsolePanelView(model: s.model, skim: skim, hasSets: hasSets)
                .environment(\.showsPanelTitles, !hasSets).frame(width: 560, height: 520).background(Color(white: 0.12)))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = CGRect(x: 0, y: 0, width: 560, height: 520)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name).png"))
        }
        try draw("mac-edition", hasSets: false)
        try draw("sets")
        s.model.editing = true
        s.sets[0].texts = ["{CALL} {ME} {CWOPS}"]
        s.publish()
        s.backend.values["cwmacros"]?["tokens"] = .list(["ME", "CWOPS"].enumerated().map {
            .map(["index": .int($0), "name": .string($1), "value": .string("")])
        })
        try draw("fill")
        s.model.editing = false
        s.sets[0].name = "Wednesday CWT and SST Qx"
        s.publish()
        s.model.report("Wait for the CW to end.")
        try draw("long")
    }
}
