import AppKit
import SwiftUI

/// One tool's switch as the MCP pane lists it, from the engine's `mcp.tools` list (the server's
/// own registry, so a new tool shows up here without a change to this file).
struct McpToolSwitch: Identifiable, Equatable, Sendable {
    /// The tool groups that have switches. stop_transmit is in none and has no switch.
    enum Group: String, CaseIterable, Sendable {
        case read = "Read"
        case control = "Control"
        case transmit = "Transmit"
    }

    let name: String
    let title: String
    let group: Group
    /// The first sentence of the tool's description.
    let description: String

    var id: String { name }
    /// The page key of this tool's switch.
    var key: String { "mcp.tool.\(name)" }

    init(name: String, title: String, group: Group, description: String = "") {
        self.name = name
        self.title = title
        self.group = group
        self.description = description
    }

    /// Nil for an entry without a name or with a group the pane does not show.
    init?(_ v: SettingValue) {
        guard let name = v["name"]?.stringValue, !name.isEmpty,
              let group = v["group"]?.stringValue.flatMap(Group.init(rawValue:)) else { return nil }
        self.init(name: name, title: v["title"]?.stringValue ?? name, group: group,
                  description: v["description"]?.stringValue ?? "")
    }
}

/// Settings → MCP: the MCP server (src/mcp/McpServer.h) in three cards. Server and access (run,
/// port, endpoint, token, client command); Transmit (allow transmit, its limits, the TX state
/// with Stop and Re-arm); and Tools, one switch per tool, grouped Read, Control and Transmit.
/// A tool runs only while its own switch and its group's switch are on.
struct McpSettingsPane: View {
    @Bindable var store: SettingsStore

    /// What turning on "Allow MCP clients to transmit" asks first.
    nonisolated static let transmitWarning = "MCP clients will be able to key the transmitter while the console's TX switch is on: MOX, TUNE, 2-Tone and CW, for at most the time limit below, at no more than the drive cap. Use a dummy load until you trust it."

    /// A new MCP access token: 32 random hex characters (128 bits from the system's secure
    /// generator).
    nonisolated static func randomToken() -> String {
        var rng = SystemRandomNumberGenerator()
        let digits = Array("0123456789abcdef")
        return String((0..<32).map { _ in digits[Int.random(in: 0..<16, using: &rng)] })
    }

    /// The client command as the card shows it: the token in its bearer header hidden, as its
    /// field hides it. Copy still takes the real line.
    nonisolated static func maskedCommand(_ command: String, token: String) -> String {
        token.isEmpty ? command : command.replacingOccurrences(of: "Bearer \(token)", with: "Bearer ••••••••")
    }

    /// The tools under their groups, in the pane's group order and the engine's tool order;
    /// a group with no tools is left out.
    nonisolated static func grouped(_ tools: [McpToolSwitch]) -> [(group: McpToolSwitch.Group, tools: [McpToolSwitch])] {
        McpToolSwitch.Group.allCases.compactMap { g in
            let inGroup = tools.filter { $0.group == g }
            return inGroup.isEmpty ? nil : (g, inGroup)
        }
    }

    /// Why a group's switches have no effect now: its master switch is off. Nil for Read, which
    /// has no master, and while the master is on.
    nonisolated static func groupNote(_ group: McpToolSwitch.Group, allowControl: Bool,
                                      allowTransmit: Bool) -> String? {
        switch group {
        case .read: nil
        case .control: allowControl ? nil
            : "Allow control is off (Server and access), so none of these run, whatever their switches say."
        case .transmit: allowTransmit ? nil
            : "Allow transmit is off (Transmit), so none of these run, whatever their switches say."
        }
    }

