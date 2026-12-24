import AppKit
import SwiftUI
import XCTest
@testable import Observatory

final class LyraDesignSystemTests: XCTestCase {
    private func components(_ color: Color) -> (red: Double, green: Double, blue: Double) {
        let ns = NSColor(color).usingColorSpace(.sRGB)!
        return (Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
    }

    func testSpectrumStopsAreOrderedAndBounded() {
        let s = LyraDS.Palette.spectrumStops
        XCTAssertEqual(s.count, 5)
        XCTAssertEqual(s.first?.position, 0.0)
        XCTAssertEqual(s.last?.position, 1.0)
        XCTAssertEqual(s.map(\.position), s.map(\.position).sorted())
    }

    func testSampleHitsStopsAndClamps() {
        let s = LyraDS.Palette.spectrumStops
        XCTAssertEqual(LyraDS.Palette.sample(s, at: 0.3), s[1].rgba)
        XCTAssertEqual(LyraDS.Palette.sample(s, at: -2), s[0].rgba)
        XCTAssertEqual(LyraDS.Palette.sample(s, at: 9), s[4].rgba)
    }

    func testSampleInterpolatesMidpoint() {
        let s = LyraDS.Palette.spectrumStops
        let mid = LyraDS.Palette.sample(s, at: 0.15)
        let expect = (s[0].rgba + s[1].rgba) / 2
        for i in 0..<4 { XCTAssertEqual(mid[i], expect[i], accuracy: 1e-5) }
    }

    func testCyanTokenMatchesHex() {
        let c = components(LyraDS.Palette.cyan)
        XCTAssertEqual(c.red, 0, accuracy: 0.01)
        XCTAssertEqual(c.green, 229.0 / 255, accuracy: 0.01)
        XCTAssertEqual(c.blue, 1, accuracy: 0.01)
    }

    /// Lyra Glass shows the console's panels in its own colours: one accent, red for trouble, greys for the rest.
    func testASchemeReplacesTheNeonSet() {
        LoggerLook.shared.scheme = .init(accent: Color(hex: "#5B9BFF"), glassTop: .gray, glassBottom: .black)
        defer { LoggerLook.shared.scheme = nil }
        for lit in [LyraDS.Palette.cyan, LyraDS.Palette.green, LyraDS.Palette.electricBlue] {
            XCTAssertEqual(components(lit).blue, 1, accuracy: 0.01)
            XCTAssertEqual(components(lit).red, 91.0 / 255, accuracy: 0.01)
        }
        for grey in [LyraDS.Palette.purple, LyraDS.Palette.magenta, LyraDS.Palette.yellow, LyraDS.Palette.textMuted] {
            XCTAssertEqual(components(grey).red, components(grey).blue, accuracy: 0.01)
        }
    }

    private func alpha(_ color: Color) -> Double { Double(NSColor(color).usingColorSpace(.sRGB)!.alphaComponent) }

    private func rgb(_ color: Color, dark: Bool) -> [Int] {
        var out: [Int] = []
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            out = [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        return out
    }

    /// Lyra Mac Edition, which has no scheme, keeps the boxes it had; Lyra Glass gives every box its scheme's one shade.
    func testTextBoxesAreShadedAlikeOnlyInAScheme() {
        XCTAssertNil(LoggerLook.shared.scheme)
        XCTAssertEqual(rgb(LoggerStyle.textBox, dark: true), [0x2A, 0x2F, 0x42])
        XCTAssertEqual(rgb(LoggerStyle.textBox, dark: false), [0xEE, 0xF0, 0xF6])
        XCTAssertEqual(rgb(LyraDS.Palette.textBox, dark: true), [0x13, 0x16, 0x28])
        XCTAssertEqual(alpha(LoggerStyle.textBox), 1)
        XCTAssertEqual(alpha(LyraDS.Palette.textBox), 1)
        XCTAssertEqual(alpha(LoggerStyle.placeholder), 0.7, accuracy: 0.001)

        LoggerLook.shared.scheme = .init(accent: Color(hex: "#4F8CFF"), glassTop: .gray, glassBottom: .black)
        defer { LoggerLook.shared.scheme = nil }
        for box in [LoggerStyle.textBox, LyraDS.Palette.textBox] {
            XCTAssertEqual(rgb(box, dark: true), [0x1E, 0x22, 0x2A])
            XCTAssertEqual(alpha(box), 1)
        }
        LoggerLook.shared.scheme?.textBox = Color(hex: "#232323")
        XCTAssertEqual(rgb(LyraDS.Palette.textBox, dark: true), [0x23, 0x23, 0x23])
    }

    @MainActor private func draw(_ view: some View) -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: 120, height: 40).background(.black).environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(x: 0, y: 0, width: 120, height: 40)
        host.layoutSubtreeIfNeeded()
        let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }

