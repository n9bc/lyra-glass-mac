import Foundation

/// The top bar layout: which chips the top bar shows, chosen chip by chip in Settings, Visuals.
/// It belongs to this Mac (UserDefaults, `storageKey`), never to a profile, so loading a profile
/// cannot change it. Locked: the power chip (not listed at all), and the MCP badge with its Stop
/// while an MCP client holds a key-down. A hidden tool or DSP panel chip stays reachable from
/// the Tools ▾ menu.
struct TopBarLayout: Equatable, Sendable {
    /// The UserDefaults key: the hidden chip ids, one per line.
    nonisolated static let storageKey = "console.topBar.hidden"

    nonisolated static let radio = "radio"
    nonisolated static let profile = "profile"
    nonisolated static let apps = "apps"
    nonisolated static let mcp = "mcp"
    nonisolated static let recorder = "recorder"
    nonisolated static let clocks = "clocks"
    nonisolated static let settings = "settings"
    /// A panel chip: a TX DSP stage, RX EQ or a tool.
    nonisolated static func tool(_ name: String) -> String { "tool.\(name)" }

    /// The name the operator sees for a panel, where it differs from the engine's panel name
    /// (the id the layout, the commands and the engine use).
    nonisolated static func title(_ name: String) -> String { name == "CW" ? "CW Keyer" : name }

    /// The TX DSP chips, in bar order.
    nonisolated static let txDSP = ["Speech", "EQ", "Combinator", "Plating"]
    nonisolated static let rxEQ = "RX EQ"

    private(set) var hidden: Set<String> = []

    nonisolated init() {}

    nonisolated init(stored: String) {
        hidden = Set(stored.split(separator: "\n").map(String.init))
    }

    nonisolated var stored: String { hidden.sorted().joined(separator: "\n") }

    nonisolated func shows(_ id: String) -> Bool { !hidden.contains(id) }

    nonisolated mutating func setShown(_ id: String, _ shown: Bool) {
        if shown { hidden.remove(id) } else if id != "power" { hidden.insert(id) }
    }

    /// The MCP badge shows while switched on, and always while an MCP client is keying.
    nonisolated func showsMcpBadge(_ phase: McpBadgeModel.Phase) -> Bool {
        phase == .keyed || shows(Self.mcp)
    }

    /// The hidden panel chips, in bar order: TX DSP, RX EQ, then tools.
    nonisolated func hiddenPanels(dsp: [String], tools: [String]) -> [String] {
        (dsp + [Self.rxEQ] + tools).filter { !shows(Self.tool($0)) }
    }

    /// The Tools ▾ menu: the hidden panels; collapsed for width, the hidden DSP panels and every
    /// tool. Empty means no menu.
    nonisolated func toolsMenu(collapsed: Bool, dsp: [String], tools: [String]) -> [String] {
        guard collapsed else { return hiddenPanels(dsp: dsp, tools: tools) }
        return hiddenPanels(dsp: dsp, tools: []) + tools
    }

    /// One switch in Settings, Visuals.
    struct Item: Equatable, Sendable {
        var id: String
        var title: String
    }

    /// Every chip that can be hidden, in bar order.
    nonisolated static func items(tools: [String]) -> [Item] {
        [Item(id: radio, title: "Radio name and address"), Item(id: profile, title: "Profile")]
            + (txDSP + [rxEQ] + tools).map { Item(id: tool($0), title: title($0)) }
            + [Item(id: apps, title: "Apps"),
               Item(id: mcp, title: "MCP badge (always shown while an MCP client is keying)"),
               Item(id: recorder, title: "REC"), Item(id: clocks, title: "Clocks"),
               Item(id: settings, title: "Settings gear (Settings stays in the Lyra Mac Edition menu)")]
    }
}
