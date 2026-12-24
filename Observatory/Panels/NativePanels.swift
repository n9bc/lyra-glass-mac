import AppKit
import SwiftUI

/// The tool panels that have a native window, by the name the console's top bar uses for them.
/// The console's tool toggle asks here first; a name not listed still opens its Qt dock.
@MainActor
final class NativePanels {
    static let shared = NativePanels()

    init(lp100a: LP100AModel = LP100AModel()) {
        self.lp100a = lp100a
    }

    /// The panel names with a native window, in top-bar order.
    nonisolated static let nativeNames = ["Speech", "EQ", "Combinator", "Plating", "RX EQ", "Tuner", "CW Decoder", "QSO", "QRV", "Freq cal", "Voice Keyer", "CW", "PureSignal", "Amp", "LP-100A", "CW Skim"] + LoggerPanels.names
    /// Native panels with no Qt dock behind them: the engine does not list them, so the console
    /// adds them to its tools.
    nonisolated static let swiftOnlyTools = ["LP-100A", "CW Skim"] + LoggerPanels.names
    /// Native panels shown in the console itself rather than in a window of their own. The
    /// LP-100A sits at the bottom of the right column.
    nonisolated static let dockedNames = ["LP-100A"]

    private var specs: [String: PanelSpec] = [:]
    private var windows: [String: PanelWindowController] = [:]
    private var eqModels: [EqSide: EqPanelModel] = [:]
    private var stores: [String: PanelObjectStore] = [:]
    private var cwDecoder: CwDecoderModel?
    private var qrv: QrvPanelModel?
    private var cwSkim: CwSkimModel?
    private var freqCal: FreqCalPanelModel?
    private var cwConsole: CwConsoleModel?
    private let psPoll = PanelPoll()
    private let ampPoll = PanelPoll()
    private var objects: (any PanelObjectBackend)?
    /// The Settings store, for panels that offer one of its settings (the mic picker).
    var settings: SettingsStore?
    /// The external LP-100A wattmeter. Its link runs whether or not the meter is on show, for the Tuner's SWR.
    let lp100a: LP100AModel
    /// The radio the LP-100A sweep tunes and keys; set by the host on the live engine.
    var sweepRadio: @MainActor () -> (any RadioBackend)? = { nil }
    /// The LP-100A antenna sweep, made on first use.
    private(set) lazy var lp100aSweep = LP100ASweep(radio: { [unowned self] in self.sweepRadio() }, meter: lp100a)
    /// The transmit deck's keyer strip; nil until `install`. F1…F12 fire it from every panel window too.
    private(set) var keyerStrip: KeyerStripModel?
    /// Whether the CW Decoder decodes for as long as it is open, with no button for it (Lyra Glass).
    var cwDecodesWhileOpen = false
    /// Whether the CW Console has the menu of macro sets (Lyra Glass).
    var hasCwMacroSets = false { didSet { cwConsole?.hasSets = hasCwMacroSets } }
    /// Runs when a panel opens or closes, so the console can re-read which tools are open.
    var onVisibilityChange: (@MainActor () -> Void)?
    /// Runs when Lyra's own call or grid may have changed; the logbook sets it.
    var onStationChange: (@MainActor () -> Void)?

