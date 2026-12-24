import CoreGraphics
import Testing
@testable import Observatory

/// The staircase spot labels step down into, and the overflow count for those it has no room for.
/// Glossary: CONTEXT.md, "Console and spots".
@Suite struct SpotStaircaseTests {
    private func spot(_ id: String, x: CGFloat, width: CGFloat = 40, worked: Bool = false,
                      addedMs: Int64 = 0) -> SpotLabelItem {
        SpotLabelItem(id: id, x: x, width: width, isLandmark: false, worked: worked, addedMs: addedMs)
    }

    @Test func labelsThatOverlapStepDownOneStepEach() {
        // Three 40 pt labels centred 10 pt apart: each overlaps the ones before it.
        let p = SpotStaircase.place([spot("A", x: 100), spot("B", x: 110), spot("C", x: 120)],
                                    steps: 5, maxLabels: 0)
        #expect(p.steps == ["A": 0, "B": 1, "C": 2])
        #expect(p.overflow.isEmpty)
    }

    @Test func aLabelWithNoStepFreeGoesToTheOverflowInsteadOfOverlapping() {
        let p = SpotStaircase.place([spot("A", x: 100, addedMs: 3), spot("B", x: 105, addedMs: 2),
                                     spot("C", x: 110, addedMs: 1)],
                                    steps: 2, maxLabels: 0)
        #expect(p.steps.count == 2)
        #expect(p.overflow.count == 1)
        #expect(Set(p.steps.values) == [0, 1])
    }

    @Test func theOldestSpotGivesWayWhenNoneIsWorked() {
        // A is leftmost but oldest: it gives way, not C, which merely comes last by frequency.
        let p = SpotStaircase.place([spot("A", x: 100, addedMs: 1), spot("B", x: 105, addedMs: 2),
                                     spot("C", x: 110, addedMs: 3)],
                                    steps: 2, maxLabels: 0)
        #expect(p.overflow == ["A"])
        #expect(p.steps == ["B": 0, "C": 1])
    }

    @Test func aWorkedSpotGivesWayBeforeAnOlderOne() {
        let p = SpotStaircase.place([spot("A", x: 100, addedMs: 1), spot("B", x: 105, worked: true, addedMs: 9),
                                     spot("C", x: 110, addedMs: 3)],
                                    steps: 2, maxLabels: 0)
        #expect(p.overflow == ["B"])
        #expect(p.steps == ["A": 0, "C": 1])
    }

    @Test func onlyLabelsInTheCrowdGiveWay() {
        // D is old but stands alone far away: it keeps its place while the crowd at 100 sheds one.
        let p = SpotStaircase.place([spot("D", x: 400, addedMs: 0), spot("A", x: 100, addedMs: 1),
                                     spot("B", x: 105, addedMs: 2), spot("C", x: 110, addedMs: 3)],
                                    steps: 2, maxLabels: 0)
        #expect(p.overflow == ["A"])
        #expect(p.steps["D"] == 0)
    }

    @Test func overTheMaximumWorkedThenOldestSpotsGoToTheOverflowFirst() {
        // Far apart, so every one would fit; the maximum of 2 alone sends two away.
        let p = SpotStaircase.place([spot("A", x: 100, addedMs: 1), spot("B", x: 300, worked: true, addedMs: 9),
                                     spot("C", x: 500, addedMs: 3), spot("D", x: 700, addedMs: 4)],
                                    steps: 5, maxLabels: 2)
        #expect(p.overflow == ["B", "A"])
        #expect(p.steps == ["C": 0, "D": 0])
    }

    @Test func landmarksAreNotCountedAgainstTheMaximum() {
        var beacon = spot("14.100", x: 100)
        beacon.isLandmark = true
        let p = SpotStaircase.place([beacon, spot("A", x: 300, addedMs: 1), spot("B", x: 500, addedMs: 2)],
                                    steps: 5, maxLabels: 1)
        #expect(p.overflow == ["A"])
        #expect(p.steps == ["14.100": 0, "B": 0])
    }

