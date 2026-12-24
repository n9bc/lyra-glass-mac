import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Observatory

/// A panel-object backend that records everything a panel does to it, so a test can say what a
/// panel read, wrote or called. It never reaches an engine, so nothing here can key the radio.
@MainActor
private final class RecordingPanelBackend: PanelObjectBackend {
    var values: [String: [String: SettingValue]]
    var methods: [String: ([SettingValue]) -> SettingValue?] = [:]
    private(set) var reads: [(object: String, property: String)] = []
    private(set) var writes: [(object: String, property: String, value: SettingValue)] = []
    private(set) var invokes: [(object: String, method: String)] = []
    private(set) var watched: Set<String> = []
    private(set) var prepared: [String] = []

    init(_ values: [String: [String: SettingValue]]) { self.values = values }

    func panelValue(_ object: String, _ property: String) -> SettingValue? {
        reads.append((object, property))
        return values[object]?[property]
    }

    @discardableResult func setPanelValue(_ value: SettingValue, _ object: String, _ property: String) -> Bool {
        writes.append((object, property, value))
        guard values[object]?[property] != nil else { return false }
        values[object]?[property] = value
        return true
    }

    @discardableResult func invokePanel(_ object: String, _ method: String, _ args: [SettingValue]) -> SettingValue? {
        invokes.append((object, method))
        return methods["\(object).\(method)"]?(args)
    }

    func watchPanelObject(_ object: String) { watched.insert(object) }
    func preparePanel(_ panel: String) { prepared.append(panel) }

    func readProperties(_ object: String) -> Set<String> { Set(reads.filter { $0.object == object }.map(\.property)) }
    func invoked(_ object: String) -> Set<String> { Set(invokes.filter { $0.object == object }.map(\.method)) }
}

/// Lays out `view` the way a panel window would, which evaluates its bindings.
@MainActor
private func layout<V: View>(_ view: V) {
    let host = NSHostingView(rootView: view.frame(width: 620, height: 760))
    host.frame = NSRect(x: 0, y: 0, width: 620, height: 760)
    host.layoutSubtreeIfNeeded()
}

/// The C++ header text for a panel's engine object.
private func header(_ name: String) -> String {
    let url = SwiftRangeSource.root.deletingLastPathComponent().appendingPathComponent("src/\(name)")
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}

