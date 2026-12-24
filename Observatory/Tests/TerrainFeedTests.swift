import XCTest
@testable import Observatory

@MainActor
private final class FakeTerrainSource: TerrainAudioSource {
    var flagCalls: [Bool] = []
    var handler: (@Sendable (UnsafeBufferPointer<Float>, Int, _ voice: Bool) -> Void)?
    func setConsoleAudioStreaming(_ on: Bool) { flagCalls.append(on) }
    func onConsoleAudio(_ handler: (@Sendable (UnsafeBufferPointer<Float>, Int, _ voice: Bool) -> Void)?) { self.handler = handler }

    /// Delivers `count` samples of a 1 kHz tone at 48 kHz.
    func feedTone(count: Int = 6_400, voice: Bool = false) {
        let tone = (0..<count).map { sinf(2 * .pi * 1_000 * Float($0) / 48_000) * 0.5 }
        tone.withUnsafeBufferPointer { handler?($0, 48_000, voice) }
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval = 100
    var now: TimeInterval { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ dt: TimeInterval) { lock.lock(); t += dt; lock.unlock() }
}

@MainActor
final class TerrainFeedTests: XCTestCase {
    private func makeFeed(_ source: FakeTerrainSource, clock: Clock = Clock()) -> TerrainFeed {
        TerrainFeed(source: source, clock: { clock.now })
    }

    /// The calm terrain is slower, looks at all of the audio, and its noise scatters less.
    func testTheCalmPaceIsSlowerAndSteadier() {
        XCTAssertEqual(TerrainPace.calm.rowSeconds, TerrainPace.standard.rowSeconds * 2, accuracy: 0.01)
        XCTAssertLessThan(TerrainPace.calm.lookSeconds, 4_096 / 48_000)
        var seed: UInt64 = 7
        func noise() -> [Float] {
            (0..<4_096).map { _ in
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Float(seed >> 40) / Float(1 << 24) - 0.5
            }
        }
        func scatter(_ looks: Int) -> Float {
            var stft = TerrainSTFT(), mean = TerrainRowMean(), rows: [[Float]] = []
            while rows.count < 12 {
                if let row = mean.add(noise().withUnsafeBufferPointer { stft.row(from: $0) }, of: looks) { rows.append(row) }
            }
            let all = rows.flatMap { $0[20..<180] }, middle = all.reduce(0, +) / Float(all.count)
            return (all.map { ($0 - middle) * ($0 - middle) }.reduce(0, +) / Float(all.count)).squareRoot()
        }
        XCTAssertLessThan(scatter(4), scatter(1) * 0.6)
    }

    func testARowIsTheMeanPowerOfItsLooks() {
        var mean = TerrainRowMean()
        XCTAssertEqual(mean.add([-10], of: 1), [-10])
        XCTAssertNil(mean.add([-10, -200], of: 2))
        let row = mean.add([-20, -200], of: 2)
        XCTAssertEqual(row?[0] ?? 0, 10 * log10f(0.055), accuracy: 1e-3)
        XCTAssertEqual(row?[1] ?? 0, -200, accuracy: 1e-2)
        // The next row starts afresh, and so does one whose range has another number of points.
        XCTAssertNil(mean.add([-10, -10], of: 2))
        XCTAssertNil(mean.add([-30], of: 2))
        XCTAssertEqual(mean.add([-30], of: 2)?[0] ?? 0, -30, accuracy: 1e-3)
    }

    func testConsoleFlagIgnoresTciChanges() {
        let source = FakeTerrainSource()
        let feed = makeFeed(source)
        feed.isStreaming = true
        feed.start()
        XCTAssertEqual(source.flagCalls, [true])
        // Nothing the console does while expanded, visible and streaming switches the tap off, and a
        // repeated, unchanged condition sends nothing at all (a TCI client's flag is its own).
        feed.isExpanded = true
        feed.isOccluded = false
        feed.isStreaming = true
        XCTAssertEqual(source.flagCalls, [true])
        feed.stop()
    }

