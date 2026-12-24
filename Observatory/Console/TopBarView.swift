import SwiftUI

/// Label, style and help for the top bar's power chip. Keyed on the connection capability alone:
/// another mocked feature must not hide a real connection, and a mocked connection never reads
/// as a running radio.
struct PowerChipModel: Equatable, Sendable {
    nonisolated let label: String
    nonisolated let style: ConsoleChipStyle
    nonisolated let help: String

    nonisolated static func phaseName(_ phase: ConnectionPhase) -> String {
        switch phase {
        case .disconnected: "Disconnected"
        case .discovering: "Discovering"
        case .connecting: "Connecting"
        case .socketOpen: "Socket open"
        case .streaming: "Running"
        case .stalled: "Stalled"
        case .error: "Error"
        }
    }

    nonisolated init(phase: ConnectionPhase, connectionStatus: CapabilityStatus) {
        let name = Self.phaseName(phase)
        switch connectionStatus {
        case .mocked:
            label = "Sample data"; style = .warn; help = "Sample data: no radio is connected"
        case .available:
            label = name; style = phase == .streaming ? .armed : .plain
            if case .error(let reason) = phase, !reason.isEmpty {
                help = "Radio connection: \(name). \(reason)"
            } else {
                help = "Radio connection: \(name)"
            }
        case .unavailable(let reason):
            label = name; style = .plain; help = "Radio connection unavailable: \(reason)"
        }
    }
}

/// The two lines beside the power chip. Normally the radio's name, address, sample rate and
/// protocol; after a failed connect, the reason it failed instead, so the last radio's details
/// don't read as a radio that is there.
struct RadioLineModel: Equatable, Sendable {
    nonisolated let primary: String
    nonisolated let secondary: String
    nonisolated let isError: Bool

    nonisolated init(_ c: ConnectionSnapshot) {
        if case .error(let reason) = c.phase {
            primary = reason.isEmpty ? "Connection failed" : reason
            secondary = "Check the radio's power and network cable, then press Start"
            isError = true
        } else {
            primary = "\(c.radioName) \u{00B7} \(c.address)"
            secondary = "\(c.sampleRateHz / 1000) kHz \u{00B7} Protocol \(c.protocolVersion)"
            isError = false
        }
    }
}

/// The top bar's MCP badge, from the MCP server and its transmit guard. Nothing while the server
/// is off; a quiet "MCP" while it runs and its clients cannot key; amber once they can (transmit
/// allowed and console TX on); red with Stop while an MCP client holds a key-down, asked for or on
/// the air; "MCP TX STOPPED" with Re-arm after the operator stopped MCP transmit.
struct McpBadgeModel: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case hidden, quiet, armed, keyed, stopped
    }

    /// The button beside the badge, styled and worded as in Settings, MCP. Stop only ever
    /// unkeys; Re-arm only lets MCP clients key again.
    enum Action: Equatable, Sendable {
        case stop, rearm

        nonisolated var title: String { self == .stop ? "Stop" : "Re-arm" }
        nonisolated var style: ConsoleChipStyle { self == .stop ? .hot : .warn }
        nonisolated var command: RadioCommand { self == .stop ? .mcpStopTransmit : .mcpRearmTransmit }
        nonisolated var help: String {
            switch self {
            case .stop: "Unkey now, and keep MCP transmit stopped until you re-arm it."
            case .rearm: "Let MCP clients transmit again."
            }
        }
    }

    nonisolated let phase: Phase
    nonisolated let label: String
    nonisolated let style: ConsoleChipStyle
    nonisolated let help: String
    nonisolated let action: Action?

    nonisolated var isShown: Bool { phase != .hidden }

    nonisolated init(_ m: McpSnapshot, txLive: Bool) {
        let client = m.lastClient.isEmpty ? "" : " Last client: \(m.lastClient)."
        if m.txKeyed {
            // First, even with the server stopped: while MCP holds a key-down, Stop stays in reach.
            let kind = m.txKind.isEmpty ? "transmit" : m.txKind
            phase = .keyed
            label = ["MCP ON AIR", m.txKind, "\(m.txSecondsLeft)s"].filter { !$0.isEmpty }
                .joined(separator: " ")
            style = .hot
            help = (m.txOnAir
                ? "An MCP client is on the air (\(kind)), \(m.txSecondsLeft) s left. Stop unkeys it."
                : "An MCP client asked to key \(kind) and the radio has not keyed yet. Stop cancels it.")
                + client
            action = .stop
        } else if !m.running {
            phase = .hidden; label = ""; style = .dim; help = ""; action = nil
        } else if m.txBlocked && m.allowTransmit {
            // Only while the stop is what holds MCP off the air: with transmit not allowed it is
            // moot, and allowing transmit again clears it.
            phase = .stopped
            label = "MCP TX STOPPED"
            style = .plain
            let reason = m.txBlockReason.isEmpty ? "by the operator" : m.txBlockReason
            help = "MCP transmit stopped: \(reason). Re-arm lets MCP clients key again." + client
            action = .rearm
        } else if m.allowTransmit && txLive {
            phase = .armed
            label = "MCP TX ARMED"
            style = .warn
            help = "MCP clients may transmit: MCP transmit is allowed and console TX is on." + client
            action = nil
        } else {
            phase = .quiet
            label = "MCP"
            style = .dim
            help = (m.allowTransmit
                ? "MCP server running. Its clients may transmit only while console TX is on."
                : "MCP server running. Its clients cannot transmit (Settings, MCP).") + client
            action = nil
        }
    }
}

