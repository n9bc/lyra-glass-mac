import Foundation
import Testing
@testable import Observatory

struct CwTranscriptTests {
    @Test func appendTrimsBackOnceItGrowsPastTheCap() {
        let long = String(repeating: "E", count: CwTranscript.cap)
        #expect(CwTranscript.append("", to: long).count == CwTranscript.cap)
        let trimmed = CwTranscript.append("T", to: long)
        #expect(trimmed.count == CwTranscript.keep)
        #expect(trimmed.hasSuffix("ET"))
    }

    @Test func runsMarkCallShapedTokens() {
        let runs = CwTranscript.runs("CQ DE W1AW K1ABC K 599")
        #expect(runs == [
            .text("CQ DE "), .call("W1AW"), .text(" "),
            .call("K1ABC"), .text(" K "), .call("599"),
        ])
        // Lower case, short tokens and digit-less words stay plain.
        #expect(CwTranscript.runs("w1aw TU 73 CQ") == [.text("w1aw TU 73 CQ")])
        #expect(CwTranscript.runs("") == [])
    }

    @Test func callShapeIsTheFallbackTest() {
        for call in ["W1AW", "K1ABC", "VE3XYZ", "2E0ABC", "DL1AB/P", "N8SDR"] {
            #expect(CwTranscript.isCallShaped(call), "\(call)")
        }
        for junk in ["599", "AA0TTDE", "5NN", "TU73", "W1"] {
            #expect(!CwTranscript.isCallShaped(junk), "\(junk)")
        }
    }

    @Test func wordAtAnOffsetTakesLettersDigitsAndSlash() {
        let t = "CQ DE DL1AB/P K"
        #expect(CwTranscript.word(in: t, at: 8) == "DL1AB/P")
        #expect(CwTranscript.word(in: t, at: 6) == "DL1AB/P")
        #expect(CwTranscript.word(in: t, at: 14) == "K")
        #expect(CwTranscript.word(in: t, at: 2) == "CQ")
        #expect(CwTranscript.word(in: t, at: 99) == "")
        #expect(CwTranscript.word(in: "", at: 0) == "")
    }
}

@MainActor
struct CwDecoderModelTests {
    private func backend() -> MockPanelObjectBackend {
        MockPanelObjectBackend(values: [
            "engine": ["mode": .string("CWU"), "cwDecodeEnabled": .bool(true), "cwDecodeEngine": .int(0),
                       "cwDeepCwAvailable": .bool(true), "cwLearnEnabled": .bool(true),
                       "cwBlankPenalty": .double(0), "cwModelError": .string("")],
            "prefs": ["cwDecodeBandwidth": .int(150), "cwDecodeSpeed": .int(18), "cwDecodeTracking": .bool(true),
                      "cwDecodeMatchedFilter": .bool(false), "cwDecodeSquelchOn": .bool(false),
                      "cwDecodeSquelchValue": .double(12), "cwBlankPenalty": .double(-0.5),
                      "cwDecodeEngine": .int(1), "cwDecodeColor": .string("#39ff14"), "cwDecodeFontSize": .int(16)],
            "spots": [:],
            "cwmacros": ["hisCall": .string(""), "opName": .string("")],
            "stream": ["cwKeyerSpeedWpm": .int(20)],
        ])
    }

    private func model(_ b: MockPanelObjectBackend, now: @escaping () -> Date = Date.init) -> CwDecoderModel {
        CwDecoderModel(engine: PanelObjectStore(object: "engine", backend: b, watch: false),
                       prefs: PanelObjectStore(object: "prefs", backend: b),
                       spots: PanelObjectStore(object: "spots", backend: b),
                       macros: PanelObjectStore(object: "cwmacros", backend: b),
                       stream: PanelObjectStore(object: "stream", backend: b, watch: false), now: now)
    }

    @Test func eventsBuildTheTranscripts() {
        let m = model(backend())
        m.handle(.char("C"))
        m.handle(.char("Q"))
        m.handle(.deepCw(" DE W1AW"))
        #expect(m.transcript == "CQ DE W1AW")
        m.handle(.engineChanged)
        #expect(m.transcript.hasSuffix(" • "))
        m.handle(.rxWpm(22))
        #expect(m.rxWpm == 22)
        m.clear()
        #expect(m.transcript.isEmpty)
        // A switch with nothing copied leaves no seam.
        m.handle(.engineChanged)
        #expect(m.transcript.isEmpty)
    }

    /// Lyra Glass has no Decode button: its card decodes whenever it is open.
    @Test func decodingFollowsThePanelWhereItRunsItself() throws {
        let b = backend()
        b.values["engine"]?["cwDecodeEnabled"] = .bool(false)
        let panels = NativePanels()
        panels.install(eq: MockEqBackend(), objects: b)
        let spec = try #require(panels.spec("CW Decoder"))
        spec.visibility?(true)
        #expect(b.values["engine"]?["cwDecodeEnabled"] == .bool(false), "the console keeps its button")
        panels.cwDecodesWhileOpen = true
        spec.visibility?(true)
        #expect(b.values["engine"]?["cwDecodeEnabled"] == .bool(true))
        spec.visibility?(false)
        #expect(b.values["engine"]?["cwDecodeEnabled"] == .bool(false))
    }