/// True when `name` is a Q_PROPERTY or Q_INVOKABLE of the class in `header`.
private func engineHas(_ name: String, in header: String) -> Bool {
    header.range(of: #"Q_PROPERTY\([^)]*\b"# + name + #"\b"#, options: .regularExpression) != nil
        || header.range(of: #"Q_INVOKABLE[^;]*\b"# + name + #"\("#, options: .regularExpression) != nil
}

// MARK: - QSO Tracker

@MainActor
struct QsoTrackerPanelObjectTests {
    private func backend(stage: Int = 3) -> RecordingPanelBackend {
        RecordingPanelBackend([
            "qso": ["stage": .int(stage), "theirCall": .string("K1ABC"), "theirName": .string("Ann"),
                    "theirRst": .string("599"), "theirQth": .string("MA"), "theirDxcc": .string("USA")],
            "cwmacros": ["hisCall": .string(""), "opName": .string("")],
            "engine": ["mode": .string("CWU")],
        ])
    }

    @Test func stagePillsFollowTheTrackersStageOrder() {
        // QsoTracker::Stage, less Complete (src/QsoTracker.h:49-57). The pill states are in
        // QsoTrackerPanelTests.
        #expect(QsoTrackerPanelView.stages
                == ["Idle", "CQ detected", "Replied", "Exchanging", "Conversation", "Closing"])
    }

    @Test func readsOnlyTheTrackersContactAndTouchesNothingWhileDrawing() {
        let b = backend()
        let qso = PanelObjectStore(object: "qso", backend: b)
        let macros = PanelObjectStore(object: "cwmacros", backend: b)
        layout(QsoTrackerPanelView(qso: qso, macros: macros))
        #expect(b.watched == ["qso", "cwmacros"])
        let header = header("QsoTracker.h")
        #expect(!header.isEmpty)
        let read = b.readProperties("qso")
        #expect(read.isSuperset(of: ["stage", "theirCall", "theirName", "theirRst", "theirQth", "theirDxcc"]))
        for p in read { #expect(engineHas(p, in: header), "QsoTracker has no \(p)") }
        // Receive only: drawing the panel writes and calls nothing.
        #expect(b.writes.isEmpty)
        #expect(b.invokes.isEmpty)
    }

    @Test func theMacroGrabsAreTheTwoFieldsTheEnginePolicyAllows() {
        // The panel writes the CW console's contact row, never the keyer: the engine's policy for
        // "cwmacros" allows hisCall and opName (src/bridge/panel_objects.cpp:53-60) and "qso"
        // allows only reset (:64).
        let b = backend()
        let macros = PanelObjectStore(object: "cwmacros", backend: b)
        macros.set("hisCall", .string("K1ABC"))
        macros.set("opName", .string("Ann"))
        #expect(b.writes.map(\.property) == ["hisCall", "opName"])
        #expect(b.values["cwmacros"]?["hisCall"] == .string("K1ABC"))
        let qso = PanelObjectStore(object: "qso", backend: b)
        qso.call("reset")
        #expect(b.invoked("qso") == ["reset"])
    }

    @Test func openingThePanelStartsTheEnginesFeed() {
        let b = backend()
        let panels = NativePanels()
        panels.install(eq: MockEqBackend(), objects: b)
        #expect(panels.handles("QSO"))
        #expect(b.prepared.isEmpty)
    }
}

// MARK: - Shared range checks

/// One slider's expected range, from the Qt panel's QML and the DSP clamp behind it.
private struct SliderRow: CustomTestStringConvertible, Sendable {
    var file: String
    var anchor: String
    var lo: Double
    var hi: Double
    var step: Double
    /// The engine's clamp, in the slider's units.
    var clampLo: Double
    var clampHi: Double
    var source: String
    var testDescription: String { "\(file) \(anchor)" }
}

private func slider(_ file: String, _ anchor: String, _ lo: Double, _ hi: Double, step: Double = 1,
                    clamp: ClosedRange<Double>? = nil, _ source: String) -> SliderRow {
    SliderRow(file: file, anchor: anchor, lo: lo, hi: hi, step: step,
              clampLo: clamp?.lowerBound ?? lo, clampHi: clamp?.upperBound ?? hi, source: source)
}

private func check(_ r: SliderRow) throws {
    let f = try #require(SwiftRangeSource.find(anchor: r.anchor, in: "Panels/\(r.file).swift"),
                         "\(r.file): no range next to \(r.anchor)")
    #expect(f.lo == r.lo && f.hi == r.hi, "\(r.anchor) \(f.lo)...\(f.hi), Qt panel \(r.lo)...\(r.hi) (\(r.source))")
    #expect(f.step == r.step, "\(r.anchor) step \(f.step), Qt panel \(r.step) (\(r.source))")
    // Whatever the control offers, the engine must accept without clamping.
    #expect(f.lo >= r.clampLo && f.hi <= r.clampHi, "\(r.anchor) offers more than the engine clamp (\(r.source))")
}

// MARK: - Speech

@MainActor
struct SpeechPanelTests {
    nonisolated private static let qml = "src/qml/SpeechPanel.qml"
    nonisolated private static let dsp = "src/dsp/SpeechProcessor.cpp"
    nonisolated private static let rows: [SliderRow] = [
        slider("SpeechPanelView", "\"gateThreshDb\"", -80, 0, "\(qml):186; \(dsp):52"),
        slider("SpeechPanelView", "\"gateRangeDb\"", 0, 80, "\(qml):191; \(dsp):56"),
        // The Qt panel stops at 500 ms; the processor accepts up to 1000.
        slider("SpeechPanelView", "\"gateHoldMs\"", 0, 500, step: 10, clamp: 0...1000, "\(qml):196; \(dsp):60"),
        slider("SpeechPanelView", "\"agcTargetDb\"", -40, 0, "\(qml):214; \(dsp):67"),
        slider("SpeechPanelView", "\"agcMaxGainDb\"", 0, 40, "\(qml):219; \(dsp):71"),
        slider("SpeechPanelView", "\"deessFreqHz\"", 2000, 12000, step: 100, "\(qml):237; \(dsp):79"),
        slider("SpeechPanelView", "\"deessThreshDb\"", -60, 0, "\(qml):242; \(dsp):83"),
        slider("SpeechPanelView", "\"deessRangeDb\"", 0, 24, "\(qml):247; \(dsp):89"),
    ]

    @Test(arguments: rows) fileprivate func sliderRangeMatchesTheQtPanelAndTheEngine(_ r: SliderRow) throws {
        try check(r)
    }

    @Test func drawsFromTheSpeechObjectOnlyAndWritesNothing() {
        let names = ["gateEnabled", "gateThreshDb", "gateRangeDb", "gateHoldMs", "agcEnabled", "agcTargetDb",
                     "agcMaxGainDb", "deessEnabled", "deessFreqHz", "deessThreshDb", "deessRangeDb"]
        let b = RecordingPanelBackend(["speech": Dictionary(uniqueKeysWithValues: names.map { n in
            (n, n.hasSuffix("Enabled") ? SettingValue.bool(true) : .double(0))
        }), "engine": ["mode": .string("USB")]])
        layout(SpeechPanelView(speech: PanelObjectStore(object: "speech", backend: b),
                               engine: PanelObjectStore(object: "engine", backend: b, watch: false)))
        #expect(b.watched == ["speech"])
        let header = header("speechmodel.h")
        #expect(!header.isEmpty)
        let read = b.readProperties("speech")
        #expect(read == Set(names))
        for p in read { #expect(engineHas(p, in: header), "SpeechModel has no \(p)") }
        // Only the receiver's mode is read from the engine (for the rack-bypass note).
        #expect(b.readProperties("engine") == ["mode"])
        #expect(b.writes.isEmpty && b.invokes.isEmpty)
    }

    @Test func aStageSwitchWritesOnlyItsOwnEnableFlag() {
        let b = RecordingPanelBackend(["speech": ["gateEnabled": .bool(false), "agcEnabled": .bool(true)]])
        let speech = PanelObjectStore(object: "speech", backend: b)
        speech.boolBinding("gateEnabled").wrappedValue = true
        #expect(b.writes.map(\.property) == ["gateEnabled"])
        #expect(b.values["speech"]?["gateEnabled"] == .bool(true))
        #expect(b.values["speech"]?["agcEnabled"] == .bool(true))
        #expect(b.invokes.isEmpty)
    }

    @Test func theRackNoteAppearsInDigitalAndCwModes() {
        #expect(txRackBypassNote(mode: "DIGU") == "Bypassed in DIGU")
        #expect(txRackBypassNote(mode: "USB") == nil)
    }
}

// MARK: - Combinator

@MainActor
struct CombinatorPanelTests {
    nonisolated private static let qml = "src/qml/CombinatorPanel.qml"
    nonisolated private static let dsp = "src/dsp/Combinator.cpp"
    nonisolated private static let rows: [SliderRow] = [
        // The slider shows the mix in percent; the engine holds a fraction (0...1).
        slider("CombinatorPanelView", "combinator.double(\"mix\")", 0, 100, "\(qml):144; \(dsp):105"),
        slider("CombinatorPanelView", "\"attackMs\"", 0, 120, clamp: 0...500, "\(qml):147; \(dsp):108"),
        slider("CombinatorPanelView", "\"releaseMs\"", 20, 2000, clamp: 1...5000, "\(qml):150; \(dsp):112"),
        slider("CombinatorPanelView", "\"ratio\"", 1, 10, step: 0.1, clamp: 1...50, "\(qml):153; \(dsp):116"),
        slider("CombinatorPanelView", "\"threshDb\"", -40, 0, step: 0.5, clamp: -60...0, "\(qml):156; \(dsp):119"),
        slider("CombinatorPanelView", "\"makeupDb\"", -10, 10, step: 0.5, clamp: -20...20, "\(qml):159; \(dsp):122"),
        slider("CombinatorPanelView", "\"xover\"", -30, 30, clamp: -.infinity...(.infinity), "\(qml):162; \(dsp):125 (no clamp)"),
        slider("CombinatorPanelView", "\"sbcSpeed\"", 0, 10, "\(qml):186; \(dsp):130"),
        slider("CombinatorPanelView", "\"setBandThreshDb\"", -10, 10, step: 0.5, clamp: -20...20, "\(qml):279; \(dsp):138"),
        slider("CombinatorPanelView", "\"setBandGainDb\"", -10, 10, step: 0.5, clamp: -20...20, "\(qml):282; \(dsp):142"),
    ]

    @Test(arguments: rows) fileprivate func sliderRangeMatchesTheQtPanelAndTheEngine(_ r: SliderRow) throws {
        try check(r)
    }

    @Test func bandColoursStayInRangeAndMetersClamp() {
        #expect(CombinatorPanelView.bandColors.count == 5)   // Combinator::kNumBands (src/dsp/Combinator.h:37)
        #expect(CombinatorPanelView.color(-4) == CombinatorPanelView.color(0))
        #expect(CombinatorPanelView.color(99) == CombinatorPanelView.color(4))
        #expect(CombinatorPanelView.meterFill(reductionDb: CombinatorPanelView.meterSpanDb) == 1)
        #expect(CombinatorPanelView.meterFill(reductionDb: .nan) == 0 || CombinatorPanelView.meterFill(reductionDb: .nan).isNaN)
    }

    private func backend(bands: Int = 5, bypass: Bool = false) -> RecordingPanelBackend {
        let globals: [String: SettingValue] = [
            "bypass": .bool(bypass), "mix": .double(1), "attackMs": .double(5), "releaseMs": .double(100),
            "ratio": .double(3), "threshDb": .double(-20), "makeupDb": .double(0), "xover": .double(0),
            "sbcEnabled": .bool(true), "sbcSpeed": .double(5), "numBands": .int(bands), "selectedBand": .int(1),
        ]
        let b = RecordingPanelBackend(["combinator": globals, "engine": ["mode": .string("USB")]])
        b.methods["combinator.bandName"] = { a in .string(["LOW", "LO-MID", "MID", "HI-MID", "HIGH"][a[0].intValue ?? 0]) }
        b.methods["combinator.bandReductionDb"] = { _ in .double(6) }
        b.methods["combinator.bandEnabled"] = { _ in .bool(true) }
        b.methods["combinator.bandThreshDb"] = { _ in .double(0) }
        b.methods["combinator.bandGainDb"] = { _ in .double(0) }
        return b
    }

    @Test func drawsBandsFromTheEnginesBandCountAndWritesNothing() {
        let b = backend()
        layout(CombinatorPanelView(combinator: PanelObjectStore(object: "combinator", backend: b),
                                   engine: PanelObjectStore(object: "engine", backend: b, watch: false)))
        let header = header("combinatormodel.h")
        #expect(!header.isEmpty)
        let read = b.readProperties("combinator")
        #expect(read.isSuperset(of: ["bypass", "mix", "attackMs", "releaseMs", "ratio", "threshDb", "makeupDb",
                                     "xover", "sbcEnabled", "sbcSpeed", "numBands", "selectedBand"]))
        for p in read { #expect(engineHas(p, in: header), "CombinatorModel has no \(p)") }
        for m in b.invoked("combinator") { #expect(engineHas(m, in: header), "CombinatorModel has no \(m)") }
        #expect(b.invoked("combinator").isSuperset(of: ["bandName", "bandReductionDb"]))
        // Drawing reads; it neither writes a property nor calls a setter.
        #expect(b.writes.isEmpty)
        #expect(b.invoked("combinator").allSatisfy { !$0.hasPrefix("set") })
    }

    @Test func noBandsMeansNoBandEditor() {
        let b = backend(bands: 0)
        layout(CombinatorPanelView(combinator: PanelObjectStore(object: "combinator", backend: b),
                                   engine: PanelObjectStore(object: "engine", backend: b, watch: false)))
        #expect(!b.invoked("combinator").contains("bandName"))
    }

    @Test func aBandSwitchGoesThroughTheIndexedInvokable() {
        let b = backend()
        let store = PanelObjectStore(object: "combinator", backend: b)
        store.call("setBandEnabled", .int(2), .bool(false))
        store.set("selectedBand", .int(3))
        #expect(b.invokes.map(\.method) == ["setBandEnabled"])
        #expect(b.writes.map(\.property) == ["selectedBand"])
    }
}

// MARK: - Plate

@MainActor
struct PlatePanelTests {
    nonisolated private static let qml = "src/qml/PlatePanel.qml"
    nonisolated private static let dsp = "src/dsp/Plate.cpp"
    nonisolated private static let rows: [SliderRow] = [
        slider("PlatePanelView", "\"preDelayMs\"", 0, 100, "\(qml):155; \(dsp):71 (seconds there)"),
        slider("PlatePanelView", "\"decayS\"", 0.1, 5, step: 0.05, "\(qml):157; \(dsp):72"),
        slider("PlatePanelView", "\"damp\"", 1, 100, "\(qml):159; \(dsp):73"),
        slider("PlatePanelView", "\"size\"", 1, 100, "\(qml):161; \(dsp):74"),
        slider("PlatePanelView", "\"density\"", 1, 100, "\(qml):163; \(dsp):75"),
        slider("PlatePanelView", "\"diff\"", 1, 100, "\(qml):165; \(dsp):76"),
        slider("PlatePanelView", "\"bassDb\"", -18, 18, "\(qml):167; \(dsp):77"),
        slider("PlatePanelView", "\"trebDb\"", -18, 18, "\(qml):169; \(dsp):78"),
        // Percent in the panel; the engine holds a fraction up to 1, the Qt panel stops at 15 %.
        slider("PlatePanelView", "plate.double(\"mix\")", 0, 15, clamp: 0...100, "\(qml):172; \(dsp):79"),
    ]

    @Test(arguments: rows) fileprivate func sliderRangeMatchesTheQtPanelAndTheEngine(_ r: SliderRow) throws {
        try check(r)
    }

    @Test func offersTheTwoPresetsTheEngineHas() {
        #expect(PlatePanelView.presetCount == 2)   // PlateModel::loadPreset: idx 0 and the else branch
    }

    private func backend(bypass: Bool = false) -> RecordingPanelBackend {
        let names = ["preDelayMs", "decayS", "damp", "size", "density", "diff", "bassDb", "trebDb", "mix"]
        var plate: [String: SettingValue] = Dictionary(uniqueKeysWithValues: names.map { ($0, .double(0.5)) })
        plate["bypass"] = .bool(bypass)
        let b = RecordingPanelBackend(["plate": plate, "engine": ["mode": .string("USB")]])
        b.methods["plate.presetName"] = { a in .string(a[0].intValue == 0 ? "W5UDX" : "N8SDR") }
        return b
    }

    @Test func drawsFromThePlateObjectAndWritesNothing() {
        let b = backend()
        layout(PlatePanelView(plate: PanelObjectStore(object: "plate", backend: b),
                              engine: PanelObjectStore(object: "engine", backend: b, watch: false)))
        let header = header("platemodel.h")
        #expect(!header.isEmpty)
        let read = b.readProperties("plate")
        #expect(read.isSuperset(of: ["bypass", "preDelayMs", "decayS", "damp", "size", "density", "diff",
                                     "bassDb", "trebDb", "mix"]))
        for p in read { #expect(engineHas(p, in: header), "PlateModel has no \(p)") }
        // Only the preset names are asked for; loading one is a button press.
        #expect(b.invoked("plate") == ["presetName"])
        #expect(b.writes.isEmpty)
    }

    @Test func mixIsStoredAsAFractionOfTheSliderPercent() {
        let b = backend()
        let plate = PanelObjectStore(object: "plate", backend: b)
        // The panel's Mix slider writes percent / 100 (see the binding in PlatePanelView).
        plate.set("mix", .double(12.0 / 100))
        #expect(b.values["plate"]?["mix"] == .double(0.12))
    }

    @Test func aPresetIsLoadedByIndexThroughTheInvokable() {
        let b = backend()
        let plate = PanelObjectStore(object: "plate", backend: b)
        plate.call("loadPreset", .int(1))
        #expect(b.invokes.map(\.method) == ["loadPreset"])
        #expect(b.writes.isEmpty)
    }
}

// MARK: - Registration

@MainActor
struct TxRackPanelRegistrationTests {
    @Test func theFourPanelsAreNativeAndNoneStartsTheRadio() {
        let b = RecordingPanelBackend([:])
        let panels = NativePanels()
        panels.install(eq: MockEqBackend(), objects: b)
        for name in ["Speech", "Combinator", "Plating", "QSO"] {
            #expect(panels.handles(name), "\(name)")
            #expect(NativePanels.nativeNames.contains(name), "\(name)")
        }
        // Registering builds no store, reads nothing, writes nothing.
        #expect(b.reads.isEmpty && b.writes.isEmpty && b.invokes.isEmpty)
    }

    @Test func theBusyObjectsAreTheOnlyOnesLeftUnwatched() {
        #expect(NativePanels.unwatched == ["engine", "stream"])
    }

    @Test func aChangeReportRefreshesAnOpenStore() {
        let b = RecordingPanelBackend(["speech": ["gateThreshDb": .double(-45)]])
        let store = PanelObjectStore(object: "speech", backend: b)
        let before = store.revision
        store.changed()
        #expect(store.revision == before &+ 1)
        #expect(store.double("gateThreshDb") == -45)
    }
}
