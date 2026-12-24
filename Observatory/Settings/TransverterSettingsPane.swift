import SwiftUI

/// Settings → Transverters (Lyra Glass): the engine's eight slots (`XvtrSlots`), one at a time. Nothing is saved until
/// Save, so half a set of figures never reaches the radio.
struct TransverterSettingsPane: View {
    @Bindable var store: SettingsStore
    @State private var index = 0
    @State private var draft = TransverterDraft(index: 0)
    @State private var refusal: String?

    private var slots: [TransverterDraft] { store.list("xvtr.slots").compactMap(TransverterDraft.init) }

    /// The slot as the page shows it: an example that came with the engine is not on until it is saved here.
    nonisolated static func shown(_ slot: TransverterDraft) -> TransverterDraft {
        var d = slot
        if !d.isSetUp { d.enabled = false }
        return d
    }

    nonisolated static func title(_ slot: TransverterDraft) -> String {
        let state = !slot.isSetUp ? (slot.name.isEmpty ? "empty" : "example") : !slot.enabled ? "off" : slot.receiveOnly ? "on, receive only" : "on"
        return "\(slot.index + 1)  \(slot.isSetUp || !slot.name.isEmpty ? slot.name + " " : "")(\(state))"
    }

    var body: some View {
        let slots = slots
        Group {
            if slots.isEmpty {
                SettingsNote("The radio engine is not running yet.")
            } else {
                card(slots)
            }
        }
        .onAppear { load(index, slots) }
        .onChange(of: slots) { old, new in
            // Someone else's change shows, but never over what is being typed.
            let was = old.first { $0.index == index }
            if was == nil || draft == was.map(Self.shown) { load(index, new) }
        }
    }

    private func load(_ i: Int, _ slots: [TransverterDraft]) {
        guard let slot = slots.first(where: { $0.index == i }) else { return }
        (index, draft, refusal) = (i, Self.shown(slot), nil)
    }

    private func card(_ slots: [TransverterDraft]) -> some View {
        let old = slots.first { $0.index == index }
        let changed = old.map { Self.shown($0) != draft } ?? false
        let problem = draft.problem(others: slots)
        return SettingsCard("Transverters", subtitle: "Each one that is on has a button on the More Bands card.") {
            SettingsRow("Slot") {
                SettingsMenuPicker("Slot", selection: Binding(get: { index }, set: { pick($0, changed, slots) }), options: slots.map { ($0.index, Self.title($0)) })
            }
            SettingsCheck("On", isOn: $draft.enabled)
            SettingsRow("Name") { SettingsTextField("Name", text: $draft.name, placeholder: "2 m", width: 120) }
            SettingsRow("Band starts at") { mhz("Band starts at", $draft.lowMHz) }
            SettingsRow("Band ends at") { mhz("Band ends at", $draft.highMHz) }
            SettingsRow("Oscillator", help: "The transverter's local oscillator. The radio tunes to the band less this.") { mhz("Oscillator", $draft.loMHz) }
            SettingsRow("Oscillator error", help: "How far off the oscillator is. Set it so a signal you know reads right.") {
                SettingsNumberField("Oscillator error", value: $draft.errorHz, range: -1_000_000...1_000_000, step: 10, suffix: "Hz")
            }
            if draft.highMHz > draft.lowMHz {
                SettingsRow("Radio tunes") {
                    Text(String(format: "%.3f to %.3f MHz", draft.radioMHz.low, draft.radioMHz.high)).font(.system(size: 12)).monospacedDigit()
                }
            }
            SettingsCheck("Receive only", isOn: $draft.receiveOnly).help("Lyra will not transmit anywhere in this band.")
            SettingsCheck("Keep the radio\u{2019}s amplifier off", isOn: $draft.paOff)
                .help("Holds the radio's own power amplifier off in this band, so only its low-level drive reaches the transverter.")
            if let text = refusal ?? problem { SettingsNote(text, tone: LyraDS.Palette.yellow) }
            HStack(spacing: 8) {
                Button("Save") { save(old) }.buttonStyle(ConsoleChipButtonStyle(.on)).disabled(problem != nil || !(changed || old?.isSetUp == false))
                Button("Undo") { load(index, slots) }.buttonStyle(ConsoleChipButtonStyle(.plain)).disabled(!changed)
            }
        }
    }

    private func mhz(_ label: String, _ value: Binding<Double>) -> some View {
        SettingsNumberField(label, value: value, range: 0...10_500, step: 1, decimals: 6, suffix: "MHz")
    }

    private func pick(_ i: Int, _ changed: Bool, _ slots: [TransverterDraft]) {
        guard i != index, !changed || SettingsDialogs.confirm("Leave without saving?", "The changes to slot \(index + 1) will be lost.", button: "Leave") else { return }
        load(i, slots)
    }

    private func save(_ old: TransverterDraft?) {
        if let risk = draft.risk(was: old), !SettingsDialogs.confirm("Save \(draft.name)?", risk, button: "Save", destructive: true) { return }
        // The bridge says why when it refuses, and nothing at all is a refusal too.
        let answer = store.perform("xvtr.set", draft.saved)?.stringValue
        if answer == "" { load(index, slots) } else { refusal = answer ?? "It could not be saved." }
    }
}