    /// Registers the panels. Call once, with the live engine or mocks. `swr` reads the console's
    /// live SWR (nil on receive) for the Tuner; a live LP-100A's SWR takes its place. `txLive` reads
    /// the console's TX switch for the keyer strip.
    func install(eq: any EqBackend, objects: any PanelObjectBackend,
                 qrv qrvBackend: any QrvBackend = MockQrvBackend(nil),
                 cwSkim cwSkimBackend: any CwSkimBackend = MockCwSkimBackend(nil),
                 settings: any SettingsBackend = MockSettingsBackend(),
                 press: @escaping @MainActor (String) -> Void = { _ in },
                 txLive: @escaping @MainActor () -> Bool = { false },
                 swr: @escaping @MainActor () -> Double? = { nil }) {
        self.objects = objects
        keyerStrip = KeyerStripModel(voice: store("voicekeyer"), clips: store("clips"), cw: cwConsoleModel(),
                                     txLive: txLive)
        registerEq("EQ", side: .tx, backend: eq)
        registerEq("RX EQ", side: .rx, backend: eq)
        register("Speech", PanelSpec(
            title: "TX Speech", id: "txspeech",
            defaultSize: NSSize(width: 620, height: 640), minSize: NSSize(width: 520, height: 560),
            makeView: { [unowned self] in
                AnyView(SpeechPanelView(speech: self.store("speech"), engine: self.store("engine")))
            }))
        register("Combinator", PanelSpec(
            title: "TX Combinator", id: "txcombinator",
            defaultSize: NSSize(width: 620, height: 700), minSize: NSSize(width: 520, height: 640),
            makeView: { [unowned self] in
                AnyView(CombinatorPanelView(combinator: self.store("combinator"), engine: self.store("engine")))
            }))
        register("Plating", PanelSpec(
            title: "TX Plating", id: "txplate",
            defaultSize: NSSize(width: 620, height: 600), minSize: NSSize(width: 520, height: 540),
            makeView: { [unowned self] in
                AnyView(PlatePanelView(plate: self.store("plate"), engine: self.store("engine")))
            }))
        register("Tuner", PanelSpec(
            title: "Tuner", id: "tuner",
            defaultSize: NSSize(width: 560, height: 520), minSize: NSSize(width: 460, height: 260),
            makeView: { [unowned self] in
                // The LP-100A's SWR while it reads; the radio's own otherwise.
                AnyView(TunerPanelView(tuner: self.store("tuner"), swr: { [unowned self] in
                    LP100AModel.preferredSWR(radio: swr(), meter: self.lp100a.liveSWR)
                }))
            }))
        register("CW Decoder", PanelSpec(
            title: "CW Decoder", id: "cwdecoder",
            defaultSize: NSSize(width: 640, height: 820), minSize: NSSize(width: 580, height: 640),
            makeView: { [unowned self] in AnyView(CwDecoderPanelView(model: self.cwDecoderModel(), hasSwitch: !self.cwDecodesWhileOpen, hasFontSize: !self.cwDecodesWhileOpen)) },
            visibility: { [unowned self] open in
                let model = self.cwDecoderModel()
                if open { model.prepare() }
                if self.cwDecodesWhileOpen { model.engine.set("cwDecodeEnabled", .bool(open)) }
            }))
        register("QSO", PanelSpec(
            title: "QSO Tracker", id: "qsotracker",
            defaultSize: NSSize(width: 600, height: 400), minSize: NSSize(width: 560, height: 340),
            makeView: { [unowned self] in
                AnyView(QsoTrackerPanelView(qso: self.store("qso"), macros: self.store("cwmacros")))
            },
            visibility: { open in if open { objects.preparePanel("qso") } }))
        register("QRV", PanelSpec(
            title: "QRV", id: "qrv",
            defaultSize: NSSize(width: 560, height: 420), minSize: NSSize(width: 440, height: 260),
            makeView: { [unowned self] in AnyView(QrvPanelView(model: self.qrvModel(qrvBackend))) },
            // The board's roster is fetched only while a QRV panel shows, as for the Qt dock.
            visibility: { [unowned self] open in self.qrvModel(qrvBackend).watch(open) }))
        register("CW Skim", PanelSpec(
            title: "CW Skim", id: "cwskim",
            defaultSize: NSSize(width: 760, height: 640), minSize: NSSize(width: 560, height: 420),
            makeView: { [unowned self] in AnyView(CwSkimPanelView(model: self.cwSkimModel(cwSkimBackend))) },
            visibility: { [unowned self] open in self.cwSkimModel(cwSkimBackend).panelShown(open) }))
        register("Voice Keyer", PanelSpec(
            title: "Voice Keyer", id: "voicekeyer",
            defaultSize: NSSize(width: 520, height: 620), minSize: NSSize(width: 470, height: 380),
            makeView: { [unowned self] in
                AnyView(VoiceKeyerPanelView(keyer: self.store("voicekeyer"), clips: self.store("clips"),
                                            stream: self.store("stream"), engine: self.store("engine"),
                                            settings: self.settings))
            }))
        register("PureSignal", PanelSpec(
            title: "PureSignal", id: "ps",
            defaultSize: NSSize(width: 640, height: 150), minSize: NSSize(width: 560, height: 130),
            makeView: { [unowned self] in
                AnyView(PureSignalPanelView(stream: self.store("stream"), prefs: self.store("prefs"),
                                            poll: self.psPoll, press: press))
            },
            visibility: { [unowned self] open in self.psPoll.open = open }))
        register("Amp", PanelSpec(
            title: "Amp View", id: "ampview",
            defaultSize: NSSize(width: 620, height: 520), minSize: NSSize(width: 520, height: 420),
            makeView: { [unowned self] in AnyView(AmpViewPanelView(stream: self.store("stream"), poll: self.ampPoll)) },
            visibility: { [unowned self] open in self.ampPoll.open = open }))
        register("CW", PanelSpec(
            title: "CW Console", id: "cwconsole",
            defaultSize: NSSize(width: 620, height: 760), minSize: NSSize(width: 560, height: 520),
            makeView: { [unowned self] in
                AnyView(CwConsolePanelView(model: self.cwConsoleModel(), skim: self.cwSkimModel(cwSkimBackend), hasSets: self.hasCwMacroSets))
            },
            visibility: { [unowned self] open in if !open { self.cwConsole?.closed() } }))
        register("LP-100A Sweep", PanelSpec(
            title: "LP-100A Antenna Sweep", id: "lp100asweep",
            defaultSize: NSSize(width: 1000, height: 640), minSize: NSSize(width: 860, height: 520),
            makeView: { [unowned self] in AnyView(LP100ASweepView(sweep: self.lp100aSweep)) },
            // Closing the window stops a running sweep, which unkeys.
            visibility: { [unowned self] open in if !open { self.lp100aSweep.stop() } }))
        register("Freq cal", PanelSpec(
            title: "Freq Cal", id: "freqcal",
            defaultSize: NSSize(width: 560, height: 400), minSize: NSSize(width: 460, height: 300),
            makeView: { [unowned self] in AnyView(FreqCalPanelView(model: self.freqCalModel(settings))) },
            visibility: { [unowned self] open in
                let m = self.freqCalModel(settings)
                if open { m.opened() } else { m.closed() }
            }))
    }

