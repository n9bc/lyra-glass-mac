import Foundation
import Testing
@testable import Observatory

/// CW Skim's spot colour on the Network page's spot settings (ticket 06).
@MainActor
struct SkimSpotColourSettingsTests {
    typealias Pane = NetworkSettingsPane

    @Test func skimColourIsCyanByDefault() {
        #expect(Pane.skimColourKey == "spots.skimColor")
        #expect(Pane.skimColourDefault == "#00e5ff")
    }

    @Test func defaultMatchesTheSpotStore() throws {
        let src = try #require(SwiftRangeSource.source("../src/spotstore.h"))
        let m = try #require(src.firstMatch(of: /skimColor_\s*=\s*QStringLiteral\("(#[0-9a-fA-F]{6})"\)/))
        #expect(String(m.1).lowercased() == Pane.skimColourDefault)
    }

    @Test func thePaneShowsAColourWellForIt() throws {
        let src = try #require(SwiftRangeSource.source("Settings/NetworkSettingsPane.swift"))
        #expect(src.contains(#"SettingsColorWell("CW Skim spot colour", hex: store.pageString(Self.skimColourKey, Self.skimColourDefault))"#))
    }

    @Test func theBridgeBindsTheKey() throws {
        let src = try #require(SwiftRangeSource.source("../src/bridge/settings_page_network.cpp"))
        #expect(src.contains(#"bind(t, "spots.skimColor", &Services::spots, &SpotStore::skimColor, &SpotStore::setSkimColor);"#))
    }

    @Test func skimColourRoundTripsThroughTheStore() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        #expect(store.page(Pane.skimColourKey, .string(Pane.skimColourDefault)).stringValue == "#00e5ff")
        store.pageString(Pane.skimColourKey, Pane.skimColourDefault).wrappedValue = "#ff8800"
        #expect(backend.pageValues[Pane.skimColourKey] == .string("#ff8800"))
    }
}
