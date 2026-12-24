import SwiftUI

// The sets of CW macros: one is in use, and is what the CW Console, the keyer strip and F1 to F12
// show and send. The engine keeps them and has the last word on names and on when the set may
// change (src/CwMacroModel.h). Only Lyra Glass offers them (`NativePanels.hasCwMacroSets`).

/// What a new set starts as.
enum CwMacroSetKind: String {
    case blank, copy, everyday, contest, cwt

    /// The name offered for it.
    @MainActor func name(copying current: String) -> String {
        switch self {
        case .blank: "New Set"
        case .copy: current
        case .everyday: "Everyday"
        case .contest: "Contest"
        case .cwt: "CWT"
        }
    }
}

/// Each change returns nil when done, else why not. None of them sends anything.
extension CwConsoleModel {
    /// The names, in order.
    var sets: [(index: Int, name: String)] {
        (macros.value("macroSets")?.listValue ?? []).enumerated().map { i, s in
            (s["index"]?.intValue ?? i, s["name"]?.stringValue ?? "")
        }
    }
    var setIndex: Int { macros.int("setIndex") }
    var setName: String { sets.first { $0.index == setIndex }?.name ?? "" }
    var canRemoveSet: Bool { sets.count > 1 }

    @discardableResult func useSet(_ index: Int) -> String? {
        guard index != setIndex else { return nil }
        commitDrafts()
        return changeSet { macros.call("useSet", .int(index)) }
    }

    @discardableResult func useNextSet() -> String? {
        let count = sets.count
        return count > 1 ? useSet((setIndex + 1) % count) : nil
    }

    /// Adds a set and uses it.
    func addSet(_ name: String, from kind: CwMacroSetKind) -> String? {
        commitDrafts()
        return changeSet { macros.call("addSet", .string(name), .string(kind.rawValue)) }
    }

    /// Renames the set in use.
    func renameSet(_ name: String) -> String? {
        changeSet { macros.call("renameSet", .int(setIndex), .string(name)) }
    }

    /// Deletes the set in use.
    func removeSet() -> String? {
        changeSet { macros.call("removeSet", .int(setIndex)) }
    }

    /// The operator's own tokens that this set uses and that are still blank: a macro with one is not sent.
    var tokensToFill: [String] {
        CwConsoleMath.blankTokens(in: bank.map(\.text).joined(separator: " "), tokens)
    }
}

/// The macro set in use, and the menu that changes it.
struct CwMacroSetMenu: View {
    let model: CwConsoleModel

    var body: some View {
        Menu {
            ForEach(model.sets, id: \.index) { s in
                Toggle(s.name, isOn: Binding(get: { model.setIndex == s.index },
                                             set: { _ in if let why = model.useSet(s.index) { model.report(why) } }))
            }
            Divider()
            Menu("New") {
                Button("Blank\u{2026}") { add(.blank) }
                Divider()
                Button("Everyday\u{2026}") { add(.everyday) }
                Button("Contest\u{2026}") { add(.contest) }
                Button("CWT\u{2026}") { add(.cwt) }
            }
            Button("Copy\u{2026}") { add(.copy) }
            Button("Rename\u{2026}") { ask("Rename \u{201C}\(model.setName)\u{201D}", model.setName, button: "Rename") { model.renameSet($0) } }
            Button("Delete\u{2026}", action: remove).disabled(!model.canRemoveSet)
        } label: {
            HStack(spacing: 5) {
                Text(model.setName).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ConsoleChipButtonStyle(.plain))
        .help("The set of macros in use. Shift-Command-M goes to the next one.")
        .accessibilityLabel("Macro set")
        .accessibilityValue(model.setName)
    }

    private func add(_ kind: CwMacroSetKind) {
        let wanted = kind.name(copying: model.setName)
        let free = model.macros.read("freeSetName", .string(wanted))?.stringValue ?? wanted
        ask(kind == .copy ? "Copy \u{201C}\(model.setName)\u{201D}" : "New macro set", free, button: "Add") { name in
            let why = model.addSet(name, from: kind)
            // A blank set is there to be filled, and so are the tokens of a ready-made one.
            if why == nil, kind == .blank || !model.tokensToFill.isEmpty { model.editing = true }
            return why
        }
    }

    /// Asks for a name until it is taken or the operator cancels.
    private func ask(_ title: String, _ start: String, button: String, _ act: (String) -> String?) {
        guard mayAsk() else { return }
        var name = start, why = ""
        while let answer = SettingsDialogs.prompt(title, why, text: name, button: button, allowEmpty: true) {
            guard let problem = act(answer) else { return }
            (name, why) = (answer, problem)
        }
    }

    private func remove() {
        guard mayAsk() else { return }
        let count = model.bank.count
        guard SettingsDialogs.confirm("Delete \u{201C}\(model.setName)\u{201D}?",
                                      "Its \(count == 1 ? "macro is" : "\(count) macros are") deleted too. This can\u{2019}t be undone.",
                                      button: "Delete", destructive: true) else { return }
        if let why = model.removeSet() { model.report(why) }
    }

    /// Not while CW is going out: a question would be in front of Stop.
    private func mayAsk() -> Bool {
        let why = model.macros.string("setRefusal")
        if !why.isEmpty { model.report(why) }
        return why.isEmpty
    }
}
