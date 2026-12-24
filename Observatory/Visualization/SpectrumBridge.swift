import Foundation
import Observation

/// One receiver's spectrum view state, shared by its renderer and its dB grid: which receiver
/// to draw, the pump that supplies frames, and the display settings from the snapshot.
@Observable @MainActor
final class SpectrumBridge {
    static let maxBins = 4096

    /// Shared by both stacks; the pump de-duplicates their pulls.
    @ObservationIgnored let pump: SpectrumPump
    @ObservationIgnored let receiver: ReceiverID
    /// Whether the Sub stack is on screen, so the pump pulls the Sub streams.
    @ObservationIgnored var pullsSub = false

    /// The trace's colours, dark to bright (exactly five). Lyra's own unless the app sets others.
    @ObservationIgnored var traceStops = LyraDS.Palette.spectrumStops { didSet { traceStopsEpoch &+= 1 } }
    @ObservationIgnored private(set) var traceStopsEpoch: UInt64 = 0

    /// dB range being drawn. Follows `dbRange` unless it is auto, in which case the renderer
    /// publishes the auto-fit range here so the grid labels match the trace.
    var dbFloor: Double = -130
    var dbCeiling: Double = -20
    /// The snapshot's settings, applied by `apply(_:)`; defaults match the Qt panadapter.
    @ObservationIgnored private(set) var dbRange = DbRange(floor: -130, ceiling: -20, auto: false)
    @ObservationIgnored private(set) var peakHold: PeakHoldSetting = .off
    @ObservationIgnored private(set) var peakDecayDbps = 10.0
    @ObservationIgnored private(set) var smoothing = 0
    /// The waterfall's own settings (its range is independent of the spectrum's).
    @ObservationIgnored private(set) var waterfallRange = DbRange(floor: -120, ceiling: -20, auto: false)
    @ObservationIgnored private(set) var waterfallRowsPerSecond = 20
    @ObservationIgnored private(set) var waterfallColors: WaterfallColors = .custom(baseRGB: 0x30B0FF)
    /// Bump when the waterfall history must be dropped / the colour table rebuilt; the renderer
    /// compares them with what it last saw.
    @ObservationIgnored private(set) var waterfallClearEpoch: UInt64 = 0
    @ObservationIgnored private(set) var waterfallColorEpoch: UInt64 = 0
    /// Bumped by `clearPeaks()`; the renderer wipes its held peaks when it sees a new value.
    @ObservationIgnored private(set) var peakClearEpoch: UInt64 = 0
    @ObservationIgnored private var lastDisplay: DisplaySnapshot?
    /// Grid brightness (0-100) and the frame rate to aim for; observed, so the grid and the
    /// Metal views follow a change.
    private(set) var gridLevel = 35
    private(set) var targetFps = 60
    /// Whether the connection is streaming; the stack dims its live panes while it is not.
    private(set) var isStreaming = true
    /// The noise-floor line: whether it shows, its colour (0xRRGGBB), and the floor the
    /// renderer measured (nil while hidden or with no frame to measure).
    private(set) var noiseFloorVisible = true
    private(set) var noiseFloorRGB: UInt32 = 0x78C88C
    private(set) var noiseFloorDb: Double?
    /// The peak labels: what they show, and the peaks the renderer found (empty while hidden).
    private(set) var peakLabels = PeakLabelSettings()
    private(set) var peakMarks: [SpectrumPeak] = []
    /// Where the renderer looks for peaks (the receive passband, as fractions of the span) and
    /// what a peak's audio frequency is measured against.
    @ObservationIgnored private(set) var peakBand: ClosedRange<Double> = 0...1
    @ObservationIgnored private(set) var spanLowHz: Int64 = 0
    @ObservationIgnored private(set) var spanHighHz: Int64 = 0
    @ObservationIgnored private(set) var zeroBeatHz: Int64 = 0

    /// Peak labels need peak hold (they read its trace) and something to show, as in Qt.
    var peakLabelsActive: Bool { peakHold != .off && peakLabels.any }

    init(pump: SpectrumPump, receiver: ReceiverID = .main) {
        self.pump = pump
        self.receiver = receiver
    }

    convenience init(source: any SpectrumSource, receiver: ReceiverID = .main) {
        self.init(pump: SpectrumPump(source: source), receiver: receiver)
    }

