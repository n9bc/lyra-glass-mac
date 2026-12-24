import AppKit
import XCTest
@testable import Observatory

final class FirstRunSetupTests: XCTestCase {
    typealias C = FirstRunSetupContent

    func testCardsRotateEveryCardSecondsAndWrap() {
        XCTAssertEqual(C.cardIndex(elapsed: 0), 0)
        XCTAssertEqual(C.cardIndex(elapsed: C.cardSeconds - 0.01), 0)
        XCTAssertEqual(C.cardIndex(elapsed: C.cardSeconds), 1)
        XCTAssertEqual(C.cardIndex(elapsed: C.cardSeconds * Double(C.cards.count)), 0)
        XCTAssertEqual(C.cardIndex(elapsed: -5), 0)
    }

    func testCardsLeaveOutQtOnlyFeatures() {
        let text = C.cards.map { $0.title + " " + $0.body }.joined(separator: "\n")
        XCTAssertFalse(text.contains("Vulkan"))
        XCTAssertFalse(text.contains("Share a layout"))
    }

    func testPulseStartsRedAndBlendsThroughStops() {
        XCTAssertEqual(C.pulseColor(elapsed: 0), C.pulseStops[0])
        let oneStop = 1 / C.pulseStopsPerSecond
        let blue = C.pulseColor(elapsed: 2 * oneStop)
        XCTAssertEqual(blue.x, C.pulseStops[2].x, accuracy: 1e-9)
        let half = C.pulseColor(elapsed: 0.5 * oneStop)
        XCTAssertEqual(half.x, (C.pulseStops[0].x + C.pulseStops[1].x) / 2, accuracy: 1e-9)
        // After white the cycle returns to red.
        let wrapped = C.pulseColor(elapsed: 4 * oneStop)
        XCTAssertEqual(wrapped.x, C.pulseStops[0].x, accuracy: 1e-9)
        XCTAssertEqual(wrapped.y, C.pulseStops[0].y, accuracy: 1e-9)
    }

    func testTwinkleFlashesThreeTimesThenRests() {
        let flash = 2 / C.flashRate
        XCTAssertEqual(C.twinkle(elapsed: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(C.twinkle(elapsed: flash / 2), 1, accuracy: 1e-9)
        XCTAssertEqual(C.twinkle(elapsed: flash * 2.5), 1, accuracy: 1e-9)
        XCTAssertEqual(C.twinkle(elapsed: flash * 3 + 0.01), 0.4)
        XCTAssertEqual(C.twinkle(elapsed: 600), 0.4)
    }

    func testStatusLineCollapsesWhitespaceAndHidesEmpty() {
        XCTAssertNil(C.statusLine(nil))
        XCTAssertNil(C.statusLine("  \n\t "))
        XCTAssertEqual(C.statusLine("  Planning COMPLEX FORWARD\n  FFT size 4096 "),
                       "Planning COMPLEX FORWARD FFT size 4096")
    }

    func testQuickStartPrefersTheBundledPdf() {
        let dir = URL(fileURLWithPath: "/Apps/lyra.app/Contents/MacOS")
        let pdf = C.quickStartURL(executableDir: dir, exists: { _ in true })
        XCTAssertEqual(pdf.path, "/Apps/lyra.app/Contents/MacOS/docs/Lyra-Getting-Started.pdf")
        XCTAssertEqual(C.quickStartURL(executableDir: dir, exists: { _ in false }), C.quickStartWebURL)
        XCTAssertEqual(C.quickStartURL(executableDir: nil, exists: { _ in true }), C.quickStartWebURL)
    }

    /// Its text is white in Lyra Glass, on a see-through background, so the window itself must be dark on a light Mac.
    @MainActor func testTheNoticeIsDarkWhateverTheMacsLook() {
        _ = NSApplication.shared
        FirstRunSetupSheet.present(on: nil, status: { nil })
        defer { FirstRunSetupSheet.dismiss() }
        // The window's own setting, not `effectiveAppearance`, which is dark on a dark Mac anyway.
        XCTAssertEqual(FirstRunSetupSheet.sheet?.appearance?.name, .darkAqua)
    }
}
