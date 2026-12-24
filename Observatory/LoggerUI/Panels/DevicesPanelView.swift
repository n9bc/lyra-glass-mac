import SwiftUI

/// The station's devices, a card for each one that is switched on.
struct DevicesPanelView: View {
    let model: DevicesModel
    /// The station in focus and its short-path beam heading, when known.
    var focusedCall: String?
    var focusedBearing: Double?
    var focusedKm: Double?
    var home: Maidenhead.Point?
    @Environment(\.loggerHostTitle) private var host

    var body: some View {
        if host != nil, model.showsOnlyRotor {
            RotorView(model: model, focusedCall: focusedCall, focusedBearing: focusedBearing, focusedKm: focusedKm, home: home)
        } else {
            stack
        }
    }

    private var stack: some View {
        let s = model.settings, r = model.readings
        return LoggerPanelFrame(scrolls: true) {
            if let problem = model.problem {
                LoggerCard("That did not work", icon: "exclamationmark.triangle.fill", tint: LoggerStyle.red) {
                    LoggerNote(problem, kind: .problem)
                }
            }
            if s.rotator.enabled, host != nil {
                RotorView(model: model, focusedCall: focusedCall, focusedBearing: focusedBearing, focusedKm: focusedKm, home: home).frame(height: 230)
            } else if s.rotator.enabled {
                RotatorCard(model: model, status: r.rotator, presets: s.rotator.presets,
                            focusedCall: focusedCall, focusedBearing: focusedBearing)
            }
            if s.antennaGenius.enabled { AntennaGeniusCard(model: model, reading: r.antenna) }
            if s.tunerGenius.enabled { TunerGeniusCard(model: model, reading: r.tuner) }
            if s.powerGenius.enabled { PowerGeniusCard(model: model, reading: r.amplifier) }
            if s.sat.enabled { SatelliteCard(model: model, state: r.satellite, settings: s.sat, inMiles: s.station.useMiles) }
            if ![s.rotator.enabled, s.antennaGenius.enabled, s.tunerGenius.enabled, s.powerGenius.enabled, s.sat.enabled].contains(true) {
                LoggerCard("Devices", icon: "switch.2") {
                    LoggerNote("No station device is switched on. Switch on the rotator, the 4O3A boxes or the satellite controller in \(SettingsCatalog.isOne ? "Settings" : "the logger's settings").")
                    SettingsLink("Set up a device", "devices")
                }
            }
        }
    }
}

// MARK: - Shared pieces

private struct DeviceLinkPill: View {
    let link: DeviceLink

    var body: some View {
        switch link {
        case .off: LoggerPill("Off", color: LoggerStyle.gray)
        case .searching: LoggerPill("Searching", color: LoggerStyle.orange)
        case .connecting: LoggerPill("Connecting", color: LoggerStyle.orange)
        case .connected: LoggerPill("Connected", color: LoggerStyle.green)
        case .retrying: LoggerPill("Not connected", color: LoggerStyle.red)
        }
    }
}

/// A 4O3A box's card: its controls while connected, otherwise why there are none.
private struct GeniusCard<Status: GeniusStatus, Content: View>: View {
    let title: String
    let icon: String
    let tint: Color
    let reading: GeniusReading<Status>
    /// A name of the operator's, when the box has one.
    var nickname = ""
    @ViewBuilder let content: Content