    var body: some View {
        SettingsColumns {
            VStack(alignment: .leading, spacing: 14) {
                serverCard
                transmitCard
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 14) {
                toolsCard
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Server and access

    private var serverCard: some View {
        let running = store.pageBool("mcp.enabled", false)
        let token = store.page("mcp.token", .string("")).stringValue ?? ""
        let endpoint = store.page("mcp.endpoint", .string("")).stringValue ?? ""
        let command = store.page("mcp.clientCommand", .string("")).stringValue ?? ""
        let status = store.page("mcp.status", .string("Off")).stringValue ?? "Off"
        // On but not listening (a port in use) reads as an error.
        let failed = running.wrappedValue && !(store.page("mcp.listening", .bool(false)).boolValue ?? false)
        return SettingsCard("Server and access", subtitle: "For Claude Code and other MCP clients; off by default") {
            SettingsCheck("Run the MCP server", isOn: running)
                .help("Lets an MCP client on this Mac, such as Claude Code, read the radio and, as allowed on this page, control it.")
            SettingsNote(status, tone: failed ? LyraDS.Palette.pink : LyraDS.Palette.textMuted)
            SettingsRow("Port") {
                SettingsNumberField("MCP port", value: store.pageInt("mcp.port", 47810), range: 1024...65535)
            }
            SettingsRow("Endpoint", help: "The address an MCP client connects to (Streamable HTTP).") {
                copyable(endpoint, shown: endpoint, what: "endpoint")
            }
            SettingsRow("Access token", help: "When set, a client must send it as “Authorization: Bearer <token>”; the client command below includes it. Empty lets any program on this Mac connect. Letters, digits and - . _ ~ + / only.") {
                HStack(spacing: 8) {
                    SettingsTextField("MCP access token", text: store.pageString("mcp.token", ""), placeholder: "none",
                                      secure: true, width: 150)
                    Button("New token") { setNewToken(replacing: token) }
                        .buttonStyle(ConsoleChipButtonStyle(.plain))
                        .help("Make a random 32-character token.")
                }
            }
            SettingsRow("Client command", help: "Paste it into a terminal to add Lyra to Claude Code. Copy takes the whole line, token included.") {
                copyable(command, shown: Self.maskedCommand(command, token: token), what: "client command")
            }

            Divider().overlay(LyraDS.Palette.chipBorder)

            SettingsCheck("Allow MCP clients to control the radio", isOn: store.pageBool("mcp.allowControl", true))
                .help("Lets MCP clients change frequency, mode, filters, DSP and the other settings, through the Control tools that are on below. Reading the radio always works, and this never keys the transmitter.")
            SettingsNote("Listens on this Mac only (127.0.0.1). Web pages cannot reach it. The token, Run and Allow transmit are never saved in a backup or restored from one.")
        }
    }

    // MARK: Transmit

    private var transmitCard: some View {
        let allowTransmit = store.page("mcp.allowTransmit", .bool(false)).boolValue ?? false
        return SettingsCard("Transmit", subtitle: "Off by default; every key-down goes through the transmit guard") {
            SettingsCheck("Allow MCP clients to transmit", isOn: Binding(get: { allowTransmit }, set: { setTransmit($0) }))
                .help("MOX, TUNE, 2-Tone and CW from an MCP client, through the Transmit tools that are on, only while the console's TX switch is on. Turning it off unkeys an MCP key-down at once.")
            SettingsRow("Time limit", help: "The longest one MCP key-down may last. It ends by itself at the limit.") {
                SettingsNumberField("MCP time limit", value: store.pageInt("mcp.txMaxSeconds", 30), range: 1...120, suffix: "s")
            }
            SettingsRow("Drive cap", help: "The most drive an MCP key-down may use: the drive for MOX and 2-Tone, the tune drive for TUNE. CW is held to it at the power it keys at: on the Hermes-Lite 2 a keyed CW carrier is hotter than voice at the same drive, so CW keys only at a lower drive. Above it MCP cannot key, and a key-down ends if the drive rises past it.") {
                SettingsNumberField("MCP drive cap", value: store.pageInt("mcp.txMaxDrivePct", 25), range: 0...100, suffix: "%")
            }
            // Polled, so the seconds left count down.
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                txRow
            }
        }
    }

    /// The TX state line, with Stop while an MCP key-down runs and Re-arm while MCP transmit is
    /// stopped.
    private var txRow: some View {
        let line = store.page("mcp.txState", .string("")).stringValue ?? ""
        let keyed = store.page("mcp.txKeyed", .bool(false)).boolValue ?? false
        let stopped = store.page("mcp.txStopped", .bool(false)).boolValue ?? false
        return HStack(spacing: 10) {
            SettingsNote(line, tone: keyed ? LyraDS.Palette.pink : (stopped ? LyraDS.Palette.yellow : LyraDS.Palette.textMuted))
            if keyed {
                Button("Stop") { store.perform("mcp.stopTransmit") }
                    .buttonStyle(ConsoleChipButtonStyle(.hot))
                    .help("Unkey now, and keep MCP transmit stopped until you re-arm it.")
            }
            if stopped {
                Button("Re-arm") { store.perform("mcp.rearm") }
                    .buttonStyle(ConsoleChipButtonStyle(.warn))
                    .help("Let MCP clients transmit again.")
            }
        }
    }

    // MARK: Tools

    private var toolsCard: some View {
        let tools = store.list("mcp.tools").compactMap(McpToolSwitch.init)
        let allowControl = store.page("mcp.allowControl", .bool(true)).boolValue ?? true
        let allowTransmit = store.page("mcp.allowTransmit", .bool(false)).boolValue ?? false
        return SettingsCard("Tools", subtitle: "All on by default; a tool runs only while its switch and its group's are on") {
            if tools.isEmpty {
                SettingsNote("The tool list is not available.")
            }
            ForEach(Self.grouped(tools), id: \.group) { entry in
                let note = Self.groupNote(entry.group, allowControl: allowControl, allowTransmit: allowTransmit)
                SettingsSubheading(entry.group.rawValue)
                if let note { SettingsNote(note, tone: LyraDS.Palette.yellow) }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(entry.tools) { toolRow($0) }
                }
                .opacity(note == nil ? 1 : 0.45)
            }
            SettingsNote("A turned-off tool stays listed to clients and is refused with “turned off in Lyra's settings”. Turning a Transmit tool off refuses its new calls; a key-down it already started runs to the time limit or until the client stops it. stop_transmit has no switch and always works.")
        }
    }

    private func toolRow(_ tool: McpToolSwitch) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            SettingsCheck(tool.title, isOn: store.pageBool(tool.key, true))
            Text(tool.name)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(LyraDS.Palette.textMuted)
        }
        .help(tool.description)
        .accessibilityElement(children: .combine)
        .accessibilityHint(tool.description)
    }

    // MARK: Helpers

    /// `shown`, and a Copy button that puts `text` on the clipboard; `what` names it for the
    /// tooltip and VoiceOver.
    private func copyable(_ text: String, shown: String, what: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(shown)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(LyraDS.Palette.chipText)
                .fixedSize(horizontal: false, vertical: true)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            .buttonStyle(ConsoleChipButtonStyle(.plain))
            .disabled(text.isEmpty)
            .help("Copy the \(what) to the clipboard.")
            .accessibilityLabel("Copy the \(what)")
        }
    }

    /// Turning MCP transmit on asks first; turning it off never does.
    private func setTransmit(_ on: Bool) {
        if on, !SettingsDialogs.confirm("Allow MCP clients to transmit?", Self.transmitWarning,
                                        button: "Allow", destructive: true) { return }
        store.setPage("mcp.allowTransmit", .bool(on))
    }

    /// A new random token; asks first when it replaces one that clients may be using.
    private func setNewToken(replacing current: String) {
        if !current.isEmpty, !SettingsDialogs.confirm(
            "Replace the access token?",
            "MCP clients that send the current token are refused until they have the new one. Copy the client command again afterwards.",
            button: "Replace", destructive: true) { return }
        store.setPage("mcp.token", .string(Self.randomToken()))
    }
}

