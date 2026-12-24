import Foundation
import Testing
@testable import Observatory

/// Peak labels with audio frequency and dB (ported from the Qt panadapter's peak flags).
struct PeakLabelTests {
    /// A flat -100 dB spectrum with carriers at the given bin -> dB pairs.
    private func spectrum(bins: Int = 4096, _ carriers: [Int: Float]) -> [Float] {
        var s = [Float](repeating: -100, count: bins)
        for (bin, db) in carriers { s[bin] = db }
        return s
    }

    private func peaks(_ s: [Float], columns: Int = 800, passband: Range<Int> = 0..<800,
                       nf: Double? = nil) -> [SpectrumPeak] {
        s.withUnsafeBufferPointer {
            SpectrumTraceProcessor.findPeaks($0, columns: columns, passband: passband, noiseFloorDb: nf)
        }
    }

    @Test func strongestFirstAndOnlyAboveTheThreshold() {
        // Columns are 4096/800 bins wide: bin 2048 is column 400.
        let found = peaks(spectrum([2048: -60, 1024: -70, 3072: -97]))
        // -97 is only 3 dB over the -100 floor, under the 6 dB minimum.
        #expect(found.map(\.db) == [-60, -70])
        #expect(abs(found[0].frac - 0.5) < 0.002 && abs(found[1].frac - 0.25) < 0.002)
    }

    @Test func noiseFloorRaisesTheBar() {
        // With a measured floor of -75, a peak must reach -67.
        let found = peaks(spectrum([2048: -60, 1024: -70]), nf: -75)
        #expect(found.map(\.db) == [-60])
    }

    @Test func onlyInsideThePassband() {
        let found = peaks(spectrum([2048: -60, 1024: -50]), passband: 380..<480)
        #expect(found.map(\.db) == [-60])
    }

    @Test func neighboursWithinTheSpacingAreDropped() {
        // 10 columns apart (about 51 bins): only the stronger stays.
        let found = peaks(spectrum([2048: -60, 2099: -65, 2560: -66]))
        #expect(found.map(\.db) == [-60, -66])
    }

    @Test func atMostEight() {
        var carriers: [Int: Float] = [:]
        for k in 0..<12 { carriers[200 + k * 300] = -60 - Float(k) }
        #expect(peaks(spectrum(carriers)).count == SpectrumTraceProcessor.maxPeakLabels)
    }

    @Test func tooNarrowFindsNothing() {
        #expect(peaks(spectrum([2048: -60]), columns: 10).isEmpty)
        #expect(peaks(spectrum([2048: -60]), passband: 395..<405).isEmpty)
    }

    @Test func audioFrequencyIsTheDistanceFromZeroBeat() {
        // A 24 kHz span; the zero beat is at its centre (no CTUN).
        let hz = SpectrumTraceProcessor.peakAudioHz(frac: 0.55, lowHz: 14_188_000, highHz: 14_212_000,
                                                    zeroBeatHz: 14_200_000)
        #expect(abs(hz - 1_200) < 0.01)
        // Below the zero beat (LSB) reads the same way.
        let lsb = SpectrumTraceProcessor.peakAudioHz(frac: 0.45, lowHz: 14_188_000, highHz: 14_212_000,
                                                     zeroBeatHz: 14_200_000)
        #expect(abs(lsb - 1_200) < 0.01)
    }

    @Test func labelsReadAsQtWroteThem() {
        #expect(SpectrumTraceProcessor.peakHzText(743) == "740 Hz")
        #expect(SpectrumTraceProcessor.peakHzText(1_840) == "1.8 kHz")
        #expect(SpectrumTraceProcessor.peakDbText(-62.4) == "-62")
        #expect(SpectrumTraceProcessor.peakDbText(3.2) == "+3")
    }

    @MainActor @Test func settingsReachTheBridgeAndNeedPeakHold() {
        var e = EngineState.idle
        e.radio.rx1Hz = 14_200_000
        e.display.spanHz = 24_000
        e.display.iqRateHz = 192_000
        e.display.passbandLowHz = 100
        e.display.passbandHighHz = 2_900
        e.display.peakShowAudioHz = true
        e.display.peakRGB = 0x123456
        var snap = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                               now: Date(timeIntervalSince1970: 0),
                                               timeZone: TimeZone(identifier: "UTC")!).display
        #expect(snap.peakLabels == PeakLabelSettings(showAudioHz: true, showDb: false, rgb: 0x123456))
        #expect(snap.mainZeroBeatHz == 14_200_000)
        // Qt drew peak flags on RX1 only.
        #expect(!snap.view(for: .sub).peakLabels.any)

        let bridge = SpectrumBridge.mock()
        snap.peakHold = .off
        bridge.apply(snap)
        #expect(!bridge.peakLabelsActive)
        snap.peakHold = .hold
        bridge.apply(snap)
        #expect(bridge.peakLabelsActive)
        // The passband 14.200 100 to 14.202 900 inside 14.188 to 14.212.
        #expect(abs(bridge.peakBand.lowerBound - 12_100.0 / 24_000) < 1e-9)
        #expect(abs(bridge.peakBand.upperBound - 14_900.0 / 24_000) < 1e-9)
        // Turning the labels off clears any peaks already found.
        bridge.publishPeaks([SpectrumPeak(frac: 0.5, db: -60, audioHz: 600)])
        snap.peakLabels.showAudioHz = false
        bridge.apply(snap)
        #expect(bridge.peakMarks.isEmpty)
    }

    @Test func flagsAlternateRowsAndStayAboveTheirSignal() {
        // One line lands where Qt put it; two lines push the second row clear of the first.
        #expect(PeakLabelsView.flagTop(rank: 0, lines: 1) == 20 && PeakLabelsView.flagTop(rank: 1, lines: 1) == 38)
        #expect(PeakLabelsView.flagTop(rank: 1, lines: 2) == 51)
        // Rows go by place from the left, not by strength, so neighbours alternate.
        let marks = [SpectrumPeak(frac: 0.52, db: -42, audioHz: 480),
                     SpectrumPeak(frac: 0.61, db: -71, audioHz: 2_640),
                     SpectrumPeak(frac: 0.56, db: -88, audioHz: 1_440)]
        #expect(PeakLabelsView.leftToRightRanks(marks) == [0, 2, 1])
        // A peak at the ceiling would sit under its own label, so it is pushed below it.
        #expect(PeakLabelsView.signalY(db: -20, dbFloor: -130, dbCeiling: -20, height: 300, labelBottom: 46) == 50)
        #expect(PeakLabelsView.signalY(db: -75, dbFloor: -130, dbCeiling: -20, height: 300, labelBottom: 46) == 150)
    }
}