    /// Objects whose own signals fire constantly (the DSP engine, the radio stream): not watched.
    /// The changes a panel needs reach them by name instead ("mode", "engine", "stream").
    nonisolated static let unwatched: Set<String> = ["engine", "stream"]

    /// The store for a panel object, made on first use.
    private func store(_ object: String) -> PanelObjectStore {
        if let s = stores[object] { return s }
        guard let objects else { preconditionFailure("NativePanels used before install") }
        let s = PanelObjectStore(object: object, backend: objects, watch: !Self.unwatched.contains(object))
        stores[object] = s
        return s
    }

    private func registerEq(_ name: String, side: EqSide, backend: any EqBackend) {
        register(name, PanelSpec(
            title: side.title, id: side.panelKey,
            defaultSize: NSSize(width: 980, height: 560), minSize: NSSize(width: 760, height: 440),
            makeView: { [unowned self] in AnyView(EqPanelView(model: self.eqModel(side, backend))) },
            visibility: { [unowned self] open in
                let m = self.eqModels[side]
                m?.isVisible = open
                if open { m?.reload() }
            }))
    }

    /// A panel's title, sizes and view, for an app that shows it somewhere other than a window.
    func spec(_ name: String) -> PanelSpec? { specs[name] }

    /// Lyra Glass opens panels as cards: true when it took this one, so no window opens.
    var openAsCard: (@MainActor (String) -> Bool)?

    func register(_ name: String, _ spec: PanelSpec) {
        specs[name] = spec
    }

    private func eqModel(_ side: EqSide, _ backend: any EqBackend) -> EqPanelModel {
        if let m = eqModels[side] { return m }
        let m = EqPanelModel(side: side, backend: backend)
        eqModels[side] = m
        return m
    }

    private func cwDecoderModel() -> CwDecoderModel {
        if let m = cwDecoder { return m }
        let m = CwDecoderModel(engine: store("engine"), prefs: store("prefs"), spots: store("spots"),
                               macros: store("cwmacros"), stream: store("stream"))
        cwDecoder = m
        return m
    }

    private func qrvModel(_ backend: any QrvBackend) -> QrvPanelModel {
        if let m = qrv { return m }
        let m = QrvPanelModel(backend: backend)
        qrv = m
        return m
    }

    private func cwSkimModel(_ backend: any CwSkimBackend) -> CwSkimModel {
        if let m = cwSkim { return m }
        let m = CwSkimModel(backend: backend)
        cwSkim = m
        return m
    }

    private func cwConsoleModel() -> CwConsoleModel {
        if let m = cwConsole { return m }
        let m = CwConsoleModel(macros: store("cwmacros"), stream: store("stream"), engine: store("engine"))
        m.hasSets = hasCwMacroSets
        cwConsole = m
        return m
    }

