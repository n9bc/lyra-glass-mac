// Lyra Glass: named arrangements of the cards, saved and brought back from the View menu. A layout holds
// which cards are open, where they are and how big. One saved with the radio also sets its mode, filter and noise
// reduction, and never anything else: not the drive, not the TX switch, not the frequency.
import AppKit
import SwiftUI

struct GlassLayout: Codable, Equatable {
    var name: String
    /// Every card by its raw value, the closed ones too.
    var places: [String: GlassDesk.Place]
    /// The spectrum's share of the Spectrum card.
    var split: Double
    /// Nil leaves the radio as it is.
    var radio: RadioSetup?
    /// The heading it is listed under in the Layouts menu; nil lists it on its own.
    var group: String?
    /// The color scheme it brings. One without brings back the colors that were picked by hand.
    var scheme: String?
    /// The picture behind its cards, a `Backdrop`; nil is the plain background.
    var backdrop: String?
    /// Whose spots show, and what is on the 2D map; nil leaves both as they are.
    var spots: SpotSetup?
}

/// What a layout may set on the radio.
struct RadioSetup: Codable, Equatable {
    var mode: String
    var filterHz: Int
    /// The noise reduction that is on, by the names on the DSP card. The rest is switched off.
    var noise: [String]

    static let functions: [DSPFunction] = [.nb, .nr, .nnr, .anf, .lms, .snb]

    init(_ s: RadioSnapshot) {
        // While the band replays the main receiver shown is the replay's, and nothing of that is kept.
        mode = s.session.live?.mainMode ?? s.main.mode.rawValue
        filterHz = s.session.live?.mainFilterHz ?? s.main.filterHz
        noise = Self.functions.map(\.rawValue).filter { name in s.dsp.toggles.contains { $0.id == name && $0.isOn } }
    }

    /// The filter comes after the mode, which brings its own back.
    var commands: [RadioCommand] {
        guard let mode = RadioMode(rawValue: mode) else { return [] }
        let off = Self.functions.filter { !noise.contains($0.rawValue) }, on = Self.functions.filter { noise.contains($0.rawValue) }
        return [.setMode(.main, mode), .setFilter(.main, hz: filterHz)] + off.map { .setDSP($0, false) } + on.map { .setDSP($0, true) }
    }

    var text: String { "\(mode), \(filterHz.formatted()) Hz, \(noise.isEmpty ? "no noise reduction" : noise.joined(separator: " and "))" }
}

@MainActor
enum GlassLayouts {
    private static let key = "layouts", beforeKey = "layoutBefore", currentKey = "layoutCurrent"
    private static var defaults: UserDefaults { .standard }

    /// In the order of their names.
    static var all: [GlassLayout] {
        get { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([GlassLayout].self, from: $0) } ?? [] }
        set {
            let sorted = newValue.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if let data = try? JSONEncoder().encode(sorted) { defaults.set(data, forKey: key) }
        }
    }

    /// The headings in the menu, in the order of their names.
    static var groups: [String] { Set(all.compactMap(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// The one last saved or recalled.
    private(set) static var current: String? {
        get { defaults.string(forKey: currentKey) }
        set { defaults.set(newValue, forKey: currentKey) }
    }

    /// How the cards were just before the last recall, so that nothing unsaved is lost by it.
    private(set) static var before: GlassLayout? {
        get { defaults.data(forKey: beforeKey).flatMap { try? JSONDecoder().decode(GlassLayout.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: beforeKey) }
    }

    /// One with the same name, whatever its capitals, is replaced.
    static func save(_ name: String, withRadio: Bool = false) {
        var layout = now(name, withRadio)
        layout.group = all.first { same($0.name, name) }?.group
        all = all.filter { !same($0.name, name) } + [layout]
        current = name
    }

    static func recall(_ name: String) {
        guard let layout = all.first(where: { $0.name == name }) else { return }
        apply(layout)
        current = name
    }

    /// Back to the cards as they were before the last recall. Again goes forward.
    static func goBack() {
        guard let old = before else { return }
        apply(old)
        current = old.name.isEmpty ? nil : old.name
    }

    private static func now(_ name: String, _ withRadio: Bool) -> GlassLayout {
        var layout = GlassDesk.shared.layout(named: name)
        layout.spots = GlassSpots.now
        if withRadio { layout.radio = RadioSetup(GlassDesk.shared.backend.snapshot) }
        return layout
    }

    private static func apply(_ layout: GlassLayout) {
        let desk = GlassDesk.shared!
        // Going back undoes what is about to change.
        before = now(current ?? "", layout.radio != nil)
        desk.recall(layout)
        GlassSpots.use(layout.spots)
        guard let radio = layout.radio else { return }
        // On the air the radio stays as it is, and only the cards change.
        guard desk.backend.snapshot.transmit.state == .idle else {
            desk.say("Transmitting, so only the cards changed")
            return
        }
        guard desk.backend.snapshot.session.live == nil else {
            desk.say("The band is replaying, so only the cards changed")
            return
        }
        radio.commands.forEach(desk.backend.send)
    }

    static func delete(_ name: String) {
        all = all.filter { $0.name != name }
        if current == name { current = nil }
    }

    static func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }

    // MARK: From the menu

    static func askToSave() {
        let alert = NSAlert()
        alert.messageText = "Save this layout"
        alert.informativeText = "It keeps which cards are open, where they are and their sizes, whose spots show, and what is on the 2D map."
        let (field, nameBox) = SettingsDialogs.textBox(NSRect(x: 0, y: 46, width: 300, height: 24))
        field.stringValue = current ?? ""
        field.placeholderString = "Contesting"
        let radio = NSButton(checkboxWithTitle: "Also set the radio when I load it", target: nil, action: nil)
        radio.frame = NSRect(x: 0, y: 20, width: 300, height: 18)
        radio.state = all.first { $0.name == current }?.radio != nil ? .on : .off
        let what = NSTextField(labelWithString: "Now: \(RadioSetup(GlassDesk.shared.backend.snapshot).text)")
        what.font = .systemFont(ofSize: 11)
        what.textColor = .secondaryLabelColor
        what.lineBreakMode = .byTruncatingTail
        what.frame = NSRect(x: 20, y: 0, width: 280, height: 16)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 70))
        [nameBox, radio, what].forEach(box.addSubview)
        alert.accessoryView = box
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let old = all.first(where: { same($0.name, name) }),
           !SettingsDialogs.confirm("Replace the layout \u{201C}\(old.name)\u{201D}?", "It becomes the cards as they are now.", button: "Replace", destructive: true) { return }
        save(name, withRadio: radio.state == .on)
    }

    static func askToDelete(_ name: String) {
        if SettingsDialogs.confirm("Delete the layout \u{201C}\(name)\u{201D}?", "The cards on screen stay as they are.", button: "Delete", destructive: true) { delete(name) }
    }
}
