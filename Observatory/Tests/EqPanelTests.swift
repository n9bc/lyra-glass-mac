import CoreGraphics
import Foundation
import Testing
@testable import Observatory

struct EqGraphScaleTests {
    @Test func rangeFollowsTheBandwidth() {
        let ssb = EqGraphScale(bandwidthHz: 2800, mode: "USB")
        #expect(ssb.edgeHz == 2800)
        #expect(ssb.fMax == 4000)   // 2800 × 1.15 is under the 4 kHz floor
        let wide = EqGraphScale(bandwidthHz: 6000, mode: "LSB")
        #expect(abs(wide.fMax - 6900) < 0.001)
        #expect(EqGraphScale(bandwidthHz: 20_000, mode: "USB").fMax == 12_000)
    }

    @Test func doubleSidebandModesHalveTheEdge() {
        #expect(EqGraphScale(bandwidthHz: 8000, mode: "am").edgeHz == 4000)
        #expect(EqGraphScale(bandwidthHz: 8000, mode: "SAM").edgeHz == 4000)
        #expect(EqGraphScale(bandwidthHz: 8000, mode: "DIGU").edgeHz == 8000)
    }

    @Test func noBandwidthShowsTheWidestRange() {
        let s = EqGraphScale(bandwidthHz: 0, mode: "")
        #expect(s.edgeHz == 0)
        #expect(s.fMax == 12_000)
    }

    @Test func frequencyAndGainMapBothWays() {
        let s = EqGraphScale(bandwidthHz: 2800, mode: "USB")
        let w: CGFloat = 800, h: CGFloat = 300
        #expect(s.x(forFreq: EqGraphScale.fMin, width: w) == 0)
        #expect(abs(s.x(forFreq: s.fMax, width: w) - w) < 0.001)
        for f in [50.0, 440, 1000, 3500] {
            #expect(abs(s.freq(forX: s.x(forFreq: f, width: w), width: w) - f) < 0.001)
        }
        #expect(s.y(forGain: 15, height: h) == 0)
        #expect(s.y(forGain: 0, height: h) == 150)
        #expect(s.y(forGain: -15, height: h) == 300)
        #expect(abs(s.gain(forY: s.y(forGain: 4.5, height: h), height: h) - 4.5) < 0.001)
        // Off the graph clamps to its ends.
        #expect(s.freq(forX: -50, width: w) == EqGraphScale.fMin)
        #expect(abs(s.freq(forX: w + 50, width: w) - s.fMax) < 0.001)
    }

    @Test func nodesStayInsideTheBox() {
        let s = EqGraphScale(bandwidthHz: 2800, mode: "USB")
        #expect(s.clampNodeY(-40, height: 200) == EqGraphScale.nodeInset)
        #expect(s.clampNodeY(500, height: 200) == 200 - EqGraphScale.nodeInset)
        #expect(s.clampNodeY(90, height: 200) == 90)
    }

    @Test func gridShowsOnlyFrequenciesInRange() {
        #expect(EqGraphScale(bandwidthHz: 2800, mode: "USB").visibleGrid == [50, 100, 200, 500, 1000, 2000])
        #expect(EqGraphScale(bandwidthHz: 0, mode: "").visibleGrid.last == 10000)
    }

    @Test func formatsFrequencies() {
        #expect(EqGraphScale.format(50) == "50")
        #expect(EqGraphScale.format(999.6) == "1000")
        #expect(EqGraphScale.format(1000) == "1.00k")
        #expect(EqGraphScale.format(2450) == "2.45k")
        #expect(EqGraphScale.format(12_000) == "12.0k")
    }

    @Test func samplesSpreadEvenlyOnTheLogAxis() {
        let s = EqGraphScale(bandwidthHz: 2800, mode: "USB")
        let f = s.sampleFrequencies(count: 5)
        #expect(f.count == 5)
        #expect(f.first == EqGraphScale.fMin)
        #expect(abs(f.last! - s.fMax) < 0.001)
        let ratios = zip(f.dropFirst(), f).map { $0 / $1 }
        #expect(ratios.allSatisfy { abs($0 - ratios[0]) < 1e-9 })
    }

    @Test func bandMaxReadsTheBinsInRangeAndNeverDC() {
        // 5 bins over 0…24 kHz: 0, 6k, 12k, 18k, 24k.
        let bins: [Float] = [10, -30, -20, -50, -60]
        #expect(EqGraphScale.bandMax(bins, lo: 0, hi: 7000, nyquist: 24_000) == -20)
        #expect(EqGraphScale.bandMax(bins, lo: 18_000, hi: 24_000, nyquist: 24_000) == -50)
        #expect(EqGraphScale.bandMax([], lo: 0, hi: 1, nyquist: 24_000) == -200)
    }

