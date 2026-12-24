import XCTest
@testable import Observatory

/// The ADC overload ladder (quiet, amber "seen recently", red "sustained") and the A-ATT cue
/// that replaces it while Auto owns the front end, as the Qt audio panel draws them.
final class OverloadLampTests: XCTestCase {
    private func map(_ e: EngineState, phase: ConnectionPhase = .streaming) -> FrontEndSnapshot {
        LiveSnapshotMapper.snapshot(from: e, phase: phase, vfoLocked: false,
                                    now: Date(timeIntervalSince1970: 0), timeZone: .gmt).frontEnd
    }

    func testEngineTierMapsOntoTheLadder() {
        XCTAssertEqual(OverloadTier(engine: 0), .quiet)
        XCTAssertEqual(OverloadTier(engine: 1), .recent)
        XCTAssertEqual(OverloadTier(engine: 2), .sustained)
        XCTAssertEqual(OverloadTier(engine: 5), .sustained, "held inside the ladder")
        XCTAssertEqual(OverloadTier(engine: -1), .quiet)
    }

    func testMapperCarriesTheTierOnlyWhileStreaming() {
        var e = EngineState.idle
        e.frontEnd.adcOverloadTier = 1
        XCTAssertEqual(map(e).overloadTier, .recent)
        e.frontEnd.adcOverloadTier = 2
        e.frontEnd.adcOverload = true
        XCTAssertEqual(map(e).overloadTier, .sustained)
        XCTAssertEqual(map(e).overload, true, "the old bool still maps")
        XCTAssertNil(map(e, phase: .stalled).overloadTier)
        XCTAssertNil(map(e, phase: .disconnected).overload)
    }

    func testLadderText() {
        let quiet = ReceiverColumnContent.overloadText(.quiet, autoOn: false, p2: false)
        XCTAssertEqual(quiet.detail, "No overload")
        XCTAssertEqual(quiet.lamp, "ADC ok")
        XCTAssertEqual(quiet.tone, .quiet)

        let recent = ReceiverColumnContent.overloadText(.recent, autoOn: false, p2: false)
        XCTAssertEqual(recent.detail, "Overload seen recently")
        XCTAssertEqual(recent.lamp, "ADC clipped")
        XCTAssertEqual(recent.tone, .recent)

        let sustained = ReceiverColumnContent.overloadText(.sustained, autoOn: false, p2: false)
        XCTAssertEqual(sustained.detail, "Overload")
        XCTAssertEqual(sustained.lamp, "ADC overload")
        XCTAssertEqual(sustained.tone, .sustained)
        XCTAssertTrue(sustained.help.contains("Reduce LNA"))

        let unknown = ReceiverColumnContent.overloadText(nil, autoOn: false, p2: false)
        XCTAssertEqual(unknown.detail, "Overload not reported")
        XCTAssertEqual(unknown.lamp, "ADC \u{2014}")
        XCTAssertEqual(unknown.tone, .unknown)
    }

    func testAutoReplacesTheAlarmWithAAtt() {
        for tier in [OverloadTier.quiet, .recent, .sustained] {
            let t = ReceiverColumnContent.overloadText(tier, autoOn: true, p2: false)
            XCTAssertEqual(t.lamp, "A-ATT", "\(tier)")
            XCTAssertEqual(t.tone, .autoAttenuator, "\(tier)")
            XCTAssertEqual(t.detail, "Auto attenuator on")
            XCTAssertTrue(t.help.contains("Auto-LNA"))
        }
        let p2 = ReceiverColumnContent.overloadText(.sustained, autoOn: true, p2: true)
        XCTAssertEqual(p2.lamp, "A-ATT")
        XCTAssertTrue(p2.help.contains("Auto Step"))
    }
}
