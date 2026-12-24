import Testing
@testable import Observatory

struct ConsoleSlimSliderTests {
    @Test func fractionClampsAndHandlesEmptyRanges() {
        #expect(ConsoleSlimSlider.fraction(5, in: 0...10) == 0.5)
        #expect(ConsoleSlimSlider.fraction(-3, in: 0...10) == 0)
        #expect(ConsoleSlimSlider.fraction(30, in: 0...10) == 1)
        #expect(ConsoleSlimSlider.fraction(2, in: 2...2) == 0)
        #expect(ConsoleSlimSlider.fraction(.nan, in: 0...10) == 0)
    }

    @Test func valueSnapsToTheStepFromTheRangeStart() {
        #expect(ConsoleSlimSlider.value(at: 0.5, in: -40...10, step: 1) == -15)
        #expect(ConsoleSlimSlider.value(at: 0.51, in: 0...100, step: 5) == 50)
        #expect(ConsoleSlimSlider.value(at: 1.2, in: 0...1, step: 0.01) == 1)
        #expect(ConsoleSlimSlider.value(at: -1, in: 1...16, step: 0) == 1)
        #expect(ConsoleSlimSlider.value(at: 0.25, in: 0...1, step: 0) == 0.25)
    }
}