    var body: some View {
        LoggerCard(title, icon: icon, tint: tint, detail: nickname.nonBlank ?? reading.name.nonBlank) {
            DeviceLinkPill(link: reading.link)
        } content: {
            switch reading.link {
            case .connected: content
            case .searching: LoggerNote("Waiting for it to announce itself on the network, UDP port \(String(Status.discoveryPort)).")
            case .retrying(let reason): LoggerNote("\(reason) Trying again.", kind: .warning)
            case .off, .connecting: EmptyView()
            }
        }
        .help([reading.host, reading.version.nonBlank.map { "firmware \($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

private enum DeviceFormat {
    static func watts(_ w: Double) -> String { w >= 1 ? "\(Int(w.rounded())) W" : "—" }
    static func swr(_ s: Double?) -> String { s.map { $0 < 99 ? String(format: "%.1f", $0) : "—" } ?? "—" }
    static func degrees(_ d: Double?) -> String { d.map { "\(Int(Heading.normalized($0).rounded()) % 360)°" } ?? "—" }
    static func mhz(_ hz: Double) -> String { String(format: "%.4f", hz / 1_000_000) }
    static func time(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Rotator

private struct RotatorCard: View {
    let model: DevicesModel
    let status: RotatorStatus
    let presets: [LoggerSettings.Rotator.Preset]
    let focusedCall: String?
    let focusedBearing: Double?
    @State private var typed = ""
    @State private var path = BeamPath.short

    private var typedHeading: Double? {
        Double(typed.trimmed.replacingOccurrences(of: ",", with: ".")).flatMap { (0...360).contains($0) ? $0 : nil }
    }

    var body: some View {
        let beam = focusedBearing.map { path.heading(short: $0) }
        LoggerCard("Rotator", icon: "safari.fill", tint: LoggerStyle.blue) {
            DeviceLinkPill(link: status.link)
        } content: {
            HStack(alignment: .top, spacing: 16) {
                CompassDial(heading: status.heading, target: status.target, beam: beam)
                    .frame(width: 176, height: 176)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        if let target = status.target {
                            LoggerPill("Turning to \(DeviceFormat.degrees(target))", color: LoggerStyle.orange)
                        } else if status.isMoving {
                            LoggerPill("Turning", color: LoggerStyle.orange)
                        }
                        Spacer(minLength: 0)
                        Button { model.stopRotator() } label: { Label("Stop", systemImage: "stop.fill") }
                            .buttonStyle(.loggerBold(LoggerStyle.red))
                            .help("Stop the antenna where it is")
                    }
                    FlowLayout {
                        ForEach(presets.indices, id: \.self) { i in
                            let p = presets[i], azimuth = Double(p.azimuth)
                            LoggerChip(p.name, isOn: status.heading.map { Heading.difference($0, azimuth) < 5 } ?? false) {
                                model.turn(to: azimuth)
                            }
                            .help("Turn to \(p.azimuth)°")
                        }
                    }
                    HStack {
                        LoggerField("Heading", text: $typed, prompt: "0–360")
                            .onSubmit(turnToTyped)
                            .frame(maxWidth: 110)
                        Button("Turn", action: turnToTyped)
                            .buttonStyle(.loggerPlain)
                            .disabled(typedHeading == nil)
                    }
                    if let beam {
                        FlowLayout {
                            Button("Turn to \(focusedCall ?? "station") · \(DeviceFormat.degrees(beam))") { model.turn(to: beam) }
                                .buttonStyle(.loggerBold(LoggerStyle.green))
                                .help("Turn to the beam heading of the station in focus")
                            LoggerChip("Long path", isOn: path == .long, color: LoggerStyle.purple) {
                                path = path == .long ? .short : .long
                            }
                        }
                    }
                }
                .disabled(status.link != .connected)
            }
            if case .retrying(let reason) = status.link {
                LoggerNote("\(reason) Trying again.", kind: .warning)
            }
        }
    }

    private func turnToTyped() {
        if let heading = typedHeading { model.turn(to: heading) }
    }
}

/// North up: the antenna's heading as a needle, where it is going dashed, and the station's beam
/// as a mark on the rim.
private struct CompassDial: View {
    let heading: Double?
    let target: Double?
    let beam: Double?

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 2
            func point(_ degrees: Double, _ part: Double) -> CGPoint {
                let a = degrees * .pi / 180
                return CGPoint(x: centre.x + radius * part * sin(a), y: centre.y - radius * part * cos(a))
            }
            func lines(_ points: CGPoint...) -> Path { Path { $0.addLines(points) } }

            let face = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
            context.fill(face, with: .color(LoggerStyle.field))
            context.stroke(face, with: .color(LoggerStyle.line), lineWidth: 1.5)
            for degrees in stride(from: 0.0, to: 360, by: 10) {
                let major = degrees.truncatingRemainder(dividingBy: 30) == 0
                context.stroke(lines(point(degrees, major ? 0.88 : 0.93), point(degrees, 0.98)),
                               with: .color(LoggerStyle.secondary.opacity(major ? 0.9 : 0.45)), lineWidth: major ? 2 : 1)
            }
            if let beam {
                context.fill(lines(point(beam, 0.84), point(beam - 6, 1), point(beam + 6, 1)), with: .color(LoggerStyle.green))
            }
            if let target {
                context.stroke(lines(point(target, 0.36), point(target, 0.95)), with: .color(LoggerStyle.orange),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [4, 6]))
            }
            if let heading {
                context.fill(lines(point(heading, 0.92), point(heading - 12, 0.36), point(heading + 12, 0.36)), with: .color(LoggerStyle.blue))
            }
            for (name, degrees) in [("N", 0.0), ("E", 90), ("S", 180), ("W", 270)] {
                context.draw(Text(name).font(LoggerStyle.text(14, .heavy)).foregroundStyle(name == "N" ? LoggerStyle.red : LoggerStyle.ink),
                             at: point(degrees, 0.74))
            }
            context.draw(Text(DeviceFormat.degrees(heading)).font(LoggerStyle.text(22, .heavy)).foregroundStyle(LoggerStyle.ink), at: centre)
        }
        .accessibilityElement()
        .accessibilityLabel("Antenna heading")
        .accessibilityValue(DeviceFormat.degrees(heading))
    }
}

// MARK: - 4O3A

private struct AntennaGeniusCard: View {
    let model: DevicesModel
    let reading: GeniusReading<AntennaGeniusStatus>

    var body: some View {
        let s = reading.status
        GeniusCard(title: "Antenna Genius", icon: "antenna.radiowaves.left.and.right", tint: LoggerStyle.green, reading: reading) {
            HStack(spacing: 24) {
                ForEach([1, 2], id: \.self) { port in
                    LoggerStat("Radio \(port == 1 ? "A" : "B")", s.bandName(port: port) ?? "—")
                    if s.ports[port]?.isTransmitting == true { LoggerPill("TX", color: LoggerStyle.red) }
                    if s.ports[port]?.isInhibited == true { LoggerPill("Inhibited", color: LoggerStyle.orange) }
                }
            }
            if s.antennas.isEmpty { LoggerNote("It has no antennas set up.") }
            ForEach(s.antennas) { antenna in
                HStack {
                    chip("A", 1, antenna)
                    Text(antenna.name).font(LoggerStyle.text(14, .bold)).lineLimit(1)
                    Spacer(minLength: 8)
                    chip("B", 2, antenna)
                }
            }
        }
    }

    private func chip(_ title: String, _ port: Int, _ antenna: AntennaGeniusStatus.Antenna) -> some View {
        let p = reading.status.ports[port]
        let selected = p?.rxAntenna == antenna.id || p?.txAntenna == antenna.id
        let onAir = p?.isTransmitting == true && p?.txAntenna == antenna.id
        return LoggerChip(title, isOn: selected, color: onAir ? LoggerStyle.red : port == 1 ? LoggerStyle.blue : LoggerStyle.green) {
            model.select(antenna: antenna.id, port: port)
        }
        .help("Use \(antenna.name) for radio \(title)")
    }
}

private struct TunerGeniusCard: View {
    let model: DevicesModel
    let reading: GeniusReading<TunerGeniusStatus>

    var body: some View {
        let s = reading.status
        GeniusCard(title: "Tuner Genius XL", icon: "slider.horizontal.3", tint: LoggerStyle.purple, reading: reading) {
            HStack(spacing: 24) {
                LoggerStat("Forward", DeviceFormat.watts(s.forwardWatts))
                LoggerStat("SWR", DeviceFormat.swr(s.forwardWatts >= 1 ? s.swr : nil))
                LoggerStat("C1 · L · C2", "\(s.inputCapacitor) · \(s.inductor) · \(s.outputCapacitor)")
            }
            FlowLayout {
                LoggerChip(s.isOperating ? "Operate" : "Standby", isOn: s.isOperating, color: LoggerStyle.green) {
                    model.setTuner(operating: !s.isOperating)
                }
                .help(s.isOperating ? "Put the tuner in standby" : "Put the tuner in operate")
                LoggerChip(s.isBypassed ? "Bypassed" : "In line", isOn: s.isBypassed, color: LoggerStyle.orange) {
                    model.setTuner(bypassed: !s.isBypassed)
                }
                .help(s.isBypassed ? "Put the tuner back in line" : "Bypass the tuner")
                Button(s.isTuning ? "Tuning…" : "Tune") { model.autotune() }
                    .buttonStyle(.loggerBold(LoggerStyle.purple))
                    .disabled(s.isTuning || !s.isOperating)
                    .help("Start a tuning cycle. This may key the radio.")
            }
            radio("Radio A", 1, s.radioA)
            if s.radioB.isPresent { radio("Radio B", 2, s.radioB) }
        }
    }

    private func radio(_ title: String, _ number: Int, _ r: TunerGeniusStatus.Radio) -> some View {
        HStack {
            if reading.status.radioB.isPresent {
                LoggerChip(title, isOn: reading.status.activeRadio == number) { model.activate(radio: number) }
                    .help("Give the tuner to \(title)")
            } else {
                Text(title).font(LoggerStyle.text(13, .bold))
            }
            Text([r.band, r.mhz > 0 ? String(format: "%.3f MHz", r.mhz) : nil].compactMap { $0 }.joined(separator: " · ").nonBlank ?? "—")
                .font(LoggerStyle.text(13, .semibold)).monospacedDigit()
            if r.isTransmitting { LoggerPill("TX", color: LoggerStyle.red) }
        }
    }
}

private struct PowerGeniusCard: View {
    let model: DevicesModel
    let reading: GeniusReading<PowerGeniusStatus>

    var body: some View {
        let s = reading.status
        GeniusCard(title: "Power Genius XL", icon: "bolt.fill", tint: LoggerStyle.orange, reading: reading, nickname: s.nickname) {
            HStack {
                LoggerPill(s.isFaulted ? "Fault" : s.isTransmitting ? "Transmitting" : s.isOperating ? "Operate" : "Standby",
                           color: s.isFaulted || s.isTransmitting ? LoggerStyle.red : s.isOperating ? LoggerStyle.green : LoggerStyle.gray)
                if s.highSwr { LoggerPill("High SWR", color: LoggerStyle.red) }
                if s.overTemperature { LoggerPill("Too hot", color: LoggerStyle.red) }
                if s.overCurrent { LoggerPill("Too much current", color: LoggerStyle.red) }
                Spacer(minLength: 0)
                if s.isOperating {
                    Button("Standby") { model.setAmplifier(operating: false) }
                        .buttonStyle(.loggerPlain)
                        .help("Take the amplifier out of line")
                } else {
                    Button("Operate") { model.setAmplifier(operating: true) }
                        .buttonStyle(.loggerBold(LoggerStyle.orange))
                        .help("Put the amplifier in line: your next transmission is amplified")
                }
            }
            HStack(spacing: 24) {
                LoggerStat("Forward", DeviceFormat.watts(s.forwardWatts))
                LoggerStat("SWR", DeviceFormat.swr(s.swr))
                LoggerStat("Current", String(format: "%.1f A", s.drainAmps))
                LoggerStat("Temperature", String(format: "%.0f °C", s.temperature))
            }
            let facts = [s.band, s.biasA.nonBlank.map { "side A class \($0)" }, s.biasB.nonBlank.map { "side B class \($0)" }].compactMap { $0 }
            if !facts.isEmpty { LoggerNote(facts.joined(separator: " · ")) }
        }
    }
}

// MARK: - Satellites

private struct SatelliteCard: View {
    let model: DevicesModel
    let state: SatState
    let settings: LoggerSettings.Sat
    let inMiles: Bool

    var body: some View {
        LoggerCard("Satellites", icon: "globe.americas.fill", tint: LoggerStyle.gold, detail: state.isActive ? state.satellite : nil) {
            if state.isActive { phase }
            LoggerChip(state.isActive ? "Active" : "Activate", isOn: state.isActive, color: LoggerStyle.green) {
                model.setSatellite(active: !state.isActive)
            }
            .help(state.isActive ? "Stop following the controller and free its ports" : "Follow the S.A.T. controller and log its contacts")
        } content: {
            ForEach(state.problems.sorted { $0.key < $1.key }, id: \.key) { LoggerNote($0.value, kind: .problem) }
            if !state.isActive, settings.controllerIp.nonBlank == nil {
                LoggerNote("Enter the controller's address in \(SettingsCatalog.isOne ? "Settings" : "the logger's settings") to follow its passes.", kind: .warning)
            }
            if state.isActive {
                if let track = state.track { live(track) }
                if let name = state.transponder { transponder(name) }
                contacts
                if let last = state.events.last { LoggerNote("\(UtcTime.hhmm(last.time)) UTC  \(last.text)") }
            } else {
                LoggerNote(settings.autoActivate ? "Starts by itself \(settings.autoActivateLeadSeconds) s before a pass." : "Activate it to follow a pass and log its contacts.")
            }
            if let host = settings.controllerIp.nonBlank, let page = URL(string: "http://\(host)/") {
                Link("Open the controller's own page", destination: page).font(LoggerStyle.text(12, .bold))
            }
        }
    }

    @ViewBuilder private var phase: some View {
        switch state.phase {
        case .idle: LoggerPill("Idle", color: LoggerStyle.gray)
        case .tracking: LoggerPill("Waiting for AOS", color: LoggerStyle.blue)
        case .inPass: LoggerPill("In pass", color: LoggerStyle.green)
        case .passOver: LoggerPill("Pass over", color: LoggerStyle.orange)
        }
    }

    @ViewBuilder private func live(_ t: SatTrack) -> some View {
        HStack(spacing: 24) {
            LoggerStat("Azimuth", DeviceFormat.degrees(t.azimuth))
            LoggerStat("Elevation", t.elevation.map { String(format: "%.1f°", $0) } ?? "—")
            LoggerStat("Highest", state.maxElevation.map { String(format: "%.1f°", $0) } ?? "—")
            if let s = t.secondsToAos, s > 0 {
                LoggerStat("AOS in", DeviceFormat.time(s))
            } else if let s = t.secondsToLos, s > 0 {
                LoggerStat("LOS in", DeviceFormat.time(s))
            }
        }
        let facts: [(String, String?)] = [
            ("Range", t.rangeKm.map(distance)),
            ("Altitude", (t.altitudeKm ?? state.subpoint?.altitudeKm).map(distance)),
            ("Seen within", state.footprintRadiusKm.map(distance)),
            ("Over", place(t)),
            ("Antenna", t.antennaAzimuth.map { "\(DeviceFormat.degrees($0)) / \(DeviceFormat.degrees(t.antennaElevation))" }),
            ("Rises / sets", state.aosAzimuth.map { "\(DeviceFormat.degrees($0)) / \(DeviceFormat.degrees(state.losAzimuth))" }),
            ("Signal", t.signalDbm.map { String(format: "%.0f dBm", $0) }),
        ]
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 20, alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(facts.filter { $0.1 != nil }, id: \.0) { name, value in
                HStack {
                    Text(name).foregroundStyle(LoggerStyle.secondary)
                    Spacer(minLength: 8)
                    Text(value ?? "").fontWeight(.bold).monospacedDigit()
                }
                .font(LoggerStyle.text(12, .semibold))
            }
        }
    }

    private func transponder(_ name: String) -> some View {
        let doppler = state.track?.active(named: name)
        return LoggerFieldBox(label: "Transponder") {
            Text(name).font(LoggerStyle.text(14, .bold)).lineLimit(1)
            leg("arrow.up", state.liveUplinkHz ?? state.uplinkHz, state.uplinkMode, doppler?.dopplerUp)
            leg("arrow.down", state.liveDownlinkHz ?? state.downlinkHz, state.downlinkMode, doppler?.dopplerDown)
        }
    }

    @ViewBuilder private func leg(_ icon: String, _ hz: Double?, _ mode: String?, _ doppler: Double?) -> some View {
        if let hz {
            Label {
                Text(["\(DeviceFormat.mhz(hz)) MHz", mode, doppler.map { String(format: "Doppler %+.0f Hz", $0) }].compactMap { $0 }.joined(separator: "  "))
                    .monospacedDigit()
            } icon: { Image(systemName: icon) }
            .font(LoggerStyle.text(12, .semibold))
            .lineLimit(1)
        }
    }

    @ViewBuilder private var contacts: some View {
        if state.contacts.isEmpty {
            LoggerNote("No contacts this pass.")
        } else {
            Text("Contacts this pass: \(state.contacts.count)").font(LoggerStyle.text(12, .bold))
            // The newest first; the log has them all.
            ForEach(state.contacts.indices.reversed().prefix(5), id: \.self) { i in
                let c = state.contacts[i]
                Text("\(Text(c.callsign).fontWeight(.heavy))  \(c.grid)  \(c.mode)").font(LoggerStyle.text(12))
            }
        }
    }

    private func distance(_ km: Double) -> String {
        let miles = "\(Int((km * 0.621371).rounded()).formatted()) mi", metric = "\(Int(km.rounded()).formatted()) km"
        return inMiles ? "\(miles) · \(metric)" : "\(metric) · \(miles)"
    }

    private func place(_ t: SatTrack) -> String? {
        guard let lat = t.latitude ?? state.subpoint?.latitude, let lon = t.longitude ?? state.subpoint?.longitude else { return nil }
        return String(format: "%.1f°%@ %.1f°%@", abs(lat), lat >= 0 ? "N" : "S", abs(lon), lon >= 0 ? "E" : "W")
    }
}
