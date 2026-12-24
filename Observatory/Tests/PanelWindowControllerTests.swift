import AppKit
import SwiftUI
import Testing
@testable import Observatory

/// A native tool panel's window keeps the size it was given. On the air the CW Skim panel
/// opened at 560 pt wide and grew to about 1560 pt while a Live row's copy ran long.
@MainActor
struct PanelWindowControllerTests {
    private static func spec(id: String, longText: String) -> PanelSpec {
        PanelSpec(title: "Test", id: id,
                  defaultSize: NSSize(width: 560, height: 420), minSize: NSSize(width: 460, height: 260),
                  makeView: {
                      AnyView(Text(longText).lineLimit(1).truncationMode(.head)
                          .frame(maxWidth: .infinity, alignment: .leading))
                  })
    }

    /// Lyra Glass shows panels as cards: a panel it takes opens no window, and any other still does.
    @Test func aPanelTakenAsACardOpensNoWindow() {
        let panels = NativePanels()
        let id = "test.card.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(PanelWindowController.autosaveName(id))") }
        panels.register("Tuner", Self.spec(id: id, longText: "a"))
        #expect(panels.spec("Tuner")?.id == id && panels.spec("QRV") == nil)
        var taken: [String] = []
        panels.openAsCard = { taken.append($0); return $0 == "Tuner" }
        #expect(panels.toggle("Tuner") && taken == ["Tuner"] && panels.openNames.isEmpty)
        #expect(!panels.toggle("QRV"))
    }

    @Test func aLongLineOfTextDoesNotWidenThePanel() {
        let id = "test.longtext.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(PanelWindowController.autosaveName(id))") }
        let c = PanelWindowController(spec: Self.spec(id: id, longText: String(repeating: "CQ DE VE3NFN ", count: 120)))
        c.show()
        c.window?.contentView?.layoutSubtreeIfNeeded()
        c.window?.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let w = c.window?.frame.width ?? 0
        c.close()
        print("panel width \(w)")
        #expect(w > 0 && w < 600)
    }

    /// The logger's glass panels wrap their long lines; on the air the Coach opened 2,861 pt wide.
    @Test func aLongWrappingParagraphDoesNotWidenAGlassPanel() {
        let id = "test.wrap.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(PanelWindowController.autosaveName(id))") }
        let text = String(repeating: "Each request sends your callsign and the band to the AI. ", count: 40)
        let c = PanelWindowController(spec: PanelSpec(
            title: "Test", id: id, defaultSize: NSSize(width: 600, height: 500), minSize: NSSize(width: 460, height: 300),
            makeView: { AnyView(ScrollView { VStack(alignment: .leading) { Text(text); Text(text) }.padding() }) },
            glass: true))
        c.show()
        c.window?.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let size = c.window?.frame.size ?? .zero
        c.close()
        #expect(size.width > 0 && size.width < 650 && size.height < 560)
    }

    /// A frame saved while a window had grown past the screen is not brought back.
    @Test func aSavedFrameLargerThanTheScreenIsNotRestored() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fitted = PanelWindowController.fitted(NSRect(x: 100, y: 100, width: 2861, height: 680),
                                                  defaultSize: NSSize(width: 600, height: 680), screen: screen)
        #expect(fitted.size == NSSize(width: 600, height: 680) && screen.contains(fitted))
        let fine = NSRect(x: 100, y: 100, width: 600, height: 680)
        #expect(PanelWindowController.fitted(fine, defaultSize: NSSize(width: 600, height: 680), screen: screen) == fine)
    }

    @Test func theCwSkimPanelKeepsItsSizeWithALongLiveRow() {
        let id = "test.cwskim.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(PanelWindowController.autosaveName(id))") }
        let long = String(repeating: "ER ATB5 VTMDE K4WNY OK SCOTT GRT CPY BT UR ", count: 6)
        var state = CwSkimState(enabled: true, status: "skimming", vfoHz: 7_031_000,
                                spanLowHz: 7_000_000, spanHighHz: 7_060_000)
        state.rows = [CwSkimRow(id: 1, freqHz: 7_033_000, snrDb: 20, wpm: 18, text: long,
                                firstSeenMs: 0, lastHeardMs: 0)]
        let model = CwSkimModel(backend: MockCwSkimBackend(state))
        model.reload()
        let c = PanelWindowController(spec: PanelSpec(
            title: "CW Skim", id: id,
            defaultSize: NSSize(width: 760, height: 640), minSize: NSSize(width: 560, height: 420),
            makeView: { AnyView(CwSkimPanelView(model: model)) }))
        c.show()
        c.window?.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let w = c.window?.frame.width ?? 0
        c.close()
        print("cw skim panel width \(w)")
        #expect(w > 0 && w < 800)
    }
}

/// Every logger window opens at the size it was given, whatever its text.
@MainActor
struct LoggerPanelSizeTests {
    @Test func everyLoggerWindowOpensAtItsOwnSize() throws {
        let app = LoggerApp(radio: LyraRadioLink(backend: MockRadioBackend()))
        let services = try app.services.get()
        var grown: [String] = []
        for p in LoggerPanels.all {
            let id = "test.logger.\(p.id).\(UUID().uuidString)"
            defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(PanelWindowController.autosaveName(id))") }
            let c = PanelWindowController(spec: PanelSpec(title: p.title, id: id, defaultSize: p.defaultSize, minSize: p.minSize,
                                                          makeView: { p.view(services) }, glass: true))
            c.show()
            c.window?.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let size = c.window?.frame.size ?? .zero
            c.close()
            if size.width > p.defaultSize.width + 1 || size.height > p.defaultSize.height + 40 {
                grown.append("\(p.name) \(Int(size.width))x\(Int(size.height))")
            }
        }
        #expect(grown.isEmpty, "\(grown)")
    }
}
