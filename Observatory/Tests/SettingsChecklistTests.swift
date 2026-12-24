import AppKit
import Testing
@testable import Observatory

/// The restore checklist's accessory: AppKit checkboxes that change as they are clicked, with
/// Select all / Select none, giving back the ticked ids in the items' order.
@MainActor
struct SettingsChecklistTests {
    private let items: [(id: String, label: String, detail: String)] = [
        ("radio", "Radio & connection", "Sample rate and hardware options"),
        ("audio", "Audio", ""),
        ("mcp", "MCP server", "MCP port, control switch and tool switches"),
    ]

    @Test func startsWithTheInitialTicks() {
        let list = ChecklistAccessory(items: items, on: ["radio", "mcp"])
        #expect(list.boxes.map(\.title) == ["Radio & connection", "Audio", "MCP server"])
        #expect(list.chosen == ["radio", "mcp"])
    }

    @Test func clickingABoxChangesWhatIsChosen() {
        let list = ChecklistAccessory(items: items, on: ["radio", "audio", "mcp"])
        list.boxes[0].performClick(nil)
        #expect(list.boxes[0].state == .off)
        #expect(list.chosen == ["audio", "mcp"])
        list.boxes[0].performClick(nil)
        #expect(list.chosen == ["radio", "audio", "mcp"])
    }

    @Test func selectNoneThenOneBoxChoosesOnlyThat() {
        let list = ChecklistAccessory(items: items, on: Set(items.map(\.id)))
        list.selectNone.performClick(nil)
        #expect(list.chosen.isEmpty)
        #expect(list.boxes.allSatisfy { $0.state == .off })
        list.boxes[2].performClick(nil)
        #expect(list.chosen == ["mcp"])
        list.selectAll.performClick(nil)
        #expect(list.chosen == ["radio", "audio", "mcp"])
    }

    @Test func theListScrollsPastItsMaximumHeight() {
        let many = (0..<30).map { (id: "s\($0)", label: "Section \($0)", detail: "Detail \($0)") }
        let list = ChecklistAccessory(items: many, on: [])
        let scroll = list.view.subviews.compactMap { $0 as? NSScrollView }.first
        #expect(scroll?.frame.height == ChecklistAccessory.maxListHeight)
        #expect((scroll?.documentView?.frame.height ?? 0) > ChecklistAccessory.maxListHeight)
        #expect(list.view.frame.width == ChecklistAccessory.width)
    }
}
