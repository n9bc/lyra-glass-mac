import Testing
@testable import Observatory

/// The top bar layout: which chips the top bar shows. Glossary: CONTEXT.md, "Console and spots".
@Suite struct TopBarLayoutTests {
    private let dsp = ["Speech", "EQ", "Combinator", "Plating"]
    private let tools = ["Tuner", "QSO", "CW Skim"]

    @Test func theDefaultShowsEverything() {
        let layout = TopBarLayout()
        for item in TopBarLayout.items(tools: tools) { #expect(layout.shows(item.id)) }
        #expect(layout.hiddenPanels(dsp: dsp, tools: tools).isEmpty)
    }

    @Test func thePowerChipCannotBeHidden() {
        #expect(!TopBarLayout.items(tools: tools).map(\.id).contains("power"))
        var layout = TopBarLayout()
        layout.setShown("power", false)
        #expect(layout.shows("power"))
    }

    @Test func theMcpBadgeStaysWhileAClientIsKeying() {
        var layout = TopBarLayout()
        layout.setShown(TopBarLayout.mcp, false)
        #expect(!layout.showsMcpBadge(.quiet))
        #expect(!layout.showsMcpBadge(.armed))
        #expect(layout.showsMcpBadge(.keyed))
    }

    @Test func hiddenPanelsMoveToTheToolsMenuInBarOrder() {
        var layout = TopBarLayout()
        layout.setShown(TopBarLayout.tool("QSO"), false)
        layout.setShown(TopBarLayout.tool("Plating"), false)
        layout.setShown(TopBarLayout.tool("RX EQ"), false)
        #expect(layout.hiddenPanels(dsp: dsp, tools: tools) == ["Plating", "RX EQ", "QSO"])
        #expect(layout.toolsMenu(collapsed: false, dsp: dsp, tools: tools) == ["Plating", "RX EQ", "QSO"])
        // Collapsed for width, the menu holds every tool plus any hidden DSP panel.
        #expect(layout.toolsMenu(collapsed: true, dsp: dsp, tools: tools) == ["Plating", "RX EQ", "Tuner", "QSO", "CW Skim"])
    }

    @Test func noToolsMenuWhileNothingIsHiddenAndTheBarHasRoom() {
        #expect(TopBarLayout().toolsMenu(collapsed: false, dsp: dsp, tools: tools).isEmpty)
    }

    @Test func theLayoutSurvivesBeingStored() {
        var layout = TopBarLayout()
        layout.setShown(TopBarLayout.clocks, false)
        layout.setShown(TopBarLayout.tool("CW Skim"), false)
        let back = TopBarLayout(stored: layout.stored)
        #expect(back == layout)
        #expect(!back.shows(TopBarLayout.clocks))
        #expect(TopBarLayout(stored: "") == TopBarLayout())
    }

    @Test func settingsListsEveryChipButPowerInBarOrder() {
        let ids = TopBarLayout.items(tools: tools).map(\.id)
        #expect(ids == [TopBarLayout.radio, TopBarLayout.profile,
                        TopBarLayout.tool("Speech"), TopBarLayout.tool("EQ"), TopBarLayout.tool("Combinator"),
                        TopBarLayout.tool("Plating"), TopBarLayout.tool("RX EQ"),
                        TopBarLayout.tool("Tuner"), TopBarLayout.tool("QSO"), TopBarLayout.tool("CW Skim"),
                        TopBarLayout.apps, TopBarLayout.mcp, TopBarLayout.recorder, TopBarLayout.clocks,
                        TopBarLayout.settings])
    }

    @Test func theCwPanelIsTitledCwKeyerWhereverTheOperatorSeesIt() {
        #expect(TopBarLayout.title("CW") == "CW Keyer")
        #expect(TopBarLayout.title("CW Skim") == "CW Skim")
        #expect(TopBarLayout.title("CW Decoder") == "CW Decoder")
        // The id stays the engine's panel name, so a stored layout keeps working.
        let item = TopBarLayout.items(tools: ["CW"]).first { $0.id == TopBarLayout.tool("CW") }
        #expect(item?.title == "CW Keyer")
    }

    @Test func settingsOffersEveryNativeToolOnceAndNoDSPChipTwice() {
        let tools = VisualsSettingsPane.topBarTools
        #expect(tools.contains("CW Skim") && tools.contains("Tuner"))
        #expect(!tools.contains("Speech") && !tools.contains("RX EQ"))
        let ids = TopBarLayout.items(tools: tools).map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}
