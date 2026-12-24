import AppKit
import SwiftUI
import Testing
@testable import Observatory

/// The contest message keys on the CW Console's keyer. The engine here is a mock: nothing reaches a radio.
/// One at a time, as those with a window wait for it to be drawn.
@Suite(.serialized) @MainActor
struct ContestKeyerTests {
    /// The engine's side of `CwContestKeyer`, as a test sets it.
    @MainActor final class Air {
        var radio = RadioSnapshot.sample
        var refusal = ""
        var busy = false
        var mox = false
        var now: TimeInterval = 100
        let panels = MockPanelObjectBackend(values: [
            "cwmacros": ["sendingIndex": .int(-1), "macros": .list([
                .map(["index": .int(0), "name": .string("CQ"), "text": .string("CQ"), "preview": .string("CQ"), "fkey": .int(1)]),
            ])],
            "voicekeyer": ["live": .bool(false), "playingId": .string("")], "clips": ["clips": .list([])],
            "stream": ["cwKeyerSpeedWpm": .int(25), "running": .bool(true)], "engine": ["mode": .string("CWU")],
        ])

        init() {
            radio.connection.phase = .streaming
            radio.connection.protocolVersion = 1
            radio.transmit.txLive = true
            radio.transmit.state = .idle
            radio.session.live = nil
        }
        /// Every CW text handed to the engine, from whichever button.
        var sent: [String] { panels.calls.filter { $0.method == "sendCw" }.compactMap { $0.args.first?.stringValue } }
        var macros: Int { panels.calls.filter { $0.method == "sendIndex" }.count }
        var stops: Int { panels.calls.filter { $0.object == "cwmacros" && $0.method == "stop" }.count }
        /// Anything that keys, by any method the console's keyers have.
        var keyings: Int { panels.calls.filter { ["sendCw", "sendIndex", "cwTypeAhead", "playOta"].contains($0.method) }.count }
        func finish() { (busy, now) = (false, now + 5) }
    }

    let air = Air()
    let console: CwConsoleModel
    let strip: KeyerStripModel
    let keyer: CwContestKeyer
    let bench: ContestBench
    let radio = FakeRadio()
    let model: ContestEntryModel

    init() throws {
        let air = air
        func store(_ name: String) -> PanelObjectStore { PanelObjectStore(object: name, backend: air.panels) }
        console = CwConsoleModel(macros: store("cwmacros"), stream: store("stream"), engine: store("engine"))
        strip = KeyerStripModel(voice: store("voicekeyer"), clips: store("clips"), cw: console, txLive: { air.radio.transmit.txLive })
        keyer = CwContestKeyer(console: console, radio: { air.radio },
                               engine: .init(refusal: { air.refusal }, keyerBusy: { air.busy }, moxKeyed: { air.mox }), now: { air.now })
        bench = try ContestBench()
        model = ContestEntryModel(service: bench.service, radio: radio, keyer: keyer, pause: .zero)
        radio.reading = RadioReading(connected: true, frequencyHz: 14_025_000, mode: "CWU", transmitting: false)
    }

    private func start() async throws {
        try await bench.service.start("cq-wpx-cw")
        model.type(call: "DL1ABC")
    }

    // MARK: Sending

    @Test func aPressSendsThroughTheConsolesKeyer() async throws {
        try await start()
        #expect(model.send(key: 2))
        #expect(air.sent == ["DL1ABC 5NN 001"] && keyer.isSending)
        #expect(air.panels.calls.allSatisfy { $0.object == "stream" })
    }

