import XCTest
@testable import Observatory

final class DisplayAreaLayoutTests: XCTestCase {
    private func sum(_ l: DisplayAreaLayout) -> CGFloat { l.spectrum + l.waterfall + l.subSpectrum + l.subWaterfall + l.terrain }
    func testReferenceSizeDefault() {
        XCTAssertEqual(DisplayAreaLayout.compute(height: 646),
                       DisplayAreaLayout(spectrum: 218, waterfall: 132, subSpectrum: 0, subWaterfall: 0, terrain: 210))
    }
    func testPartsFillHeightInEveryCombination() {
        for h: CGFloat in [346, 500, 646, 1000] { for layout in DisplayLayout.allCases { for sub in [false, true] { for t in [false, true] {
            let l = DisplayAreaLayout.compute(height: h, layout: layout, subVisible: sub, terrainExpanded: t)
            XCTAssertEqual(sum(l) + DisplayAreaLayout.fixed(subVisible: sub), h, accuracy: 0.5, "\(h) \(layout) \(sub) \(t)")
            for v in [l.spectrum, l.waterfall, l.subSpectrum, l.subWaterfall, l.terrain] { XCTAssertGreaterThanOrEqual(v, 0) }
        } } } }
    }
    func testHiddenPanesAreZero() {
        let so = DisplayAreaLayout.compute(height: 646, layout: .spectrumOnly, subVisible: true)
        XCTAssertEqual(so.waterfall, 0); XCTAssertEqual(so.subWaterfall, 0)
        let wo = DisplayAreaLayout.compute(height: 646, layout: .waterfallOnly, subVisible: true)
        XCTAssertEqual(wo.spectrum, 0); XCTAssertEqual(wo.subSpectrum, 0)
        let noSub = DisplayAreaLayout.compute(height: 646)
        XCTAssertEqual(noSub.subSpectrum, 0); XCTAssertEqual(noSub.subWaterfall, 0)
        XCTAssertEqual(DisplayAreaLayout.compute(height: 646, terrainExpanded: false).terrain, 0)
    }
    func testSubStacksShareEqually() {
        let l = DisplayAreaLayout.compute(height: 646, subVisible: true)
        XCTAssertEqual(l.spectrum, l.subSpectrum, accuracy: 0.001); XCTAssertEqual(l.waterfall, l.subWaterfall, accuracy: 0.001)
    }
    func testShorterThanFixedIsAllZero() {
        XCTAssertEqual(sum(DisplayAreaLayout.compute(height: 40, subVisible: true)), 0)
    }
    func testSubWithoutSpectrumKeepsOneStack() {
        var d = RadioSnapshot.sample.display
        d.subSpectrumAvailable = false
        XCTAssertFalse(d.showsSubStack(subEnabled: true))
        let l = DisplayAreaLayout.compute(height: 646, subVisible: d.showsSubStack(subEnabled: true))
        XCTAssertEqual(l.subSpectrum, 0); XCTAssertEqual(l.subWaterfall, 0)
        XCTAssertEqual(l, DisplayAreaLayout.compute(height: 646))
        d.subSpectrumAvailable = true
        XCTAssertTrue(d.showsSubStack(subEnabled: true))
        XCTAssertFalse(d.showsSubStack(subEnabled: false))
    }

    // MARK: The operator's terrain height (the divider between the traces and the audio terrain)

    func testTheOperatorsTerrainHeightIsHonouredWhenThereIsRoom() {
        let l = DisplayAreaLayout.compute(height: 900, terrainHeight: 300)
        XCTAssertEqual(l.terrain, 300, accuracy: 0.001)
        XCTAssertEqual(sum(l) + DisplayAreaLayout.fixed(subVisible: false), 900, accuracy: 0.5)
        // The waterfall keeps its usual height; the spectrum takes the rest.
        XCTAssertEqual(l.waterfall, DisplayAreaLayout.idealWaterfall, accuracy: 0.001)
    }

    func testDraggingTheTerrainDownMakesTheSpectrumLarger() {
        let up = DisplayAreaLayout.compute(height: 900, terrainHeight: 300)
        let down = DisplayAreaLayout.compute(height: 900, terrainHeight: 200)
        XCTAssertEqual(down.spectrum - up.spectrum, 100, accuracy: 0.001)
        XCTAssertEqual(down.waterfall, up.waterfall, accuracy: 0.001)
        let sub = DisplayAreaLayout.compute(height: 1100, subVisible: true, terrainHeight: 150)
        XCTAssertEqual(sub.spectrum, sub.subSpectrum, accuracy: 0.001)
        XCTAssertEqual(sub.waterfall, DisplayAreaLayout.idealWaterfall, accuracy: 0.001)
    }

    func testNoOperatorHeightKeepsTheAutomaticSplit() {
        XCTAssertEqual(DisplayAreaLayout.compute(height: 646, terrainHeight: nil), DisplayAreaLayout.compute(height: 646))
    }

    func testTheTerrainKeepsItsMinimum() {
        XCTAssertEqual(DisplayAreaLayout.compute(height: 900, terrainHeight: 10).terrain, DisplayAreaLayout.minTerrain, accuracy: 0.001)
    }

    func testTheSpectrumKeepsRoomForTheWholeSpotStaircase() {
        for sub in [false, true] { for layout in DisplayLayout.allCases {
            let l = DisplayAreaLayout.compute(height: 1000, layout: layout, subVisible: sub, terrainHeight: 5000)
            XCTAssertEqual(sum(l) + DisplayAreaLayout.fixed(subVisible: sub), 1000, accuracy: 0.5, "\(layout) \(sub)")
            if layout != .waterfallOnly {
                XCTAssertEqual(SpotStaircase.stepCount(paneHeight: l.spectrum), SpotStaircase.maxSteps, "\(layout) \(sub)")
                if sub { XCTAssertEqual(SpotStaircase.stepCount(paneHeight: l.subSpectrum), SpotStaircase.maxSteps) }
            }
            if layout != .spectrumOnly { XCTAssertGreaterThanOrEqual(l.waterfall, DisplayAreaLayout.minWaterfall - 0.001) }
        } }
    }

    func testTheDividerRangeMatchesWhatComputeHonours() {
        let range = DisplayAreaLayout.terrainRange(height: 900)
        XCTAssertEqual(range.lowerBound, DisplayAreaLayout.minTerrain)
        XCTAssertEqual(DisplayAreaLayout.compute(height: 900, terrainHeight: 99_999).terrain, range.upperBound, accuracy: 0.001)
        // 900 less the toolbar, scale and terrain header, less a spectrum with the whole staircase and the least waterfall.
        XCTAssertEqual(range.upperBound, 900 - DisplayAreaLayout.fixed(subVisible: false)
                       - DisplayAreaLayout.staircaseSpectrum - DisplayAreaLayout.minWaterfall, accuracy: 0.001)
    }

    func testAWindowTooShortForTheDividerFallsBackToTheAutomaticSplit() {
        XCTAssertEqual(DisplayAreaLayout.compute(height: 346, subVisible: true, terrainHeight: 300),
                       DisplayAreaLayout.compute(height: 346, subVisible: true))
    }

    func testAHiddenTerrainIgnoresTheOperatorsHeight() {
        XCTAssertEqual(DisplayAreaLayout.compute(height: 900, terrainExpanded: false, terrainHeight: 300),
                       DisplayAreaLayout.compute(height: 900, terrainExpanded: false))
    }
}