/// Top bar (46 pt): power, radio, profile, DSP chips, tools, apps, MCP, REC, clocks, settings.
/// Which chips show is the operator's top bar layout (`TopBarLayout`, Settings, Visuals); a
/// hidden panel chip moves to the Tools ▾ menu. Power sends connect/disconnect, the profile menu recalls and Save saves the active
/// profile, the TX DSP and RX EQ chips bypass or enable their rack stage, the MCP badge's Stop and
/// Re-arm go to the MCP transmit guard, and the gear opens the engine's Settings. Tools and apps
/// have no engine path yet and are gated on their `ConsoleControl`.
/// Narrow widths degrade in three levels: everything inline, Tools in a menu, then Tools and the
/// TX DSP / RX chips in menus.
struct TopBarView: View {
    /// This Mac's top bar layout; Settings, Visuals writes the same key.
    @AppStorage(TopBarLayout.storageKey) private var hiddenChips = ""
    private var layout: TopBarLayout { TopBarLayout(stored: hiddenChips) }

    let snapshot: RadioSnapshot
    let capabilities: BackendCapabilities
    let send: (RadioCommand) -> Void
    /// Opens the engine's Settings window; nil (previews, tests) leaves the gear disabled.
    let openSettings: (@MainActor () -> Void)?
    /// Fixed time for previews and tests only; nil (the app) shows the current time.
    let clockOverride: Date?

    init(snapshot: RadioSnapshot, capabilities: BackendCapabilities,
         send: @escaping (RadioCommand) -> Void, openSettings: (@MainActor () -> Void)? = nil,
         clockOverride: Date? = nil) {
        self.snapshot = snapshot
        self.capabilities = capabilities
        self.send = send
        self.openSettings = openSettings
        self.clockOverride = clockOverride
    }

    /// The gear is usable only when it has a Settings action to run.
    nonisolated static func settingsStatus(hasAction: Bool) -> CapabilityStatus {
        hasAction ? .available : .unavailable("Settings need the radio engine")
    }

    private static let txDSP = TopBarLayout.txDSP

    private var session: SessionSnapshot { snapshot.session }

    // MARK: Power

    private var powerChip: PowerChipModel {
        PowerChipModel(phase: snapshot.connection.phase, connectionStatus: capabilities.status(.connection))
    }

    private var power: some View {
        let chip = powerChip
        let status = capabilities.control(.connect)
        return Button { send(snapshot.connection.phase.powerCommand) } label: {
            HStack(spacing: 5) {
                Image(systemName: "power").font(.system(size: 12, weight: .semibold))
                Text(chip.label)
            }
            .padding(.horizontal, 3)
        }
        .buttonStyle(ConsoleChipButtonStyle(chip.style, height: 30))
        .disabled(ConsoleAvailability.isDisabled(status))
        .accessibilityLabel("Radio power, \(chip.label)")
        .help(ConsoleAvailability.help(status, normal: chip.help))
    }

