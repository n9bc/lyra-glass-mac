import Foundation
import Observation

// The CW console's state (src/qml/CwConsolePanel.qml): the macro bank and contact row live on the
// macro model ("cwmacros"), the keyer speed and free-hand keyer on the radio stream ("stream").
// Sending is a no-op outside CW mode on the engine side; the console also greys its send line
// there, as in Qt. The console opens only while console TX is on.

struct CwMacro: Equatable, Identifiable {
    var index: Int
    var name: String
    var text: String
    /// The text with its tokens filled in from the contact row.
    var preview: String
    /// 1…12, or 0 when no F-key is assigned.
    var fkey: Int
    /// The operator's own macro (not one of the seeded defaults).
    var user: Bool
    var id: Int { index }
}

struct CwToken: Equatable, Identifiable {
    var index: Int
    var name: String
    var value: String
    var id: Int { index }
}

enum CwConsoleMath {
    static let builtinTokens = ["{CALL}", "{RST}", "{#}", "{MYCALL}", "{NAME}"]

    static func isCwMode(_ mode: String) -> Bool {
        let m = mode.uppercased()
        return m == "CWU" || m == "CWL"
    }

    static func macros(_ v: SettingValue?) -> [CwMacro] {
        (v?.listValue ?? []).enumerated().map { i, m in
            CwMacro(index: m["index"]?.intValue ?? i, name: m["name"]?.stringValue ?? "",
                    text: m["text"]?.stringValue ?? "", preview: m["preview"]?.stringValue ?? "",
                    fkey: m["fkey"]?.intValue ?? 0, user: m["user"]?.boolValue ?? false)
        }
    }

    static func tokens(_ v: SettingValue?) -> [CwToken] {
        (v?.listValue ?? []).enumerated().map { i, t in
            CwToken(index: t["index"]?.intValue ?? i, name: t["name"]?.stringValue ?? "",
                    value: t["value"]?.stringValue ?? "")
        }
    }

    /// The click-to-insert palette: the built-ins, then the operator's named tokens.
    static func palette(_ tokens: [CwToken]) -> [String] {
        builtinTokens + tokens.filter { !$0.name.isEmpty }.map { "{\($0.name)}" }
    }

    /// The operator's own tokens in `text` that have no value.
    static func blankTokens(in text: String, _ tokens: [CwToken]) -> [String] { unfilled(in: text, tokens).blank }

