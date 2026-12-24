import AppKit
import SwiftUI

/// One row of the radio list (`hw.radios`): a saved rig, the remembered radio or one that
/// answered a Discover.
struct RadioRow: Equatable, Identifiable {
    var ip = ""
    var mac = ""
    var board = ""
    var firmware = ""
    var protocolVersion = 1
    var busy = false
    var connected = false
    var activeRig = false

    var id: String { mac.isEmpty ? ip : mac }

    init(ip: String = "", mac: String = "", board: String = "", firmware: String = "", protocolVersion: Int = 1,
         busy: Bool = false, connected: Bool = false, activeRig: Bool = false) {
        self.ip = ip; self.mac = mac; self.board = board; self.firmware = firmware
        self.protocolVersion = protocolVersion; self.busy = busy; self.connected = connected
        self.activeRig = activeRig
    }

    init(_ v: SettingValue) {
        ip = v["ip"]?.stringValue ?? ""
        mac = v["mac"]?.stringValue ?? ""
        board = v["board"]?.stringValue ?? ""
        firmware = v["firmware"]?.stringValue ?? ""
        protocolVersion = v["protocol"]?.intValue ?? 1
        busy = v["busy"]?.boolValue ?? false
        connected = v["connected"]?.boolValue ?? false
        activeRig = v["activeRig"]?.boolValue ?? false
    }