    private var radio: some View {
        let line = RadioLineModel(snapshot.connection)
        return VStack(alignment: .leading, spacing: 0) {
            Text(line.primary)
                .font(.system(size: 12))
                .foregroundStyle(line.isError ? LyraDS.Palette.pink : LyraDS.Palette.textPrimary)
            Text(line.secondary)
                .font(.system(size: 11, design: line.isError ? .default : .monospaced))
                .foregroundStyle(LyraDS.Palette.textMuted)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    // MARK: Pieces

    private var sep: some View {
        Rectangle().fill(LyraDS.Palette.panelBorder).frame(width: 1, height: 28)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted).fixedSize()
    }

    private func chip(_ title: String, _ style: ConsoleChipStyle = .plain, help: String,
                      status: CapabilityStatus, action: @escaping () -> Void = {}) -> some View {
        Button(title, action: action)
            .buttonStyle(ConsoleChipButtonStyle(style))
            .accessibilityLabel(help)
            .consoleAvailability(status, help: help)
    }

    private func menuLabel(_ title: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 5) {
            Text(title)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(LyraDS.Palette.textPrimary)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(shape.fill(LyraDS.Palette.chipFill))
        .overlay(shape.strokeBorder(LyraDS.Palette.chipBorder, lineWidth: 1))
        .fixedSize()
    }

    private func menu(
        _ title: String, help: String, items: [String], status: CapabilityStatus,
        isOn: @escaping (String) -> Bool = { _ in false }, choose: @escaping (String) -> Void = { _ in }
    ) -> some View {
        Menu {
            ForEach(items, id: \.self) { item in
                Button { choose(item) } label: {
                    let title = TopBarLayout.title(item)
                    if isOn(item) { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            menuLabel(title)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(help)
        .consoleAvailability(status, help: help)
    }

    private var profile: some View {
        let status = capabilities.control(.profile)
        return HStack(spacing: 8) {
            label("Profile")
            menu(session.profileName.isEmpty ? "None" : session.profileName, help: "Recall an operating profile",
                 items: session.profiles.isEmpty ? [session.profileName] : session.profiles,
                 status: status, isOn: { $0 == session.profileName },
                 choose: { send(.loadProfile($0)) })
            Circle()
                .fill(session.profileModified ? LyraDS.Palette.yellow : LyraDS.Palette.textDim)
                .frame(width: 7, height: 7)
                .shadow(color: session.profileModified ? LyraDS.Palette.yellow : .clear, radius: 3)
                .help(session.profileModified ? "Profile modified" : "Profile unchanged")
                .accessibilityLabel(session.profileModified ? "Profile modified" : "Profile unchanged")
            chip("Save", session.profileModified ? .on : .plain, help: "Save the current settings to \(session.profileName)",
                 status: session.profileName.isEmpty ? .unavailable("No active profile to save") : status) {
                send(.saveProfile)
            }
        }
    }


    private func shownPanel(_ name: String) -> Bool { layout.shows(TopBarLayout.tool(name)) }
    private var shownTxDSP: [String] { Self.txDSP.filter(shownPanel) }
    private var showsDSP: Bool { !shownTxDSP.isEmpty || shownPanel(TopBarLayout.rxEQ) }

    @ViewBuilder private func dsp(collapsed: Bool) -> some View {
        let tx = capabilities.control(.txDSP)
        let rxShown = shownPanel(TopBarLayout.rxEQ)
        if collapsed {
            // One menu holds both; it is usable when either part is.
            let rx = capabilities.control(.rxEqualizer)
            menu("DSP", help: "TX DSP and RX equaliser panels", items: shownTxDSP + (rxShown ? ["RX EQ"] : []),
                 status: ConsoleAvailability.isDisabled(tx) ? rx : tx, isOn: panelOpen,
                 choose: { send(.toggleTool($0)) })
        } else {
            HStack(spacing: 8) {
                if !shownTxDSP.isEmpty { label("TX DSP") }
                ForEach(shownTxDSP, id: \.self) {
                    let name = $0
                    chip(name, panelOpen(name) ? .on : .plain,
                         help: panelOpen(name) ? "Close the \(name) panel" : "Open the \(name) panel", status: tx) {
                        send(.toggleTool(name))
                    }
                }
                if rxShown {
                    label("RX").padding(.leading, shownTxDSP.isEmpty ? 0 : 4)
                    chip("RX EQ", panelOpen("RX EQ") ? .on : .plain,
                         help: panelOpen("RX EQ") ? "Close the receive equaliser" : "Open the receive equaliser",
                         status: capabilities.control(.rxEqualizer)) { send(.toggleTool("RX EQ")) }
                }
            }
        }
    }

    /// A rack or tool panel is open (the chip lights, as the Qt chip does).
    private func panelOpen(_ name: String) -> Bool { session.openTools.contains(name) }

    /// The transmit-side tools open only while console TX is on; the rest follow the tools control.
    nonisolated static func toolStatus(_ name: String, base: CapabilityStatus, txLive: Bool) -> CapabilityStatus {
        guard base == .available, LiveCommandPlanner.benchTools.contains(name), !txLive else { return base }
        return .unavailable("\(TopBarLayout.title(name)) opens while console TX is on (TX switch under MOX)")
    }

    /// A panel chip's status wherever it is shown: its own gate, and the bench-tool TX rule.
    private func panelStatus(_ name: String) -> CapabilityStatus {
        let base = Self.txDSP.contains(name) ? capabilities.control(.txDSP)
            : name == TopBarLayout.rxEQ ? capabilities.control(.rxEqualizer) : capabilities.control(.tools)
        return Self.toolStatus(name, base: base, txLive: session.txLive)
    }

    private func toolsMenu(collapsed: Bool) -> [String] {
        layout.toolsMenu(collapsed: collapsed, dsp: Self.txDSP, tools: session.tools)
    }

    private var shownTools: [String] { session.tools.filter(shownPanel) }

    /// The tool chips the layout shows, then the Tools ▾ menu: every tool when collapsed for
    /// width, otherwise only the hidden panels (no menu while none is hidden).
    @ViewBuilder private func tools(collapsed: Bool) -> some View {
        let status = capabilities.control(.tools)
        let isOpen = { (name: String) in session.openTools.contains(name) }
        let menuItems = toolsMenu(collapsed: collapsed)
        HStack(spacing: 8) {
            if !collapsed, !shownTools.isEmpty {
                label("Tools")
                ForEach(shownTools, id: \.self) { name in
                    let title = TopBarLayout.title(name)
                    chip(title, isOpen(name) ? .on : .plain, help: isOpen(name) ? "Close \(title)" : "Open \(title)",
                         status: panelStatus(name)) { send(.toggleTool(name)) }
                }
            }
            if !menuItems.isEmpty {
                menu("Tools", help: "Tools",
                     items: menuItems.filter { !ConsoleAvailability.isDisabled(panelStatus($0)) },
                     status: status, isOn: isOpen) { send(.toggleTool($0)) }
            }
        }
    }

    private func showsToolsGroup(collapsed: Bool) -> Bool {
        !toolsMenu(collapsed: collapsed).isEmpty || (!collapsed && !shownTools.isEmpty) || layout.shows(TopBarLayout.apps)
    }

    /// The Apps menu: the configured shortcuts, or a disabled hint when there are none.
    private var apps: some View {
        let status = capabilities.control(.tools)
        return Menu {
            if session.apps.isEmpty {
                Text("No apps yet. Add them in Settings, Apps.")
            } else {
                ForEach(session.apps, id: \.self) { name in
                    Button(name) { send(.launchApp(name)) }
                }
            }
        } label: {
            menuLabel("Apps")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Apps")
        .consoleAvailability(status, help: "Launch a configured app")
    }

    /// UTC line ("09:17:29Z") and local line ("10:17:29 local") for `date`.
    nonisolated static func clockText(_ date: Date, localZone: TimeZone) -> (utc: String, local: String) {
        (ConsoleFormat.clock(date, in: localZone, utc: true),
         "\(ConsoleFormat.clock(date, in: localZone, utc: false)) local")
    }

    /// Live clocks, ticking once a second. "Local" is this Mac's time zone.
    private var clocks: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let text = Self.clockText(clockOverride ?? context.date, localZone: .current)
            VStack(alignment: .trailing, spacing: 0) {
                Text(text.utc)
                    .font(.system(size: 15, design: .monospaced))
                    .foregroundStyle(LyraDS.Palette.cyan)
                    .shadow(color: LyraDS.Palette.cyan.opacity(0.5), radius: 4)
                Text(text.local)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LyraDS.Palette.yellow)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }

    private var trailing: some View {
        HStack(spacing: 8) {
            mcpBadge
            if layout.shows(TopBarLayout.recorder) { recorderChip }
            if layout.shows(TopBarLayout.clocks) { clocks }
            if layout.shows(TopBarLayout.settings) {
                Button { openSettings?() } label: {
                    Image(systemName: "gearshape").font(.system(size: 14)).frame(width: 12)
                }
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 30))
                .accessibilityLabel("Settings")
                .consoleAvailability(Self.settingsStatus(hasAction: openSettings != nil), help: "Settings")
            }
        }
    }

    /// The MCP badge and, while it has one, its Stop or Re-arm button. Neither is gated on a
    /// capability: Stop has to work whenever MCP holds a key-down.
    @ViewBuilder private var mcpBadge: some View {
        let badge = McpBadgeModel(snapshot.mcp, txLive: session.txLive)
        // The layout may hide it, but never while an MCP client holds a key-down.
        if badge.isShown, layout.showsMcpBadge(badge.phase) {
            HStack(spacing: 4) {
                // A label, not a control: pressing it does nothing. Fixed-width digits keep the
                // countdown from shifting the bar every second.
                Button {} label: {
                    Text(badge.label).font(.system(size: 12, weight: .medium).monospacedDigit())
                }
                .buttonStyle(ConsoleChipButtonStyle(badge.style))
                .accessibilityRemoveTraits(.isButton)
                .accessibilityLabel(badge.help)
                .help(badge.help)
                if let action = badge.action {
                    Button(action.title) { send(action.command) }
                        .buttonStyle(ConsoleChipButtonStyle(action.style))
                        .accessibilityLabel(action.help)
                        .help(action.help)
                }
            }
        }
    }

    /// REC while idle; the red elapsed timer while recording. Either press starts or stops it.
    @ViewBuilder private var recorderChip: some View {
        let status = capabilities.status(.recorder)
        if let rec = session.recordingElapsed {
            Button("REC \(Self.hms(rec))") { send(.toggleRecording) }
                .buttonStyle(ConsoleChipButtonStyle(.hot))
                .accessibilityLabel("Recording, \(Self.hms(rec)) elapsed. Stop recording")
                .consoleAvailability(status, help: "Stop recording")
        } else {
            Button("REC") { send(.toggleRecording) }
                .buttonStyle(ConsoleChipButtonStyle(.plain))
                .accessibilityLabel("Start recording")
                .consoleAvailability(status, help: "Record the received audio")
        }
    }

    nonisolated static func hms(_ interval: TimeInterval) -> String {
        let s = max(Int(interval), 0)
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    // MARK: Body

    private func bar(toolsCollapsed: Bool, dspCollapsed: Bool) -> some View {
        HStack(spacing: 8) {
            power
            if layout.shows(TopBarLayout.radio) { radio }
            if layout.shows(TopBarLayout.profile) { sep; profile }
            if showsDSP { sep; dsp(collapsed: dspCollapsed) }
            if showsToolsGroup(collapsed: toolsCollapsed) {
                sep
                tools(collapsed: toolsCollapsed)
                if layout.shows(TopBarLayout.apps) { apps }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 10)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(toolsCollapsed: false, dspCollapsed: false)
            bar(toolsCollapsed: true, dspCollapsed: false)
            bar(toolsCollapsed: true, dspCollapsed: true)
        }
        .frame(height: ConsoleLayout.topBarHeight)
        .background(LyraDS.Palette.barFill)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LyraDS.Palette.barBorder).frame(height: 1)
        }
    }
}

#Preview("Top bar, sample, 1280") {
    TopBarView(snapshot: .sample, capabilities: .allMocked, send: { _ in }, clockOverride: RadioSnapshot.sample.telemetry.utc)
        .frame(width: 1280)
        .background(LyraDS.Palette.void)
}

#Preview("Top bar, sample, 1600") {
    TopBarView(snapshot: .sample, capabilities: .allMocked, send: { _ in })
        .frame(width: 1600)
        .background(LyraDS.Palette.void)
}

#Preview("Top bar, MCP on air, 1600") {
    mcpBadgePreview(McpSnapshot(running: true, allowTransmit: true, txKeyed: true, txOnAir: true,
                                txKind: "TUNE", txSecondsLeft: 12, lastClient: "claude-code"))
}

#Preview("Top bar, MCP stopped, 1600") {
    mcpBadgePreview(McpSnapshot(running: true, allowTransmit: true, txBlocked: true,
                                txBlockReason: "the operator pressed Stop"))
}

@MainActor private func mcpBadgePreview(_ mcp: McpSnapshot) -> some View {
    var s = RadioSnapshot.sample
    s.mcp = mcp
    return TopBarView(snapshot: s, capabilities: .allMocked, send: { _ in })
        .frame(width: 1600)
        .background(LyraDS.Palette.void)
}