    /// `.lyraBox` is the system's rounded box in Lyra Mac Edition, and in Lyra Glass the box every other field has.
    @MainActor func testTheSharedTextFieldStyleIsTheSystemsBoxWithoutAScheme() {
        let field = TextField("Port", text: .constant("")).frame(width: 100)
        _ = draw(field)  // the first field a process draws can come out a shade different
        let system = draw(field.textFieldStyle(.roundedBorder))
        XCTAssertEqual(draw(field.textFieldStyle(.lyraBox)).tiffRepresentation, system.tiffRepresentation)
        // The ADIF card's port names no style in Lyra Mac Edition.
        XCTAssertEqual(draw(field).tiffRepresentation, system.tiffRepresentation)
        // `LoggerStyle.prompt` changes nothing there either.
        func prompted(_ text: String) -> some View {
            TextField("Port", text: .constant(text), prompt: LoggerStyle.prompt("Port")).textFieldStyle(.lyraBox).frame(width: 100)
        }
        XCTAssertEqual(draw(prompted("")).tiffRepresentation, system.tiffRepresentation)

        LoggerLook.shared.scheme = .init(accent: .blue, glassTop: .gray, glassBottom: .black, textBox: Color(hex: "#804020"))
        defer { LoggerLook.shared.scheme = nil }
        let box = draw(field.textFieldStyle(.lyraBox))
        XCTAssertNotEqual(box.tiffRepresentation, system.tiffRepresentation)
        // Near the right end, clear of the text and the outline.
        let c = box.colorAt(x: box.pixelsWide * 100 / 120, y: box.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        XCTAssertEqual(c.redComponent, 128.0 / 255, accuracy: 0.02)
        XCTAssertEqual(c.greenComponent, 64.0 / 255, accuracy: 0.02)
        XCTAssertEqual(c.blueComponent, 32.0 / 255, accuracy: 0.02)

        // An empty box's prompt is grey, and what is typed is white. The brightest pixel tells, clear of the outline.
        func brightest(_ image: NSBitmapImageRep) -> CGFloat {
            let scale = image.pixelsWide / 120
            return (15 * scale..<60 * scale).flatMap { x in (14 * scale..<26 * scale).map { y in
                image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!.blueComponent
            } }.max()!
        }
        LoggerLook.shared.scheme?.textBox = Color(hex: "#1E222A")
        XCTAssertLessThan(brightest(draw(prompted(""))), 0.65)
        XCTAssertGreaterThan(brightest(draw(prompted("1234"))), 0.9)
    }

    /// The same for an alert's text field.
    @MainActor func testAnAlertsTextFieldIsTheSystemsWithoutAScheme() {
        let frame = NSRect(x: 0, y: 46, width: 280, height: 24)
        let plain = SettingsDialogs.textBox(frame)
        XCTAssertTrue(plain.view === plain.field)
        XCTAssertTrue(plain.field.isBezeled)

        LoggerLook.shared.scheme = .init(accent: .blue, glassTop: .gray, glassBottom: .black)
        defer { LoggerLook.shared.scheme = nil }
        let glass = SettingsDialogs.textBox(frame)
        XCTAssertEqual(glass.view.frame, frame)
        XCTAssertTrue(glass.field.isDescendant(of: glass.view))
        XCTAssertFalse(glass.field.isBezeled)
        glass.field.placeholderString = "Contesting"
        XCTAssertEqual(glass.field.placeholderAttributedString?.string, "Contesting")
        XCTAssertEqual(glass.field.placeholderAttributedString?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                       NSColor(LoggerStyle.placeholder))
        XCTAssertEqual(glass.view.layer?.backgroundColor, NSColor(LoggerStyle.textBox).cgColor)
    }

    /// A console panel is filled in Lyra Mac Edition; in Lyra Glass the card behind it shows through.
    func testAConsolePanelIsClearOnlyInAScheme() {
        XCTAssertEqual(rgb(LyraDS.Palette.panelFill, dark: true), [0x0B, 0x0D, 0x17])
        XCTAssertEqual(alpha(LyraDS.Palette.panelFill), 1)
        LoggerLook.shared.scheme = .init(accent: Color(hex: "#4F8CFF"), glassTop: .gray, glassBottom: .black)
        defer { LoggerLook.shared.scheme = nil }
        XCTAssertEqual(alpha(LyraDS.Palette.panelFill), 0)
    }

    /// A settings section is filled in the settings window; on one of Lyra Glass's cards the card's shade shows.
    @MainActor func testASettingsSectionOnACardHasNoFill() {
        SettingsCatalog.isOne = true
        LoggerLook.shared.scheme = .init(accent: .blue, glassTop: .gray, glassBottom: .black)
        defer { SettingsCatalog.isOne = false; LoggerLook.shared.scheme = nil }
        // Just inside the section's bottom edge, in the middle: below its empty content.
        func shade(_ host: String?) -> CGFloat {
            let image = draw(SettingsCard("") { EmptyView() }.environment(\.loggerHostTitle, host))
            return image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)!.usingColorSpace(.sRGB)!.redComponent
        }
        XCTAssertGreaterThan(shade(nil), 0.04)
        XCTAssertEqual(shade("Recorder"), 0, accuracy: 0.01)
    }
}