    @Test func nothingIsSentWhileItIsRefusedAndTheReasonIsGiven() async throws {
        try await start()
        func check(_ reason: String, _ change: (Air) -> Void, back: (Air) -> Void) {
            #expect(keyer.refusal == nil)
            // Drawn as allowed, and refused at the press.
            change(air)
            #expect(keyer.refusal?.contains(reason) == true, "\(reason): \(keyer.refusal ?? "allowed")")
            for key in 1...6 { #expect(!model.send(key: key)) }
            keyer.send(text: "TEST")
            #expect(air.keyings == 0 && !keyer.isSending, "\(reason)")
            back(air)
        }
        check("TX switch is off", { $0.radio.transmit.txLive = false }, back: { $0.radio.transmit.txLive = true })
        check("Connect", { $0.radio.connection.phase = .disconnected }, back: { $0.radio.connection.phase = .streaming })
        check("Connect", { $0.radio.connection.phase = .stalled }, back: { $0.radio.connection.phase = .streaming })
        check("Switch the radio to CW", { $0.panels.values["engine"]?["mode"] = .string("USB") }, back: { $0.panels.values["engine"]?["mode"] = .string("CWL") })
        check("band replays", { $0.radio.session.live = LiveReceiver(carrierHz: 14_025_000, mode: "CWU") }, back: { $0.radio.session.live = nil })
        check("transmitting", { $0.mox = true }, back: { $0.mox = false })
        check("transmitting", { $0.radio.transmit.state = .onAir }, back: { $0.radio.transmit.state = .idle })
        // Another program, or an AI agent, has the keyer.
        check("transmitting", { $0.busy = true }, back: { $0.busy = false })
        // The gate's own words, for where the radio is tuned and for the switches the snapshot does not hold yet.
        for reason in ["11 m is receive only", "transverter slot is RX-only", "External TX Inhibit is on",
                       "a recording is converting to MP4", "the console's TX switch is off",
                       "Transmit is off while the band replays. Click Live first."] {
            check(String(reason.dropFirst()), { $0.refusal = reason }, back: { $0.refusal = "" })
        }
        #expect(model.send(key: 1) && air.keyings == 1)
    }

    @Test func theReasonIsASentence() {
        air.refusal = "transverter slot is RX-only"
        #expect(keyer.refusal == "Transverter slot is RX-only.")
        air.refusal = "Transmit is off while the band replays. Click Live first."
        #expect(keyer.refusal == "Transmit is off while the band replays. Click Live first.")
    }

    // MARK: What the engine says

    private static let stopped = "Stopped: SWR 5.2:1. Check the antenna, then key again."
    private static let held = "A key is held down at the radio. Release it or check its cable."

    /// The gate lets it by, and only then does the engine find that CW is still stopped.
    @Test func aMessageTheEngineDropsSaysWhyAtOnce() async throws {
        try await start()
        air.radio.transmit.cwStopText = Self.stopped
        #expect(model.refusal == nil, "text is what lifts the stop on some radios, so it is not held back")
        #expect(model.sendProblem == nil)
        model.send(key: 2)
        #expect(air.sent.count == 1 && !keyer.isSending && model.sendProblem == Self.stopped)
        // It lifts at the next press, and the message goes out.
        air.panels.methods["stream.sendCw"] = { [air] _ in air.radio.transmit.cwStopText = nil; return nil }
        #expect(model.send(key: 2) && keyer.isSending && model.sendProblem == nil && air.sent.count == 2)
    }

    @Test func aRefusalThatOnlyShowsAtThePressIsTheEngines() async throws {
        try await start()
        air.panels.methods["stream.sendCw"] = { [air] _ in air.radio.transmit.keyRefusedText = Self.held; return nil }
        model.send(key: 1)
        #expect(!keyer.isSending && model.sendProblem == Self.held && air.stops == 0)
    }

    /// The engine drops the rest, which looks like the end of the message.
    @Test func aMessageCutShortSaysWhy() async throws {
        try await startOne()
        (air.radio.transmit.cwStopText, air.radio.transmit.swrTrip, air.busy) = (Self.stopped, "SWR 5.2:1", false)
        #expect(keyer.look() && !keyer.isSending && model.sendProblem == Self.stopped)
        // The engine's text goes once the stop lifts; the message was cut short all the same.
        (air.radio.transmit.cwStopText, air.radio.transmit.state, air.now) = (nil, .idle, air.now + 5)
        #expect(model.refusal == nil && model.sendProblem == Self.stopped)
        #expect(model.send(key: 3) && model.sendProblem == nil)
    }

    /// The key is still down, so the gate refuses too, and then it doesn't.
    @Test func aStopWithTheKeyHeldKeepsBothReasons() async throws {
        try await startOne()
        (air.radio.transmit.cwStopText, air.radio.transmit.swrTrip, air.refusal) = (Self.stopped, "SWR 5.2:1", Self.held)
        #expect(keyer.look() && !keyer.isSending)
        #expect(model.refusal == "SWR 5.2:1. " + Self.held)
        (air.refusal, air.busy, air.radio.transmit.cwStopText, air.radio.transmit.state) = ("", false, nil, .idle)
        air.now += 5
        #expect(model.refusal == nil && model.sendProblem == Self.stopped)
    }

    @Test func aKeyerThatNeverStartsGivesTheEnginesReason() async throws {
        try await start()
        model.send(key: 2)
        air.radio.transmit.cwStopText = Self.stopped
        air.now += 1
        #expect(keyer.look() && air.stops == 1 && model.sendProblem == Self.stopped)
    }

    /// An older trip has nothing to do with it.
    @Test func aTripAloneIsNotWhyAMessageEnded() async throws {
        air.radio.transmit.swrTrip = "SWR 5.2:1"
        try await startOne()
        air.finish()
        #expect(keyer.look() && model.sendProblem == nil)
    }

    @Test func theTxSwitchIsTheEnginesSentence() {
        (air.radio.transmit.txLive, air.refusal) = (false, "TX is off. Turn it on to transmit.")
        #expect(keyer.refusal == "TX is off. Turn it on to transmit.")
    }

    /// F3, and the engine playing it.
    private func startOne() async throws {
        try await start()
        #expect(model.send(key: 3))
        (air.busy, air.now, air.radio.transmit.state) = (true, air.now + 1, .onAir)
        #expect(!keyer.look() && air.sent == ["TU N9BC"])
    }

    @Test func oneMessageAtATime() async throws {
        try await startOne()
        #expect(keyer.refusal == nil && model.sendProblem == nil, "only a press is told")
        for key in 1...6 {
            #expect(!model.send(key: key))
            #expect(model.sendProblem == "Still sending. Stop or wait.")
        }
        keyer.send(text: "AGN")
        // However long it takes, and nothing goes out after it by itself.
        air.now += 60
        #expect(!keyer.look() && air.sent.count == 1)
        air.busy = false
        #expect(keyer.look() && !keyer.isSending && model.sendProblem == nil)
        air.now += 1
        #expect(keyer.look() && air.sent == ["TU N9BC"])
        #expect(model.send(key: 1) && air.sent == ["TU N9BC", "CQ TEST N9BC"])
        #expect(model.sendProblem == nil)
    }

    /// The keyer reports busy only once its thread wakes.
    @Test func aDoublePressBeforeTheKeyerStartsSendsOnce() async throws {
        try await start()
        #expect(model.send(key: 2) && !model.send(key: 2))
        air.now += 0.9
        #expect(!keyer.look() && !model.send(key: 2))
        keyer.send(text: "AGN")
        #expect(air.sent.count == 1 && air.stops == 0)
    }

    /// Or it would go out behind the next one.
    @Test func aTextTheKeyerNeverStartsIsTakenBack() async throws {
        try await start()
        model.send(key: 2)
        air.now += 1
        #expect(keyer.look() && !keyer.isSending && air.stops == 1)
        #expect(model.sendProblem == "The keyer did not start.")
        // Until the next message, or a Stop.
        #expect(model.send(key: 2) && air.sent.count == 2 && model.sendProblem == nil)
        air.now += 1
        #expect(keyer.look() && model.sendProblem == "The keyer did not start.")
        #expect(!model.stopSending() && model.sendProblem == nil)
    }

    /// Only that is called so: a message that was played, stopped or refused did start.
    @Test func noOtherEndSaysTheKeyerDidNotStart() async throws {
        let ends: [(String, @MainActor (Self) -> Void)] = [
            ("played", { $0.air.finish() }), ("the card", { $0.model.stopSending() }), ("TX off", { $0.air.radio.transmit.txLive = false }),
        ]
        for (name, end) in ends {
            let t = try ContestKeyerTests()
            try await t.startOne()
            end(t)
            #expect(t.keyer.look() && t.model.sendProblem == nil, "\(name)")
        }
    }

    /// The console's own keyer thread takes the same moment to begin, and a message would go out behind the macro.
    @Test func nothingIsSentRightAfterAConsoleMacro() async throws {
        try await start()
        console.send(0)
        air.panels.values["cwmacros"]?["sendingIndex"] = .int(0)
        #expect(!air.busy && keyer.refusal == "Something else is transmitting.")
        for key in 1...6 { #expect(!model.send(key: key)) }
        #expect(air.sent.isEmpty && air.stops == 0)
        air.panels.values["cwmacros"]?["sendingIndex"] = .int(-1)
        #expect(model.send(key: 2) && air.sent.count == 1)
    }

    /// The operator pressed both. Stop ends them.
    @Test func aConsoleMacroPressedDuringAMessageLeavesItAlone() async throws {
        try await startOne()
        air.panels.values["cwmacros"]?["sendingIndex"] = .int(0)
        #expect(!keyer.look() && keyer.isSending && air.stops == 0)
    }

    @Test func everyStopEndsIt() async throws {
        let stops: [(String, @MainActor (Self) -> Void)] = [
            ("the card", { $0.model.stopSending() }), ("the console", { $0.console.stop() }), ("the strip", { $0.strip.stop() }),
            ("send as you type", { $0.console.setAutoMode(true) }), ("another program", { _ in }),
        ]
        for (name, stop) in stops {
            let t = try ContestKeyerTests()
            try await t.startOne()
            stop(t)
            t.air.busy = false
            #expect(t.keyer.look() && !t.keyer.isSending && t.air.sent == ["TU N9BC"], "\(name)")
        }
    }

    /// The call must not be finished on another frequency.
    @Test func takingAStationFromTheBandMapStopsTheMessageFirst() async throws {
        try await startOne()
        radio.onTune = { [air, keyer] in #expect(air.stops == 1 && !keyer.isSending) }
        model.take(ContestSpot(callsign: "JA1ABC", frequencyHz: 14_031_000, mode: "CW", time: bench.clock.now))
        #expect(radio.tuned.count == 1 && model.call == "JA1ABC" && air.sent.count == 1)
    }

    @Test func turningTheDialDoesNotStopIt() async throws {
        try await startOne()
        radio.reading.frequencyHz += 500
        model.radioChanged()
        #expect(!keyer.look() && keyer.isSending && air.stops == 0)
    }

    /// By the band buttons, a click on the panadapter or another program: the rest must not go out there.
    @Test func anotherBandStopsItEvenOneOfTheContests() async throws {
        for hz: Int64 in [7_011_000, 21_020_000, 10_110_000] {
            let t = try ContestKeyerTests()
            try await t.startOne()
            t.radio.reading.frequencyHz = hz
            #expect(t.keyer.look() && t.air.stops == 1 && !t.keyer.isSending && t.air.sent.count == 1, "\(hz)")
        }
        // Up and down the band it was sent on goes on, and the next one belongs to the band it is sent on.
        try await startOne()
        for hz: Int64 in [14_000_000, 14_349_000] {
            radio.reading.frequencyHz = hz
            #expect(!keyer.look() && air.stops == 0, "\(hz)")
        }
        radio.reading.frequencyHz = 7_011_000
        #expect(keyer.look() && air.stops == 1)
        (air.busy, air.radio.transmit.state) = (false, .idle)
        #expect(model.send(key: 3))
        air.busy = true
        #expect(!keyer.look() && air.stops == 1 && air.sent.count == 2)
    }

    /// Looked for by itself while a message is going out, with nothing on the screen.
    @Test func anotherBandIsNoticedByItself() async throws {
        try await startOne()
        radio.reading.frequencyHz = 7_011_000
        #expect(try await LoggerTest.eventually { air.stops == 1 && !keyer.isSending })
    }

    /// Presses every key at the start of a change, when the message going out is ended.
    @MainActor private final class Presser: ContestForm {
        let model: ContestEntryModel
        private(set) var refusals: [String?] = []
        init(_ model: ContestEntryModel) { self.model = model }
        var isTyping: Bool { model.isTyping }
        var isSending: Bool { model.isSending }
        func endMessage() {
            for key in 1...6 { model.send(key: key) }
            refusals.append(model.refusal)
        }
    }

    /// It waits for the disk, and the keys stay on the card until it is done.
    @Test func nothingIsSentWhileTheContestEndsOrChanges() async throws {
        let ways: [(String, @MainActor (Self) async throws -> Void)] = [
            ("ending it", { try await $0.model.endContest() }),
            ("starting another", { try await $0.bench.service.start("cq-ww-cw", exchange: ContestMyExchange(cqZone: 4)) }),
            ("removing it", { try await $0.bench.service.delete($0.bench.service.session!) }),
        ]
        for (name, leave) in ways {
            let t = try ContestKeyerTests()
            try await t.start()
            let presser = Presser(t.model)
            t.bench.service.form = presser
            try await leave(t)
            #expect(presser.refusals == ["The contest is changing."], "\(name)")
            #expect(!t.bench.service.isChanging && t.air.keyings == 0, "\(name)")
        }
        // And a new one can send again.
        try await start()
        #expect(model.refusal == nil && model.send(key: 1))
    }

    /// Out of CW the engine stops keying but its keyer runs on, so back in CW the rest would go out.
    @Test func whatForbidsSendingAlsoStopsTheMessageGoingOut() async throws {
        let changes: [(String, @MainActor (Self) -> Void)] = [
            ("USB", { $0.air.panels.values["engine"]?["mode"] = .string("USB") }), ("TX off", { $0.air.radio.transmit.txLive = false }),
            ("disconnected", { $0.air.radio.connection.phase = .disconnected }), ("stalled", { $0.air.radio.connection.phase = .stalled }),
            ("the gate", { $0.air.refusal = "11 m is receive only" }), ("MOX", { $0.air.mox = true }),
            ("30 m", { $0.radio.reading.frequencyHz = 10_110_000 }),
            ("a replay", { $0.air.radio.session.live = LiveReceiver(carrierHz: 14_025_000, mode: "CWU") }),
        ]
        for (name, change) in changes {
            let t = try ContestKeyerTests()
            try await t.startOne()
            #expect(t.air.stops == 0)
            change(t)
            #expect(t.keyer.look() && t.air.stops == 1 && !t.keyer.isSending && t.air.sent.count == 1, "\(name)")
        }
    }

    /// A Protocol 2 radio has MOX up for these messages, and a moment longer.
    @Test func aProtocol2RadiosOwnMoxIsNotInTheWay() async throws {
        air.radio.connection.protocolVersion = 2
        try await startOne()
        air.mox = true
        #expect(!keyer.look() && air.stops == 0)
        air.busy = false
        #expect(keyer.look() && air.stops == 0 && !keyer.isSending)
    }

    /// Looked at by itself while a message is going out, with nothing on the screen.
    @Test func theEndIsNoticedByItself() async throws {
        try await startOne()
        air.busy = false
        #expect(try await LoggerTest.eventually { !keyer.isSending })
    }

    /// The transmit light can outlast the message by half a second.
    @Test func theNextMessageNeedNotWaitForTheLight() async throws {
        try await start()
        model.send(key: 2)
        (air.busy, air.now, air.radio.transmit.state) = (false, air.now + 3, .onAir)
        #expect(keyer.look())
        air.now += 0.2
        #expect(model.send(key: 3) && air.sent.count == 2)
        air.now += 3
        keyer.look()
        // The engine ends a transmission after 2 seconds of silence.
        air.now += 2.5
        #expect(keyer.refusal == nil)
        air.now += 1
        #expect(!model.send(key: 3) && air.sent.count == 2)
    }

    @Test func itKnowsWhenTheMessageIsOver() async throws {
        try await start()
        model.send(key: 1)
        #expect(!keyer.look() && keyer.isSending, "the keyer has not started yet")
        air.busy = true
        air.now += 3
        #expect(!keyer.look() && keyer.isSending)
        air.finish()
        #expect(keyer.look() && !keyer.isSending)
        // Another's message after it is not ours to queue behind.
        air.busy = true
        #expect(!model.send(key: 1) && air.sent.count == 1)
    }

    /// A repeated CQ would go out over the contact.
    @Test func aMessageEndsTheConsolesRepeat() async throws {
        try await start()
        console.setRepeat(true)
        model.send(key: 2)
        #expect(!console.repeatOn)
    }

    // MARK: Stopping

    @Test func stopping() async throws {
        try await start()
        #expect(!model.stopSending(), "nothing to stop, so Escape clears")
        model.send(key: 2)
        air.busy = true
        #expect(model.stopSending())
        #expect(air.stops == 2 && !keyer.isSending && model.call == "DL1ABC")
        air.finish()
        #expect(!model.stopSending())
        // The console's own Stop, and the strip's, end the same keyer.
        model.send(key: 2)
        let before = air.stops
        strip.stop()
        #expect(air.stops == before + 1)
    }

    /// The Stop button and Escape go with the entry card, so nothing may be sent without it.
    @Test func leavingTheContestStopsTheMessage() async throws {
        let ways: [(String, @MainActor (Self) async throws -> Void)] = [
            ("ending it", { try await $0.bench.service.stop() }),
            ("starting another", { try await $0.bench.service.start("cq-ww-cw", exchange: ContestMyExchange(cqZone: 4)) }),
            ("removing it", { try await $0.bench.service.delete($0.bench.service.session!) }),
            ("closing the card", { $0.model.endMessage() }),
        ]
        for (name, leave) in ways {
            let t = try ContestKeyerTests()
            try await t.startOne()
            try await leave(t)
            #expect(t.air.stops == 1 && !t.keyer.isSending, "\(name)")
            t.air.finish()
            t.keyer.look()
            #expect(t.air.sent.count == 1, "\(name)")
        }
    }

    /// They end only these messages: another's macro is not theirs to stop.
    @Test func leavingTheContestStopsNothingElse() async throws {
        try await start()
        air.busy = true
        try await bench.service.stop()
        model.endMessage()
        #expect(air.stops == 0)
    }

    /// Taken off the screen in any way. Another width only puts its parts side by side or in one column.
    @Test func theCardGoingAwayStopsTheMessageAndResizingItDoesNot() async throws {
        try await start()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: ContestPanelView(model: model).frame(maxWidth: .infinity, maxHeight: .infinity))
        view.sizingOptions = []
        window.contentView = view
        window.orderFront(nil)
        /// What is to the right of the call box: the whole second column where there is one.
        func rightOfCall() throws -> CGFloat {
            func boxes(_ view: NSView) -> [NSTextField] { view.subviews.flatMap { ($0 as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? boxes($0) } }
            let box = try #require(boxes(view).first { $0.stringValue == "DL1ABC" })
            return view.bounds.width - box.convert(box.bounds, to: view).maxX
        }
        func resize(_ width: CGFloat) async throws {
            window.setContentSize(CGSize(width: width, height: 900))
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
        }
        try await resize(900)
        let wide = try rightOfCall()
        model.send(key: 2)
        air.busy = true
        try await resize(560)
        let narrow = try rightOfCall()
        #expect(wide > 330 && narrow < 330, "the layout changed")
        #expect(air.stops == 0 && keyer.isSending)
        try await resize(900)
        #expect(air.stops == 0 && keyer.isSending)
        window.contentView = nil
        #expect(try await LoggerTest.eventually { air.stops == 1 && !keyer.isSending })
        window.orderOut(nil)
    }

    // MARK: What is sent

    @Test func anEmptyCallOrExchangeSendsNothing() async throws {
        try await bench.service.start("naqp-cw", exchange: ContestMyExchange(state: "OH"))
        #expect(!model.send(key: 4) && model.sendProblem?.contains("callsign") == true)
        model.type(call: "K1ABC")
        #expect(model.sendProblem == nil)
        #expect(!model.send(key: 2) && model.sendProblem?.contains("Name") == true)
        #expect(air.sent.isEmpty)
        #expect(model.send(key: 4) && model.sendProblem == nil)
        #expect(air.sent == ["K1ABC"])
        try await bench.service.start("naqp-cw", exchange: ContestMyExchange(state: "OH", name: "BRENT"))
        air.finish()
        keyer.look()
        #expect(model.send(key: 2) && air.sent.last == "K1ABC BRENT OH")
    }

    @Test func anOptionalPartOfTheExchangeMayBeEmpty() async throws {
        try await bench.service.start("ten-ten", exchange: ContestMyExchange(state: "OH", name: "BRENT"))
        model.type(call: "K1ABC")
        #expect(model.gap(in: model.messages[1]) == nil && model.text(of: model.messages[1]) == "K1ABC BRENT OH")
    }

    /// `<`, `>` and `|` change how the keyer sends, so they are not text either.
    @Test(arguments: ["K1É", "K1<ABC", "K1>", "K1|A", "K1{A}", "K1_A", "K1\u{2019}A", "😀"])
    func whatTheKeyerCannotSendIsNotSentInPart(_ call: String) async throws {
        try await start()
        model.type(call: call)
        #expect(!model.send(key: 2) && model.sendProblem?.contains("cannot send") == true)
        keyer.send(text: call)
        #expect(air.sent.isEmpty)
    }

    /// The same characters as the engine's own table, src/tx/CwMorse.cpp.
    @Test func theCharactersAreTheEngines() throws {
        let file = SwiftRangeSource.root.deletingLastPathComponent().appending(path: "src/tx/CwMorse.cpp")
        let table = try String(contentsOf: file, encoding: .utf8)
        let known = table.matches(of: /\{'(\\?.)', "[.-]+"\}/).map { Character(String($0.output.1.suffix(1))) }
        #expect(known.count > 40 && Set(known).union([" "]) == CwText.sendable)
    }

    @Test func nothingIsSentOnABandTheContestDoesNotUse() async throws {
        try await start()
        radio.reading.frequencyHz = 10_110_000
        #expect(model.refusal?.contains("band") == true)
        for key in 1...6 { #expect(!model.send(key: key)) }
        #expect(air.keyings == 0)
        radio.reading.frequencyHz = 7_011_000
        #expect(model.refusal == nil && model.send(key: 1))
    }

    // MARK: No automatic sending, and no automatic logging

    /// Only Return logs, so a message that was refused leaves no contact behind, nor does one that was sent.
    @Test func noMessageLogsAContact() async throws {
        try await start()
        for running in [true, false] {
            model.isRunning = running
            for key in 1...6 {
                #expect(model.send(key: key))
                air.finish()
                keyer.look()
                air.radio.transmit.txLive = false
                #expect(!model.press(functionKey: key, isRepeat: false, inBox: true) || !keyer.isSending)
                air.radio.transmit.txLive = true
            }
        }
        #expect(bench.service.contacts.isEmpty && model.call == "DL1ABC")
        #expect(try await bench.store.count() == 0)
    }

    @Test func nothingIsSentWithoutAPress() async throws {
        try await bench.service.start("cq-ww-cw", exchange: ContestMyExchange(cqZone: 4))
        model.type(call: "DL1ABC")
        #expect(await !model.submit())
        #expect(await model.submit() && bench.service.contacts.count == 1)
        model.take(ContestSpot(callsign: "JA1ABC", frequencyHz: 7_011_000, mode: "CW", time: bench.clock.now))
        model.type("25", in: try #require(model.fields.first { $0.key == "zone" }))
        #expect(await model.submit())
        model.correct(bench.service.contacts[0])
        #expect(await model.submit())
        model.isRunning.toggle()
        model.radioChanged()
        model.clear()
        #expect(air.panels.calls.isEmpty)
    }

    /// Only Lyra Glass connects one.
    @Test func lyraMacEditionHasNoKeyer() async throws {
        let app = LoggerApp(radio: FakeRadio())
        let entry = try app.services.get().contestEntry
        #expect(entry.keyer == nil && !entry.stopSending() && !entry.press(functionKey: 1, isRepeat: false, inBox: true))
        let host = try String(contentsOf: SwiftRangeSource.root.deletingLastPathComponent().appending(path: "src/bridge/ObservatoryHost.swift"), encoding: .utf8)
        #expect(host.contains("contestKeys: Bool = false"))
        #expect(!host.contains("contestKeys: true"))
    }

    // MARK: Function keys

    @Test func aFunctionKeyIsTheCardsOnlyWithTheCursorInItsBoxes() async throws {
        try await start()
        #expect(!model.press(functionKey: 1, isRepeat: false, inBox: false) && air.keyings == 0)
        #expect(model.press(functionKey: 1, isRepeat: false, inBox: true) && air.sent.count == 1)
        // Held down it sends once.
        #expect(model.press(functionKey: 1, isRepeat: true, inBox: true) && air.sent.count == 1)
        #expect(!model.press(functionKey: 7, isRepeat: false, inBox: true) && air.sent.count == 1)
        // Refused, it is still the card's: nothing else may take it.
        air.radio.transmit.txLive = false
        #expect(model.press(functionKey: 2, isRepeat: false, inBox: true) && air.sent.count == 1)
    }

    /// Real key events in a window like the Lyra window, where the keyer strip sees every key first.
    @Test func oneKeyPressSendsOneThing() async throws {
        try await start()
        let window = ConsoleKeyWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.keyHandler = { [strip, window] in strip.handleKey($0, in: window) }
        window.contentView = NSHostingView(rootView: ContestPanelView(model: model).frame(width: 900, height: 900))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        func key(_ code: UInt16, _ character: Int, repeated: Bool = false) async throws {
            let text = String(UnicodeScalar(UInt32(character))!)
            let e = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: character > 0xF000 ? .function : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code))
            window.sendEvent(e)
            try await Task.sleep(for: .milliseconds(200))
        }
        func boxes(_ view: NSView) -> [NSTextField] { view.subviews.flatMap { ($0 as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? boxes($0) } }

        // The cursor is in no box: the strip's macro, and only that.
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(60))
        try await key(122, NSF1FunctionKey)
        #expect((air.macros, air.sent.count) == (1, 0))
        air.finish()

        // In the call box: the card's message, and only that.
        let call = try #require(boxes(window.contentView!).first { $0.stringValue == "DL1ABC" })
        #expect(window.makeFirstResponder(call) && window.firstResponder is NSText)
        try await Task.sleep(for: .milliseconds(400))
        try await key(122, NSF1FunctionKey)
        #expect(air.macros == 1 && air.sent == ["CQ TEST N9BC"])
        try await key(122, NSF1FunctionKey, repeated: true)
        #expect(air.macros == 1 && air.sent.count == 1)

        // Escape stops it and leaves the call; the next one clears it.
        air.busy = true
        try await key(53, 0x1B)
        #expect(air.stops >= 1 && model.call == "DL1ABC")
        air.finish()
        air.radio.transmit.state = .idle
        try await key(53, 0x1B)
        #expect(model.call.isEmpty)

        // Sent with the mouse, the cursor in no box: Escape still stops it.
        window.makeFirstResponder(nil)
        #expect(model.send(key: 1))
        air.busy = true
        try await Task.sleep(for: .milliseconds(100))
        let before = air.stops
        try await key(53, 0x1B)
        #expect(air.stops > before && !keyer.isSending)
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func pictures() async throws {
        try await start()
        let size = CGSize(width: 520, height: 700)
        try PanelPictures.draw(ContestPanelView(model: model), name: "contest-keyer-ready", size: size)
        air.radio.transmit.txLive = false
        try PanelPictures.draw(ContestPanelView(model: model), name: "contest-keyer-off", size: size)
        air.radio.transmit.txLive = true
        model.send(key: 2)
        air.busy = true
        try PanelPictures.draw(ContestPanelView(model: model), name: "contest-keyer-sending", size: size)
    }
}