    @Test func rtaBarsCoverTheRange() {
        let s = EqGraphScale(bandwidthHz: 2800, mode: "USB")
        let bars = s.rtaBands()
        #expect(bars.count == 28)
        #expect(bars.first!.lo == EqGraphScale.fMin)
        #expect(abs(bars.last!.hi - s.fMax) < 0.001)
        #expect(zip(bars.dropFirst(), bars).allSatisfy { abs($0.lo - $1.hi) < 1e-6 })
    }
}

struct EqAnalyzerProcessingTests {
    @Test func peakHoldHangsThenFalls() {
        var hold = EqPeakHold()
        hold.feed([-10], decay: .fast)
        #expect(hold.levels == [-10])
        // Fast hangs 8 frames, then falls 1.5 dB a frame, never below the signal.
        for _ in 0..<8 { hold.feed([-40], decay: .fast) }
        #expect(hold.levels == [-10])
        hold.feed([-40], decay: .fast)
        #expect(hold.levels == [-11.5])
        hold.feed([-5], decay: .fast)
        #expect(hold.levels == [-5])
    }

    @Test func liveTracksAndHoldNeverFalls() {
        var live = EqPeakHold()
        live.feed([-10], decay: .live)
        live.feed([-40], decay: .live)
        #expect(live.levels == [-40])
        var hold = EqPeakHold()
        hold.feed([-10], decay: .hold)
        for _ in 0..<500 { hold.feed([-90], decay: .hold) }
        #expect(hold.levels == [-10])
    }

    @Test func peakHoldRestartsWhenTheFrameSizeChanges() {
        var hold = EqPeakHold()
        hold.feed([0, 0], decay: .medium)
        hold.feed([-3, -4, -5], decay: .medium)
        #expect(hold.levels == [-3, -4, -5])
        hold.reset()
        #expect(hold.levels.isEmpty)
    }

    @Test func autoRangeAttacksAtOnceAndReleasesSlowly() {
        var r = EqAutoRange()
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        // -20 dBFS + 16 dB headroom → -4, rounded up to 0.
        #expect(r.update(loudestDb: -20, at: t0) == 0)
        #expect(r.update(loudestDb: 5, at: t0.addingTimeInterval(0.04)) == 30)
        // The loud frame goes; 3 dB/s release: after 1 s the envelope is 2 dB → top 20.
        #expect(r.update(loudestDb: -60, at: t0.addingTimeInterval(1.04)) == 20)
        #expect(abs(r.envelopeDb - 2) < 1e-9)
    }

    @Test func autoRangeNeverZoomsIntoTheNoise() {
        #expect(EqAutoRange.top(envelopeDb: -120) == -40)
        #expect(EqAutoRange.top(envelopeDb: -56) == -40)
        #expect(EqAutoRange.top(envelopeDb: -55) == -30)
    }

    @Test func spectrumScaleSpansOneHundredDb() {
        let s = EqSpectrumScale(topDb: 10)
        #expect(s.y(forDb: 10, height: 200) == 0)
        #expect(s.y(forDb: -90, height: 200) == 200)
        #expect(s.y(forDb: -40, height: 200) == 100)
        #expect(s.y(forDb: 50, height: 200) == 0)
        #expect(s.pinkNoiseDb(at: 2000) == s.pinkNoiseDb(at: 1000) - 3)
    }
}

@MainActor
struct EqPanelModelTests {
    @Test func readsTheEngineState() {
        let backend = MockEqBackend()
        let model = EqPanelModel(side: .rx, backend: backend)
        #expect(model.state?.bands.count == 10)
        #expect(model.response.count == EqPanelModel.responseSamples)
        #expect(model.responseAtBands.count == 10)
    }

    @Test func editsGoToTheEngineAndComeBack() {
        let backend = MockEqBackend()
        let model = EqPanelModel(side: .rx, backend: backend)
        backend.onChange = { _ in model.reload() }
        model.apply(.gain(3, 6))
        #expect(backend.edits.last?.edit == .gain(3, 6))
        #expect(backend.edits.last?.side == .rx)
        #expect(model.state?.bands[3].gainDb == 6)
        #expect(backend.states[.tx]?.bands[3].gainDb == 0)   // the other side is untouched
    }

    @Test func draggingAGainlessBandMovesOnlyItsFrequency() {
        let backend = MockEqBackend()
        let model = EqPanelModel(side: .rx, backend: backend)
        backend.onChange = { _ in model.reload() }
        model.apply(.type(0, .highPass))
        model.drag(band: 0, toFreq: 120, gain: 9)
        #expect(model.state?.bands[0].freqHz == 120)
        #expect(model.state?.bands[0].gainDb == 0)
        model.drag(band: 1, toFreq: 99_999, gain: 40)
        #expect(model.state?.bands[1].freqHz == EqLimits.freqHz.upperBound)
        #expect(model.state?.bands[1].gainDb == EqLimits.gainDb.upperBound)
    }