    /// Escape in a log form: ends what a keyer or the sweep is sending, and tells whether there was any. The
    /// box being typed in takes the key, so the Stop buttons that also answer to it would not see it.
    func stopSending() -> Bool {
        let onAir = sweepRadio().map { MOXPresentation(state: $0.snapshot.transmit.state).isLit } ?? false
        var stopped = false
        if let cw = cwConsole, cw.repeatOn || cw.macros.value("sendingIndex")?.intValue ?? -1 >= 0 || (onAir && cw.cwActive) {
            cw.stop()
            stopped = true
        }
        if objects != nil, !store("voicekeyer").string("playingId").isEmpty {
            store("voicekeyer").call("stop")
            stopped = true
        }
        if onAir, lp100aSweep.isRunning {
            lp100aSweep.stop()
            stopped = true
        }
        return stopped
    }

    /// The software keyer's type-ahead line changed (the CW console's Auto mode).
    func cwTypeAheadChanged(committed: String, pending: String) {
        cwConsole?.typeAheadChanged(committed: committed, pending: pending)
    }

    private func freqCalModel(_ backend: any SettingsBackend) -> FreqCalPanelModel {
        if let m = freqCal { return m }
        let m = FreqCalPanelModel(backend: backend)
        freqCal = m
        return m
    }

    /// The engine's CW decoder produced something. Kept only once the decoder panel exists: the
    /// Qt panel also started its transcript when it first loaded.
    func cwDecodeEvent(_ event: CwDecodeEvent) {
        cwDecoder?.handle(event)
    }

    func handles(_ name: String) -> Bool { specs[name] != nil || Self.dockedNames.contains(name) }

    /// Toggles the native panel `name`. False when there is none, so the caller opens the Qt dock.
    @discardableResult func toggle(_ name: String) -> Bool {
        if let openAsCard, openAsCard(name) { return true }
        if name == "LP-100A" {
            lp100a.settings.docked.toggle()
            if lp100a.settings.docked { lp100a.refreshPorts() }
            onVisibilityChange?()
            return true
        }
        guard let spec = specs[name] else { return false }
        let controller = windows[name] ?? {
            let c = PanelWindowController(spec: spec)
            c.onVisibilityChange = { [weak self] in self?.onVisibilityChange?() }
            c.keyHandler = { [weak self] in self?.keyerStrip?.handleKey($0, in: $1) ?? false }
            windows[name] = c
            return c
        }()
        controller.toggle()
        return true
    }

    /// The native panels open now.
    var openNames: [String] {
        Self.nativeNames.filter { windows[$0]?.isOpen == true || ($0 == "LP-100A" && lp100a.settings.docked) }
    }

    /// The engine exists now: stores made before it follow its changes from here on.
    func engineAttached() {
        stores.values.forEach { $0.engineAttached() }
        onStationChange?()
    }

    /// The engine reported a panel change: "rxeq" (or "rxeq.spectrum" for a new analyzer frame),
    /// a panel object's name, "mode", or "station" for Lyra's own call or grid.
    func panelChanged(_ key: String) {
        if key == "mode" {
            stores["engine"]?.changed()
            cwConsole?.engineChanged()
            return
        }
        if key == "station" {
            onStationChange?()
            return
        }
        // The spot bank or the callsign database (it loads with a neural model) changed.
        if key == "spots" || key == "engine" { cwDecoder?.marksChanged() }
        if key == "qrv" {
            qrv?.reload()
            return
        }
        if key == "cwskim.columns" {
            cwSkim?.columnsArrived()
            return
        }
        if key == "cwskim" {
            cwSkim?.reload()
            return
        }
        if let store = stores[key] {
            store.changed()
            if key == "cwmacros" { cwConsole?.engineChanged() }
            return
        }
        let frame = key.hasSuffix(".spectrum")
        let panel = frame ? String(key.dropLast(".spectrum".count)) : key
        for (side, model) in eqModels where side.panelKey == panel {
            if frame { model.spectrumFrame() } else { model.reload() }
        }
    }

    /// The engine's tools plus the native-only ones, each once.
    nonisolated static func mergeTools(_ engine: [String]) -> [String] {
        engine + swiftOnlyTools.filter { !engine.contains($0) }
    }

    /// The console's open tools, with the native panels' state in place of their Qt docks'.
    nonisolated static func mergeOpen(qt: [String], native: [String]) -> [String] {
        qt.filter { !nativeNames.contains($0) } + native
    }
}
