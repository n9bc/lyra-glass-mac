import Foundation

/// The sidebar's groups, in the classic dialog's operating-flow order.
enum SettingsGroup: String, CaseIterable, Identifiable, Sendable {
    case myStation = "My Station"
    case station = "Station"
    case receive = "Receive"
    case transmit = "Transmit"
    case integrations = "Integrations"
    case utility = "Utility"
    // The groups only `SettingsCatalog.together` uses.
    case logging = "Logbook"
    case programs = "Programs and Backups"

    var id: String { rawValue }
}

/// One Settings page, drawn in SwiftUI. Each replaces the classic Qt dialog's tab of the same title,
/// except the pages in `SettingsCatalog.nativeOnly`.
struct SettingsCategory: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let group: SettingsGroup
    /// SF Symbol for the sidebar.
    let symbol: String
    /// One line under the page title.
    let summary: String
    /// Extra words the sidebar search matches.
    let keywords: [String]

    init(_ id: String, _ title: String, _ group: SettingsGroup, symbol: String,
         summary: String, keywords: [String] = []) {
        self.id = id
        self.title = title
        self.group = group
        self.symbol = symbol
        self.summary = summary
        self.keywords = keywords
    }

    /// Case- and diacritic-insensitive match on the title, summary and keywords; an empty
    /// query matches everything.
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        let haystack = ([title, summary] + keywords).joined(separator: " ")
        return haystack.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

enum SettingsCatalog {
    static let all: [SettingsCategory] = [
        .init("hardware", "Hardware", .station, symbol: "cpu",
              summary: "Radio list and connection, station location, TX timeout and PTT sources",
              keywords: ["radio", "connect", "hl2", "discovery", "ip", "rig", "callsign", "grid", "location",
                         "band plan", "region", "segment colours", "segment colors", "timeout", "pa", "ptt", "foot switch", "space bar", "puresignal",
                         "auto-lna", "receive input", "rf1", "alt", "log", "debug"]),
        .init("audio", "Audio", .receive, symbol: "speaker.wave.2",
              summary: "Output device, filter lows and voice keyer recording",
              keywords: ["device", "output", "voice keyer", "filter low"]),
        .init("dsp", "DSP", .receive, symbol: "waveform.path",
              summary: "Filter type per mode family", keywords: ["latency", "linear phase", "filter"]),
        .init("noise", "Noise", .receive, symbol: "waveform.badge.minus",
              summary: "Captured noise profiles", keywords: ["nr", "profile"]),
        .init("recording", "Recording", .receive, symbol: "record.circle",
              summary: "Session recorder and saved sessions",
              keywords: ["recorder", "mp4", "ffmpeg", "snapshots", "sessions"]),
        .init("visuals", "Visuals", .receive, symbol: "paintpalette",
              summary: "Spectrum, waterfall and display appearance",
              keywords: ["palette", "waterfall", "spectrum", "color", "colour", "peak", "graphics",
                         "grid", "fps", "frame rate", "zero beat", "noise floor", "cursor"]),
        .init("meter", "Meter", .receive, symbol: "gauge.with.needle",
              summary: "Meter sources, styles, power scale and S-meter calibration",
              keywords: ["s-meter", "calibration", "pwr", "swr", "alc", "ballistic", "peak"]),
        .init("filters", "Filters / BCD", .transmit, symbol: "line.3.horizontal.decrease",
              summary: "Filter board pins per band, pin actions and the HL2 IO board",
              keywords: ["oc", "bcd", "lpf", "j16", "n2adr", "open collector", "io board", "band volts",
                         "transverter", "xvtr", "yaesu"]),
        .init("tx", "TX", .transmit, symbol: "antenna.radiowaves.left.and.right",
              summary: "Protection, TR sequencing, drive, mic and speech, AM and FM",
              keywords: ["transmit", "drive", "tune", "ptt", "inhibit", "swr", "att", "mox", "rf delay",
                         "mic", "alc", "leveler", "phrot", "am", "fm", "ctcss", "deviation", "digital"]),
        .init("pagain", "PA Gain", .transmit, symbol: "bolt",
              summary: "Meter calibration, per-band PA gain and the amp cap",
              keywords: ["power", "amp", "watts", "full output", "max output", "cap", "pwr", "trim", "dummy load"]),
        .init("tuner", "Tuner", .transmit, symbol: "tuningfork",
              summary: "Manual ATU memory", keywords: ["atu"]),
        .init("vox", "VOX", .transmit, symbol: "mic", summary: "Voice-operated transmit"),
        .init("cw", "CW", .transmit, symbol: "dot.radiowaves.right",
              summary: "Keyer, break-in and sidetone",
              keywords: ["keyer", "sidetone", "morse", "wpm", "pitch", "paddle", "iambic", "qsk", "winkeyer"]),
        .init("calibration", "Calibration", .transmit, symbol: "scope",
              summary: "Frequency calibration", keywords: ["wwv", "ppm"]),
        .init("network", "Network", .integrations, symbol: "network",
              summary: "TCI server, DX-cluster spots and QRV",
              keywords: ["tci", "qrv", "logger"]),
        .init("mcp", "MCP", .integrations, symbol: "sparkles",
              summary: "MCP server for Claude Code and other agents: access, transmit and tools",
              keywords: ["mcp", "claude", "agent", "ai", "token", "tools", "model context protocol"]),
        .init("apps", "Apps", .integrations, symbol: "square.grid.2x2",
              summary: "Companion apps for the Apps chip"),
        .init("profiles", "Profiles", .utility, symbol: "person.crop.rectangle.stack",
              summary: "Profiles and per-mode recall"),
        .init("backup", "Backup & Restore", .utility, symbol: "externaldrive",
              summary: "Export, snapshots and selective restore", keywords: ["export", "import"]),
        .init("weather", "Weather", .utility, symbol: "cloud.bolt",
              summary: "Weather alert sources and thresholds", keywords: ["lightning", "wx"]),
    ]

    /// Classic tabs with no page here, kept as the record of what the Mac leaves out.
    /// CAT / Serial: the Mac build drops serial CAT in its first phase. Remote: the operator
    /// doesn't use remote access on the Mac. Bands: it held only the EiBi shortwave database
    /// (dropped with the memory bank, 2026-11-27).
    static let leftOutOnMac = ["CAT / Serial", "Remote", "Bands"]

    /// Pages the classic dialog never had: MCP was a card on its Network tab.
    static let nativeOnly = ["MCP"]

    static func category(id: String) -> SettingsCategory? { current.first { $0.id == home(of: id) } }

    /// The page a console "?" topic belongs to (the classic dialog's topic map).
    static func category(forTopic topic: String) -> SettingsCategory? {
        let map: [String: String] = [
            "panadapter": "visuals", "visuals": "visuals", "display": "visuals",
            "hardware": "hardware", "radio": "hardware", "audio": "audio", "tx": "tx",
            "vox": "vox", "cwconsole": "cw", "tuner": "tuner", "recorder": "recording",
            "profiles": "profiles", "apps": "apps", "meter": "meter", "qrv": "network",
            "mcp": "mcp",
        ]
        return map[topic].flatMap(category(id:))
    }
}