    func testFeedStopsWhenCollapsedOccludedOrNotStreaming() {
        let source = FakeTerrainSource()
        let feed = makeFeed(source)
        feed.isStreaming = true
        feed.start()
        feed.isExpanded = false
        XCTAssertEqual(source.flagCalls, [true, false])
        feed.isExpanded = true
        feed.isOccluded = true
        feed.isOccluded = false
        feed.isStreaming = false
        XCTAssertEqual(source.flagCalls, [true, false, true, false, true, false])
        feed.stop()
        XCTAssertEqual(source.flagCalls.last, false)
        XCTAssertNil(source.handler)
    }

    func testNothingIsSentBeforeStreamingAndStopSetsFalse() {
        let source = FakeTerrainSource()
        let feed = makeFeed(source)
        feed.start()
        XCTAssertEqual(source.flagCalls, [])
        feed.stop()
        XCTAssertEqual(source.flagCalls, [false])
    }

    func testFeedIsLiveOnlyWithRecentBlocks() {
        let source = FakeTerrainSource()
        let clock = Clock()
        let feed = makeFeed(source, clock: clock)
        feed.isStreaming = true
        feed.start()
        feed.refreshLiveness()
        XCTAssertFalse(feed.isLive, "no block yet")
        source.feedTone()
        feed.refreshLiveness()
        XCTAssertTrue(feed.isLive)
        clock.advance(0.49)
        feed.refreshLiveness()
        XCTAssertTrue(feed.isLive)
        clock.advance(0.02)
        feed.refreshLiveness()
        XCTAssertFalse(feed.isLive, "older than 0.5 s")
        feed.stop()
    }

    func testOnlyPlainRxCountsAsReceiving() {
        XCTAssertTrue(TerrainFeed.receives(.idle))
        XCTAssertFalse(TerrainFeed.receives(.requested))
        XCTAssertFalse(TerrainFeed.receives(.onAir))
        XCTAssertFalse(TerrainFeed.receives(.releasing))
    }

    func testNotLiveAndBlocksDiscardedWhileTransmitting() async throws {
        let source = FakeTerrainSource()
        let feed = TerrainFeed(source: source)
        feed.isStreaming = true
        feed.start()
        source.feedTone()
        feed.refreshLiveness()
        XCTAssertTrue(feed.isLive)
        feed.hearing = .nothing
        XCTAssertFalse(feed.isLive, "TX audio is not received audio")
        // Blocks arriving while keyed are dropped: no row is ever made from them.
        let until = Date().addingTimeInterval(0.6)
        while Date() < until {
            source.feedTone(count: 2_048)
            try await Task.sleep(for: .milliseconds(20))
        }
        feed.refreshLiveness()
        XCTAssertFalse(feed.isLive)
        XCTAssertTrue(feed.grid.isEmpty)
        // Confirmed RX again: rows resume from fresh blocks only.
        feed.hearing = .receiver
        feed.refreshLiveness()
        XCTAssertFalse(feed.isLive, "nothing received yet since RX returned")
        let resume = Date().addingTimeInterval(0.6)
        while Date() < resume {
            source.feedTone(count: 2_048)
            try await Task.sleep(for: .milliseconds(20))
        }
        feed.stop()
        XCTAssertFalse(feed.grid.isEmpty)
    }

    func testOnTheAirOnlyTheOperatorsVoiceIsDrawn() {
        let source = FakeTerrainSource()
        let feed = makeFeed(source)
        feed.isStreaming = true
        feed.start()
        source.feedTone(voice: true)
        feed.refreshLiveness()
        XCTAssertFalse(feed.isLive, "a voice block while receiving is dropped")
        feed.hearing = .voice
        source.feedTone()
        feed.refreshLiveness()
        XCTAssertFalse(feed.isLive, "the muted receiver is dropped while on the air")
        source.feedTone(voice: true)
        feed.refreshLiveness()
        XCTAssertTrue(feed.isLive)
        feed.hearing = .receiver
        XCTAssertFalse(feed.isLive, "the voice does not pass for received audio")
        feed.stop()
    }

