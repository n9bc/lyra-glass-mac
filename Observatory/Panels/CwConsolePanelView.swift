import SwiftUI

/// The CW console: WPM and Stop, Repeat, the contact row, the macro bank (click to send, F-keys
/// fire from the console), the operator's tokens, and the free-hand line (Manual, or Auto: send as
/// you type). See `CwConsoleModel` for where each part is bound.
struct CwConsolePanelView: View {
    @Bindable var model: CwConsoleModel
    /// The CW Skim switch sits in the header; nil hides it.
    var skim: CwSkimModel? = nil
    /// Whether the macros can be kept in several sets (Lyra Glass).
    var hasSets = false

    static var accent: Color { LyraDS.Palette.schemed(Color(hex: "#00e5ff")) }
    static var token: Color { LyraDS.Palette.schemed(Color(hex: "#ff9a3c"), Color(white: 0.85)) }

    var body: some View {
        let bank = model.bank
        VStack(alignment: .leading, spacing: 10) {
            header
            HStack(spacing: 10) {
                PanelSliderRow("WPM", value: Binding(get: { model.stream.double("cwKeyerSpeedWpm") },
                                                     set: { model.stream.set("cwKeyerSpeedWpm", .double($0.rounded())) }),
                               in: 5...60, unit: "wpm")
                Button("Stop · Esc") { model.stop() }
                    .buttonStyle(ConsoleChipButtonStyle(.hot))
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Abort keying now and turn Repeat off.")
            }
            repeatRow
            contactRow
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    macroGrid(bank.filter { !$0.user })
                    Text("My macros").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
                    macroGrid(bank.filter(\.user))
                    Button("+ Add macro") { model.addMacro() }
                        .buttonStyle(ConsoleChipButtonStyle(.plain))
                    if model.editing { tokenEditor }
                }
            }
            // The macros above it stay put, as does the line below: only the list gets shorter.
            WhyNotSending()
            freeHand
        }
        .padding(14)
    }

    // MARK: Rows

    var header: some View {
        PanelHeader("CW Console", warning: warning) {
            if hasSets { CwMacroSetMenu(model: model) }
            if let skim { CwSkimSwitch(model: skim) }
            Button(model.editing ? "Done" : "Edit") { model.editing.toggle() }
                .buttonStyle(ConsoleChipButtonStyle(model.editing ? .on : .plain))
        }
        .lineLimit(hasSets ? 1 : nil)
    }

    var warning: String? {
        let mode = model.cwActive ? nil : "Switch to CW to send"
        guard hasSets else { return model.problem ?? mode }
        let blank = model.tokensToFill
        let fill = blank.isEmpty ? nil : "Fill in \(blank.joined(separator: " "))"
        return model.problem ?? (model.editing ? fill ?? mode : mode ?? fill)
    }

    private var repeatRow: some View {
        HStack(spacing: 8) {
            Button(model.repeatOn ? "Repeat ON" : "Repeat") { model.setRepeat(!model.repeatOn) }
                .buttonStyle(ConsoleChipButtonStyle(model.repeatOn ? .warn : .plain))
                .help("Re-send the last macro on a timer (CW mode only). Stop turns it off.")
            Text("every").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
            SettingsNumberField("Repeat seconds", value: Binding(get: { Double(model.repeatSec) },
                                                                 set: { model.setRepeatSec(Int($0.rounded())) }),
                                range: 1...60, step: 1, decimals: 0, suffix: "s")
            Text("re-sends the last macro").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
            Spacer()
        }
    }

    private var contactRow: some View {
        let m = model.macros
        return HStack(spacing: 6) {
            label("His call")
            TextField("call", text: Binding(get: { m.string("hisCall") }, set: { m.set("hisCall", .string($0)) }), prompt: LoggerStyle.prompt("call"))
                .textFieldStyle(.lyraBox).frame(width: 90)
            label("Name")
            TextField("name", text: Binding(get: { m.string("opName") }, set: { m.set("opName", .string($0)) }), prompt: LoggerStyle.prompt("name"))
                .textFieldStyle(.lyraBox).frame(width: 80)
            Button("Clr") {
                m.set("hisCall", .string(""))
                m.set("opName", .string(""))
            }
            .buttonStyle(ConsoleChipButtonStyle(.plain))
            .help("Clear His call and Name")
            label("RST")
            TextField("599", text: Binding(get: { m.string("rst") }, set: { m.set("rst", .string($0)) }), prompt: LoggerStyle.prompt("599"))
                .textFieldStyle(.lyraBox).frame(width: 48)
            label("#")
            Button("−") { model.edit { m.call("bumpSerial", .int(-1)) } }.buttonStyle(ConsoleChipButtonStyle(.plain))
            Text("\(m.int("serial"))")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(Self.accent)
                .frame(minWidth: 28)
            Button("+") { model.edit { m.call("bumpSerial", .int(1)) } }.buttonStyle(ConsoleChipButtonStyle(.plain))
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
    }

    // MARK: Macros

    private func macroGrid(_ list: [CwMacro]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(list) { m in macroChip(m) }
        }
    }

    private func macroChip(_ m: CwMacro) -> some View {
        let sending = model.macros.int("sendingIndex") == m.index
        return HStack(alignment: .top, spacing: 8) {
            if m.fkey > 0 {
                Text("F\(m.fkey)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(sending ? Self.accent : LyraDS.Palette.schemed(Color(hex: "#8fb0bc"), .white.opacity(0.65)))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(sending ? Self.accent : LyraDS.Palette.schemed(Color(hex: "#5b6b76"), .white.opacity(0.3))))
            }
            if model.editing {
                VStack(spacing: 4) {
                    TextField("name", text: Binding(get: { model.draftName(m) },
                                                    set: { model.editDraft(m, name: $0) }), prompt: LoggerStyle.prompt("name"))
                        .onSubmit { model.commitDraft(m.index) }
                    TextField("CW text: {CALL} {RST} {#} {MYCALL} {NAME}", text: Binding(
                        get: { model.draftText(m) }, set: { model.editDraft(m, text: $0) }),
                              prompt: LoggerStyle.prompt("CW text: {CALL} {RST} {#} {MYCALL} {NAME}"))
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit { model.commitDraft(m.index) }
                        .simultaneousGesture(TapGesture().onEnded { model.insertTarget = .macro(m.index) })
                }
                .textFieldStyle(.lyraBox)
                Button {
                    if SettingsDialogs.confirm("Delete “\(m.name)”?", button: "Delete", destructive: true) {
                        model.removeMacro(m.index)
                    }
                } label: { Image(systemName: "trash") }
                    .buttonStyle(ConsoleChipButtonStyle(.hot))
                    .help("Delete this macro")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(m.name).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                        if sending {
                            Text("▮ sending…").font(.system(size: 11)).foregroundStyle(Self.accent)
                        }
                    }
                    Text(CwConsoleMath.line(m))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(sending ? LyraDS.Palette.schemed(Color(hex: "#9fbfca"), .white.opacity(0.85)) : LyraDS.Palette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(sending ? LyraDS.Palette.schemed(Color(hex: "#10303a"), .white.opacity(0.16)) : LyraDS.Palette.schemed(Color(hex: "#1c252b"), .white.opacity(0.07))))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(sending ? LyraDS.Palette.schemed(Color(hex: "#7fd6ef")) : LyraDS.Palette.schemed(Color(hex: "#3a4750"), .white.opacity(0.13))))
        .contentShape(Rectangle())
        .onTapGesture { if !model.editing { model.send(m.index) } }
        .help(model.editing ? "" : "Send \(m.name)")
    }

    // MARK: Tokens

    private var tokenEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("My tokens").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
            Text("Name a token (for example ME, PWR, QTH, RIG, ANT) and its value, then use it in any macro as {NAME}.")
                .font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
            ForEach(model.tokens) { t in TokenRow(token: t, model: model) }
            Button("+ Add token") { model.edit { model.macros.call("addToken", .string(""), .string("")) } }
                .buttonStyle(ConsoleChipButtonStyle(.plain))
            Text(model.insertTarget == nil ? "Click into a macro's text or the send line, then click a token:"
                                           : "Click a token to add it to that field:")
                .font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
            FlowLayout(spacing: 6) {
                ForEach(CwConsoleMath.palette(model.tokens) + ["{LOG}"], id: \.self) { tok in
                    Button(tok) { model.insert(tok) }
                        .buttonStyle(ConsoleChipButtonStyle(tok == "{LOG}" ? .sub : .warn))
                        .disabled(model.insertTarget == nil)
                        .help(tok == "{LOG}"
                              ? "Action token, not keyed as CW: when the macro is sent it logs the QSO to a linked SDRLogger+ (Combo)."
                              : "Insert \(tok)")
                }
            }
        }
    }

    // MARK: Free-hand

    private var freeHand: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Free-hand text").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
                Spacer()
                Button(model.autoMode ? "Auto: send as you type" : "Manual") { model.setAutoMode(!model.autoMode) }
                    .buttonStyle(ConsoleChipButtonStyle(model.autoMode ? .warn : .plain))
                    .help(model.autoMode
                          ? "Auto: each character keys the instant you type it. Backspace edits only what has not gone out yet."
                          : "Manual: compose the whole line, then Enter or Send transmits it.")
            }
            if model.autoMode {
                CwTypeAheadField(model: model)
            } else {
                HStack(spacing: 8) {
                    TextField("type, Enter sends. Esc stops", text: $model.line, prompt: LoggerStyle.prompt("type, Enter sends. Esc stops"))
                        .textFieldStyle(.lyraBox)
                        .font(.system(size: 13, design: .monospaced))
                        .onSubmit { model.sendLine() }
                        .simultaneousGesture(TapGesture().onEnded { model.insertTarget = .line })
                    Button("Send") { model.sendLine() }
                        .buttonStyle(ConsoleChipButtonStyle(.on))
                        .disabled(!model.cwActive || model.line.isEmpty)
                }
                .disabled(!model.cwActive)
            }
        }
        .opacity(model.cwActive ? 1 : 0.5)
    }
}

