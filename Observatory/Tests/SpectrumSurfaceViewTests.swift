import AppKit
import SwiftUI
import XCTest
@testable import Observatory

/// Drives the spectrum and waterfall gesture surface with synthetic events (final review findings
/// 8, 9, 10 and 11). The view is 1400 x 300 points over the sample's 140 kHz span: 100 Hz a point,
/// display centre 7.130 MHz at x = 700, where the one notch sits. The Main passband's edges are at
/// x = 900 and 927.
@MainActor
final class SpectrumSurfaceViewTests: XCTestCase {
    private final class Recorder {
        var commands: [RadioCommand] = []
        /// The run of the last listen begun.
        var run: UInt32 = 0
        func send(_ command: RadioCommand) {
            commands.append(command)
            if case .startHoverListen(_, _, let new) = command { run = new }
        }
    }

    private let height = 300.0

    private func display(txAxis: Bool = false) -> DisplaySnapshot {
        var d = RadioSnapshot.sample.display
        d.spanLowHz = 7_060_000
        d.spanHighHz = 7_200_000
        d.mainCarrierHz = 7_150_000
        d.mainPassband = 7_150_000...7_152_700
        d.dbRange = DbRange(floor: -130, ceiling: -20, auto: false)
        d.txAxis = txAxis
        return d
    }

    private func makeView(surface: SpectrumSurface = .spectrum) -> (SpectrumInteractionView.SurfaceView, Recorder) {
        let recorder = Recorder()
        let view = SpectrumInteractionView.SurfaceView(frame: NSRect(x: 0, y: 0, width: 1400, height: height))
        view.stack = .main
        view.surface = surface
        view.display = display()
        view.shownDbRange = (-130, -20)
        view.inputs = SpectrumGestureInputs(
            ctuneEnabled: false, subEnabled: true, splitEnabled: false, focused: .main, status: .available,
            send: { recorder.send($0) },
            notches: [NotchInfo(offsetHz: 0, widthHz: 200, active: true)], notchStatus: .available)
        return (view, recorder)
    }

