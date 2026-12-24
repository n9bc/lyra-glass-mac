import XCTest
@testable import Observatory

/// EMNR's AEPF and NPE, and NR-C's strength, floor, smoothing and FFT size: the ranges and
/// clamps are `WdspEngine`'s (and the Qt panel's), and the mapper carries what the engine reports.
final class NoiseTuningTests: XCTestCase {
    private func plan(_ c: RadioCommand, _ e: EngineState = .idle) -> [EngineCall] {
        LiveCommandPlanner.calls(for: c, state: e, vfoLocked: false)
    }

    private func map(_ e: EngineState) -> DSPSnapshot {
        LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                    now: Date(timeIntervalSince1970: 0), timeZone: .gmt).dsp
    }

    // MARK: Planner

    func testAepfAndNpePlanAndClamp() {
        XCTAssertEqual(plan(.setAEPF(false)), [.setAepfEnabled(false)])
        XCTAssertEqual(plan(.setAEPF(true)), [.setAepfEnabled(true)])
        XCTAssertEqual(plan(.setNPEMethod(1)), [.setNpeMethod(1)])
        XCTAssertEqual(plan(.setNPEMethod(7)), [.setNpeMethod(1)])
        XCTAssertEqual(plan(.setNPEMethod(-2)), [.setNpeMethod(0)])
    }

    func testNoiseLevelsClampToTheEngineRanges() {
        XCTAssertEqual(plan(.setDSPLevel(.noiseStrength, 2.3)), [.setNoiseStrength(2.3)])
        XCTAssertEqual(plan(.setDSPLevel(.noiseStrength, 0.2)), [.setNoiseStrength(1)])
        XCTAssertEqual(plan(.setDSPLevel(.noiseStrength, 9)), [.setNoiseStrength(5)])
        XCTAssertEqual(plan(.setDSPLevel(.noiseFloorDb, -17.6)), [.setNoiseFloorDb(-18)], "whole dB, as the slider steps")
        XCTAssertEqual(plan(.setDSPLevel(.noiseFloorDb, -45)), [.setNoiseFloorDb(-30)])
        XCTAssertEqual(plan(.setDSPLevel(.noiseFloorDb, 0)), [.setNoiseFloorDb(-3)])
        XCTAssertEqual(plan(.setDSPLevel(.noiseSmoothing, 0.35)), [.setNoiseSmoothing(0.35)])
        XCTAssertEqual(plan(.setDSPLevel(.noiseSmoothing, 1)), [.setNoiseSmoothing(0.95)])
        XCTAssertEqual(plan(.setDSPLevel(.noiseSmoothing, -1)), [.setNoiseSmoothing(0)])
        XCTAssertEqual(plan(.setDSPLevel(.noiseStrength, .nan)), [], "a NaN is never written")
        XCTAssertEqual(plan(.setDSPLevel(.noiseFloorDb, .infinity)), [])
    }

    func testFftSizeOnlyOfferedSizesAndOnlyAChange() {
        var e = EngineState.idle
        e.controls.noiseFftSize = 4096
        XCTAssertEqual(plan(.setNoiseFFTSize(8192), e), [.setNoiseFftSize(8192)])
        XCTAssertEqual(plan(.setNoiseFFTSize(2048), e), [.setNoiseFftSize(2048)])
        XCTAssertEqual(plan(.setNoiseFFTSize(4096), e), [], "the same size would still drop the profile path")
        XCTAssertEqual(plan(.setNoiseFFTSize(1024), e), [], "not a size the engine offers")
    }

    // MARK: Mapper

    func testMapperCarriesTheReportedTuning() {
        var e = EngineState.idle
        e.dsp.aepfEnabled = false
        e.dsp.npeMethod = 1
        e.controls.noiseStrength = 2.5
        e.controls.noiseFloorDb = -18
        e.controls.noiseSmoothing = 0.4
        e.controls.noiseFftSize = 8192
        let d = map(e)
        XCTAssertFalse(d.aepf)
        XCTAssertEqual(d.npeMethod, 1)
        XCTAssertEqual(d.noiseStrength, 2.5)
        XCTAssertEqual(d.noiseFloorDb, -18)
        XCTAssertEqual(d.noiseSmoothing, 0.4)
        XCTAssertEqual(d.noiseFftSize, 8192)
    }

    func testMapperShowsUnreportedTuningAsNil() {
        let d = map(.idle)
        XCTAssertNil(d.noiseStrength)
        XCTAssertNil(d.noiseFloorDb)
        XCTAssertNil(d.noiseSmoothing)
        XCTAssertNil(d.noiseFftSize, "0 is not reported")
    }

    // MARK: Mock

    func testMockClampsLevelsAndAFftChangeDropsTheProfile() {
        var s = RadioSnapshot.sample
        s = MockRadioBackend.applying(.setDSPLevel(.noiseStrength, 7), to: s)
        XCTAssertEqual(s.dsp.noiseStrength, 5)
        s = MockRadioBackend.applying(.setDSPLevel(.noiseFloorDb, -40), to: s)
        XCTAssertEqual(s.dsp.noiseFloorDb, -30)
        s = MockRadioBackend.applying(.setDSPLevel(.noiseSmoothing, 2), to: s)
        XCTAssertEqual(s.dsp.noiseSmoothing, 0.95)
        s = MockRadioBackend.applying(.setAEPF(false), to: s)
        XCTAssertFalse(s.dsp.aepf)
        s = MockRadioBackend.applying(.setNPEMethod(1), to: s)
        XCTAssertEqual(s.dsp.npeMethod, 1)

        s.dsp.noiseProfileValid = true
        s.dsp.noiseApply = true
        s.dsp.noiseActiveProfile = "40m"
        let same = MockRadioBackend.applying(.setNoiseFFTSize(4096), to: s)
        XCTAssertEqual(same, s, "the current size changes nothing")
        s = MockRadioBackend.applying(.setNoiseFFTSize(8192), to: s)
        XCTAssertEqual(s.dsp.noiseFftSize, 8192)
        XCTAssertFalse(s.dsp.noiseProfileValid)
        XCTAssertFalse(s.dsp.noiseApply)
        XCTAssertEqual(s.dsp.noiseActiveProfile, "")
    }

    // MARK: Console text

    func testConsoleText() {
        XCTAssertEqual(ReceiverColumnContent.npeText(0), "OSMS")
        XCTAssertEqual(ReceiverColumnContent.npeText(1), "MCRA")
        XCTAssertEqual(ReceiverColumnContent.npeText(9), "MCRA")
        XCTAssertEqual(ReceiverColumnContent.fftText(4096), "FFT 4096")
        XCTAssertEqual(ReceiverColumnContent.fftText(nil), "FFT \u{2014}")
        XCTAssertEqual(ReceiverColumnContent.strengthText(1), "1.0\u{00D7}")
        XCTAssertEqual(ReceiverColumnContent.strengthText(2.46), "2.5\u{00D7}")
        XCTAssertEqual(ReceiverColumnContent.floorText(-24), "\u{2212}24 dB")
    }

    func testAepfAndNpeStandDownWhileNnrRuns() {
        XCTAssertEqual(ReceiverColumnContent.emnrTuningStatus(.available, nnrOn: false), .available)
        XCTAssertEqual(ReceiverColumnContent.emnrTuningStatus(.mocked, nnrOn: false), .mocked)
        XCTAssertEqual(ReceiverColumnContent.emnrTuningStatus(.available, nnrOn: true),
                       .unavailable("AEPF and NPE tune EMNR; NNR is on instead"))
        XCTAssertEqual(ReceiverColumnContent.emnrTuningStatus(.unavailable("offline"), nnrOn: true),
                       .unavailable("offline"))
    }

    func testNpeMenuLightsOnlyWhileEmnrRuns() {
        XCTAssertTrue(ReceiverColumnContent.npeLit(nrOn: true, nnrOn: false))
        XCTAssertFalse(ReceiverColumnContent.npeLit(nrOn: false, nnrOn: false))
        XCTAssertFalse(ReceiverColumnContent.npeLit(nrOn: true, nnrOn: true))
        XCTAssertFalse(ReceiverColumnContent.npeLit(nrOn: false, nnrOn: true))
    }
}