    @Test func theWheelScalesQWithinItsLimits() {
        let backend = MockEqBackend()
        let model = EqPanelModel(side: .rx, backend: backend)
        backend.onChange = { _ in model.reload() }
        model.nudgeQ(band: 2, notches: 1)
        #expect(abs(model.state!.bands[2].q - 1.15) < 1e-9)
        model.nudgeQ(band: 2, notches: -2)
        #expect(abs(model.state!.bands[2].q - 1.15 * 0.87 * 0.87) < 1e-9)
        model.nudgeQ(band: 2, notches: 60)
        #expect(model.state?.bands[2].q == EqLimits.q.upperBound)
    }

    @Test func nodesOfGainlessBandsRideTheCurve() {
        let backend = MockEqBackend()
        let model = EqPanelModel(side: .rx, backend: backend)
        backend.onChange = { _ in model.reload() }
        model.apply(.gain(4, 5))
        #expect(model.nodeGain(4) == 5)
        model.apply(.type(4, .lowPass))
        #expect(model.nodeGain(4) == model.responseAtBands[4])
    }

    @Test func analyzerFramesWaitUntilThePanelIsShown() {
        let backend = MockEqBackend()
        backend.spectrum = Array(repeating: -30, count: 513)
        let model = EqPanelModel(side: .rx, backend: backend)
        model.spectrumFrame()
        #expect(model.spectrumAfter.isEmpty)
        model.isVisible = true
        model.spectrumFrame()
        #expect(model.spectrumAfter.count == 513)
        #expect(model.spectrumScale.topDb == -10)   // -30 + 16 = -14, up to the next 10
    }

    @Test func accumulateOffDropsTheHeldLine() {
        let backend = MockEqBackend()
        backend.spectrum = Array(repeating: -30, count: 513)
        let model = EqPanelModel(side: .rx, backend: backend)
        backend.onChange = { _ in model.reload() }
        model.isVisible = true
        model.apply(.accumulate(true))
        model.spectrumFrame()
        #expect(model.peakAfter.levels.count == 513)
        model.apply(.accumulate(false))
        #expect(model.peakAfter.levels.isEmpty)
    }

    @Test func modeBypassDiffersBySide() {
        #expect(EqSide.rx.bypassedInMode("digu"))
        #expect(!EqSide.rx.bypassedInMode("CWU"))
        #expect(EqSide.tx.bypassedInMode("CWU"))
        #expect(!EqSide.tx.bypassedInMode("USB"))
    }

    @Test func gainlessTypesAreThePassFilters() {
        #expect(EqFilterType.allCases.filter { !$0.usesGain } == [.lowPass, .highPass, .bandPass])
        #expect(EqFilterType(rawValue: 6) == .notch)   // the engine's ParamEq::Type order
    }
}

@MainActor
struct NativePanelsTests {
    @Test func nativePanelsReplaceTheirQtDockInTheOpenList() {
        let merged = NativePanels.mergeOpen(qt: ["Recorder", "RX EQ", "Amp"], native: [])
        #expect(merged == ["Recorder"])
        #expect(NativePanels.mergeOpen(qt: ["Recorder"], native: ["RX EQ"]) == ["Recorder", "RX EQ"])
        #expect(NativePanels.mergeOpen(qt: ["EQ", "Recorder"], native: []) == ["Recorder"])
    }

    @Test func onlyRegisteredNamesAreHandled() {
        let panels = NativePanels()
        #expect(!panels.handles("RX EQ"))
        #expect(!panels.toggle("RX EQ"))
        panels.install(eq: MockEqBackend(), objects: MockPanelObjectBackend())
        #expect(panels.handles("RX EQ"))
        #expect(panels.handles("EQ"))
        #expect(panels.handles("Speech"))
        #expect(panels.handles("Combinator"))
        #expect(panels.handles("Plating"))
        #expect(panels.handles("Tuner"))
        #expect(panels.handles("CW Decoder"))
        #expect(panels.handles("QSO"))
        // The eSSB Coach was retired: no native panel, and the engine no longer lists it.
        #expect(!panels.handles("eSSB"))
        #expect(panels.handles("QRV"))
        #expect(panels.handles("Freq cal"))
        #expect(panels.handles("Voice Keyer"))
        #expect(panels.handles("CW"))
        #expect(panels.handles("PureSignal"))
        #expect(panels.handles("Amp"))
        #expect(!panels.handles("Recorder"))
        #expect(!panels.toggle("Recorder"))
    }
}
