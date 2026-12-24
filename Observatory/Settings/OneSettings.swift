import SwiftUI

/// Lyra Glass's Settings: the radio's and the logbook's pages in one window, grouped by what the operator is
/// doing. Lyra Mac Edition keeps `SettingsCatalog.all`, with the logbook's settings in a window of their own.
extension SettingsCatalog {
    private static let one = Locked(false)

    /// Whether the logbook's settings share the Settings window; set once, at launch.
    static var isOne: Bool {
        get { one.withLock { $0 } }
        set { one.withLock { $0 = newValue } }
    }

    static var current: [SettingsCategory] { isOne ? together : all }

    /// What a page is called in this app, for text that sends the operator there.
    static func name(_ id: String) -> String {
        (current.first { $0.id == home(of: id) } ?? all.first { $0.id == id })?.title ?? "Settings"
    }

    /// Where a page of `all` that has no page of its own in `together` went.
    static func home(of id: String) -> String { isOne && id == "apps" ? "network" : id }

    /// How the logbook's messages name one of its settings pages: "Log Settings → AI", or where that is now.
    static func log(_ id: String, was old: String? = nil) -> String {
        isOne ? "Settings → \(name(id))" : old.map { "Log Settings → \($0)" } ?? "Log Settings"
    }

    // The ids are those of `all` where a page has a counterpart there, so links and the remembered page still work.
    // Each page's keywords include what it used to be called.
    static let together: [SettingsCategory] = [
        .init("station", "Call and Location", .myStation, symbol: "person.crop.circle",
              summary: "Your call, grid, region and units, used by the radio and the log",
              keywords: ["callsign", "grid", "name", "town", "latitude", "longitude", "miles", "kilometers", "region", "country", "s-meter report", "log settings"]),
        .init("hardware", "Radio Connection", .myStation, symbol: "cpu",
              summary: "Your radio, its receive input, tuning and overload protection",
              keywords: ["hardware", "connect", "hl2", "discover", "ip", "rig", "auto-lna", "receive input", "rf1", "alt", "sample rate", "debug", "log file", "mute"]),
        .init("devices", "Rotor and Station Gear", .myStation, symbol: "location.north.circle",
              summary: "The antenna rotor, the 4O3A boxes and the satellite controller",
              keywords: ["devices", "rotator", "antenna genius", "tuner genius", "power genius", "sat"]),
        .init("weather", "Weather Alerts", .myStation, symbol: "cloud.bolt",
              summary: "Lightning and wind warnings for your location", keywords: ["lightning", "wx", "wind", "metar"]),

        .init("audio", "Speaker and Sound", .receive, symbol: "speaker.wave.2",
              summary: "Where you hear the radio, the lowest tones, and how long voice keyer recordings run",
              keywords: ["audio", "device", "output", "voice keyer", "filter low"]),
        .init("visuals", "Spectrum and Waterfall", .receive, symbol: "paintpalette",
              summary: "Levels, peaks, smoothing and how fast they draw",
              keywords: ["visuals", "palette", "color", "colour", "graphics", "grid", "fps", "frame rate", "zero beat", "noise floor", "cursor", "spot labels"]),
        .init("bandplan", "Band Plan", .receive, symbol: "ruler",
              summary: "The strip over the spectrum, its markers and the out-of-band warning",
              keywords: ["segments", "beacons", "band edge", "licence", "license", "cb", "11 m", "hardware"]),
        .init("meter", "Meters", .receive, symbol: "gauge.with.needle",
              summary: "What the meters show, and S-meter calibration",
              keywords: ["s-meter", "calibration", "pwr", "swr", "alc", "ballistic", "peak"]),
        .init("dsp", "Filter Sound", .receive, symbol: "waveform.path",
              summary: "Cleanest sound or least delay, for each kind of mode", keywords: ["dsp", "latency", "linear phase"]),
        .init("noise", "Saved Noise Profiles", .receive, symbol: "waveform.badge.minus",
              summary: "Noise you captured for NR-C to remove", keywords: ["nr", "captured"]),
        .init("recording", "Recordings", .receive, symbol: "record.circle",
              summary: "Where recordings go, how long they run, and the ones you have",
              keywords: ["recorder", "mp4", "ffmpeg", "snapshots", "sessions"]),
        .init("calibration", "Frequency Calibration", .receive, symbol: "scope",
              summary: "Make the dial read true against a time station", keywords: ["wwv", "chu", "ppm"]),

        .init("tx", "Microphone and Drive", .transmit, symbol: "mic",
              summary: "Microphone, speech processing, drive, high-SWR protection, AM and FM",
              keywords: ["tx", "transmit", "tune", "inhibit", "swr", "att", "mox", "rf delay", "alc", "leveler", "phrot", "ctcss", "deviation", "digital"]),
        .init("safety", "Transmit Safety", .transmit, symbol: "exclamationmark.shield",
              summary: "The transmit time limit, and what may key the radio",
              keywords: ["timeout", "pa", "ptt", "foot switch", "space bar", "puresignal", "hardware"]),
        .init("vox", "Voice-Activated Transmit", .transmit, symbol: "person.wave.2", summary: "Transmit when you speak (VOX)",
              keywords: ["vox", "anti-vox"]),
        .init("cw", "CW Keyer", .transmit, symbol: "dot.radiowaves.right",
              summary: "Speed, pitch, paddles, break-in and sidetone",
              keywords: ["morse", "wpm", "iambic", "qsk", "winkeyer"]),
        .init("pagain", "Power on Each Band", .transmit, symbol: "bolt",
              summary: "Make watts read true, even out the bands, and cap the power for an amplifier",
              keywords: ["pa gain", "amp", "watts", "full output", "max output", "pwr", "trim", "dummy load", "calibration"]),
        .init("tuner", "Antenna Tuner Memory", .transmit, symbol: "tuningfork",
              summary: "Your manual tuner's settings for each antenna and frequency", keywords: ["atu"]),
        .init("filters", "Filter Board and Relays", .transmit, symbol: "line.3.horizontal.decrease",
              summary: "Which filter or relay switches on for each band",
              keywords: ["filters", "bcd", "oc", "lpf", "j16", "n2adr", "open collector", "io board", "band volts", "transverter", "xvtr", "yaesu"]),
        .init("transverters", "Transverters", .transmit, symbol: "arrow.up.arrow.down",
              summary: "The bands your transverters add, and what the radio may send into them",
              keywords: ["xvtr", "converter", "vhf", "uhf", "2 m", "70 cm", "23 cm", "lo", "oscillator"]),
        .init("profiles", "Saved Radio Setups", .transmit, symbol: "person.crop.rectangle.stack",
              summary: "Save and recall microphone, drive and bandwidth, by hand or by mode", keywords: ["profiles", "recall"]),

        .init("lookup", "Callsign Lookup", .logging, symbol: "person.text.rectangle",
              summary: "Your QRZ and HamQTH logins, and the known-call list",
              keywords: ["callbook", "qrz", "hamqth", "password", "super check partial", "log settings"]),
        .init("qsl", "Uploads and QSLs", .logging, symbol: "checkmark.seal",
              summary: "QRZ Logbook, LoTW, eQSL, Club Log and HRDLog",
              keywords: ["qsl", "tqsl", "password", "api key", "login", "log settings"]),
        .init("spots", "Spots", .logging, symbol: "mappin.and.ellipse",
              summary: "Where spots come from, how they look, and which ones you need",
              keywords: ["cluster", "dx", "spothole", "pota", "hot list", "telnet", "network", "cw skim", "log settings"]),
        .init("wsjtx", "FT8 and Digital Programs", .logging, symbol: "waveform",
              summary: "Contacts and decodes from WSJT-X, JTDX and MSHV, and alerts",
              keywords: ["wsjt-x", "ft4", "decode", "udp", "log settings"]),
        .init("contest", "Contests", .logging, symbol: "flag.checkered",
              summary: "Contests offered, call history and online scores", keywords: ["n1mm", "score"]),
        .init("ai", "DX Coach and AI", .logging, symbol: "sparkles",
              summary: "What the coach lists, and the AI that suggests talk points",
              keywords: ["api key", "model", "talk points", "log settings"]),

        .init("network", "Other Programs", .programs, symbol: "network",
              summary: "Programs that share the radio (TCI), ones Lyra can open, and the QRV board",
              keywords: ["tci", "qrv", "apps", "network", "launch", "port"]),
        .init("mcp", "Control by AI Agents", .programs, symbol: "terminal",
              summary: "Lets Claude Code and other agents work the radio (MCP)",
              keywords: ["mcp", "claude", "agent", "token", "tools", "model context protocol"]),
        .init("backup", "Backups", .programs, symbol: "externaldrive",
              summary: "Your log, and the radio's settings", keywords: ["restore", "export", "import", "snapshot", "live copy", "reset", "log settings"]),
    ]
}