/// One personal token: {NAME} = value, and delete.
private struct TokenRow: View {
    let token: CwToken
    let model: CwConsoleModel
    @State private var name = ""
    @State private var value = ""

    var body: some View {
        HStack(spacing: 4) {
            Text("{").foregroundStyle(CwConsolePanelView.token)
            TextField("NAME", text: $name, prompt: LoggerStyle.prompt("NAME")).frame(width: 80).onSubmit(commit)
            Text("}").foregroundStyle(CwConsolePanelView.token)
            Text("=").foregroundStyle(LyraDS.Palette.textMuted)
            TextField("value, e.g. Rick / 25 watts / Hamilton OH", text: $value,
                      prompt: LoggerStyle.prompt("value, e.g. Rick / 25 watts / Hamilton OH")).onSubmit(commit)
            Button {
                if SettingsDialogs.confirm("Delete the {\(token.name)} token?", button: "Delete", destructive: true) {
                    model.edit { model.macros.call("removeToken", .int(token.index)) }
                }
            } label: { Image(systemName: "trash") }
                .buttonStyle(ConsoleChipButtonStyle(.hot))
        }
        .font(.system(size: 12, design: .monospaced))
        .textFieldStyle(.lyraBox)
        .onAppear { name = token.name; value = token.value }
        .onChange(of: token) { _, t in name = t.name; value = t.value }
        .onDisappear(perform: commit)
    }

