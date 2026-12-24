import AppKit
import XCTest
@testable import Observatory

/// The terrain's frequency axis follows the Main receive filter (user report 2026-11-24: "the audio
/// terrain does not lock to the RX/TX BW"). Filter edges are `WdspEngine::computePassband`'s.
final class TerrainAxisTests: XCTestCase {
    /// USB, LSB, CWU, CWL, AM and a wide ESSB filter, as the engine reports them.
    private let filters: [(name: String, lo: Double, hi: Double)] = [
        ("USB 2.7k", 150, 2_850), ("LSB 2.7k", -2_850, -150), ("CWU 500", 350, 850),
        ("CWL 500", -850, -350), ("AM 10k", -5_000, 5_000), ("ESSB", 50, 3_500),
        ("CW 50", 575, 625), ("zero width", 600, 600), ("wide", -30_000, 30_000),
    ]

    /// The band the listener hears: edge magnitudes, from 0 when the filter straddles the carrier.
    private func audioBand(_ lo: Double, _ hi: Double) -> ClosedRange<Double> {
        lo < 0 && hi > 0 ? 0...max(-lo, hi) : min(abs(lo), abs(hi))...max(abs(lo), abs(hi))
    }

    func testAxisCoversTheWholeAudibleFilterBand() {
        for f in filters {
            let a = TerrainAxis.forFilter(lowOffsetHz: f.lo, highOffsetHz: f.hi)
            let band = audioBand(f.lo, f.hi).clamped(to: 0...TerrainAxis.maxHz)
            XCTAssertLessThanOrEqual(a.lowHz, band.lowerBound, f.name)
            XCTAssertGreaterThanOrEqual(a.highHz, band.upperBound, f.name)
        }
    }

    func testAxisStaysInsideTheAudioRateAndHasWidth() {
        for f in filters {
            let a = TerrainAxis.forFilter(lowOffsetHz: f.lo, highOffsetHz: f.hi)
            XCTAssertGreaterThanOrEqual(a.lowHz, 0, f.name)
            XCTAssertLessThanOrEqual(a.highHz, TerrainAxis.maxHz, f.name)
            XCTAssertGreaterThan(a.widthHz, 0, f.name)
        }
    }

    /// Locked to the filter: a filter of 500 Hz or more fills at least half the axis.
    func testTheFilterFillsMostOfTheAxis() {
        for f in filters where audioBand(f.lo, f.hi).upperBound - audioBand(f.lo, f.hi).lowerBound >= 500
            && f.name != "wide" {
            let a = TerrainAxis.forFilter(lowOffsetHz: f.lo, highOffsetHz: f.hi)
            let band = audioBand(f.lo, f.hi)
            XCTAssertGreaterThanOrEqual((band.upperBound - band.lowerBound) / a.widthHz, 0.5, f.name)
        }
    }

    func testMirroredSidebandsShareAnAxis() {
        XCTAssertEqual(TerrainAxis.forFilter(lowOffsetHz: 150, highOffsetHz: 2_850),
                       TerrainAxis.forFilter(lowOffsetHz: -2_850, highOffsetHz: -150))
        XCTAssertEqual(TerrainAxis.forFilter(lowOffsetHz: 350, highOffsetHz: 850),
                       TerrainAxis.forFilter(lowOffsetHz: -850, highOffsetHz: -350))
    }

    /// A non-finite edge must never reach the STFT, where it would trap converting a bin position.
    func testNonFiniteEdgesFallBack() {
        XCTAssertEqual(TerrainAxis.forFilter(lowOffsetHz: .nan, highOffsetHz: 2_850), .fallback)
        XCTAssertEqual(TerrainAxis.forFilter(lowOffsetHz: 150, highOffsetHz: .infinity), .fallback)
    }

    func testFallbackTicksMatchTheFixedLabels() {
        XCTAssertEqual(TerrainAxis.fallback.ticks().map(\.label),
                       ["0", "500", "1 k", "1.5 k", "2 k", "2.5 k", "3 k Hz"])
    }