extension EnvironmentValues {
    /// Opens the Settings window at a page of `SettingsCatalog.together`. Nil where the logbook has its own settings.
    @Entry var openSettingsPage: ((String) -> Void)?
}

/// A button to a page of the one Settings window; nothing where there isn't one.
struct SettingsLink: View {
    let title: String
    let page: String
    @Environment(\.openSettingsPage) private var open

    init(_ title: String, _ page: String) { (self.title, self.page) = (title, page) }

    var body: some View {
        if let open { Button(title) { open(page) }.buttonStyle(.loggerPlain) }
    }
}

/// The pages `SettingsCatalog.together` adds or joins; nil leaves a page to the window.
@MainActor
struct OneSettingsPages {
    let store: SettingsStore
    let log: LoggerServices?

    func callAsFunction(_ id: String) -> AnyView? {
        switch id {
        case "station": page { StationSettingsPage(store: store, log: log?.settingsModel) }
        case "hardware": page { HardwareSettingsPane(store: store, parts: [.radio, .receive, .diagnostics]) }
        case "bandplan": page { HardwareSettingsPane(store: store, parts: [.bandPlan], showsRegion: false) }
        case "safety": page { HardwareSettingsPane(store: store, parts: [.transmit]) }
        case "transverters": page { TransverterSettingsPane(store: store) }
        case "weather": page { WeatherSettingsPane(store: store, showsUnit: false) }
        case "network": page {
            NetworkSettingsPane(store: store, parts: [.tci])
            AppsSettingsPane(store: store)
            NetworkSettingsPane(store: store, parts: [.qrv])
        }
        case "spots": page {
            if let log {
                SpotsSettingsCards(model: log.settingsModel)
                SpotSourceCard(rbn: log.rbnSpots, model: log.settingsModel)
            }
            NetworkSettingsPane(store: store, parts: [.feeds])
            NetworkSettingsPane(store: store, parts: [.spots])
        }
        case "backup": page {
            if let log {
                heading("Your log")
                BackupSettingsCards(model: log.settingsModel)
            }
            heading("The radio's settings")
            BackupSettingsPane(store: store)
        }
        case "devices": logPage { DevicesSettingsCards(model: $0.settingsModel) }
        case "lookup": logPage { LoggerSettingsPanelView(model: $0.settingsModel, knownCalls: $0.knownCalls, testLogin: $0.testLogin).callbook }
        case "qsl": logPage { QslSettingsCards(model: $0.settingsModel, qsl: $0.qsl) }
        case "wsjtx": logPage { WsjtxSettingsCards(model: $0.settingsModel) }
        case "contest": logPage { ContestSettingsCard(service: $0.contest) }
        case "ai": logPage {
            DxCoachSettingsCard(settings: $0.settingsModel)
            AiSettingsCards(settings: $0.settingsModel, ai: $0.ai)
        }
        default: nil
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(LoggerStyle.text(16, .heavy)).padding(.top, 6).accessibilityAddTraits(.isHeader)
    }

    private func logPage(@ViewBuilder _ content: (LoggerServices) -> some View) -> AnyView {
        page {
            if let log {
                if let p = log.settingsModel.problem { LoggerNote(p, kind: .problem) }
                content(log)
            } else {
                LoggerNote("The logbook is not open, so its settings can't be changed.", kind: .warning)
            }
        }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 14) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(LoggerStyle.text(13))
            .foregroundStyle(LoggerStyle.ink)
            .tint(LoggerStyle.blue)
            .onAppear { log?.settingsModel.checkSecrets() })
    }
}

