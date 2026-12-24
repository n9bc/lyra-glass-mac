import Foundation
import Testing
@testable import Observatory

/// The Hardware page's band-plan segment colours: the classic dialog's "Segment colors" swatches.
@MainActor
struct BandPlanColourSettingsTests {
    typealias Pane = HardwareSettingsPane

    @Test func swatchesAreTheClassicKindsInOrder() {
        // SettingsDialog's swatch row: CW, DIG, SSB, FM (no MIX or BC).
        #expect(Pane.segmentColourKinds.map(\.kind) == ["CW", "DIG", "SSB", "FM"])
        #expect(Pane.segmentColourKinds.map(\.console) == [.cw, .digital, .phone, .fm])
        #expect(Pane.segmentColourKinds.map(\.key) == [
            "hw.bandPlanColor.CW", "hw.bandPlanColor.DIG", "hw.bandPlanColor.SSB", "hw.bandPlanColor.FM",
        ])
    }

    @Test func defaultsMatchPrefs() throws {
        // kBpDefaultColors in src/prefs.cpp (Prefs::defaultBandPlanColor).
        let src = try #require(SwiftRangeSource.source("../src/prefs.cpp"))
        var qt: [String: String] = [:]
        for m in src.matches(of: /\{QStringLiteral\("([A-Z]+)"\),\s*QStringLiteral\("(#[0-9a-fA-F]{6})"\)\}/) {
            qt[String(m.1)] = String(m.2)
        }
        for k in Pane.segmentColourKinds {
            #expect(qt[k.kind] == k.defaultHex, "\(k.kind)")
        }
    }

    @Test func customMeansDifferentFromTheDefault() {
        #expect(!Pane.isCustomColour("#3c5a9c", default: "#3c5a9c"))
        #expect(!Pane.isCustomColour("#3C5A9C", default: "#3c5a9c"))
        #expect(!Pane.isCustomColour("", default: "#3c5a9c"))
        #expect(Pane.isCustomColour("#112233", default: "#3c5a9c"))
    }

    @Test func colourRoundTripsThroughTheStore() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        let cw = Pane.segmentColourKinds[0]
        #expect(store.page(cw.key, .string(cw.defaultHex)).stringValue == "#3c5a9c")
        let before = store.revision
        store.pageString(cw.key, cw.defaultHex).wrappedValue = "#112233"
        #expect(backend.pageValues[cw.key] == .string("#112233"))
        #expect(store.page(cw.key, .string(cw.defaultHex)).stringValue == "#112233")
        #expect(store.revision != before)
        // A colour from the picker is stored the way Qt's QColor::name() writes it.
        let picked = SettingsColor.hex(SettingsColor.color(hex: "#ABCDEF")!)
        store.setPage(cw.key, .string(picked))
        #expect(backend.pageValues[cw.key] == .string("#abcdef"))
    }

    @Test func resetRunsTheEngineAction() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        store.perform("hw.resetBandPlanColors")
        #expect(backend.actions.map(\.name) == ["hw.resetBandPlanColors"])
    }

    @Test func aChangeFromTheClassicDialogRereadsThePage() {
        // The bridge reports Prefs::bandPlanColorsChanged as the page key "hw.bandPlanColors".
        #expect(SettingsStore.isPageKey("hw.bandPlanColors"))
    }

    @Test func searchFindsTheSwatches() {
        #expect(SettingsCatalog.category(id: "hardware")!.matches("segment colours"))
    }
}