    /// A mouse event at (x, y) in the view's flipped coordinates.
    private func mouse(_ type: NSEvent.EventType, x: Double, y: Double = 150, t: TimeInterval,
                       flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: height - y), modifierFlags: flags,
                           timestamp: t, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1,
                           pressure: 1)!
    }

    private func wheel(x: Double) -> NSEvent {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)!
        e.location = CGPoint(x: x, y: 150)
        return NSEvent(cgEvent: e)!
    }

    private func isNotchCommand(_ c: RadioCommand) -> Bool {
        switch c {
        case .moveNotch, .removeNotch, .addNotch, .setNotchWidth: true
        default: false
        }
    }

    // MARK: Finding 8

    func testWaterfallDragOverANotchPansInsteadOfMovingIt() {
        let (view, rec) = makeView(surface: .waterfall)
        view.mouseDown(with: mouse(.leftMouseDown, x: 700, t: 1))
        view.mouseDragged(with: mouse(.leftMouseDragged, x: 760, t: 1.1))
        view.mouseUp(with: mouse(.leftMouseUp, x: 760, t: 1.2))
        XCTAssertFalse(rec.commands.isEmpty)
        XCTAssertFalse(rec.commands.contains(where: isNotchCommand), "\(rec.commands)")
    }

    func testWaterfallClickOverANotchTunes() {
        let (view, rec) = makeView(surface: .waterfall)
        view.mouseDown(with: mouse(.leftMouseDown, x: 701, t: 1))
        view.mouseUp(with: mouse(.leftMouseUp, x: 701, t: 1.05))
        XCTAssertEqual(rec.commands.count, 1)
        if case .tuneCarrier = rec.commands.first {} else { XCTFail("\(rec.commands)") }
    }

    func testWaterfallRightClickOverANotchDoesNotRemoveIt() {
        let (view, rec) = makeView(surface: .waterfall)
        view.rightMouseDown(with: mouse(.rightMouseDown, x: 700, t: 1))
        view.rightMouseUp(with: mouse(.rightMouseUp, x: 700, t: 1.05))
        XCTAssertFalse(rec.commands.contains(where: isNotchCommand), "\(rec.commands)")
    }

    func testWaterfallScrollOverANotchTunes() {
        let (view, rec) = makeView(surface: .waterfall)
        view.scrollWheel(with: wheel(x: 700))
        XCTAssertEqual(rec.commands, [.wheelTune(.main, ticks: 1)])
    }

    func testSpectrumStillHasNotchGestures() {
        let (view, rec) = makeView(surface: .spectrum)
        view.rightMouseDown(with: mouse(.rightMouseDown, x: 700, t: 1))
        view.rightMouseUp(with: mouse(.rightMouseUp, x: 700, t: 1.05))
        XCTAssertEqual(rec.commands, [.removeNotch(index: 0)])
    }

    // MARK: Finding 9

    func testPlainClickOnAnEdgeHandleWritesNothing() {
        let (view, rec) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, x: 903, t: 1))
        view.mouseUp(with: mouse(.leftMouseUp, x: 903, t: 1.05))
        XCTAssertEqual(rec.commands, [])
    }

    // MARK: Finding 10

    func testDbDragEndsSilentlyWhenTxTakesTheAxis() {
        let (view, rec) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, x: 1380, y: 150, t: 1))
        view.mouseDragged(with: mouse(.leftMouseDragged, x: 1380, y: 170, t: 1.1))
        XCTAssertEqual(rec.commands.count, 1)
        view.display = display(txAxis: true)
        view.mouseDragged(with: mouse(.leftMouseDragged, x: 1380, y: 190, t: 1.2))
        view.mouseUp(with: mouse(.leftMouseUp, x: 1380, y: 200, t: 1.3))
        XCTAssertEqual(rec.commands.count, 1, "nothing written into the TX pair: \(rec.commands)")
    }

    func testEdgeDragEndsSilentlyWhenTxTakesTheAxis() {
        let (view, rec) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, x: 903, t: 1))
        view.mouseDragged(with: mouse(.leftMouseDragged, x: 950, t: 1.1))
        XCTAssertEqual(rec.commands.count, 1)
        view.display = display(txAxis: true)
        view.mouseDragged(with: mouse(.leftMouseDragged, x: 990, t: 1.2))
        view.mouseUp(with: mouse(.leftMouseUp, x: 1000, t: 1.3))
        XCTAssertEqual(rec.commands.count, 1, "\(rec.commands)")
    }

    // MARK: Finding 11

    func testOptionClickOnANotchTogglesFocus() {
        let (view, rec) = makeView()
        view.mouseDown(with: mouse(.leftMouseDown, x: 700, t: 1, flags: .option))
        view.mouseUp(with: mouse(.leftMouseUp, x: 700, t: 1.05, flags: .option))
        XCTAssertEqual(rec.commands, [.spectrumFocusToggle(hz: 7_130_000)])
    }

    // MARK: Hover to listen

    /// Time that moves only when told to, and a pointer that is where it was last put: in the view's
    /// own coordinates, nil where the Mac would say it is not to be had there.
    @MainActor private final class World {
        var now = 100.0
        var pointer: CGPoint?
        /// How often it was asked for.
        private(set) var looks = 0
        private var jobs: [Int: (at: TimeInterval, work: @MainActor () -> Void)] = [:]
        private var count = 0
        var timers: Int { jobs.count }

        var surroundings: HoverSurroundings {
            HoverSurroundings(now: { self.now }, after: { seconds, work in
                self.count += 1
                let id = self.count
                self.jobs[id] = (self.now + seconds, work)
                return { self.jobs[id] = nil }
            }, pointer: { _ in
                self.looks += 1
                return self.pointer
            })
        }
        func pass(_ seconds: TimeInterval) {
            let end = now + seconds
            while let next = jobs.min(by: { $0.value.at < $1.value.at }), next.value.at <= end {
                jobs[next.key] = nil
                now = max(now, next.value.at)
                next.value.work()
            }
            now = end
        }
        /// Long enough for a resting pointer to start.
        func rest() { pass(HoverListenModel.dwell + 0.15) }
    }

    /// A view with hover to listen on, and 1 kHz steps.
    private func hoverView(surface: SpectrumSurface = .spectrum) -> (SpectrumInteractionView.SurfaceView, Recorder, CursorReadoutModel, World) {
        let (view, rec) = makeView(surface: surface)
        let cursor = CursorReadoutModel(), world = World()
        view.cursor = cursor
        view.surroundings = world.surroundings
        view.inputs?.hover = HoverListenInputs(accent: .cyan)
        view.display?.wheelStepHz = 1000
        view.display?.exactTuning = false
        view.display?.hoverRun = 0
        view.displayChanged()
        return (view, rec, cursor, world)
    }
    private func move(_ view: SpectrumInteractionView.SurfaceView, _ world: World, x: Double, y: Double = 150) {
        world.pointer = CGPoint(x: x, y: y)
        view.mouseMoved(with: mouse(.mouseMoved, x: x, y: y, t: world.now))
    }
    /// The engine's answer, as the console passes it on.
    private func answer(_ view: SpectrumInteractionView.SurfaceView, _ on: Bool) {
        view.display?.hoverRun = on ? view.cursor?.listeningRun ?? 0 : 0
        view.displayChanged()
    }
    /// A view that plays 7.090 MHz, its commands so far forgotten.
    private func playingView() -> (SpectrumInteractionView.SurfaceView, Recorder, CursorReadoutModel, World) {
        let (view, rec, cursor, world) = hoverView()
        move(view, world, x: 303)
        world.rest()
        XCTAssertEqual(rec.commands, [.startHoverListen(.main, hz: 7_090_000, run: rec.run)])
        answer(view, true)
        XCTAssertEqual(cursor.listeningHz, 7_090_000)
        rec.commands = []
        return (view, rec, cursor, world)
    }
    private func starts(_ rec: Recorder) -> Bool {
        rec.commands.contains { if case .startHoverListen = $0 { true } else { false } }
    }
    /// What `displayChanged` leaves for later has been done.
    private func laterIsDone() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
    /// SwiftUI takes its own time to draw a change.
    private func wait(_ what: String, _ met: () -> Bool) async {
        let limit = ContinuousClock.now + .seconds(20)
        while !met() {
            guard ContinuousClock.now < limit else { return XCTFail("never: \(what)") }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testRestingPlaysWhatAClickThereWouldTuneTo() {
        for surface in [SpectrumSurface.spectrum, .waterfall] {
            let (view, rec, cursor, world) = hoverView(surface: surface)
            move(view, world, x: 303)                   // 7.0903 MHz
            world.pass(HoverListenModel.dwell - 0.01)
            XCTAssertEqual(rec.commands, [])
            world.pass(0.01)
            XCTAssertEqual(rec.commands, [.startHoverListen(.main, hz: 7_090_000, run: rec.run)])
            XCTAssertEqual(cursor.listeningHz, 7_090_000)
            answer(view, true)
            world.pass(0.15)
            move(view, world, x: 320)
            XCTAssertEqual(rec.commands.last, .moveHoverListen(.main, hz: 7_092_000))
            XCTAssertEqual(cursor.listeningHz, 7_092_000)
            view.mouseExited(with: mouse(.mouseMoved, x: 1500, t: world.now))
            XCTAssertEqual(rec.commands.last, .stopHoverListen(run: rec.run))
            XCTAssertNil(cursor.listeningHz)
        }
    }

    func testNothingPlaysOverANotchAnEdgeOrTheScale() {
        let (view, rec, _, world) = hoverView()
        for x in [700.0, 900, 1395] {
            move(view, world, x: x)
            world.rest()
            XCTAssertEqual(rec.commands, [], "x = \(x)")
        }
        // The waterfall has none of them.
        let (fall, heard, _, time) = hoverView(surface: .waterfall)
        move(fall, time, x: 700)
        time.rest()
        XCTAssertEqual(heard.commands, [.startHoverListen(.main, hz: 7_130_000, run: heard.run)])
    }

    func testNothingPlaysWhileItIsOffOrOnTheAir() async {
        for change: (SpectrumInteractionView.SurfaceView) -> Void in [
            { $0.inputs?.hover = nil }, { $0.display?.txKeyed = true }, { $0.display?.txAxis = true },
            { $0.inputs?.status = .unavailable("Off") },
        ] {
            let (view, rec, _, world) = hoverView()
            change(view)
            view.displayChanged()
            move(view, world, x: 303)
            await laterIsDone()
            world.rest()
            XCTAssertEqual(rec.commands, [])
        }
    }

    func testAButtonAWheelAndAPinchEndItAtOnce() {
        let presses: [(SpectrumInteractionView.SurfaceView) -> Void] = [
            { $0.mouseDown(with: self.mouse(.leftMouseDown, x: 303, t: 1)) },
            { $0.rightMouseDown(with: self.mouse(.rightMouseDown, x: 303, t: 1)) },
            { $0.otherMouseDown(with: self.mouse(.otherMouseDown, x: 303, t: 1)) },
            { $0.scrollWheel(with: self.wheel(x: 303)) },
        ]
        for (i, press) in presses.enumerated() {
            let (view, rec, cursor, world) = playingView()
            press(view)
            XCTAssertEqual(rec.commands.first, .stopHoverListen(run: rec.run), "press \(i)")
            XCTAssertNil(cursor.listeningHz)
            // And it stays ended under a pointer that rests there still.
            move(view, world, x: 304)
            world.rest()
            XCTAssertFalse(starts(rec), "press \(i)")
        }
    }

    func testTransmitANewDialAndTheSwitchEndIt() async {
        let changes: [(SpectrumInteractionView.SurfaceView) -> Void] = [
            { $0.display?.txKeyed = true }, { $0.display?.mainCarrierHz += 1000 },
            { $0.display?.spanLowHz += 1000; $0.display?.spanHighHz += 1000 }, { $0.inputs?.hover = nil },
            { $0.display?.hoverRun = 0 },     // the engine ended it
        ]
        for (i, change) in changes.enumerated() {
            let (view, rec, cursor, world) = playingView()
            change(view)
            view.displayChanged()
            await laterIsDone()
            XCTAssertNil(cursor.listeningHz, "change \(i)")
            XCTAssertEqual(rec.commands, [.stopHoverListen(run: rec.run)], "change \(i)")
            move(view, world, x: 304)
            world.rest()
            XCTAssertFalse(starts(rec), "change \(i)")
        }
    }

    /// AppKit may never say that the pointer left: the view looks for itself, twice a second.
    func testAPointerThatLeftUnsaidEndsIt() {
        // Another window or app in use, or lying over it; or the pointer is outside.
        for gone in [nil, CGPoint(x: 1500, y: 150), CGPoint(x: 303, y: -5)] {
            let (_, rec, cursor, world) = playingView()
            world.pass(5)
            XCTAssertEqual(rec.commands, [], "it is there still")
            XCTAssertEqual(cursor.listeningHz, 7_090_000)
            world.pointer = gone
            world.pass(0.5)
            XCTAssertEqual(rec.commands, [.stopHoverListen(run: rec.run)])
            XCTAssertNil(cursor.listeningHz)
            XCTAssertNil(cursor.point)
            world.pass(5)
            XCTAssertEqual(rec.commands, [.stopHoverListen(run: rec.run)])
        }
        // Moves that go on coming do not put it off.
        let (view, rec, _, world) = playingView()
        for i in 1...6 {
            move(view, world, x: 303 + Double(i) * 20)
            world.pointer = nil
            world.pass(0.1)
        }
        XCTAssertTrue(rec.commands.contains(.stopHoverListen(run: rec.run)))
        // One that rests and is gone before its time never starts.
        let (other, heard, _, time) = hoverView()
        move(other, time, x: 303)
        time.pointer = nil
        time.pass(5)
        XCTAssertEqual(heard.commands, [])
    }

    /// Following a signal takes up to 25 timers a second; the look asks the window server, and need not.
    func testItLooksForThePointerTwiceASecondHoweverItMoves() {
        let (view, rec, _, world) = playingView()
        let before = world.looks
        for i in 1...100 {                              // two seconds
            move(view, world, x: 203 + Double(i * 10 % 400))
            world.pass(0.02)
        }
        XCTAssertGreaterThan(rec.commands.count, 20)
        XCTAssertFalse(rec.commands.contains(.stopHoverListen(run: rec.run)))
        XCTAssertLessThanOrEqual(world.looks - before, 5)
    }

    /// The pointer goes from the spectrum to the waterfall while the engine's word of the first is
    /// still on its way. The receiver is low until a stop names the run that plays.
    func testFromOnePaneToAnother() async {
        let (one, rec, _, world) = playingView()
        let (two, heard, cursor, time) = hoverView(surface: .waterfall)
        one.mouseExited(with: mouse(.mouseMoved, x: 1500, t: world.now))
        XCTAssertEqual(rec.commands, [.stopHoverListen(run: rec.run)])
        move(two, time, x: 303)
        time.rest()
        XCTAssertEqual(heard.commands, [.startHoverListen(.main, hz: 7_090_000, run: heard.run)])
        XCTAssertNotEqual(heard.run, rec.run, "the late stop of the first is not the second's")
        /// What the engine says, to both.
        func say(_ run: UInt32) async {
            for view in [one, two] {
                view.display?.hoverRun = run
                view.displayChanged()
            }
            await laterIsDone()
        }
        await say(rec.run)                              // late
        await say(0)
        XCTAssertEqual(heard.commands.count, 1)
        XCTAssertEqual(cursor.listeningHz, 7_090_000)
        await say(heard.run)
        time.pass(5)
        XCTAssertEqual(heard.commands.count, 1, "it has its own answer")
        two.mouseExited(with: mouse(.mouseMoved, x: 1500, t: time.now))
        XCTAssertEqual(heard.commands.last, .stopHoverListen(run: heard.run))
        XCTAssertEqual(rec.commands.count, 1)
    }

    /// The other way: the first was never told that the pointer left, and the second plays.
    func testTheOtherPanePlaysNow() async {
        let (one, rec, cursor, _) = playingView()
        let (two, heard, _, time) = hoverView(surface: .waterfall)
        move(two, time, x: 303)
        time.rest()
        for view in [one, two] {
            view.display?.hoverRun = heard.run
            view.displayChanged()
        }
        await laterIsDone()
        XCTAssertNil(cursor.listeningHz)
        XCTAssertEqual(rec.commands, [.stopHoverListen(run: rec.run)])
        XCTAssertNotEqual(rec.run, heard.run)
        XCTAssertEqual(heard.commands.count, 1)
    }

    /// The engine ends it, and the view goes with its card before the stop is out.
    func testAViewLetGoAtOnceStillSendsItsStop() async {
        var held: (SpectrumInteractionView.SurfaceView, Recorder, CursorReadoutModel, World)? = playingView()
        let rec = held!.1, world = held!.3
        answer(held!.0, false)
        held = nil
        world.pass(0.5)
        await laterIsDone()
        XCTAssertEqual(rec.commands, [.stopHoverListen(run: rec.run)])
    }

    func testNoTimerRunsWhileNothingPlays() async {
        let (view, rec, _, world) = hoverView()
        XCTAssertEqual(world.timers, 0)
        move(view, world, x: 700)                       // a notch
        XCTAssertEqual(world.timers, 0)
        move(view, world, x: 303)
        XCTAssertEqual(world.timers, 1)
        world.rest()
        answer(view, true)
        XCTAssertEqual(world.timers, 1)
        view.mouseExited(with: mouse(.mouseMoved, x: 1500, t: world.now))
        XCTAssertEqual(world.timers, 0)
        XCTAssertEqual(rec.commands.last, .stopHoverListen(run: rec.run))
        // The engine ends it.
        let (other, _, _, time) = playingView()
        answer(other, false)
        await laterIsDone()
        XCTAssertEqual(time.timers, 0)
        // Hover to listen off, as always in Lyra Mac Edition.
        let (mac, _, _, never) = hoverView()
        mac.inputs?.hover = nil
        mac.displayChanged()
        move(mac, never, x: 303)
        XCTAssertEqual(never.timers, 0)
    }

    /// A card closed while it plays takes its view with it, and still the receiver must come back.
    func testAViewThatIsLetGoEndsIt() {
        var held: (SpectrumInteractionView.SurfaceView, Recorder, CursorReadoutModel, World)? = playingView()
        let rec = held!.1, world = held!.3
        weak let view = held!.0
        held = nil
        world.pointer = nil
        world.pass(0.5)
        XCTAssertEqual(rec.commands, [.stopHoverListen(run: rec.run)])
        XCTAssertNil(view)
    }

    /// The app's own timer: it goes off once, unless it was dropped.
    func testTheRealTimer() async {
        var ran: [String] = []
        let mac = HoverSurroundings()
        let drop = mac.after(0.01) { ran.append("dropped") }
        _ = mac.after(0.05) { ran.append("kept") }
        drop()
        await wait("the timer goes off") { !ran.isEmpty }
        XCTAssertEqual(ran, ["kept"])
    }

    /// What the app itself asks: nothing is hovered with no window, or with one that is not in use.
    func testThePointerIsNowhereInAWindowNotInUse() {
        let (view, _) = makeView()
        XCTAssertNil(HoverSurroundings().pointer(view))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        XCTAssertNil(HoverSurroundings().pointer(view))
        view.removeFromSuperview()
    }

    /// In a window: another card lying over the spectrum takes the pointer, and losing the focus ends it.
    func testAViewOnTopAndLosingTheFocus() async {
        let (view, rec, _, world) = hoverView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: height), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        // As in the app: SwiftUI hosts the surface, with drawings above it that let the pointer through.
        let card = CoverModel()
        window.contentView = NSHostingView(rootView: Covered(surface: view, cover: card))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.bounds.width, 1400)
        /// What a click in the middle of the view lands on.
        func clicked() -> NSView? {
            guard let content = window.contentView, let frame = content.superview else { return nil }
            return content.hitTest(frame.convert(CGPoint(x: 400, y: 150), from: view))
        }
        func play(x: Double) {
            rec.commands = []
            move(view, world, x: x)
            world.rest()
            XCTAssertEqual(rec.commands.count, 1)
            XCTAssertTrue(starts(rec))
            answer(view, true)
            world.pass(2)
            XCTAssertEqual(rec.commands.count, 1)
        }
        await wait("the surface is there") { clicked() === view }
        play(x: 303)
        XCTAssertEqual(rec.commands, [.startHoverListen(.main, hz: 7_090_000, run: rec.run)])
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertEqual(rec.commands.last, .stopHoverListen(run: rec.run))

        // A card comes to lie over it under a pointer that does not move.
        answer(view, false)
        play(x: 400)
        card.shown = true
        await wait("the card is over it") { clicked() !== view }
        world.pass(0.5)
        XCTAssertEqual(rec.commands.last, .stopHoverListen(run: rec.run))
        rec.commands = []
        answer(view, false)
        move(view, world, x: 450)
        world.rest()
        XCTAssertEqual(rec.commands, [])
        card.shown = false
        await wait("the card is gone") { clicked() === view }

        // The pane is hidden, then taken away.
        play(x: 500)
        view.isHidden = true
        world.pass(0.5)
        XCTAssertEqual(rec.commands.last, .stopHoverListen(run: rec.run))
        view.isHidden = false
        answer(view, false)
        play(x: 550)
        window.contentView = nil
        XCTAssertEqual(rec.commands.last, .stopHoverListen(run: rec.run))
        XCTAssertEqual(world.timers, 0)
    }
}

@Observable @MainActor private final class CoverModel { var shown = false }

private struct Covered: View {
    let surface: SpectrumInteractionView.SurfaceView
    let cover: CoverModel
    private struct Host: NSViewRepresentable {
        let view: SpectrumInteractionView.SurfaceView
        func makeNSView(context: Context) -> SpectrumInteractionView.SurfaceView { view }
        func updateNSView(_ view: SpectrumInteractionView.SurfaceView, context: Context) {}
    }
    var body: some View {
        ZStack {
            Host(view: surface).help("Tune").accessibilityLabel("Surface")
            Color.white.opacity(0.2).allowsHitTesting(false)
            if cover.shown { Color.black.contentShape(.rect).onTapGesture {} }
        }
        .frame(width: 1400, height: 300)
        .ignoresSafeArea()
    }
}