/// The operator's details, each asked for once and used by the radio and the log.
struct StationSettingsPage: View {
    @Bindable var store: SettingsStore
    let log: LoggerSettingsModel?

    /// The log's name for a band plan region; nil for "None", which leaves the log's as it is.
    nonisolated static func ituRegion(_ bandPlan: String) -> Int? { ["US": 2, "IARU_R1": 1, "IARU_R3": 3][bandPlan] }

    static func setRegion(_ region: String, _ store: SettingsStore, _ log: LoggerSettingsModel?) {
        store.set("bandPlanRegion", .string(region))
        if let itu = ituRegion(region) { log?.change { $0.station.ituRegion = itu } }
    }

    static func setMiles(_ miles: Bool, _ store: SettingsStore, _ log: LoggerSettingsModel?) {
        store.setPage("qs:wx/distance_unit", .string(miles ? "mi" : "km"))
        log?.change { $0.station.useMiles = miles }
    }

    var body: some View {
        HardwareSettingsPane(store: store, parts: [.station])
        SettingsCard("Region and units") {
            SettingsRow("Region", help: "Band edges, band plan and out-of-band warnings follow it.") {
                SettingsMenuPicker("Region", selection: Binding(get: { store.string("bandPlanRegion") }, set: { Self.setRegion($0, store, log) }),
                                   options: HardwareSettingsPane.regions)
            }
            SettingsRow("Country", help: "Refines the region where a country's allocation differs (currently 60 m for the UK and Canada).") {
                SettingsMenuPicker("Country", selection: store.stringBinding("bandPlanCountry"), options: HardwareSettingsPane.countries)
            }
            SettingsRow("Distances in") {
                LyraSegmentedControl("Distances in", selection: Binding(
                    get: { log?.value.station.useMiles ?? (store.page("qs:wx/distance_unit", .string("mi")).stringValue != "km") },
                    set: { Self.setMiles($0, store, log) }),
                    options: [true, false], title: { $0 ? "Miles" : "Kilometers" }, accent: LyraDS.Palette.cyan)
            }
        }
        if let log {
            SettingsCard("In your log") {
                SettingsRow("Name") { SettingsTextField("Name", text: bind(log, \.station.operatorName)) }
                SettingsRow("Town") { SettingsTextField("Town", text: bind(log, \.station.city)) }
                // Only an operator who already logs under another call or grid sees these.
                if !log.value.station.callsign.isEmpty {
                    SettingsRow("Log under this call", help: "Clear it to use the call above.") {
                        SettingsTextField("Log under this call", text: bind(log, \.station.callsign), width: 140)
                    }
                }
                if !log.value.station.grid.isEmpty {
                    SettingsRow("Log from this grid", help: "Clear it to use the grid above.") {
                        SettingsTextField("Log from this grid", text: bind(log, \.station.grid), width: 140)
                    }
                }
                SettingsCheck("Fill in the received report from the S-meter", isOn: bind(log, \.entry.autoReport))
            }
        }
    }

    private func bind<T>(_ log: LoggerSettingsModel, _ field: WritableKeyPath<LoggerSettings, T> & Sendable) -> Binding<T> {
        Binding(get: { log.value[keyPath: field] }, set: { new in log.change { $0[keyPath: field] = new } })
    }
}