extension McpSettingsPane {
    /// A backend with the server running, a token set and a few tools, one of them off.
    @MainActor static func previewBackend(allowControl: Bool = true, allowTransmit: Bool = false) -> MockSettingsBackend {
        let backend = MockSettingsBackend()
        backend.pageValues["mcp.enabled"] = .bool(true)
        backend.pageValues["mcp.listening"] = .bool(true)
        backend.pageValues["mcp.status"] = .string("Listening on http://127.0.0.1:47810/mcp, last client claude-code")
        backend.pageValues["mcp.endpoint"] = .string("http://127.0.0.1:47810/mcp")
        backend.pageValues["mcp.token"] = .string("0123456789abcdef0123456789abcdef")
        backend.pageValues["mcp.clientCommand"] = .string(
            "claude mcp add --transport http lyra http://127.0.0.1:47810/mcp --header \"Authorization: Bearer 0123456789abcdef0123456789abcdef\"")
        backend.pageValues["mcp.allowControl"] = .bool(allowControl)
        backend.pageValues["mcp.allowTransmit"] = .bool(allowTransmit)
        backend.pageValues["mcp.txState"] = .string(allowTransmit
            ? "Allowed while the console's TX switch is on: up to 30 s a key-down, at no more than 25% drive."
            : "Off: MCP clients cannot transmit.")
        func tool(_ name: String, _ title: String, _ group: String, _ text: String) -> SettingValue {
            .map(["name": .string(name), "title": .string(title), "group": .string(group),
                  "description": .string(text), "on": .bool(true)])
        }
        backend.actionResults["mcp.tools"] = .list([
            tool("get_state", "Get State", "Read", "Reads the radio and both receivers."),
            tool("get_transmit", "Get Transmit", "Read", "Reads transmit's settings and state."),
            tool("set_frequency", "Set Frequency", "Control", "Tunes a receiver's VFO."),
            tool("set_band", "Set Band", "Control", "Moves a receiver to a band."),
            tool("set_mox", "Set MOX", "Transmit", "Keys MOX for at most the time limit."),
            tool("send_cw", "Send CW", "Transmit", "Sends CW at the keyer's speed."),
        ])
        backend.pageValues["mcp.tool.set_band"] = .bool(false)
        return backend
    }
}

#Preview("MCP") {
    McpSettingsPane(store: SettingsStore(backend: McpSettingsPane.previewBackend()))
        .padding(20)
        .frame(width: 1000)
        .background(LyraDS.Palette.void)
}

#Preview("MCP, transmit allowed") {
    McpSettingsPane(store: SettingsStore(backend: McpSettingsPane.previewBackend(allowControl: false, allowTransmit: true)))
        .padding(20)
        .frame(width: 1000)
        .background(LyraDS.Palette.void)
}