    /// The operator's own tokens in `text` that have no value, and each {X} the engine would leave there, so
    /// that its letters would be keyed. They are filled in as the engine does it (CwMacroModel::expand): the
    /// built-ins win, then the tokens in order, whatever their case.
    /// `extra`: a brace is left over as well, so a token there was not seen as one.
    static func unfilled(in text: String, _ tokens: [CwToken]) -> (blank: [String], left: [String], extra: Bool) {
        var blank: [String] = []
        var text = (builtinTokens + ["{LOG}"]).reduce(text) {
            $0.replacingOccurrences(of: $1, with: " ", options: .caseInsensitive)
        }
        for t in tokens where !t.name.isEmpty {
            let name = "{\(t.name.uppercased())}"
            guard name != "{LOG}", !builtinTokens.contains(name),
                  text.range(of: name, options: .caseInsensitive) != nil else { continue }
            if t.value.allSatisfy(\.isWhitespace) { blank.append(name) }
            text = text.replacingOccurrences(of: name, with: t.value, options: .caseInsensitive)
        }
        return (blank, text.matches(of: #/\{[^{}]*\}/#).map { String($0.output) }, hasBrace(text))
    }

    static func hasBrace(_ text: String) -> Bool { text.contains { $0 == "{" || $0 == "}" } }
    static let extraBrace = "There is an extra { or }"

    /// Why `text` can't be sent as it was meant; nil when it can.
    static func tokenProblem(in text: String, _ tokens: [CwToken]) -> String? {
        let (blank, left, extra) = unfilled(in: text, tokens)
        if let t = left.first {
            // The value of another token held it, and it was filled in before that one.
            let isToken = (palette(tokens) + ["{LOG}"]).contains { $0.uppercased() == t.uppercased() }
            return isToken ? "\(t) can't be inside a token" : "\(t) isn't a token"
        }
        if extra { return extraBrace }
        return blank.isEmpty ? nil : "Fill in \(blank.joined(separator: " ")) first"
    }

    /// The dim line under a macro's name: the filled-in text, or the raw text before it has one.
    static func line(_ m: CwMacro) -> String { m.preview.isEmpty ? m.text : m.preview }
}

/// Where a token-palette click inserts: a macro's text field, or the free-hand line.
enum CwInsertTarget: Equatable {
    case macro(Int)
    case line
}

@MainActor @Observable
final class CwConsoleModel {
    @ObservationIgnored let macros: PanelObjectStore
    @ObservationIgnored let stream: PanelObjectStore
    @ObservationIgnored let engine: PanelObjectStore

    var editing = false {
        didSet { if !editing && oldValue { commitDrafts() } }
    }
    /// The last macro fired, for Repeat.
    private(set) var lastIndex: Int?
    private(set) var repeatOn = false
    /// The Repeat period, 1…60 s.
    private(set) var repeatSec = 4
    /// The free-hand line (Manual mode).
    var line = ""
    /// Send-as-you-type: what is on the air, and the tail Backspace can still edit.
    private(set) var committed = ""
    var pending: String { unsent + openToken }
    private var unsent = ""
    /// A token being typed, from its "{" on: nothing of it is keyed before its "}".
    private var openToken = ""
    var insertTarget: CwInsertTarget? { didSet { targetBank = bankId } }
    /// Unsaved macro edits by index: name and text.
    var drafts: [Int: (name: String, text: String)] = [:]

    @ObservationIgnored private var timer: Timer?
    /// The `bankId` that `lastIndex`, `insertTarget` and `drafts` are places in.
    @ObservationIgnored private var lastBank = ""
    @ObservationIgnored private var targetBank = ""
    @ObservationIgnored private var draftsBank = ""
    /// Whether the macros can be kept in several sets (Lyra Glass). A ready-made set brings blank tokens, so
    /// then text with a token that can't be filled in is not sent, and the free-hand line has tokens too.
    @ObservationIgnored var hasSets = false
    /// Why something was not sent or the set not changed, for a few seconds.
    private(set) var problem: String?

    init(macros: PanelObjectStore, stream: PanelObjectStore, engine: PanelObjectStore) {
        self.macros = macros
        self.stream = stream
        self.engine = engine
    }

    var cwActive: Bool { CwConsoleMath.isCwMode(engine.string("mode")) }
    var autoMode: Bool { macros.bool("typeAhead") }
    var bank: [CwMacro] { CwConsoleMath.macros(macros.value("macros")) }
    var tokens: [CwToken] { CwConsoleMath.tokens(macros.value("tokens")) }
    /// Another once a macro's place may hold a different one: another set, or a restored backup.
    private var bankId: String { "\(macros.string("setId")) \(macros.int("loads"))" }

    // MARK: Sending

    func send(_ index: Int) {
        guard !lacksToken(index) else { return }
        macros.call("sendIndex", .int(index))
        lastIndex = index
        lastBank = bankId
    }

    /// Stop · Esc: aborts keying and turns Repeat off.
    func stop() {
        openToken = ""
        macros.call("stop")
        setRepeat(false)
    }

    func setRepeat(_ on: Bool) {
        repeatOn = on
        if on { scheduleRepeat() } else { timer?.invalidate(); timer = nil }
    }

    func setRepeatSec(_ s: Int) {
        repeatSec = min(max(s, 1), 60)
        if repeatOn { scheduleRepeat() }
    }

    /// One Repeat period: re-sends the last macro, only in CW mode.
    func repeatTick() {
        guard repeatOn, cwActive, let i = lastIndex else { return }
        guard bankId == lastBank else { return forgetLast() }
        guard !lacksToken(i) else { return setRepeat(false) }
        macros.call("sendIndex", .int(i))
    }

    /// True, and says so, when the macro would go out without one of the operator's own facts, or with the
    /// letters of a token that is not there.
    private func lacksToken(_ index: Int) -> Bool {
        guard hasSets, let m = bank.first(where: { $0.index == index }) else { return false }
        // The contact row may hold a brace too.
        let extra = CwConsoleMath.hasBrace(m.preview) ? CwConsoleMath.extraBrace : nil
        guard let why = CwConsoleMath.tokenProblem(in: m.text, tokens) ?? extra else { return false }
        report(why)
        return true
    }

    /// What was typed by hand, with its tokens filled in as a macro's are (Lyra Glass). Nil when there is
    /// nothing to send, or when it can't be sent, which it says.
    private func filled(_ typed: String) -> String? {
        guard hasSets, CwConsoleMath.hasBrace(typed) else { return typed }
        let log = typed.range(of: "{LOG}", options: .caseInsensitive) != nil
        if let why = log ? "{LOG} only works in a macro" : CwConsoleMath.tokenProblem(in: typed, tokens) {
            report(why)
            return nil
        }
        let text = macros.read("expand", .string(typed))?.stringValue ?? ""
        if CwConsoleMath.hasBrace(text) {
            report(CwConsoleMath.extraBrace)
            return nil
        }
        return text.allSatisfy(\.isWhitespace) ? nil : text
    }

    private func forgetLast() {
        setRepeat(false)
        lastIndex = nil
    }

    // MARK: Sets of macros (CwMacroSets.swift)

    /// Runs a call that may put another set in use: Repeat ends with the old one, and so do the edits
    /// that were not saved. Nil when it was done, else the engine's reason.
    func changeSet(_ call: () -> SettingValue?) -> String? {
        let before = macros.string("setId")
        let why = call()?.stringValue ?? "The engine is not running."
        if macros.string("setId") != before {
            forgetLast()
            drafts = [:]
            if insertTarget != .line { insertTarget = nil }
        }
        return why.isEmpty ? nil : why
    }

    func report(_ problem: String) {
        self.problem = problem
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.problem == problem { self?.problem = nil }
        }
    }

    private func scheduleRepeat() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(repeatSec), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.repeatTick() }
        }
    }

    /// Closing the console ends Repeat, so nothing keys from a window that is not showing.
    func closed() {
        openToken = ""
        setRepeat(false)
        commitDrafts()
    }

    // MARK: Free-hand

    func sendLine() {
        guard cwActive, !line.isEmpty, let text = filled(line) else { return }
        stream.call("sendCw", .string(text))
        // What the engine refused stays to be sent again, by hand.
        if macros.read("cwTaken")?.boolValue ?? true { line = "" }
    }

    /// Manual ↔ Auto: abort any half-keyed line and clear the display, as the Qt console does.
    func setAutoMode(_ on: Bool) {
        guard edit({ macros.set("typeAhead", .bool(on)) }) else { return }
        macros.call("stop")
        committed = ""
        unsent = ""
        openToken = ""
    }

    /// Keys what is typed at once, but for a token (Lyra Glass), which waits for its "}" to be filled in.
    func typeAhead(_ text: String) {
        guard cwActive, !text.isEmpty else { return }
        guard hasSets else {
            stream.call("cwTypeAhead", .string(text))
            return
        }
        for c in text {
            var ready: String? = String(c)
            if !openToken.isEmpty || c == "{" || c == "}" {
                openToken.append(c)
                guard c == "}" else { continue }
                ready = filled(openToken)
                openToken = ""
            }
            if let ready { stream.call("cwTypeAhead", .string(ready)) }
        }
    }

    func backspace() {
        guard cwActive else { return }
        guard openToken.isEmpty else {
            openToken.removeLast()
            return
        }
        stream.call("cwBackspaceTypeAhead")
    }

    /// The radio's mode or the macros changed. Out of CW or Auto a token left open is dropped, or its end,
    /// typed much later, would send it.
    func engineChanged() {
        if !openToken.isEmpty, !cwActive || !autoMode { openToken = "" }
    }

    /// The keyer's report of its type-ahead line.
    func typeAheadChanged(committed: String, pending: String) {
        self.committed = committed
        unsent = pending
    }

    // MARK: Editing

    /// Makes a change that is saved.
    @discardableResult func edit(_ change: () -> Void) -> Bool {
        guard mayEdit() else { return false }
        change()
        return true
    }

    /// False, and says why, while the engine waits to read a restored backup, which would replace the change.
    private func mayEdit() -> Bool {
        let why = macros.string("editRefusal")
        if !why.isEmpty { report(why) }
        return why.isEmpty
    }

    func draftName(_ m: CwMacro) -> String { draft(m)?.name ?? m.name }
    func draftText(_ m: CwMacro) -> String { draft(m)?.text ?? m.text }
    private func draft(_ m: CwMacro) -> (name: String, text: String)? { bankId == draftsBank ? drafts[m.index] : nil }

    func editDraft(_ m: CwMacro, name: String? = nil, text: String? = nil) {
        let edited = (name ?? draftName(m), text ?? draftText(m))
        if bankId != draftsBank { (drafts, draftsBank) = ([:], bankId) }
        drafts[m.index] = edited
    }

    func commitDraft(_ index: Int) {
        guard let d = drafts[index], bankId == draftsBank,
              let m = bank.first(where: { $0.index == index }),
              d.name != m.name || d.text != m.text else {
            drafts[index] = nil
            return
        }
        guard mayEdit() else { return }
        drafts[index] = nil
        // Repeat would key it as far as it is written.
        if index == lastIndex, d.text != m.text { setRepeat(false) }
        macros.call("setMacro", .int(index), .string(d.name), .string(d.text))
    }

    func commitDrafts() {
        for i in drafts.keys.sorted() { commitDraft(i) }
    }

    func addMacro() {
        guard mayEdit() else { return }
        commitDrafts()
        macros.call("addMacro", .string("New"), .string(""))
        editing = true
    }

    func removeMacro(_ index: Int) {
        guard mayEdit() else { return }
        // Indices shift after a removal: save the other edits first, and end Repeat, which would key
        // whatever moved into its macro's place.
        drafts[index] = nil
        commitDrafts()
        forgetLast()
        macros.call("removeMacro", .int(index))
        if case .macro(let i)? = insertTarget {
            insertTarget = i == index || bankId != targetBank ? nil : .macro(i > index ? i - 1 : i)
        }
    }

    /// Appends a token to the field last clicked into (SwiftUI text fields do not expose the cursor).
    func insert(_ token: String) {
        switch insertTarget {
        case .macro(let i)?:
            guard bankId == targetBank, let m = bank.first(where: { $0.index == i }) else {
                insertTarget = nil
                return
            }
            editDraft(m, text: draftText(m) + token)
            commitDraft(i)
        case .line?:
            line += token
        case nil:
            break
        }
    }
}