    @Test func noMaximumWhenItIsZero() {
        let p = SpotStaircase.place((0..<40).map { spot("S\($0)", x: CGFloat($0) * 50) },
                                    steps: 5, maxLabels: 0)
        #expect(p.overflow.isEmpty)
    }

    @Test func theSpectrumHeightDecidesHowManyStepsThereAreUpToFive() {
        // Steps start under the band-plan strip at y 26 and are 18 pt tall.
        #expect(SpotStaircase.stepCount(paneHeight: 30) == 0)
        #expect(SpotStaircase.stepCount(paneHeight: 44) == 1)
        #expect(SpotStaircase.stepCount(paneHeight: 79) == 2)
        #expect(SpotStaircase.stepCount(paneHeight: 116) == 5)
        #expect(SpotStaircase.stepCount(paneHeight: 900) == 5)
        #expect(SpotStaircase.stepCount(paneHeight: .infinity) == 5)
        #expect(SpotStaircase.stepY(0) == 26)
        #expect(SpotStaircase.stepY(4) == 98)
    }

    @Test func theOverflowCountKeepsItsCornerOfTheTopStepClear() {
        // The "+N" sits at the right end of the top step; a label reaching under it steps down.
        let p = SpotStaircase.place([spot("A", x: 100), spot("B", x: 480)],
                                    steps: 5, maxLabels: 0, topStepEndsAt: 450)
        #expect(p.steps == ["A": 0, "B": 1])
    }

    @Test func labelWidthsComeFromTheFontAndGrowWithAFlag() {
        let three = SpotLabelMetrics.width(label: "K1A", flag: nil)
        let six = SpotLabelMetrics.width(label: "K1ABCD", flag: nil)
        #expect(SpotLabelMetrics.width(label: "K1ABCD", flag: nil) == six)
        let flagged = SpotLabelMetrics.width(label: "K1ABCD", flag: "\u{1F1FA}\u{1F1F8}")
        // Monospaced: three more characters add three equal advances, about 6.6 pt each at 11 pt.
        #expect(six - three > 18 && six - three < 24)
        // Padding: 5 pt each side plus the 1 pt border each side.
        #expect(three > 3 * 6 + 12)
        #expect(flagged > six + 10)
    }

    @Test func theSpectrumKeepsTheOverflowCornerClearOnlyWhenThereIsAnOverflow() {
        let axis = FrequencyAxis(lowHz: 7_000_000, highHz: 7_100_000, width: 1000)
        // A spot at the very right end sits on the top step while nothing overflows...
        let edge = Spot(call: "EDGE", frequencyHz: 7_099_000, kind: .dx, addedMs: 50)
        let alone = SpectrumOverlayControls.layout([edge], axis: axis, height: 200, maxLabels: 30) { _ in 40 }
        #expect(alone.steps[edge.id] == 0)
        // ...and steps down once a crowd elsewhere sends a label to the "+N".
        let crowd = (0..<6).map { Spot(call: "C\($0)", frequencyHz: 7_010_000 + Int64($0) * 100, kind: .dx, addedMs: Int64($0)) }
        let busy = SpectrumOverlayControls.layout(crowd + [edge], axis: axis, height: 200, maxLabels: 30) { _ in 40 }
        #expect(busy.overflow == ["C0@7010000"])
        #expect(busy.steps[edge.id] == 1)
    }

    @Test func onTheSpectrumAWorkedSpotGivesWayFirst() {
        let axis = FrequencyAxis(lowHz: 7_000_000, highHz: 7_100_000, width: 1000)
        var worked = Spot(call: "W1AW", frequencyHz: 7_010_000, kind: .dx, addedMs: 99)
        worked.worked = true
        let fresh = Spot(call: "K1ABC", frequencyHz: 7_010_100, kind: .dx, addedMs: 1)
        let p = SpectrumOverlayControls.layout([worked, fresh], axis: axis, height: 44, maxLabels: 30) { _ in 40 }
        #expect(p.overflow == [worked.id])
    }

    @Test func workedSpotsAreDrawnDimmedButStayClickable() {
        #expect(SpectrumOverlayControls.labelOpacity(worked: true) < 0.6)
        #expect(SpectrumOverlayControls.labelOpacity(worked: false) == 1)
    }
}
