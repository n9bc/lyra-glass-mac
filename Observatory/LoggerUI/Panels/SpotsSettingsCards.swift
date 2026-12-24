import SwiftUI

/// Whose spots the spectrum and the 2D map show. A layout in Lyra Glass brings its own choice.
struct SpotSourceCard: View {
    let rbn: RbnSpots
    let model: LoggerSettingsModel

    var body: some View {
        LoggerCard("On the spectrum and the 2D map", icon: "dot.radiowaves.left.and.right") {
            Picker("Spots", selection: Binding(get: { rbn.isShown }, set: { rbn.show($0) })) {
                Text("From the sources below").tag(false)
                Text("From RBN, CW only").tag(true)
            }
            .fixedSize()
            Toggle("Connect to RBN, which sends it your callsign",
                   isOn: Binding(get: { model.value.rbn.enabled }, set: { on in model.change { $0.rbn.enabled = on } }))
            if let p = rbn.problem { LoggerNote(p, kind: .warning) }
        }
    }
}

/// The Spots page of the logger's settings: how spots are marked against the log, POTA, and the
/// Hot List's voice.
struct SpotsSettingsCards: View {
    let model: LoggerSettingsModel

    var body: some View {
        LoggerCard("Spot status", icon: "checkmark.seal.fill", tint: LoggerStyle.green) {
            Toggle("On", isOn: bind(\.spots.statusEnabled)).toggleStyle(.switch)
        } content: {
            LoggerNote("Lyra's spots, on the panadapter and in the Spots window, are marked from your log.")
            HStack(spacing: 14) {
                Toggle("New DXCC", isOn: bind(\.spots.showNewDxcc))
                Toggle("New band", isOn: bind(\.spots.showNewBand))
                Toggle("Worked", isOn: bind(\.spots.showWorked))
            }
            .disabled(!model.value.spots.statusEnabled)
            Toggle("Fade worked spots in the Spots window", isOn: bind(\.spots.dimWorked))
            Picker("Needed until", selection: bind(\.spots.needUntil)) {
                Text("Worked").tag("worked")
                Text("Confirmed (any)").tag(ConfirmationRule.any.rawValue)
                Text("Confirmed (LoTW or card)").tag(ConfirmationRule.awardRules.rawValue)
            }
            .fixedSize()
            LoggerNote(model.value.spots.needUntil == "worked"
                       ? "An entity, zone or grid stops being needed once you have worked it."
                       : "An entity, zone or grid stays needed until a contact with it is confirmed. A station you have worked on a band is still marked worked.")
        }
        LoggerCard("POTA", icon: "tree.fill", tint: LoggerStyle.green) {
            Toggle("Show only the radio's band", isOn: bind(\.spots.potaFollowBand))
            Toggle("Show only the radio's mode", isOn: bind(\.spots.potaFollowMode))
        }
        LoggerCard("Hot List", icon: "flame.fill", tint: LoggerStyle.orange) {
            Toggle("On", isOn: bind(\.hotList.enabled)).toggleStyle(.switch)
        } content: {
            Toggle("Say hot spots aloud", isOn: bind(\.hotList.speak))
            Stepper("Say each call at most every \(model.value.hotList.cooldownMinutes) minutes",
                    value: bind(\.hotList.cooldownMinutes), in: 1...240)
            LoggerNote("Add calls and entities in the Hot List window.")
        }
    }

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T>) -> Binding<T> {
        Binding(get: { model.value[keyPath: field] }, set: { new in model.change { $0[keyPath: field] = new } })
    }
}
