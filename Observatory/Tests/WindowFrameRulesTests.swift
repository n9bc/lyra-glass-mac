import XCTest
@testable import Observatory

final class WindowFrameRulesTests: XCTestCase {
    let minSize = CGSize(width: 1280, height: 828)
    func testInsideIsUnchanged() {
        let f = CGRect(x: 100, y: 100, width: 1600, height: 1000)
        XCTAssertEqual(WindowFrameRules.clamp(f, into: CGRect(x: 0, y: 0, width: 3000, height: 1800), minSize: minSize), f)
    }
    func testFrameFromDisconnectedDisplayComesBack() {
        let f = CGRect(x: 3500, y: 200, width: 1600, height: 1000)
        XCTAssertEqual(WindowFrameRules.clamp(f, into: CGRect(x: 0, y: 0, width: 1512, height: 944), minSize: minSize),
                       CGRect(x: 0, y: 0, width: 1512, height: 944))
    }
    func testPartlyOffscreenIsPulledIn() {
        let f = CGRect(x: 1000, y: 100, width: 1300, height: 850)
        XCTAssertEqual(WindowFrameRules.clamp(f, into: CGRect(x: 0, y: 0, width: 1512, height: 944), minSize: minSize),
                       CGRect(x: 212, y: 94, width: 1300, height: 850))
    }
    func testTooSmallGrowsToMinimum() {
        let f = CGRect(x: 10, y: 10, width: 900, height: 600)
        XCTAssertEqual(WindowFrameRules.clamp(f, into: CGRect(x: 0, y: 0, width: 3000, height: 1800), minSize: minSize),
                       CGRect(x: 10, y: 10, width: 1280, height: 828))
    }
    func testScreenSmallerThanMinimumKeepsTitleBarVisible() {
        let f = CGRect(x: 0, y: 0, width: 1280, height: 828)
        XCTAssertEqual(WindowFrameRules.clamp(f, into: CGRect(x: 0, y: 0, width: 1024, height: 700), minSize: minSize),
                       CGRect(x: 0, y: -128, width: 1280, height: 828))
    }
    func testInitialContentSize() {
        XCTAssertEqual(WindowFrameRules.initialContentSize(visible: CGSize(width: 2000, height: 1400)), CGSize(width: 1600, height: 1100))
        XCTAssertEqual(WindowFrameRules.initialContentSize(visible: CGSize(width: 1470, height: 900)), CGSize(width: 1470, height: 900))
        XCTAssertEqual(WindowFrameRules.initialContentSize(visible: CGSize(width: 1000, height: 700)), CGSize(width: 1280, height: 800))
    }
    func testSavedFrameReturnsToItsOwnScreen() {
        let screens = [CGRect(x: 0, y: 67, width: 3440, height: 1342), CGRect(x: 3440, y: -956, width: 3840, height: 2129)]
        XCTAssertEqual(WindowFrameRules.screenIndex(for: CGRect(x: 4600, y: 90, width: 1400, height: 900), among: screens), 1)
        XCTAssertEqual(WindowFrameRules.screenIndex(for: CGRect(x: 100, y: 100, width: 1400, height: 900), among: screens), 0)
        // Straddling: the screen holding most of the window wins.
        XCTAssertEqual(WindowFrameRules.screenIndex(for: CGRect(x: 3000, y: 100, width: 1400, height: 900), among: screens), 1)
        // Saved on a display that is gone: no screen claims it.
        XCTAssertNil(WindowFrameRules.screenIndex(for: CGRect(x: 9000, y: 100, width: 1400, height: 900), among: screens))
    }

    // MARK: - AppKit's saved frame string

    func testAutosavedFrameIsTheFirstFourNumbers() {
        let frame = CGRect(x: 119, y: 68, width: 3320, height: 1332)
        XCTAssertEqual(WindowFrameRules.autosavedFrame("119 68 3320 1332 0 0 3440 1409"), frame)
        XCTAssertEqual(WindowFrameRules.autosavedFrame("119 68 3320 1332 0 0 3440 1409 "), frame)
        XCTAssertEqual(WindowFrameRules.autosavedFrame("3440 -168 2560 1332 3440 -236 2560 1409 "),
                       CGRect(x: 3440, y: -168, width: 2560, height: 1332))
        XCTAssertEqual(WindowFrameRules.autosavedFrame("-1500 -20.5 1400 900 -1512 -38 1512 982 "),
                       CGRect(x: -1500, y: -20.5, width: 1400, height: 900))
    }
    func testUnreadableAutosavedFrameIsNil() {
        for string in ["", " ", "garbage", "119 68 wide 1332 0 0 3440 1409 ", "119 68 3320", "{{119, 68}, {3320, 1332}}",
                       "119 68 0 1332 0 0 3440 1409 ", "119 68 3320 0 0 0 3440 1409 ", "119 68 -3320 1332 0 0 3440 1409 ",
                       "119 68 inf 1332 0 0 3440 1409 ", "119 68 3320 nan 0 0 3440 1409 ", "nan 68 3320 1332 0 0 3440 1409 "] {
            XCTAssertNil(WindowFrameRules.autosavedFrame(string), string)
        }
    }

    // MARK: - Where the saved window goes

    /// A wide monitor and a TV to its right, as `NSScreen` gave them when the window opened on the TV.
    let monitor = CGRect(x: 0, y: 0, width: 3440, height: 1409), tv = CGRect(x: 3440, y: -169, width: 2560, height: 1373)
    let glassMin = CGSize(width: 170, height: 84)

    func testWindowSavedOnTheMonitorStaysThereAtFullWidth() {
        let saved = "119 68 3320 1332 0 0 3440 1409 ", frame = CGRect(x: 119, y: 68, width: 3320, height: 1332)
        XCTAssertEqual(WindowFrameRules.restoredFrame(saved, among: [monitor, tv], minSize: glassMin), frame)
        XCTAssertEqual(WindowFrameRules.restoredFrame(saved, among: [tv, monitor], minSize: glassMin), frame)
    }
    func testWindowSavedOnTheTVStaysOnTheTV() {
        XCTAssertEqual(WindowFrameRules.restoredFrame("3440 -168 2560 1332 3440 -236 2560 1409 ", among: [monitor, tv], minSize: glassMin),
                       CGRect(x: 3440, y: -168, width: 2560, height: 1332))
    }
    func testWindowWhoseScreenIsGoneGoesToTheMainScreen() {
        XCTAssertEqual(WindowFrameRules.restoredFrame("6100 200 1400 900 6000 0 1920 1080 ", among: [monitor, tv], minSize: glassMin),
                       CGRect(x: 2040, y: 200, width: 1400, height: 900))
    }
    func testNothingToRestoreIsNil() {
        XCTAssertNil(WindowFrameRules.restoredFrame(nil, among: [monitor, tv], minSize: glassMin))
        XCTAssertNil(WindowFrameRules.restoredFrame("garbage", among: [monitor, tv], minSize: glassMin))
        XCTAssertNil(WindowFrameRules.restoredFrame("119 68 3320 1332 0 0 3440 1409 ", among: [], minSize: glassMin))
    }
}