    private func commit() {
        let n = name.uppercased()
        guard n != token.name || value != token.value else { return }
        model.edit { model.macros.call("setToken", .int(token.index), .string(n), .string(value)) }
    }
}

/// Auto mode's line: click it, then each key sends. The keyed part shows locked (dim), the tail
/// still editable with Backspace; Esc stops.
private struct CwTypeAheadField: View {
    let model: CwConsoleModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            (Text(model.committed).foregroundStyle(LyraDS.Palette.textMuted)
                + Text(model.pending).foregroundStyle(CwConsolePanelView.accent)
                + Text(focused ? "▏" : "").foregroundStyle(CwConsolePanelView.accent))
                .font(.system(size: 14, design: .monospaced))
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 6).fill(LyraDS.Palette.schemed(Color(hex: "#0b141b"), LoggerStyle.textBox)))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .stroke(focused ? CwConsolePanelView.accent : LyraDS.Palette.schemed(Color(hex: "#2a4a5a"), LoggerStyle.line),
                            lineWidth: focused && LoggerStyle.scheme != nil ? 2 : 1))
                .focusable(model.cwActive)
                .focusEffectDisabled()
                .focused($focused)
                .onTapGesture { focused = true }
                .onKeyPress(phases: .down) { press in
                    if press.key == .escape { model.stop(); return .handled }
                    if press.key == .delete { model.backspace(); return .handled }
                    let s = press.characters.filter { !$0.isNewline }
                    guard !s.isEmpty, press.modifiers.subtracting(.shift).isEmpty else { return .ignored }
                    model.typeAhead(s)
                    return .handled
                }
            Text("click, then type: each key sends · Backspace edits unsent · Esc stops")
                .font(.system(size: 10))
                .foregroundStyle(LyraDS.Palette.textMuted)
        }
    }
}