    /// "HermesLite · gw v73.2, 4 rx · BUSY".
    var detail: String {
        var parts = [board.isEmpty ? "radio" : board, firmware]
        if busy { parts.append("BUSY") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Settings → Hardware, natively (SettingsDialog::buildHardwareTab): the radio list and
/// connection, the operator's location, the band plan region and segment colours, the transmit
/// safety timeout and PTT sources, the IQ sample rate and receive around transmit, and diagnostics. The sample rate
/// was the Rate box on the Qt console's Mode / Filter panel.
///
/// Nothing here keys the radio. Opening a radio starts receive only, and the PA enable stays
/// on the console's TX deck (shown here, not switched). Turning off the TX timeout and turning
/// on the hardware PTT input both ask first. Left out on the Mac: the USB tuning knob, the
/// Performance group and the startup .exe slots (Windows only; the Apps page's auto-start
/// covers startup apps), the Protocol 2 hardware profile and bench TX arm, memory on the
/// Tuning panel and the 1750 Hz burst (the Metal console
/// doesn't show them), and the classic "Restart now" on a
/// rig switch: the switch takes effect at the next launch.
struct HardwareSettingsPane: View {
    /// The page's cards, for an app that puts them on different pages.
    enum Part: CaseIterable { case radio, station, bandPlan, transmit, receive, diagnostics }

    @Bindable var store: SettingsStore
    var parts = Set(Part.allCases)
    /// Whether the band plan has the region and country too.
    var showsRegion = true
    @State private var selectedIp: String?
    @State private var manualIp = ""
    @State private var statusLine: String?
    @State private var location = Coordinates()
    @State private var locationNote: String?

    nonisolated static let regions: [(value: String, title: String)] = [
        ("US", "US / IARU Region 2"), ("IARU_R1", "IARU Region 1 (EU / Africa)"),
        ("IARU_R3", "IARU Region 3 (Asia-Pacific)"), ("NONE", "None"),
    ]
    nonisolated static let countries: [(value: String, title: String)] = [
        ("AUTO", "Auto (use region)"), ("UK", "United Kingdom"), ("CA", "Canada"),
    ]

    /// The IQ sample rates the radio streams at. 48 kHz is left out, as on the Qt console: it
    /// breaks the HL2's EP2 cadence. Protocol 1 runs every receiver at this one wire rate.
    nonisolated static let sampleRates: [(value: Int, title: String)] = [
        (96_000, "96 kHz"), (192_000, "192 kHz"), (384_000, "384 kHz"),
    ]

    /// The menu's selection for a stored rate: a rate the menu doesn't offer shows as 192 kHz,
    /// as the Qt Rate box did.
    nonisolated static func sampleRateSelection(_ hz: Int) -> Int {
        sampleRates.contains { $0.value == hz } ? hz : 192_000
    }

    /// The connection line under the Radio card's title.
    nonisolated static func connectionText(state: String, ip: String) -> String {
        switch state {
        case "p1": "Connected to \(ip)"
        case "p2": "Connected to \(ip) (Protocol 2, receive)"
        case "opening": "Opening \(ip)… Close cancels it."
        default: "Not connected"
        }
    }

    /// The scan line: what Discover found, or that it is still looking.
    nonisolated static func scanText(scanning: Bool, lastCount: Int) -> String? {
        if scanning { return "Scanning…" }
        guard lastCount >= 0 else { return nil }
        return lastCount == 1 ? "Scan complete: 1 radio found." : "Scan complete: \(lastCount) radios found."
    }

    /// What to tell the operator about an `hw.open` result. Nil for "opening" and "otherRig",
    /// which the page handles itself.
    nonisolated static func openMessage(_ code: String) -> (text: String, alert: Bool)? {
        switch code {
        case "opening", "otherRig": nil
        case "busy": ("A radio is already open. Close it first, then open the other one.", false)
        case "p1Anan": ("Lyra doesn't drive a classic ANAN or Hermes over Protocol 1, which would use the Hermes Lite wire layout. Open its Protocol 2 row instead.", true)
        case "noP2": ("Protocol 2 isn't available in this build.", true)
        default: ("That radio isn't in the list any more. Discover again.", false)
        }
    }

    /// What to tell the operator about an `hw.switchRig` result.
    nonisolated static func switchMessage(_ code: String, label: String) -> (text: String, warning: Bool) {
        switch code {
        case "ok": ("\(label) is now the active rig. Quit and reopen Lyra to load its settings and connect to it.", false)
        case "transmitting": ("Lyra can't switch rigs while transmitting. Unkey first.", true)
        case "unknownTx": ("Lyra can't read this radio's transmit state, so it won't switch rigs.", true)
        case "desk": ("Detach the remote desk before switching rigs on this computer.", true)
        default: ("That rig isn't saved any more.", true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if parts.contains(.radio) { radioCard }
            if parts.contains(.station) { stationCard }
            if parts.contains(.bandPlan) { bandPlanCard }
            if parts.contains(.transmit) { transmitCard }
            if parts.contains(.receive) { receiveCard }
            if parts.contains(.diagnostics) { diagnosticsCard }
        }
    }

    // MARK: - Radio

    private var radioCard: some View {
        let status = store.read("hw.status") ?? .map([:])
        let state = status["state"]?.stringValue ?? "off"
        let ip = status["ip"]?.stringValue ?? ""
        let scanning = status["scanning"]?.boolValue ?? false
        let lastCount = status["lastCount"]?.intValue ?? -1
        let canDiscover = status["canDiscover"]?.boolValue ?? false
        let rows = store.list("hw.radios").map(RadioRow.init)
        let selected = rows.first { $0.ip == selectedIp }
        let open = state != "off"
        return SettingsCard("Radio", subtitle: Self.connectionText(state: state, ip: ip)) {
            radioList(rows)
            if let line = statusLine ?? Self.scanText(scanning: scanning, lastCount: lastCount) {
                SettingsNote(line, tone: LyraDS.Palette.chipText)
            }
            HStack(spacing: 8) {
                Button("Discover") { statusLine = nil; store.perform("hw.discover") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .disabled(!canDiscover || scanning)
                    .help("Scan the network for radios. Radios answer even while another program is using them.")
                Button("Open") { if let selected { openRadio(selected) } }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .disabled(selected == nil || open)
                    .help(open ? "A radio is already open. Close it first." : "Open the selected radio (receive only).")
                Button("Close") { statusLine = nil; store.perform("hw.close") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .disabled(!open)
                Button("Remove") { if let selected { remove(selected) } }
                    .buttonStyle(ConsoleChipButtonStyle(.warn))
                    .disabled(selected == nil)
                    .help("Forget the selected radio, so it isn't listed or connected at launch. Doesn't close a connection.")
                Spacer()
            }
            HStack(spacing: 8) {
                SettingsTextField("Add by IP", text: $manualIp, placeholder: "Add by IP, e.g. 192.168.1.50", width: 220)
                Button("Add") { addByIp() }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .disabled(manualIp.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("For a radio Discover can't reach: a fixed address, another subnet, or broadcasts blocked.")
                Spacer()
            }
            SettingsCheck("Connect to the radio when Lyra opens", isOn: store.boolBinding("autoStartOnLaunch"))
                .help("Off: Lyra opens disconnected until you connect from the console or here.")
        }
    }

    private func radioList(_ rows: [RadioRow]) -> some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                Text("No radios yet. Click Discover, or add one by IP.")
                    .font(.system(size: 12))
                    .foregroundStyle(LyraDS.Palette.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            ForEach(rows) { row in
                radioRowView(row)
                if row.id != rows.last?.id { Divider().overlay(LyraDS.Palette.chipBorder) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(LyraDS.Palette.chipFill))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(LyraDS.Palette.chipBorder))
    }

    private func radioRowView(_ row: RadioRow) -> some View {
        let isSelected = row.ip == selectedIp
        return HStack(spacing: 10) {
            Circle()
                .fill(row.connected ? LyraDS.Palette.green : LyraDS.Palette.textDim)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.ip)
                    .font(.system(size: 12, weight: row.connected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(row.connected ? LyraDS.Palette.green : LyraDS.Palette.textPrimary)
                Text(row.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(LyraDS.Palette.textMuted)
            }
            Spacer()
            if row.activeRig {
                Text("ACTIVE RIG")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LyraDS.Palette.cyan)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? LyraDS.Palette.cyan.opacity(0.10) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { selectedIp = row.ip; openRadio(row) }
        .onTapGesture { selectedIp = row.ip; statusLine = nil }
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func openRadio(_ row: RadioRow) {
        let r = store.perform("hw.open", .string(row.ip)) ?? .map([:])
        let code = r["result"]?.stringValue ?? ""
        if code == "otherRig" {
            switchRig(r["rigId"]?.stringValue ?? "", label: r["label"]?.stringValue ?? row.ip)
            return
        }
        if code == "opening" { statusLine = "Opening \(row.ip)…"; return }
        guard let msg = Self.openMessage(code) else { return }
        statusLine = msg.text
        if msg.alert { SettingsDialogs.notify("Can't open this radio", msg.text, warning: true) }
    }

    private func switchRig(_ rigId: String, label: String) {
        guard SettingsDialogs.confirm(
            "Switch to \"\(label)\"?",
            "This radio has its own saved settings. Lyra loads a rig's settings when it starts, so the switch takes effect the next time you open Lyra.",
            button: "Switch at next launch") else {
            statusLine = nil
            return
        }
        let code = store.perform("hw.switchRig", .string(rigId))?["result"]?.stringValue ?? ""
        let msg = Self.switchMessage(code, label: label)
        statusLine = msg.text
        SettingsDialogs.notify(code == "ok" ? "Rig switched" : "Rig not switched", msg.text, warning: msg.warning)
    }

    private func remove(_ row: RadioRow) {
        guard SettingsDialogs.confirm(
            "Remove \(row.ip)?",
            "Lyra forgets this radio and won't connect to it at launch. The settings saved for it are kept.",
            button: "Remove", destructive: true) else { return }
        let code = store.perform("hw.remove", .map(["ip": .string(row.ip), "mac": .string(row.mac)]))?["result"]?
            .stringValue ?? ""
        if code == "activeRig" {
            statusLine = "\(row.ip) is the active rig's radio, so it stays. Switch to another rig first."
        } else {
            statusLine = "Removed \(row.ip)."
            selectedIp = nil
        }
    }

    private func addByIp() {
        let ip = manualIp.trimmingCharacters(in: .whitespaces)
        let code = store.perform("hw.addByIp", .string(ip))?["result"]?.stringValue ?? ""
        if code == "ok" {
            selectedIp = ip
            manualIp = ""
            statusLine = "Added \(ip). Probing it for radio details; select it and click Open to connect."
        } else {
            statusLine = "Enter a valid IPv4 address, e.g. 192.168.1.50."
        }
    }

    // MARK: - Station and band plan

    private var stationCard: some View {
        let computed = store.page("hw.location", .string("")).stringValue ?? ""
        return SettingsCard(SettingsCatalog.isOne ? "Your station" : "Operator / Station", subtitle: SettingsCatalog.isOne
            ? "Used by your log, spots, weather alerts and band conditions" : "Your location drives the weather alerts and the solar panel") {
            SettingsRow("Callsign", help: "Used by TCI and logging.") {
                SettingsTextField("Callsign", text: store.stringBinding("callsign"), placeholder: "e.g. N8SDR", width: 140,
                                  transform: { $0.trimmingCharacters(in: .whitespaces).uppercased() })
            }
            SettingsRow("Grid square", help: "Used when valid; the manual latitude and longitude are the fallback.") {
                SettingsTextField("Grid square", text: store.stringBinding("gridSquare"), placeholder: "e.g. EN82", width: 140)
            }
            SettingsRow("Location in use") {
                Text(computed.isEmpty ? "Not set" : computed)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(LyraDS.Palette.chipText)
            }
            SettingsRow("Manual latitude (°)", help: "North is positive. Clear both to remove the fallback.") {
                SettingsTextField("Manual latitude", text: draftBinding(\.lat), placeholder: "e.g. 41.5", width: 140)
            }
            SettingsRow("Manual longitude (°)", help: "East is positive, so the Americas are negative.") {
                SettingsTextField("Manual longitude", text: draftBinding(\.lon), placeholder: "e.g. -83.6", width: 140)
            }
            if let locationNote { SettingsNote(locationNote, tone: LyraDS.Palette.yellow) }
        }
        .onAppear {
            location = Coordinates(lat: store.page("hw.manualLat", .string("")).stringValue ?? "",
                                   lon: store.page("hw.manualLon", .string("")).stringValue ?? "")
        }
    }

    /// The typed manual latitude and longitude. They're stored as a pair, so the first half
    /// waits here until the second is typed.
    struct Coordinates: Equatable {
        var lat = ""
        var lon = ""
    }

    /// What the pair as typed means: nil to store it, else the note to show.
    nonisolated static func coordinateProblem(_ c: Coordinates) -> String? {
        let lat = c.lat.trimmingCharacters(in: .whitespaces), lon = c.lon.trimmingCharacters(in: .whitespaces)
        if lat.isEmpty && lon.isEmpty { return nil }
        if lat.isEmpty || lon.isEmpty { return "Enter both a latitude and a longitude." }
        guard let la = Double(lat), let lo = Double(lon), (-90...90).contains(la), (-180...180).contains(lo) else {
            return "Latitude runs from -90 to 90 and longitude from -180 to 180, in decimal degrees."
        }
        return nil
    }

    private func draftBinding(_ field: WritableKeyPath<Coordinates, String>) -> Binding<String> {
        Binding(
            get: { location[keyPath: field] },
            set: { text in
                location[keyPath: field] = text
                locationNote = Self.coordinateProblem(location)
                guard locationNote == nil else { return }
                store.perform("hw.setManualLocation", .map(["lat": .string(location.lat), "lon": .string(location.lon)]))
            })
    }

    private var bandPlanCard: some View {
        SettingsCard("Band plan", subtitle: "The panadapter's band-plan overlay and the transmit warning") {
            if showsRegion {
            SettingsRow("Region", help: "Sub-band segments, landmarks and out-of-band advice follow it, as do the CB click-tune modes.") {
                SettingsMenuPicker("Region", selection: store.stringBinding("bandPlanRegion"), options: Self.regions)
            }
            SettingsRow("Country", help: "Refines the region where a country's allocation differs (currently 60 m for the UK and Canada).") {
                SettingsMenuPicker("Country", selection: store.stringBinding("bandPlanCountry"), options: Self.countries)
            }
            }
            SettingsCheck("Sub-band segments", isOn: store.boolBinding("bandPlanSegments"))
            SettingsCheck("Digital landmarks (FT8 / FT4 / WSPR / PSK)", isOn: store.boolBinding("bandPlanLandmarks"))
            SettingsCheck("NCDXF beacon markers", isOn: store.boolBinding("bandPlanBeacons"))
            SettingsCheck("Band-edge lines", isOn: store.boolBinding("bandPlanEdges"))
                .help("A red dashed line at each edge of an amateur band in view.")
            SettingsCheck("US licence-class phone edges", isOn: store.boolBinding("bandPlanClassEdges"))
                .help("Amber dashed lines where Extra, Advanced, General and Technician phone privileges begin. US region only; a reference, not a limit Lyra enforces.")
                .disabled(store.string("bandPlanRegion") != "US")
            SettingsCheck("11 m / CB band chip and channel markers", isOn: store.boolBinding("cbBandEnabled"))
                .help("Adds a CB chip to the Band panel and Ch1 to Ch40 ticks to the spectrum. The transmit out-of-band warning skips the CB band while this is on.")
            SettingsCheck("Warn on transmit out of band", isOn: store.boolBinding("bandPlanTxWarn"))
                .help("At key-down, warns when the whole occupied bandwidth (mode and TX filter, VFO B when split) falls outside your region's amateur band, or a transverter slot's RF range. Advisory only: it never inhibits transmit.")
            segmentColours
        }
    }

    /// One of the classic dialog's "Segment colors" swatches. `defaultHex` is Prefs'
    /// default (kBpDefaultColors in src/prefs.cpp); the engine reports its own as
    /// "hw.bandPlanColorDefault.<kind>", which wins.
    struct SegmentColourKind: Identifiable, Equatable {
        let kind: String
        let title: String
        let defaultHex: String
        let console: BandPlanKind
        var id: String { kind }
        var key: String { "hw.bandPlanColor.\(kind)" }
        var defaultKey: String { "hw.bandPlanColorDefault.\(kind)" }
    }

    /// The kinds the classic dialog has a swatch for, in its order. MIX (the CB strip) and BC
    /// keep their defaults there, so they have none here either.
    nonisolated static let segmentColourKinds: [SegmentColourKind] = [
        .init(kind: "CW", title: "CW segments", defaultHex: "#3c5a9c", console: .cw),
        .init(kind: "DIG", title: "Digital segments", defaultHex: "#9c3c9c", console: .digital),
        .init(kind: "SSB", title: "Phone segments", defaultHex: "#3c9c6a", console: .phone),
        .init(kind: "FM", title: "FM segments", defaultHex: "#c47a2a", console: .fm),
    ]

    /// Prefs keeps a colour only while it differs from the default (compared without case).
    nonisolated static func isCustomColour(_ hex: String, default defaultHex: String) -> Bool {
        !hex.isEmpty && hex.caseInsensitiveCompare(defaultHex) != .orderedSame
    }

    private func segmentColourDefault(_ k: SegmentColourKind) -> String {
        store.page(k.defaultKey, .string(k.defaultHex)).stringValue ?? k.defaultHex
    }

    private func segmentColour(_ k: SegmentColourKind) -> String {
        store.page(k.key, .string(k.defaultHex)).stringValue ?? k.defaultHex
    }

    private var segmentColours: some View {
        let anyCustom = Self.segmentColourKinds.contains {
            Self.isCustomColour(segmentColour($0), default: segmentColourDefault($0))
        }
        return VStack(alignment: .leading, spacing: 8) {
            SettingsSubheading("Segment colours")
            ForEach(Self.segmentColourKinds) { k in
                segmentColourRow(k)
            }
            SettingsRow("") {
                Button("Reset to defaults") { store.perform("hw.resetBandPlanColors") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .disabled(!anyCustom)
                    .help("Restore the default segment colours.")
            }
            SettingsNote("Until you pick one, a kind is drawn in the console theme's colour for it.")
        }
    }

    /// The swatch shows what the console draws: the picked colour, or the theme's for the kind.
    private func segmentColourRow(_ k: SegmentColourKind) -> some View {
        let hex = segmentColour(k)
        let custom = Self.isCustomColour(hex, default: segmentColourDefault(k))
        return SettingsRow(k.title, help: "The \(k.kind) sub-band colour on the panadapter's band-plan strip.") {
            HStack(spacing: 8) {
                ColorPicker(k.title, selection: Binding(
                    get: {
                        custom ? (SettingsColor.color(hex: hex) ?? SpectrumOverlays.color(for: k.console))
                               : SpectrumOverlays.color(for: k.console)
                    },
                    set: { store.setPage(k.key, .string(SettingsColor.hex($0))) }), supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 44, height: 22)
                Text(custom ? hex.uppercased() : "Default")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(LyraDS.Palette.textMuted)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(k.title)
            .accessibilityValue(custom ? hex.uppercased() : "Default")
        }
    }

    // MARK: - Transmit

    private var transmitCard: some View {
        let bypass = store.pageBool("hw.txTimeoutBypass", false)
        let pa = store.page("hw.paEnabled", .bool(false)).boolValue ?? false
        let hwPtt = store.boolBinding("hwPttEnabled")
        return SettingsCard("Transmit safety", subtitle: "Set once and leave: timeout, PA status and PTT sources") {
            SettingsRow("TX timeout", help: "Unkeys after this long on the air. 1 to 20 minutes.") {
                SettingsNumberField("TX timeout", value: store.pageInt("hw.txTimeoutMin", 10), range: 1...20, suffix: "min")
                    .disabled(bypass.wrappedValue)
            }
            SettingsCheck("Bypass the TX timeout", isOn: Binding(get: { bypass.wrappedValue }, set: { on in
                if on, !SettingsDialogs.confirm(
                    "Turn off the TX timeout?",
                    "A stuck key would then stay on the air until you unkey. Use this only for long transmissions you watch, such as a slow digital mode.",
                    button: "Turn off timeout", destructive: true) { return }
                bypass.wrappedValue = on
            }))
            SettingsRow("PA", help: "Switch it with the PA chip on the console's TX deck.") {
                Text(pa ? "Enabled: RF reaches the antenna on the next key" : "Disabled")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pa ? LyraDS.Palette.yellow : LyraDS.Palette.chipText)
            }
            SettingsNote("Use a dummy load and a wattmeter for the first session. With the PA on, quit Lyra while keyed once to check the radio's watchdog drops PA current within a few seconds.",
                         tone: LyraDS.Palette.yellow)
            SettingsCheck("I have the PureSignal feedback coupler installed", isOn: store.pageBool("hw.psAttestation", false))
                .help("Ticked for you the first time you switch PureSignal on. Untick it to disable PureSignal on a radio with no coupler.")
            SettingsSubheading("PTT sources")
            SettingsCheck("Hardware PTT input (foot switch / hand mic)", isOn: Binding(get: { hwPtt.wrappedValue }, set: { on in
                if on, !SettingsDialogs.confirm(
                    "Let the radio's PTT input key the transmitter?",
                    "Some Hermes Lite units read the PTT pin as pressed at rest, which keys the radio by itself. Check your unit reads released with nothing plugged in before you turn this on.",
                    button: "Turn on PTT input", destructive: true) { return }
                hwPtt.wrappedValue = on
            }))
            SettingsCheck("Space bar keys PTT", isOn: store.boolBinding("spaceBarPttEnabled"))
                .help("While the console has focus and no text field is being edited. The MOX button, a foot switch and TCI keying aren't affected.")
        }
    }

    private var receiveCard: some View {
        let autoMute = store.pageBool("hw.autoMuteOnTx", true)
        let rate = Binding(get: { Self.sampleRateSelection(store.sampleRate) },
                           set: { hz in if hz != store.sampleRate { store.applySampleRate(hz) } })
        return SettingsCard("Receive", subtitle: "Input, IQ sample rate, around transmit, tuning and Auto-LNA") {
            SettingsRow("Receive input", help: "RF1 is the main antenna. Alt is the separate receive-only port on an HL2 with the I/O board.") {
                SettingsMenuPicker("Receive input", selection: store.pageInt("hw.rxInput", 0),
                                   options: [(value: 0, title: "RF1"), (value: 2, title: "Alt")])
            }
            SettingsRow("IQ sample rate", help: "For the panadapter and the DSP. A higher rate shows a wider span. Every receiver shares this wire rate on Protocol 1.") {
                SettingsMenuPicker("IQ sample rate", selection: rate, options: Self.sampleRates)
            }
            SettingsCheck("Mute receive audio while transmitting", isOn: autoMute)
                .help("Off lets you listen to your own transmission, for ESSB monitoring.")
            SettingsRow("Receive resumes after unkey", help: "Holds receive muted while the transmit tail drains, so there's no thump or echo.") {
                SettingsNumberField("Receive resume delay", value: store.pageInt("hw.rxResumeDelayMs", 50), range: 0...500,
                                    step: 10, suffix: "ms")
            }
            SettingsCheck("Snap wheel tuning to the step grid", isOn: store.boolBinding("vfoStickyWheel"))
                .help("On: the first wheel notch lands on the step grid, then steps (14.228.200 at a 500 Hz step goes to 14.228.500). The wheel over a digit always steps that digit.")
            SettingsCheck("Auto LNA: lower the receive gain when the radio overloads", isOn: store.pageBool("hw.autoLna", false))
            SettingsCheck("Auto-LNA / Auto Step: creep gain back when the band clears", isOn: store.pageBool("hw.autoLnaUndo", true))
            SettingsRow("Hold time", help: "How long the band must stay clear before gain creeps back.") {
                SettingsNumberField("Auto-LNA hold time", value: store.pageInt("hw.autoLnaHoldSec", 4), range: 1...60, suffix: "s")
            }
        }
    }

    private var diagnosticsCard: some View {
        SettingsCard("Diagnostics") {
            SettingsCheck("Verbose debug logging", isOn: store.boolBinding("debugLogging"))
                .help("Capture debug and info messages, not just warnings and errors. Leave off for normal use.")
            HStack {
                Button("Show log in Finder") { showLog() }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                Spacer()
            }
        }
    }

    private func showLog() {
        let dir = store.page("hw.logDir", .string("")).stringValue ?? ""
        guard !dir.isEmpty else { return }
        let file = URL(fileURLWithPath: dir).appendingPathComponent("lyra-log.txt")
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: dir))
        }
    }
}
