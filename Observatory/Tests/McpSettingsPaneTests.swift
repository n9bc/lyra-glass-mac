import Testing
@testable import Observatory

/// Settings → MCP: the tool list read from the engine, its grouping, the dimmed-group notes and
/// the token helpers moved from the Network pane.
struct McpSettingsPaneTests {
    private func entry(_ name: String, _ group: String, title: String? = nil) -> SettingValue {
        var m: [String: SettingValue] = ["name": .string(name), "group": .string(group),
                                         "description": .string("Does \(name).")]
        if let title { m["title"] = .string(title) }
        return .map(m)
    }

    @Test func toolSwitchReadsTheEngineEntry() {
        let t = McpToolSwitch(entry("set_band", "Control", title: "Set Band"))
        #expect(t == McpToolSwitch(name: "set_band", title: "Set Band", group: .control, description: "Does set_band."))
        #expect(t?.key == "mcp.tool.set_band")
        // No title: the name stands in.
        #expect(McpToolSwitch(entry("get_log", "Read"))?.title == "get_log")
    }

    @Test func entriesWithoutASwitchAreLeftOut() {
        #expect(McpToolSwitch(entry("", "Read")) == nil)
        #expect(McpToolSwitch(entry("stop_transmit", "")) == nil)
        #expect(McpToolSwitch(entry("x", "Stop")) == nil)
        #expect(McpToolSwitch(.string("get_state")) == nil)
    }

    @Test func toolsGroupReadControlTransmitInEngineOrder() {
        let tools = [entry("set_mox", "Transmit"), entry("get_state", "Read"), entry("set_band", "Control"),
                     entry("get_log", "Read"), entry("send_cw", "Transmit")].compactMap(McpToolSwitch.init)
        let g = McpSettingsPane.grouped(tools)
        #expect(g.map(\.group) == [.read, .control, .transmit])
        #expect(g[0].tools.map(\.name) == ["get_state", "get_log"])
        #expect(g[2].tools.map(\.name) == ["set_mox", "send_cw"])
        // A group with no tools is not shown.
        #expect(McpSettingsPane.grouped(Array(tools.prefix(2))).map(\.group) == [.read, .transmit])
        #expect(McpSettingsPane.grouped([]).isEmpty)
    }

    @Test func aGroupIsDimmedOnlyWhileItsMasterIsOff() {
        #expect(McpSettingsPane.groupNote(.read, allowControl: false, allowTransmit: false) == nil)
        #expect(McpSettingsPane.groupNote(.control, allowControl: true, allowTransmit: false) == nil)
        #expect(McpSettingsPane.groupNote(.control, allowControl: false, allowTransmit: true)?
            .hasPrefix("Allow control is off") == true)
        #expect(McpSettingsPane.groupNote(.transmit, allowControl: false, allowTransmit: true) == nil)
        #expect(McpSettingsPane.groupNote(.transmit, allowControl: true, allowTransmit: false)?
            .hasPrefix("Allow transmit is off") == true)
    }

    @Test func tokenHelpers() {
        let a = McpSettingsPane.randomToken()
        #expect(a.count == 32 && a.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(a != McpSettingsPane.randomToken())
        let cmd = "claude mcp add --transport http lyra http://127.0.0.1:47810/mcp --header \"Authorization: Bearer abc\""
        #expect(McpSettingsPane.maskedCommand(cmd, token: "abc").hasSuffix("Bearer ••••••••\""))
        #expect(McpSettingsPane.maskedCommand(cmd, token: "") == cmd)
    }

    @MainActor @Test func theListAndTheSwitchesGoThroughTheStore() {
        let backend = McpSettingsPane.previewBackend()
        let store = SettingsStore(backend: backend)
        let tools = store.list("mcp.tools").compactMap(McpToolSwitch.init)
        #expect(tools.map(\.group) == [.read, .read, .control, .control, .transmit, .transmit])
        let setBand = store.pageBool("mcp.tool.set_band", true)
        #expect(setBand.wrappedValue == false)
        #expect(store.pageBool("mcp.tool.get_state", true).wrappedValue)
        setBand.wrappedValue = true
        #expect(backend.pageValues["mcp.tool.set_band"] == .bool(true))
    }

    @Test func mcpHasItsOwnPage() {
        let page = SettingsCatalog.category(id: "mcp")
        #expect(page?.title == "MCP" && page?.group == .integrations)
        #expect(page?.matches("claude") == true)
        #expect(SettingsCatalog.category(id: "network")?.matches("mcp") == false)
    }
}
