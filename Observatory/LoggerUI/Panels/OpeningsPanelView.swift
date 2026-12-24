import SwiftUI

/// Band-opening alerts: which VHF and UHF bands are watched, how close a skimmer must be, and the
/// openings seen so far.
struct OpeningsPanelView: View {
    let model: OpeningsModel
    let settings: LoggerSettingsModel
    private enum Box { case distance, minutes, port }
    @FocusState private var typing: Box?
    /// Lyra Mac Edition's boxes here show no outline.
    private func isTyping(_ box: Box) -> Bool { LoggerStyle.scheme != nil && typing == box }

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            LoggerCard("Band openings", icon: "sun.horizon.fill", tint: LoggerStyle.orange) {
                Toggle("Watch the Reverse Beacon Network", isOn: bind(\.rbn.enabled))
            } content: {
                RbnStatusLine(status: model.status)
                FlowLayout(spacing: 6) {
                    ForEach(BandOpeningRules.alertBands.map(\.band), id: \.self) { band in
                        LoggerChip(band, isOn: settings.value.rbn.bands.contains(band), color: LoggerStyle.orange) { toggle(band) }
                    }
                }
                HStack(spacing: 8) {
                    LoggerFieldBox(label: "Skimmer within", focused: isTyping(.distance)) {
                        HStack(spacing: 4) {
                            TextField("Distance", value: bind(\.rbn.distance), format: .number.precision(.fractionLength(0)))
                                .textFieldStyle(.plain).labelsHidden().textBoxFont(14, .bold).focused($typing, equals: .distance)
                            Picker("Unit", selection: bind(\.rbn.distanceInMiles)) {
                                Text("mi").tag(true)
                                Text("km").tag(false)
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                    LoggerFieldBox(label: "Quiet for (minutes)", focused: isTyping(.minutes)) {
                        TextField("Minutes", value: bind(\.rbn.cooldownMinutes), format: .number)
                            .textFieldStyle(.plain).labelsHidden().textBoxFont(14, .bold).focused($typing, equals: .minutes)
                    }
                }
                Toggle("Say each opening out loud", isOn: bind(\.rbn.voice))
                LoggerNote("A band is open here when a skimmer this close hears anyone on it. Skimmer grids come from your callbook, so QRZ or HamQTH must be on.")
            }
            LoggerCard("Seen", icon: "clock.fill", tint: LoggerStyle.blue, detail: model.openings.isEmpty ? nil : "\(model.openings.count)") {
                if model.openings.isEmpty { LoggerNote("No openings yet.") }
                ForEach(model.openings) { o in
                    HStack(spacing: 10) {
                        LoggerPill(o.band, color: LoggerStyle.orange).frame(minWidth: 50)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: o.dxCall).font(LoggerStyle.text(14, .heavy))
                            Text(verbatim: "heard by \(o.skimmer), \(o.distance) \(o.inMiles ? "mi" : "km") away · \(o.mode) \(o.snr) dB")
                                .font(LoggerStyle.text(11.5, .semibold)).foregroundStyle(LoggerStyle.secondary)
                        }
                        Spacer(minLength: 6)
                        Text(UtcTime.hhmm(o.time) + "z").font(LoggerStyle.text(13, .bold)).monospacedDigit()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
                }
            }
            LoggerCard("RBN server", icon: "server.rack", tint: LoggerStyle.gray) {
                HStack(spacing: 8) {
                    LoggerField("Host", text: bind(\.rbn.host))
                    LoggerFieldBox(label: "Port", focused: isTyping(.port)) {
                        TextField("Port", value: bind(\.rbn.port), format: .number.grouping(.never))
                            .textFieldStyle(.plain).labelsHidden().textBoxFont(14, .bold).focused($typing, equals: .port)
                    }
                    .frame(width: 90)
                }
                LoggerNote("Lyra logs in with your callsign. The same connection shows who hears you.")
            }
        }
    }

    private func bind<T>(_ field: WritableKeyPath<LoggerSettings, T> & Sendable) -> Binding<T> {
        Binding(get: { settings.value[keyPath: field] }, set: { new in settings.change { $0[keyPath: field] = new } })
    }

    private func toggle(_ band: String) {
        settings.change { s in
            if let i = s.rbn.bands.firstIndex(of: band) { s.rbn.bands.remove(at: i) } else { s.rbn.bands.append(band) }
        }
    }
}