    /// After an over the receiver used to be drawn at full height, all red, until the scale the
    /// voice left behind had caught up.
    func testTheReceiverHasItsOwnScaleStraightAfterAnOver() async throws {
        guard let ctx = MetalContext.shared else { throw XCTSkip("No Metal device") }
        let source = FakeTerrainSource()
        let feed = TerrainFeed(source: source)
        feed.isStreaming = true
        feed.start()
        let r = try TerrainRenderer(context: ctx)
        r.setSource(.feed(feed))
        var now: TimeInterval = 1
        func hear(_ amplitude: Float, voice: Bool, for seconds: TimeInterval) async throws {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                let noise = (0..<960).map { _ in Float.random(in: -1...1) * amplitude }
                noise.withUnsafeBufferPointer { source.handler?($0, 48_000, voice) }
                r.prepareFrame(now: now)
                now += 0.02
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        feed.hearing = .voice
        try await hear(0.0001, voice: true, for: 0.6)
        feed.hearing = .receiver
        XCTAssertTrue(feed.grid.isEmpty, "the voice does not scroll on behind the receiver")
        // The receiver stays muted a moment after the key is up, and then all but muted.
        try await hear(0, voice: false, for: 0.3)
        try await hear(0.000_001, voice: false, for: 0.9)
        try await hear(0.3, voice: false, for: 0.6)
        feed.stop()
        let newest = try XCTUnwrap(feed.grid.first)
        let middle = newest.sorted()[newest.count / 2]
        XCTAssertLessThan(r.autoRange.level(middle), 0.85, "ordinary noise is not drawn as a peak")
        XCTAssertLessThanOrEqual(newest.max()! - r.autoRange.ceilingDb, 6)
    }

    func testTuneKeepsTheReceiversRows() async throws {
        let source = FakeTerrainSource()
        let feed = TerrainFeed(source: source)
        feed.isStreaming = true
        feed.start()
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline { source.feedTone(count: 2_048); try await Task.sleep(for: .milliseconds(20)) }
        let rows = feed.grid.count
        XCTAssertGreaterThan(rows, 0)
        feed.hearing = .nothing
        feed.hearing = .receiver
        XCTAssertEqual(feed.grid.count, rows)
        XCTAssertEqual(feed.sourceChanges, 0)
        feed.stop()
    }

    func testWhatTheTerrainHears() {
        typealias Hearing = TerrainFeed.Hearing
        XCTAssertEqual(Hearing.now(.idle, mode: .usb, tone: false), .receiver)
        XCTAssertEqual(Hearing.now(.blocked("TX inhibit"), mode: .usb, tone: false), .receiver)
        XCTAssertEqual(Hearing.now(.onAir, mode: .lsb, tone: false), .voice)
        XCTAssertEqual(Hearing.now(.onAir, mode: .lsb, tone: true), .nothing, "Tune sends no voice")
        XCTAssertEqual(Hearing.now(.onAir, mode: .cwu, tone: false), .nothing)
        XCTAssertEqual(TerrainAxis.forVoice(txBandwidthHz: 4_000).lowHz, 0)
        XCTAssertGreaterThanOrEqual(TerrainAxis.forVoice(txBandwidthHz: 4_000).highHz, 4_000)
        XCTAssertTrue(AudioTerrainView.detailText(focused: .main, voice: true).contains("your voice"))
    }

    func testTerrainLabelAlwaysMain() {
        XCTAssertTrue(AudioTerrainView.detailText(focused: .sub).contains("MAIN"))
        XCTAssertFalse(AudioTerrainView.detailText(focused: .sub).contains("SUB"))
    }

    func testRowsArriveWithinCadence() async throws {
        let source = FakeTerrainSource()
        // The real clock, so blocks stay recent while rows tick.
        let live = TerrainFeed(source: source)
        live.isStreaming = true
        live.start()
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline {
            source.feedTone(count: 2_048)
            try await Task.sleep(for: .milliseconds(20))
        }
        live.stop()
        // About 1 s / 133 ms = 7 rows; allow scheduling slack either way.
        XCTAssertGreaterThanOrEqual(live.grid.count, 4)
        XCTAssertLessThanOrEqual(live.grid.count, 9)
        let row = try XCTUnwrap(live.grid.first)
        XCTAssertEqual(row.count, 201)
        // The 1 kHz tone is bin 67 of 201 points over 0-3 kHz.
        let peak = row.enumerated().max { $0.element < $1.element }!.offset
        XCTAssertEqual(peak, 67, accuracy: 2)
    }

    /// Rows are made over the feed's axis (the Main filter's), not a fixed 0-3 kHz.
    func testRowsFollowTheAxis() async throws {
        let source = FakeTerrainSource()
        let live = TerrainFeed(source: source)
        live.axis = TerrainAxis(lowHz: 500, highHz: 1_500)
        live.isStreaming = true
        live.start()
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline {
            source.feedTone(count: 2_048)
            try await Task.sleep(for: .milliseconds(20))
        }
        live.stop()
        let row = try XCTUnwrap(live.grid.first)
        // 1 kHz is the middle of 500-1500 Hz: point 100 of 201.
        let peak = row.enumerated().max { $0.element < $1.element }!.offset
        XCTAssertEqual(peak, 100, accuracy: 2)
    }

    /// A filter change moves the rows already drawn onto the new axis; it never empties the
    /// terrain, so dragging a passband edge keeps the surface in view.
    func testAxisChangeMovesRowsInsteadOfClearing() async throws {
        let source = FakeTerrainSource()
        let live = TerrainFeed(source: source)
        live.isStreaming = true
        live.start()
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline {
            source.feedTone(count: 2_048)
            try await Task.sleep(for: .milliseconds(20))
        }
        live.stop()
        let count = live.grid.count
        let pushed = live.rowsPushed
        XCTAssertGreaterThan(count, 0)
        live.axis = TerrainAxis(lowHz: 500, highHz: 1_500)
        XCTAssertEqual(live.grid.count, count)
        XCTAssertEqual(live.rowsPushed, pushed, "a remap is not a row arrival")
        let row = try XCTUnwrap(live.grid.first)
        let peak = row.enumerated().max { $0.element < $1.element }!.offset
        XCTAssertEqual(peak, 100, accuracy: 3)
    }

    /// The feed moves its rows onto a new axis without pushing one or changing their count; the
    /// renderer must still rebuild, or a filter change while the terrain is paused or collapsed
    /// would leave the old rows under the new labels.
    func testRendererRebuildsWhenTheAxisMoves() async throws {
        guard let ctx = MetalContext.shared else { throw XCTSkip("No Metal device") }
        let source = FakeTerrainSource()
        let live = TerrainFeed(source: source)
        live.isStreaming = true
        live.start()
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline {
            source.feedTone(count: 2_048)
            try await Task.sleep(for: .milliseconds(20))
        }
        live.stop()
        XCTAssertGreaterThan(live.grid.count, 0)
        let r = try TerrainRenderer(context: ctx)
        r.setSource(.feed(live))
        r.prepareFrame(now: 1)
        let before = r.builtRows
        live.axis = TerrainAxis(lowHz: 500, highHz: 1_500)
        r.prepareFrame(now: 1.016)
        XCTAssertNotEqual(r.builtRows, before)
    }
}

/// Final review fixes (M5a findings 2 and 3).
@MainActor
final class TerrainFeedFinalReviewTests: XCTestCase {
    /// Silent (or squelch-closed) audio makes identical rows; each one still counts as pushed, so
    /// the renderer keeps scrolling.
    func testSilentRowsStillAdvanceThePushedRowCounter() async throws {
        let source = FakeTerrainSource()
        let feed = TerrainFeed(source: source)
        feed.isStreaming = true
        feed.start()
        let silence = [Float](repeating: 0, count: 2_048)
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline {
            silence.withUnsafeBufferPointer { source.handler?($0, 48_000, false) }
            try await Task.sleep(for: .milliseconds(20))
        }
        feed.stop()
        XCTAssertGreaterThanOrEqual(feed.rowsPushed, 4)
        XCTAssertEqual(feed.rowsPushed, feed.grid.count, "fewer than 30 rows: every push is in the grid")
        XCTAssertTrue(feed.grid.dropFirst().allSatisfy { $0 == feed.grid.first }, "the rows are identical")
    }

    /// Blocks that arrive while the console tap is off (a TCI client keeps the engine emitting)
    /// are dropped at once: nothing is copied into the ring or recorded.
    func testBlocksAreDroppedWhileTheTapIsOff() {
        let source = FakeTerrainSource()
        let feed = TerrainFeed(source: source)
        feed.isStreaming = true
        feed.start()
        source.feedTone()
        XCTAssertEqual(feed.blocksTaken, 1)
        feed.isExpanded = false
        source.feedTone()
        source.feedTone()
        XCTAssertEqual(feed.blocksTaken, 1, "tap off: no ring work")
        feed.isExpanded = true
        source.feedTone()
        XCTAssertEqual(feed.blocksTaken, 2)
        feed.stop()
    }
}
