import AppKit
import Observation
import SwiftUI
import Testing
@testable import Observatory

/// The Live tab's waterfall: its speed, its columns and its drawing.
@MainActor
struct CwSkimWaterfallTests {
    private static let span = (lo: 7_000_000.0, hi: 7_060_000.0)
    private static let bins = 512
    /// Two views of a waterfall, as the model knows them.
    private let card = NSObject(), floating = NSObject()

    private static func state(rows: Int = 20, enabled: Bool = true) -> CwSkimState {
        CwSkimState(enabled: enabled, status: enabled ? "skimming" : "off", vfoHz: 7_003_000,
                    spanLowHz: span.lo, spanHighHz: span.hi, spectrumRowsPerSecond: rows)
    }
    /// Noise with a line in it, different in every column.
    private static func column(_ serial: Int64, lowHz: Double = span.lo) -> CwSkimColumn {
        CwSkimColumn(serial: serial, lowHz: lowHz, binHz: 11.71875,
                     db: (0..<bins).map { $0 == 250 ? 40 : Float((Int(serial) * 7919 + $0 * 104_729) % 13) - 4 })
    }
    private static func columns(_ r: ClosedRange<Int64>) -> [CwSkimColumn] { r.map { column($0) } }

    /// Named after the test, as an emptied domain still leaves a file behind.
    private func scratch(_ test: String = #function, _ body: (UserDefaults) throws -> Void) rethrows {
        let name = "lyra-test-skim-\(test.prefix { $0 != "(" })"
        UserDefaults.standard.removePersistentDomain(forName: name)
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        try body(UserDefaults(suiteName: name)!)
    }

    // MARK: Speed

    @Test func sameAsSpectrumMovesAsFarAcrossTheScreenAsTheSpectrum() {
        func columns(_ rows: Int, _ pixels: Double) -> Double {
            CwSkimWaterfallSpeed.spectrum.columnsPerSecond(spectrumRowsPerSecond: rows, pixelsPerPoint: pixels)
        }
        // The Spectrum's rows are a screen pixel high, the skimmer's columns a point wide.
        #expect(columns(20, 2) == 10)
        #expect(columns(20, 1) == 20)
        #expect(columns(120, 2) == 60)
        // A card drawn at 0.8 of its size needs a quarter more columns.
        #expect(columns(20, 1.6) == 12.5)
        // Within what the engine makes.
        #expect(columns(120, 1) == 60)
        #expect(columns(1, 2) == 1)
    }

    @Test func theFixedSpeedsDoNotFollowTheSpectrum() {
        let speeds = CwSkimWaterfallSpeed.allCases.filter { $0 != .spectrum }.map {
            $0.columnsPerSecond(spectrumRowsPerSecond: 77, pixelsPerPoint: 2)
        }
        #expect(speeds == [2, 5, 10, 40])
    }

    @Test func theSpeedStartsAtTodaysAndIsRemembered() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            #expect(model.waterfallSpeed == .slow)
            model.waterfallShown(true, in: card)
            #expect(mock.columnsPerSecondCalls.last == 2)
            model.setWaterfallSpeed(.fastest)
            #expect(mock.columnsPerSecondCalls.last == 40)      // at once
            #expect(CwSkimModel(backend: mock, defaults: d).waterfallSpeed == .fastest)
        }
    }

    /// Lyra Glass registers its own default, which a choice made by the operator outranks.
    @Test func aRegisteredDefaultHoldsUntilTheOperatorChooses() {
        scratch { d in
            // Registered defaults are the whole process's, so they are put back.
            let before = d.volatileDomain(forName: UserDefaults.registrationDomain)
            defer { d.setVolatileDomain(before, forName: UserDefaults.registrationDomain) }
            d.register(defaults: [CwSkimWaterfallSpeed.defaultsKey: CwSkimWaterfallSpeed.spectrum.rawValue])
            let model = CwSkimModel(backend: MockCwSkimBackend(Self.state()), defaults: d)
            #expect(model.waterfallSpeed == .spectrum)
            model.setWaterfallSpeed(.slow)
            #expect(CwSkimModel(backend: MockCwSkimBackend(Self.state()), defaults: d).waterfallSpeed == .slow)
        }
    }

    @Test func sameAsSpectrumFollowsTheSpectrumsSettingLive() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state(rows: 20))
            let model = CwSkimModel(backend: mock, defaults: d)
            model.setWaterfallSpeed(.spectrum)
            model.waterfallShown(true, in: card)
            #expect(mock.columnsPerSecondCalls.last == 10)
            mock.state = Self.state(rows: 50)
            model.reload()
            #expect(mock.columnsPerSecondCalls.last == 25)
            model.setWaterfallScale(pixelsPerPoint: 1)
            #expect(mock.columnsPerSecondCalls.last == 50)
        }
    }

    // MARK: Only while on screen

    @Test func theEngineMakesColumnsOnlyWhileAWaterfallIsOnScreen() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            #expect(mock.columnsPerSecondCalls == [0])
            model.waterfallShown(true, in: card)
            // A card moving to its own window: the new view comes before the old one goes.
            model.waterfallShown(true, in: floating)
            model.waterfallShown(false, in: card)
            #expect(mock.columnsPerSecondCalls == [0, 2])
            model.panelShown(false)                              // a closed window keeps its views
            #expect(mock.columnsPerSecondCalls == [0, 2, 0])
            model.panelShown(true)
            model.waterfallShown(false, in: floating)                          // the Spots tab
            #expect(mock.columnsPerSecondCalls == [0, 2, 0, 2, 0])
            mock.columns = Self.columns(1...3)
            model.columnsArrived()
            #expect(model.waterfall.isEmpty)
        }
    }

    @Test func aViewThatSaysItTwiceOrGoesWithoutAWordLeavesNothingRunning() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            model.waterfallShown(true, in: card)
            model.waterfallShown(true, in: card)
            model.waterfallShown(false, in: card)
            #expect(mock.columnsPerSecondCalls == [0, 2, 0])
            model.waterfallShown(false, in: card)
            model.waterfallShown(true, in: card)
            #expect(mock.columnsPerSecondCalls == [0, 2, 0, 2])
            model.waterfallShown(false, in: card)
            autoreleasepool { model.waterfallShown(true, in: NSObject()) }   // gone at once
            mock.columns = Self.columns(1...3)
            model.columnsArrived()                               // the next column finds nobody there
            #expect(mock.columnsPerSecondCalls.last == 0)
            #expect(model.waterfall.isEmpty)
        }
    }

    @Test func anEngineThatComesLateIsToldTheSpeed() {
        scratch { d in
            let mock = MockCwSkimBackend(nil)
            let model = CwSkimModel(backend: mock, defaults: d)
            model.waterfallShown(true, in: card)
            #expect(mock.columnsPerSecondCalls.isEmpty)
            mock.state = Self.state()
            model.reload()
            #expect(mock.columnsPerSecondCalls == [2])
        }
    }

    // MARK: Columns

    @Test func eachNewColumnIsKeptOnceAndTheOldestScrollOff() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            model.waterfallShown(true, in: card)
            mock.columns = Self.columns(1...1)
            model.columnsArrived()
            model.columnsArrived()                               // nothing new: not kept twice
            model.reload()
            #expect(model.waterfall.map(\.serial) == [1])
            mock.columns = Self.columns(1...4)                   // three at once
            model.columnsArrived()
            #expect(model.waterfall.map(\.serial) == [1, 2, 3, 4])
            let last = Int64(CwSkimModel.waterfallColumns + 5)
            for s in 5...last {
                mock.columns = Self.columns(max(1, s - 119)...s)
                model.columnsArrived()
            }
            #expect(model.waterfall.map(\.serial) == Array(6...last))
        }
    }

    @Test func aWaterfallShownAgainStartsEmptyAndGoesOn() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            model.waterfallShown(true, in: card)
            mock.columns = Self.columns(1...3)
            model.columnsArrived()
            model.waterfallShown(false, in: card)
            #expect(model.waterfall.isEmpty)
            model.waterfallShown(true, in: card)
            mock.columns = Self.columns(1...5)
            model.columnsArrived()
            #expect(model.waterfall.map(\.serial) == [4, 5])
        }
    }

    /// Columns the engine made for an earlier look would stand against the new ones as if no time had
    /// passed between.
    @Test func whatWasMadeBeforeAWaterfallCameOnScreenIsNotDrawn() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            mock.columns = Self.columns(1...3)                   // another reader's
            model.waterfallShown(true, in: card)
            #expect(mock.columnReads == 0)                       // their number is enough
            model.columnsArrived()
            #expect(model.waterfall.isEmpty)
            mock.columns = Self.columns(1...4)
            model.columnsArrived()
            #expect(model.waterfall.map(\.serial) == [4])
            mock.columns = Self.columns(1...6)                   // made, but not read before it went
            model.waterfallShown(false, in: card)
            model.waterfallShown(true, in: card)
            mock.columns = Self.columns(1...7)
            model.columnsArrived()
            #expect(model.waterfall.map(\.serial) == [7])
        }
    }

    @Test func nothingIsRedrawnWhenNothingCame() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            model.waterfallShown(true, in: card)
            mock.columns = Self.columns(1...3)
            model.columnsArrived()
            nonisolated(unsafe) var changes = 0
            withObservationTracking { _ = model.waterfall; _ = model.state } onChange: { changes += 1 }
            model.columnsArrived()
            model.reload()
            #expect(changes == 0)
            mock.columns = Self.columns(1...4)
            model.columnsArrived()
            #expect(changes == 1)
        }
    }

    /// Ten columns a second must not redraw the rows, the scale and the spots.
    @Test func aNewColumnLeavesTheRestOfThePanelAlone() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            model.waterfallShown(true, in: card)
            nonisolated(unsafe) var changes = 0
            withObservationTracking { _ = model.state; _ = model.liveSlice; _ = model.spottedCalls } onChange: { changes += 1 }
            mock.columns = Self.columns(1...4)
            model.columnsArrived()
            #expect(model.waterfall.count == 4 && changes == 0)
        }
    }

    // MARK: Drawing

    private static let slice = CwSkimSlice(centreHz: 7_003_000, widthHz: 5_000)

    private static func bytes(_ image: CGImage?) -> Data? { image?.dataProvider?.data as Data? }

    @Test func paintingColumnByColumnGivesThePictureAWholePaintDoes() throws {
        let all = Self.columns(1...200)
        let painter = CwSkimWaterfallPainter()
        var shown: CGImage?
        for end in [1, 2, 5, 119, 120, 121, 127, 200] {
            let now = Array(all[..<end].suffix(CwSkimModel.waterfallColumns))
            shown = painter.image(now, slice: Self.slice)
            #expect(try #require(Self.bytes(shown)) == Self.bytes(CwSkimWaterfallPainter().image(now, slice: Self.slice)))
        }
        #expect(shown?.width == CwSkimModel.waterfallColumns)
    }

    @Test func onlyNewColumnsArePaintedAndNoneTwice() {
        let painter = CwSkimWaterfallPainter()
        let first = painter.image(Self.columns(1...50), slice: Self.slice)
        #expect(painter.paintedColumns == 50)
        #expect(painter.image(Self.columns(1...50), slice: Self.slice) === first)
        #expect(painter.paintedColumns == 50)
        _ = painter.image(Self.columns(1...53), slice: Self.slice)
        #expect(painter.paintedColumns == 53)
        // The VFO moved: everything, once.
        _ = painter.image(Self.columns(1...53), slice: CwSkimSlice(centreHz: 7_003_500, widthHz: 5_000))
        #expect(painter.paintedColumns == 106)
    }

    @Test func aColumnLandsAtItsFrequencyWhereverItsSpanBegan() throws {
        // The same signal, before and after the receiver's centre moved ten bins.
        var moved = Self.column(2, lowHz: Self.span.lo + 10 * 11.71875)
        moved.db = [Float](repeating: 0, count: Self.bins)
        moved.db[240] = 40
        let image = try #require(CwSkimWaterfallPainter().image([Self.column(1), moved], slice: Self.slice))
        let px = try #require(Self.bytes(image))
        func brightest(_ x: Int) -> Int? { (0..<image.height).max { px[$0 * image.width * 4 + x * 4] < px[$1 * image.width * 4 + x * 4] } }
        #expect(brightest(118) == brightest(119))
        // Bitmap rows run up from the slice's low edge.
        let hz = Self.span.lo + 250 * 11.71875
        #expect(abs(Double(try #require(brightest(119))) - (hz - Self.slice.lowHz) / 11.71875) <= 1)
    }

    /// A column's `lowHz` is the middle of its first bin. The scale and the spot labels both go by
    /// `CwSkimLive.y`, so a line has to be there too, to half a bin.
    @Test func aLineIsDrawnWhereTheScaleAndTheSpotLabelsPutIt() throws {
        // Slices that begin at different places within a bin, as tuning leaves them.
        for slice in (0..<5).map({ CwSkimSlice(centreHz: 7_003_000 + Double($0) * 2.5, widthHz: $0 % 2 == 0 ? 5_000 : 1_000) }) {
            for bin in stride(from: Int((slice.lowHz - Self.span.lo) / 11.71875) + 2, to: Int((slice.highHz - Self.span.lo) / 11.71875) - 2, by: 7) {
                var column = Self.column(1)
                column.db = [Float](repeating: 0, count: Self.bins)
                guard bin < Self.bins else { continue }
                column.db[bin] = 40
                let image = try #require(CwSkimWaterfallPainter().image([column], slice: slice))
                let px = try #require(Self.bytes(image))
                let lit = (0..<image.height).filter { px[$0 * image.width * 4 + 119 * 4 + 2] > 100 }
                let row = try #require(lit.first)
                // The rows fill the height, the lowest frequency at the bottom.
                let drawn = CGFloat(image.height) - (CGFloat(row + (lit.last ?? row)) / 2 + 0.5)
                let y = CwSkimLive.y(hz: Self.span.lo + Double(bin) * 11.71875, slice: slice, height: CGFloat(image.height))
                #expect(abs(drawn - y) <= 0.51, "bin \(bin) of a \(slice.widthHz) Hz slice")
            }
        }
    }

    @Test func weakSignalsShowAndStrongOnesDoNotAllLookTheSame() {
        let b = { CwSkimWaterfallPainter.brightness(db: $0) }
        #expect(b(0) == 0)
        #expect(b(8) > 0.3)
        #expect(b(20) - b(8) > 0.2 && b(35) - b(20) > 0.15 && b(50) - b(35) > 0.15)
        #expect(b(50) == 1 && b(90) == 1)
    }

    // MARK: On screen

    /// The card's scale has to come through SwiftUI, and the views have to report themselves.
    @Test func thePanelTellsTheEngineItsSpeedAndScaleWhileItIsUp() throws {
        try scratch { d in
            let mock = MockCwSkimBackend(Self.state(rows: 20))
            let model = CwSkimModel(backend: mock, defaults: d)
            model.setWaterfallSpeed(.spectrum)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let half = CwSkimPanelView(model: model).frame(width: 640, height: 480)
                .scaleEffect(0.5, anchor: .topLeading)
            window.contentView = NSHostingView(rootView: half)
            window.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let pixels = Double(window.backingScaleFactor) * 0.5
            #expect(mock.columnsPerSecondCalls.last == 20 / pixels)
            window.contentView = NSView()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            #expect(mock.columnsPerSecondCalls.last == 0)
            window.close()
        }
    }

    /// SwiftUI says nothing when a window that keeps its views is closed or ordered out.
    @Test func aWindowPutAwayWithItsViewsStopsTheColumnsUntilItIsBack() {
        scratch { d in
            let mock = MockCwSkimBackend(Self.state())
            let model = CwSkimModel(backend: mock, defaults: d)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: CwSkimPanelView(model: model).frame(width: 640, height: 480))
            @MainActor func speed(after change: () -> Void) -> Double? {
                change()
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                return mock.columnsPerSecondCalls.last
            }
            #expect(speed { window.orderFront(nil) } == 2)
            #expect(speed { window.orderOut(nil) } == 0)
            #expect(speed { window.orderFront(nil) } == 2)
            #expect(speed { window.close() } == 0)
        }
    }
}
