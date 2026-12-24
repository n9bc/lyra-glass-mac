import SwiftUI

/// The Devices page of the logger's settings: where each device is and whether to use it.
struct DevicesSettingsCards: View {
    let model: LoggerSettingsModel

    var body: some View {
        LoggerCard("Rotator", icon: "safari.fill") {
            Toggle("On", isOn: bind(\.rotator.enabled)).toggleStyle(.switch)
        } content: {
            Picker("Speaks", selection: bind(\.rotator.protocol)) {
                Text("rotctld (Hamlib)").tag("rotctld")
                Text("GS-232A over TCP").tag("arco_tcp")
            }
            HStack(spacing: 8) {
                SettledField(label: "Address", text: bind(\.rotator.host), prompt: "127.0.0.1")
                WholeNumberField(label: "Port", value: bind(\.rotator.port), range: 1...65_535).frame(width: 100)
                WholeNumberField(label: "Ask every ms", value: bind(\.rotator.pollingMs), range: 100...10_000).frame(width: 110)
            }
        }
        device("Antenna Genius", "antenna.radiowaves.left.and.right", \.antennaGenius)
        device("Tuner Genius XL", "dial.medium.fill", \.tunerGenius)
        device("Power Genius XL", "bolt.fill", \.powerGenius)
        LoggerCard("S.A.T. satellite controller", icon: "globe.americas.fill", tint: LoggerStyle.purple) {
            Toggle("On", isOn: bind(\.sat.enabled)).toggleStyle(.switch)
        } content: {
            HStack(spacing: 8) {
                SettledField(label: "Controller address", text: bind(\.sat.controllerIp), prompt: "Found on the network")
                WholeNumberField(label: "UDP port", value: bind(\.sat.udpPort), range: 1...65_535).frame(width: 100)
                WholeNumberField(label: "ADIF port", value: bind(\.sat.adifPort), range: 1...65_535).frame(width: 100)
            }
            Toggle("Take control before a pass", isOn: bind(\.sat.autoActivate))
            WholeNumberField(label: "Seconds before the pass", value: bind(\.sat.autoActivateLeadSeconds), range: 0...900).frame(width: 170)
            LoggerNote("Contacts are taken only from the controller's own address.")
        }
    }

    private func device(_ title: String, _ icon: String, _ path: WritableKeyPath<LoggerSettings, LoggerSettings.Device>) -> some View {
        LoggerCard(title, icon: icon, tint: LoggerStyle.orange) {
            Toggle("On", isOn: bind(path.appending(path: \.enabled))).toggleStyle(.switch)
        } content: {
            HStack(spacing: 8) {
                SettledField(label: "Address", text: bind(path.appending(path: \.host)), prompt: "Found on the network")
                WholeNumberField(label: "Port", value: bind(path.appending(path: \.port)), range: 1...65_535).frame(width: 100)
            }
        }
    }

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T>) -> Binding<T> {
        Binding(get: { model.value[keyPath: field] }, set: { new in model.change { $0[keyPath: field] = new } })
    }
}