    @Test func openingPushesThePersistedKnobsOnce() {
        let b = backend()
        let m = model(b)
        m.prepare()
        let calls = b.calls.filter { $0.object == "engine" }.map(\.method)
        #expect(calls == ["setCwDecodeBandwidthHz", "setCwDecodeSpeedWpm", "setCwDecodeTracking",
                          "setCwDecodeMatchedFilter", "setCwDecodeSquelch", "setCwBlankPenalty"])
        #expect(b.calls.first { $0.method == "setCwDecodeSquelch" }?.args == [.bool(false), .double(12)])
        // The saved engine (Deep CW) is restored.
        #expect(b.values["engine"]?["cwDecodeEngine"] == .int(1))
        m.prepare()
        #expect(b.calls.filter { $0.object == "engine" }.count == calls.count)
    }

    @Test func anEngineIsPersistedOnlyWhenItEngaged() {
        let b = backend()
        let m = model(b)
        m.selectEngine(.deepCw)
        #expect(b.values["prefs"]?["cwDecodeEngine"] == .int(1))
        // A model that failed to load: the engine stays where it was, and so does the pref.
        b.values["engine"]?["cwDecodeEngine"] = .int(1)
        let refusing = MockPanelObjectBackend(values: b.values)
        let m2 = model(refusing)
        refusing.values["engine"]?["cwDecodeEngine"] = .int(0)
        m2.engine.changed()
        _ = m2.activeEngine
        m2.selectEngine(.classic)
        #expect(refusing.values["prefs"]?["cwDecodeEngine"] == .int(0))
    }

    @Test func knobsPersistThenApply() {
        let b = backend()
        let m = model(b)
        m.setSpeed(70)
        #expect(b.values["prefs"]?["cwDecodeSpeed"] == .int(50))
        #expect(b.calls.last?.method == "setCwDecodeSpeedWpm")
        #expect(b.calls.last?.args == [.int(50)])
        m.setSquelch(on: true)
        #expect(b.calls.last?.args == [.bool(true), .double(12)])
        m.setSquelch(level: 30)
        #expect(b.calls.last?.args == [.bool(true), .double(30)])
        m.setSensitivity(0.5)
        #expect(b.values["prefs"]?["cwBlankPenalty"] == .double(0.5))
        #expect(b.calls.last?.method == "setCwBlankPenalty")
    }

    @Test func keyerFollowsTheReceiveSpeedWithinItsRange() {
        #expect(CwDecoderModel.keyerSpeed(forRxWpm: 25, current: 20) == 25)
        #expect(CwDecoderModel.keyerSpeed(forRxWpm: 21, current: 20) == nil)
        #expect(CwDecoderModel.keyerSpeed(forRxWpm: 90, current: 20) == 60)
        #expect(CwDecoderModel.keyerSpeed(forRxWpm: 2, current: 20) == 5)
        let b = backend()
        let m = model(b)
        m.handle(.rxWpm(28))
        #expect(b.values["stream"]?["cwKeyerSpeedWpm"] == .int(20))   // off until asked
        m.matchTxSpeed = true
        #expect(b.values["stream"]?["cwKeyerSpeedWpm"] == .int(28))
        m.handle(.rxWpm(33))
        #expect(b.values["stream"]?["cwKeyerSpeedWpm"] == .int(33))
    }

    @Test func grabsFillTheConsolesContactRow() {
        let b = backend()
        let m = model(b)
        m.grab(hisCall: " w1aw\n")
        m.grab(name: " Hiram ")
        m.grab(hisCall: "  ")
        #expect(b.values["cwmacros"]?["hisCall"] == .string("W1AW"))
        #expect(b.values["cwmacros"]?["opName"] == .string("Hiram"))
    }

    @Test func callsAreMarkedAndSpottedOnesLearned() {
        let b = backend()
        var clock = Date(timeIntervalSince1970: 0)
        b.methods["spots.isSpottedHere"] = { .bool($0.first == .string("K1ABC")) }
        b.methods["engine.cwCallKnown"] = { .bool($0.first == .string("W1AW")) }
        let m = model(b, now: { clock })
        #expect(m.mark("K1ABC") == .spotted)
        #expect(m.mark("W1AW") == .known)
        #expect(m.mark("599") == .none)
        let learns = { b.calls.filter { $0.method == "cwNoteConfirmedCall" }.count }
        #expect(learns() == 1)
        // Cached: no second lookup; the ten-minute memo holds the learn note back.
        let lookups = b.calls.count
        #expect(m.mark("K1ABC") == .spotted)
        #expect(b.calls.count == lookups)
        clock = clock.addingTimeInterval(CwDecoderModel.learnInterval + 1)
        _ = m.mark("K1ABC")
        #expect(learns() == 2)
        // A spot change re-checks: no longer spotted, it falls back to its call shape.
        b.methods["spots.isSpottedHere"] = { _ in .bool(false) }
        m.marksChanged()
        #expect(m.mark("K1ABC") == .known)
    }

    @Test func callShapeMarksACallNotSeenBefore() {
        let b = backend()
        let m = model(b)
        #expect(m.mark("VE3XYZ") == .known)
        #expect(m.mark("5NN") == .none)
    }
}

struct QsoTrackerPanelTests {
    @Test func pillsShowWhereTheQsoStands() {
        #expect(QsoTrackerPanelView.pill(0, stage: 0) == .active)
        #expect(QsoTrackerPanelView.pill(1, stage: 0) == .ahead)
        #expect(QsoTrackerPanelView.pill(1, stage: 3) == .done)
        #expect(QsoTrackerPanelView.pill(3, stage: 3) == .active)
        // Complete (6) lights every pill as done.
        #expect((0..<QsoTrackerPanelView.stages.count).allSatisfy { QsoTrackerPanelView.pill($0, stage: 6) == .done })
    }
}