    func testTicksOnANarrowAxis() {
        let ticks = TerrainAxis(lowHz: 380, highHz: 820).ticks()
        XCTAssertEqual(ticks.map(\.hz), [400, 500, 600, 700, 800])
        XCTAssertEqual(ticks.map(\.label), ["400", "500", "600", "700", "800 Hz"])
        XCTAssertEqual(TerrainAxis(lowHz: 0, highHz: 5_500).ticks().map(\.label),
                       ["0", "1 k", "2 k", "3 k", "4 k", "5 k Hz"])
    }

    func testRangeText() {
        XCTAssertEqual(TerrainAxis.fallback.rangeText, "0\u{2013}3 kHz")
        XCTAssertEqual(TerrainAxis(lowHz: 380, highHz: 820).rangeText, "380\u{2013}820 Hz")
        XCTAssertEqual(TerrainAxis(lowHz: 100, highHz: 2_900).rangeText, "100 Hz\u{2013}2.9 kHz")
        XCTAssertEqual(TerrainAxis(lowHz: 0, highHz: 5_500).rangeText, "0\u{2013}5.5 kHz")
        XCTAssertEqual(TerrainAxis(lowHz: 1_200, highHz: 3_400).rangeText, "1.2\u{2013}3.4 kHz")
    }

    /// The range reads to 10 Hz, and the unit follows the rounded edges.
    func testRangeTextToTenHertz() {
        XCTAssertEqual(TerrainAxis(lowHz: 850, highHz: 1_150).rangeText, "850 Hz\u{2013}1.15 kHz")
        XCTAssertEqual(TerrainAxis(lowHz: 1_050, highHz: 1_350).rangeText, "1.05\u{2013}1.35 kHz")
        XCTAssertEqual(TerrainAxis(lowHz: 0, highHz: 3_070).rangeText, "0\u{2013}3.07 kHz")
        XCTAssertEqual(TerrainAxis(lowHz: 996, highHz: 1_500).rangeText, "1\u{2013}1.5 kHz")
        XCTAssertEqual(TerrainAxis(lowHz: 380, highHz: 996).rangeText, "380 Hz\u{2013}1 kHz")
    }

    /// FM's filter edges are its IF deviation width (16 kHz here), not its audio: the terrain
    /// shows the demodulator's own 240-3300 Hz band. Other modes take the filter's axis, and the
    /// fallback while the edges are unknown.
    func testFMShowsTheDemodulatedAudioBand() {
        let wide = -8_000.0...8_000.0
        XCTAssertEqual(TerrainAxis.forReceiver(mode: .fm, filterHz: wide), .fmAudio)
        XCTAssertEqual(TerrainAxis.forReceiver(mode: .fm, filterHz: nil), .fmAudio)
        XCTAssertLessThanOrEqual(TerrainAxis.fmAudio.lowHz, 240)
        XCTAssertGreaterThanOrEqual(TerrainAxis.fmAudio.highHz, 3_300)
        XCTAssertLessThan(TerrainAxis.fmAudio.highHz, 4_000)
        XCTAssertEqual(TerrainAxis.forReceiver(mode: .am, filterHz: wide),
                       .forFilter(lowOffsetHz: -8_000, highOffsetHz: 8_000))
        XCTAssertEqual(TerrainAxis.forReceiver(mode: .usb, filterHz: nil), .fallback)
    }