    /// Takes the engine-owned display settings from the snapshot.
    func apply(_ display: DisplaySnapshot) {
        dbRange = display.dbRange
        peakHold = display.peakHold
        peakDecayDbps = display.peakDecayDbps
        smoothing = display.smoothing
        waterfallRange = display.waterfallRange
        waterfallRowsPerSecond = display.waterfallRowsPerSecond
        if let last = lastDisplay {
            if WaterfallHistoryPolicy.shouldClear(old: last, new: display) { waterfallClearEpoch &+= 1 }
            if last.waterfallColors != display.waterfallColors { waterfallColorEpoch &+= 1 }
        }
        waterfallColors = display.waterfallColors
        if gridLevel != display.gridLevel { gridLevel = display.gridLevel }
        if targetFps != display.targetFps { targetFps = display.targetFps }
        if noiseFloorVisible != display.noiseFloorVisible {
            noiseFloorVisible = display.noiseFloorVisible
            if !noiseFloorVisible { noiseFloorDb = nil }
        }
        if noiseFloorRGB != display.noiseFloorRGB { noiseFloorRGB = display.noiseFloorRGB }
        if peakLabels != display.peakLabels { peakLabels = display.peakLabels }
        spanLowHz = display.spanLowHz
        spanHighHz = display.spanHighHz
        zeroBeatHz = display.mainZeroBeatHz
        peakBand = Self.band(display.mainPassband, lowHz: display.spanLowHz, highHz: display.spanHighHz)
        if !peakLabelsActive { publishPeaks([]) }
        lastDisplay = display
        if !display.dbRange.auto {
            let r = Self.constrained(floor: display.dbRange.floor, ceiling: display.dbRange.ceiling)
            if dbFloor != r.floor { dbFloor = r.floor }
            if dbCeiling != r.ceiling { dbCeiling = r.ceiling }
        }
    }

    /// Asks the renderer to wipe the held peak trace (the toolbar's Clear button).
    func clearPeaks() {
        peakClearEpoch &+= 1
    }

    /// Follows the connection: stops (or resumes) the shared pump and tells the stack to dim.
    func setStreaming(_ streaming: Bool) {
        pump.isStreaming = streaming
        if isStreaming != streaming { isStreaming = streaming }
    }

    /// Publishes the auto-fit range for the grid, only when it moved enough to matter.
    func publishAutoRange(floor: Double, ceiling: Double) {
        guard abs(floor - dbFloor) >= 0.25 || abs(ceiling - dbCeiling) >= 0.25 else { return }
        dbFloor = floor
        dbCeiling = ceiling
    }

    /// Publishes the measured noise floor for the NF line, only when it moved enough to matter
    /// (a quarter dB) or appeared or went away.
    func publishNoiseFloor(_ db: Double?) {
        switch (noiseFloorDb, db) {
        case (nil, nil): return
        case let (old?, new?) where abs(new - old) < 0.25: return
        default: noiseFloorDb = db
        }
    }

    /// Publishes the peaks to label, only when they changed.
    func publishPeaks(_ peaks: [SpectrumPeak]) {
        if peaks != peakMarks { peakMarks = peaks }
    }

    /// `passband` as fractions of `lowHz...highHz`, clamped to the span.
    nonisolated static func band(_ passband: ClosedRange<Int64>, lowHz: Int64, highHz: Int64) -> ClosedRange<Double> {
        guard highHz > lowHz else { return 0...0 }
        let span = Double(highHz - lowHz)
        let a = min(max(Double(passband.lowerBound - lowHz) / span, 0), 1)
        let b = min(max(Double(passband.upperBound - lowHz) / span, 0), 1)
        return a...max(a, b)
    }

    /// Keeps the ceiling as given and pushes the floor down to preserve `minGap` dB.
    nonisolated static func constrained(floor: Double, ceiling: Double,
                                        minGap: Double = 10) -> (floor: Double, ceiling: Double) {
        ceiling - floor < minGap ? (ceiling - minGap, ceiling) : (floor, ceiling)
    }

    static func mock(receiver: ReceiverID = .main) -> SpectrumBridge {
        SpectrumBridge(source: SyntheticSpectrumSource(), receiver: receiver)
    }
}