    /// An axis that ends on a tick puts its last label ("1.15 k Hz") at the pane's edge; it is
    /// moved in so none of it is clipped. The fallback's labels need no move.
    func testEdgeLabelsStayInsideThePane() {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for axis in [TerrainAxis(lowHz: 850, highHz: 1_150), TerrainAxis(lowHz: 500, highHz: 1_100), .fallback] {
            for width: CGFloat in [600, 1_100] {
                for tick in axis.ticks() {
                    let measured = (tick.label as NSString).size(withAttributes: [.font: font]).width
                    XCTAssertLessThanOrEqual(measured, CGFloat(tick.label.count) * AudioTerrainView.labelCharWidthPt,
                                             tick.label)
                    let x = AudioTerrainView.labelCentreX(fraction: axis.fraction(ofHz: tick.hz),
                                                          text: tick.label, width: width)
                    XCTAssertGreaterThanOrEqual(x - measured / 2, 0, "\(axis) \(width) \(tick.label)")
                    XCTAssertLessThanOrEqual(x + measured / 2, width, "\(axis) \(width) \(tick.label)")
                }
            }
        }
        for tick in TerrainAxis.fallback.ticks() {
            let f = TerrainAxis.fallback.fraction(ofHz: tick.hz)
            XCTAssertEqual(AudioTerrainView.labelCentreX(fraction: f, text: tick.label, width: 600),
                           AudioTerrainView.labelX(fraction: f, width: 600), tick.label)
        }
    }

    func testRemapOntoTheSameAxisKeepsTheRow() {
        let row: [Float] = [1, 2, 3, 4]
        XCTAssertEqual(TerrainAxis.fallback.remap(row, from: .fallback), row)
    }

    func testRemapOntoANarrowerAxisInterpolates() {
        // 0-3 kHz over 201 points is 15 Hz a point; the value is the point's index.
        let row = (0..<201).map { Float($0) }
        let narrow = TerrainAxis(lowHz: 1_500, highHz: 3_000)
        let out = narrow.remap(row, from: .fallback)
        XCTAssertEqual(out.count, 201)
        for p in 0..<201 {
            XCTAssertEqual(out[p], 100 + Float(p) / 2, accuracy: 1e-3, "point \(p)")
        }
    }

    func testRemapOutsideTheOldAxisTakesTheRowFloor() {
        var row = [Float](repeating: -50, count: 201)
        row[100] = -20
        let out = TerrainAxis.fallback.remap(row, from: TerrainAxis(lowHz: 1_000, highHz: 2_000))
        // 1 kHz is point 67 of 0-3 kHz, 2 kHz point 133; outside them nothing was measured.
        XCTAssertEqual(out[0], -50)
        XCTAssertEqual(out[200], -50)
        XCTAssertEqual(out[100], -20, accuracy: 1e-3, "1.5 kHz keeps the peak")
    }

    func testHistorySetAxisMovesEveryRow() {
        var h = TerrainHistory()
        let row = (0..<201).map { Float($0) }
        h.push(row); h.push(row)
        h.setAxis(TerrainAxis(lowHz: 1_500, highHz: 3_000))
        XCTAssertEqual(h.grid.count, 2)
        XCTAssertEqual(h.grid[1][0], 100, accuracy: 1e-3)
    }

    /// A row made for the axis before a change is drawn on the current one.
    func testARowMadeForAnOlderAxisIsDrawnOnTheCurrentOne() {
        var h = TerrainHistory()
        h.setAxis(TerrainAxis(lowHz: 1_500, highHz: 3_000))
        h.push((0..<201).map { Float($0) }, madeFor: .fallback)
        XCTAssertEqual(h.grid[0][0], 100, accuracy: 1e-3)
    }

    /// Dragging a passband edge sends dozens of small axis changes. Each row is moved once, from
    /// the axis it was made for, so the drag never smears a peak, and going back restores it.
    func testManySmallAxisChangesMoveEachRowOnce() {
        var row = [Float](repeating: -100, count: 201)
        row[100] = -20
        var h = TerrainHistory()
        h.push(row)
        var last = TerrainAxis.fallback
        for step in 1...50 {
            last = TerrainAxis(lowHz: Double(step) * 7, highHz: 3_000 + Double(step) * 3)
            h.setAxis(last)
        }
        var once = TerrainHistory()
        once.push(row)
        once.setAxis(last)
        XCTAssertEqual(h.grid, once.grid)
        h.setAxis(.fallback)
        XCTAssertEqual(h.grid, [row])
    }
}
