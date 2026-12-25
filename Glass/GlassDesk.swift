// Lyra Glass: which cards are open, where they sit and how big they are. Radio state comes only from the
// shared `RadioBackend`; the engine-owned settings are never copied here.
import AppKit
import SwiftUI

/// The View menu's headings for the logbook's cards.
enum LogGroup: String, CaseIterable { case logbook = "Logbook", spots = "Spots and Map", contest = "Contest" }

enum CardID: String, CaseIterable, Codable {
    case frequency, filter, meter, band, spectrum, transmit, levels, dsp, receiver, keyer, station, log
    case vfob, subspectrum, txmeters, dsplevels, morebands, bandchart, bandrewind
    // Lyra Mac Edition's tool panels; see GlassTools.swift.
    case cwdecoder, cwconsole, lp100a, sweep, tuner, tunerpoints, speech, txeq, combinator, plating, voicekeyer, recorder, rxeq, cwskim, puresignal, ampview, qso, qrv, terrain, profiles, freqcal
    // The logbook's panels, by `LoggerPanel.id`. Its settings are in the Settings window instead.
    case logentry, qrzprofile, loghistory, wsjtx, spots, hotlist, qsl, coach, heardme, openings, awards, statistics, gridtracker, map2d, contests, contestscore, multipliers, contest, devices, logcare, adif

    @MainActor private static let panels = Dictionary(uniqueKeysWithValues: LoggerPanels.all.map { ($0.id, $0) })
    @MainActor static let radioCards = allCases.filter { $0.panel == nil && $0.extraGroup == nil }
    @MainActor static let logCards = allCases.filter { $0.panel != nil }
    @MainActor static func logCards(in group: LogGroup) -> [CardID] { logCards.filter { $0.logGroup == group } }
    private var logGroup: LogGroup {
        switch self {
        case .spots, .hotlist, .coach, .heardme, .openings, .gridtracker, .map2d, .devices: .spots
        case .contest, .contests, .contestscore, .multipliers: .contest
        default: .logbook
        }
    }
    /// The logbook panel this card shows; nil for the cards made for Lyra Glass.
    @MainActor var panel: LoggerPanel? { Self.panels[rawValue] }
    /// Cards that take any shape and show more as they grow. The others keep their proportions.
    @MainActor var isFree: Bool { panel != nil || tool != nil || [.spectrum, .subspectrum, .dsplevels, .log, .bandrewind].contains(self) }
    /// There are many tools and logbook cards, so all but these wait in the menus until asked for.
    private static let shownAtFirst: Set<CardID> = [.vfob, .loghistory, .spots, .qrzprofile, .map2d, .gridtracker, .statistics, .contests, .contestscore, .multipliers]
    @MainActor var startsHidden: Bool { (panel != nil || extraGroup != nil || self == .bandrewind) && !Self.shownAtFirst.contains(self) }
}

@Observable @MainActor
final class GlassDesk {
    struct Place: Codable, Equatable { var floating = false; var pinned = false; var frame: CGRect?; var width: CGFloat?; var hidden: Bool?
        /// Nil keeps the card in its own shape.
        var height: CGFloat?
        /// Where the card was put in the Lyra window; nil lets the window find it a free spot.
        var spot: CGPoint?
        /// Higher is in front. Only cards that have been moved have one.
        var order: Int?
        /// The card's size where it is not now: in the Lyra window while popped out, popped out while docked.
        var away: Size?
        struct Size: Codable, Equatable { var width: CGFloat?; var height: CGFloat? }
        /// A card has one size in the Lyra window and another popped out, so resizing one leaves the other alone.
        mutating func cross() {
            let here = Size(width: width, height: height)
            if let away { width = away.width; height = away.height }
            away = here
        } }

    /// The app's one desk; made by `GlassHost` before any view.
    static var shared: GlassDesk!

    let backend: any RadioBackend
    /// For What's wrong?.
    @ObservationIgnored let overload: OverloadFollower
    let keyer: KeyerStripModel
    /// One bridge for the one spectrum card, wherever it is, so its renderer always has the same source.
    @ObservationIgnored let spectrum: SpectrumBridge
    /// The second receiver's, on the same pump.
    @ObservationIgnored let subSpectrum: SpectrumBridge
    @ObservationIgnored private let pump: SpectrumPump
    /// What the Audio Terrain card draws; nil on sample data.
    @ObservationIgnored let terrain: TerrainFeed?
    /// The terrain's own view settings.
    @ObservationIgnored let displayStore: DisplayStore
    /// Shared with the Settings window: the engine reports changes to one listener.
    @ObservationIgnored var settings: SettingsStore?
    /// The Lyra window, which docked cards lift out of.
    @ObservationIgnored weak var hub: NSWindow?
    /// Each docked card's frame in the Lyra window, so a card lifts out of its own place.
    @ObservationIgnored var docked: [CardID: CGRect] = [:]
    /// Each card's frame on the board, its popped-out placeholder included.
    @ObservationIgnored var onBoard: [CardID: CGRect] = [:]
    private(set) var places: [CardID: Place]
    /// Opens the View menu under the title bar's View button, given the button's frame in the window; nil on sample data.
    @ObservationIgnored var openViewMenu: ((CGRect) -> Void)?
    /// Opens the Settings window; nil on sample data.
    @ObservationIgnored var openSettings: ((_ page: String?) -> Void)?
    /// Called when a card opens or closes, for the ticks in the View menu.
    @ObservationIgnored var onCardsChanged: (() -> Void)?
    var scheme: LyraScheme {
        didSet {
            UserDefaults.standard.set(scheme.rawValue, forKey: "scheme")
            spectrum.traceStops = scheme.traceStops
            subSpectrum.traceStops = scheme.traceStops
            LoggerLook.shared.scheme = scheme.loggerLook
        }
    }
    /// The colors picked by hand, while a layout wears its own; nil while they are on.
    private var ownScheme: LyraScheme? {
        get { UserDefaults.standard.string(forKey: "ownScheme").flatMap(LyraScheme.init(rawValue:)) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "ownScheme") }
    }
    /// The picture behind the cards; nil is the plain background.
    private(set) var backdrop = UserDefaults.standard.string(forKey: "backdrop").flatMap(Backdrop.init(rawValue:)) {
        didSet { UserDefaults.standard.set(backdrop?.rawValue, forKey: "backdrop") }
    }
    /// How solid the cards are: clearer over a picture.
    var cardShare: Double { backdrop == nil ? 1 : Backdrop.cardShare }
    /// The logbook, shared with Lyra Mac Edition, or why it could not open; nil on sample data.
    /// What stations near the operator are hearing, for Band Conditions; nil without a logbook, which holds the location.
    var bandActivity: BandActivityModel?
    @ObservationIgnored var logbook: Result<LoggerServices, any Error>?
    /// The spectrum's share of the Spectrum card; the waterfall has the rest.
    static let splits = 0.1 ... 0.9
    var split: Double { didSet { UserDefaults.standard.set(split, forKey: "split") } }
    /// Hover to listen: resting the pointer on a signal plays it. Lyra's engine keeps no setting of its own for it.
    var hoverListen = UserDefaults.standard.bool(forKey: "hoverListen") {
        didSet {
            UserDefaults.standard.set(hoverListen, forKey: "hoverListen")
            backend.send(.setHoverListen(hoverListen))
        }
    }
    /// Whether there is a live band to listen to: never on the air, nor while an old stretch of the band plays.
    var canHoverListen: Bool {
        let s = backend.snapshot
        return hoverListen && s.connection.phase == .streaming && s.session.live == nil && !s.display.txKeyed
    }
    /// The engine's stream object, for whether Tune or 2-Tone is what has the radio on the air; nil on sample data.
    @ObservationIgnored var stream: PanelObjectStore?
    /// Whether the radio said, when last scanned, that another program had it.
    @ObservationIgnored var radioWasInUse: () -> Bool = { false }
    /// A short notice beside the app's name, for a few seconds.
    private(set) var notice: String?
    func say(_ text: String) {
        notice = text
        Task { try? await Task.sleep(for: .seconds(6)); if notice == text { notice = nil } }
    }
    /// Why the radio won't transmit, or why it stopped, in the engine's words. Nil when nothing is in the way.
    var notSending: String? { backend.snapshot.transmit.shownProblem }
    /// The words beside the app's name: a notice, else why nothing was sent where no open card has room for that,
    /// else how the connection is.
    var titleLine: String {
        if let notice { return notice }
        let t = backend.snapshot.transmit
        if backend.snapshot.connection.phase == .streaming {
            // What the keyer held back is no matter of MOX's, so only the Keyer card tells of it otherwise.
            if t.state != .onAir, !isOpen([.keyer]), let why = keyer.blocked { return t.withTrip(why) }
            if let notSending, !isOpen([.transmit, .txmeters, .cwconsole, .voicekeyer, .puresignal]) { return notSending }
        }
        return connectionLabel
    }
    /// Whether one of these cards is open, and not as a strip.
    private func isOpen(_ ids: Set<CardID>) -> Bool { shown.contains { ids.contains($0) && !fit($0).compact } }
    /// Nil on sample data, which has no audio.
    @ObservationIgnored var replay: ReplayModel?
    /// Rewinding the whole band; nil on sample data.
    @ObservationIgnored var band: BandModel?
    @ObservationIgnored lazy var recorder: WindowRecorder = { let r = WindowRecorder(); r.say = { [weak self] in self?.say($0) }; return r }()
    /// The connection in a few words, naming the likely cause when another program has the radio.
    var connectionLabel: String {
        let phase = backend.snapshot.connection.phase
        switch phase {
        case .error, .stalled: return radioWasInUse() ? "Radio in use by another program" : phase.glassLabel
        default: return phase.glassLabel
        }
    }
    @ObservationIgnored private var windows: [CardID: CardWindow] = [:]

    init(backend: any RadioBackend, spectrumSource: any SpectrumSource, keyer: KeyerStripModel, terrainSource: (any TerrainAudioSource)?, displayStore: DisplayStore) {
        self.backend = backend
        overload = OverloadFollower(backend)
        self.displayStore = displayStore
        terrain = terrainSource.map { TerrainFeed(source: $0, pace: .calm) }
        self.keyer = keyer
        let pump = SpectrumPump(source: spectrumSource)
        spectrum = SpectrumBridge(pump: pump, receiver: .main)
        subSpectrum = SpectrumBridge(pump: pump, receiver: .sub)
        self.pump = pump
        let d = UserDefaults.standard
        let saved = LyraScheme(rawValue: d.string(forKey: "scheme") ?? "") ?? .ice
        scheme = saved
        spectrum.traceStops = saved.traceStops
        subSpectrum.traceStops = saved.traceStops
        LoggerLook.shared.scheme = saved.loggerLook
        let share = d.object(forKey: "split") as? Double ?? 0.55
        split = min(max(share, Self.splits.lowerBound), Self.splits.upperBound)
        places = d.data(forKey: "places").map(Self.savedPlaces) ?? [:]
        if hoverListen { backend.send(.setHoverListen(true)) }
    }

    /// Saved as key, value, key, value. A card that no longer exists is skipped, keeping the others.
    private static func savedPlaces(_ data: Data) -> [CardID: Place] {
        let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] ?? []
        var out: [CardID: Place] = [:]
        for i in stride(from: 0, to: list.count - 1, by: 2) {
            guard let id = (list[i] as? String).flatMap(CardID.init(rawValue:)), let value = list[i + 1] as? [String: Any],
                  let raw = try? JSONSerialization.data(withJSONObject: value) else { continue }
            out[id] = try? JSONDecoder().decode(Place.self, from: raw)
        }
        return out
    }

    func place(_ id: CardID) -> Place { places[id] ?? Place() }

    private func update(_ id: CardID, save: Bool = true, _ change: (inout Place) -> Void) {
        let was = isHidden(id)
        var p = place(id); change(&p); places[id] = p
        if isHidden(id) != was { onCardsChanged?() }
        if save, let data = try? JSONEncoder().encode(places) { UserDefaults.standard.set(data, forKey: "places") }
    }

    func fit(_ id: CardID) -> CardFit { CardFit(id, width: place(id).width ?? CardFit.full(id).width, height: place(id).height) }

    /// Resizes a card, docked or floating. It keeps its top-left corner, or its right edge when `right` says where that is.
    func resize(_ id: CardID, width: CGFloat, height: CGFloat? = nil, right: CGFloat? = nil) {
        let fit = CardFit(id, width: width, height: height ?? place(id).height), size = fit.size
        var frame = windows[id]?.frame
        if let f = frame { frame = CGRect(x: right.map { $0 - size.width } ?? f.minX, y: f.maxY - size.height, width: size.width, height: size.height) }
        update(id) { $0.width = size.width; if !fit.compact { $0.height = size.height }
            if let frame { $0.frame = frame } else if let right, let spot = $0.spot { $0.spot = CGPoint(x: max(0, right - size.width), y: spot.y) } }
        if let frame { windows[id]?.setFrame(frame, display: true) }
    }

    /// The board's visible width.
    var boardWidth: CGFloat = 0

    /// As wide as the Lyra window, in place if nothing is beside it, else in the first free row.
    func fillWidth(_ id: CardID) {
        let now = fit(id), height = id.isFree ? place(id).height : now.compact ? CardFit.full(id).height : now.size.height
        let wide = CardFit(id, width: boardWidth, height: height).size
        withAnimation(.snappy) {
            let y = pickUp(id).y, row = CGRect(origin: CGPoint(x: 0, y: y), size: wide)
            let clear = !shown.contains { $0 != id && (onBoard[$0]?.intersects(row) ?? false) }
            resize(id, width: wide.width, height: height)
            update(id) { $0.spot = clear ? row.origin : nil }
        }
    }

    /// Where a card's right edge is: on the board, or on the screen when it is popped out.
    func rightEdge(_ id: CardID) -> CGFloat {
        if let f = windows[id]?.frame { return f.maxX }
        return pickUp(id).x + fit(id).size.width
    }

    /// A header drag begins. Every card is held where it is first, so that moving one never shuffles the rest.
    func pickUp(_ id: CardID) -> CGPoint {
        for other in shown where place(other).spot == nil {
            if let f = onBoard[other] { update(other, save: false) { $0.spot = f.origin } }
        }
        let front = (places.values.compactMap(\.order).max() ?? 0) + 1
        update(id) { $0.order = front }
        return place(id).spot ?? .zero
    }

    func move(_ id: CardID, to spot: CGPoint) {
        update(id, save: false) { $0.spot = CGPoint(x: max(0, spot.x), y: max(0, spot.y)) }
    }

    /// The drag ends: line up with a close neighbour or the board's edge, then remember.
    func putDown(_ id: CardID) {
        guard let spot = place(id).spot else { return }
        let others = shown.filter { $0 != id }.compactMap { onBoard[$0] }
        // Only the board's top and left are edges; it grows to the right and down.
        let board = CGRect(x: -Snap.gap, y: -Snap.gap, width: 1e6, height: 1e6)
        let target = Snap.snapped(CGRect(origin: spot, size: fit(id).size), others: others, screen: board).origin
        update(id) { $0.spot = CGPoint(x: max(0, target.x), y: max(0, target.y)) }
    }

    /// Packs every card close together again, at its own size.
    func tidy() { withAnimation(.snappy) { for id in CardID.allCases { update(id) { $0.spot = nil; $0.order = nil } } } }

    /// The cards as they are now. The ones the board placed by itself are held where it put them.
    func layout(named name: String) -> GlassLayout {
        var all: [String: Place] = [:]
        for id in CardID.allCases {
            var p = place(id)
            p.hidden = p.hidden ?? id.startsHidden
            if p.spot == nil, !p.floating, !isHidden(id) { p.spot = onBoard[id]?.origin }
            all[id.rawValue] = p
        }
        return GlassLayout(name: name, places: all, split: split, scheme: ownScheme == nil ? nil : scheme.rawValue, backdrop: backdrop?.rawValue)
    }

    /// Puts the cards as a layout has them. One it does not know, being newer, is closed.
    func recall(_ layout: GlassLayout) {
        let open = Set(shown)
        var new: [CardID: Place] = [:]
        for id in CardID.allCases {
            // On the air, what can stop it stays where it is.
            if holdsTransmit(id), open.contains(id) { new[id] = place(id); continue }
            windows.removeValue(forKey: id)?.orderOut(nil)
            new[id] = layout.places[id.rawValue] ?? Place(hidden: true)
        }
        wear(layout)
        withAnimation(.snappy) { places = new; split = min(max(layout.split, Self.splits.lowerBound), Self.splits.upperBound) }
        if let data = try? JSONEncoder().encode(places) { UserDefaults.standard.set(data, forKey: "places") }
        onCardsChanged?()
        restore()
        for id in CardID.allCases where open.contains(id) == isHidden(id) { tellPanel(id) }
        watchWindows()
    }

    /// A layout's own colors and picture, or the colors picked by hand and no picture.
    private func wear(_ layout: GlassLayout) {
        if let new = layout.scheme.flatMap(LyraScheme.init(rawValue:)) {
            if ownScheme == nil { ownScheme = scheme }
            scheme = new
        } else if let own = ownScheme {
            scheme = own
            ownScheme = nil
        }
        backdrop = layout.backdrop.flatMap(Backdrop.init(rawValue:))
    }

    func restore() { for id in shown where place(id).floating { open(id) } }

    /// The cards with a way to stop transmitting stay while the radio is on the air.
    func holdsTransmit(_ id: CardID) -> Bool {
        [.transmit, .keyer, .txmeters, .cwconsole, .voicekeyer, .sweep, .puresignal, .contest].contains(id) && MOXPresentation(state: backend.snapshot.transmit.state).isLit
    }

    func isHidden(_ id: CardID) -> Bool { (id.panel != nil && logbook == nil) || (id.tool?.native).map { NativePanels.shared.spec($0) == nil } ?? false || (place(id).hidden ?? id.startsHidden) }
    var shown: [CardID] { CardID.allCases.filter { !isHidden($0) } }

    func setHidden(_ id: CardID, _ hidden: Bool) {
        guard !hidden || !holdsTransmit(id) else { return }
        if hidden { windows.removeValue(forKey: id)?.orderOut(nil) }
        withAnimation(.snappy) { update(id) { $0.hidden = hidden } }
        if !hidden, place(id).floating { open(id) }
        tellPanel(id)
    }

    /// Some panels only read their feeds, or must stop what they started, as they are shown or hidden.
    private func tellPanel(_ id: CardID) {
        watchWindows()
        if let spec = id.tool?.native.flatMap(NativePanels.shared.spec) {
            // Its model has to exist before it can be told.
            _ = spec.makeView()
            spec.visibility?(!isHidden(id))
        }
        if id == .terrain { terrain?.isExpanded = !isHidden(id) }
        if id == .lp100a, !isHidden(id) { NativePanels.shared.lp100a.refreshPorts() }
        if let services = try? logbook?.get() { id.panel?.visibility?(services, !isHidden(id)) }
    }

    /// Whether the second receiver has a spectrum to draw.
    var showsSub: Bool { backend.snapshot.display.showsSubStack(subEnabled: backend.snapshot.sub.enabled) }

    /// Follows which windows can be seen: a covered one pulls nothing from the engine. Both spectrum bridges
    /// have to agree on the second receiver, or whichever draws first decides for the shared pump.
    func watchWindows() {
        func seen(_ id: CardID) -> Bool {
            guard !isHidden(id) else { return false }
            return (place(id).floating ? windows[id] : hub)?.occlusionState.contains(.visible) == true
        }
        let sub = seen(.subspectrum)
        pump.isSuspended = !(seen(.spectrum) || sub)
        terrain?.isOccluded = !seen(.terrain)
        spectrum.pullsSub = sub && showsSub
        subSpectrum.pullsSub = sub && showsSub
    }

    /// The tool cards on show start work, and a panel's link to another panel opens its card.
    func startTools() {
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchWindows() }
        }
        terrain?.isExpanded = !isHidden(.terrain)
        terrain?.start()
        CardID.allCases.filter { $0.tool != nil && !isHidden($0) }.forEach(tellPanel)
        NativePanels.shared.openAsCard = { [unowned self] name in
            guard let id = CardID.allCases.first(where: { $0.tool?.native == name || (name == "LP-100A" && $0 == .lp100a) }) else { return false }
            show(id)
            return true
        }
    }

    private static let unfinishedKey = "unfinishedContact"

    /// Keeps a half-typed contact as it changes, so quitting or a crash doesn't lose it.
    private func keepUnfinished(_ entry: LogEntryModel) {
        let typed = withObservationTracking { entry.unfinished } onChange: {
            Task { @MainActor [weak self, weak entry] in if let entry { self?.keepUnfinished(entry) } }
        }
        if let typed, let data = try? JSONEncoder().encode(typed) {
            UserDefaults.standard.set(data, forKey: Self.unfinishedKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
        }
    }

    /// Once the logbook is open: its cards start work, and its own links open cards instead of windows.
    func startLogbook() {
        if let log = try? logbook?.get(), let psk = log.heardMe.psk {
            bandActivity = BandActivityModel(ask: { await psk.pollEverywhere() }, home: { [unowned log] in log.station.position })
        }
        // The Log card has no POTA or satellite choice, so neither may stay on unseen. A park picked from a spot
        // still goes in the remarks.
        if let entry = (try? logbook?.get())?.logEntry {
            entry.kind = .general
            if let data = UserDefaults.standard.data(forKey: Self.unfinishedKey),
               let typed = try? JSONDecoder().decode(LogEntryModel.Unfinished.self, from: data) { entry.putBack(typed) }
            keepUnfinished(entry)
        }
        CardID.logCards.filter { !isHidden($0) }.forEach(tellPanel)
        (try? logbook?.get())?.openPanel = { [unowned self] name in
            if name == "Log Settings" { openSettings?("lookup") }
            if let id = CardID.logCards.first(where: { $0.panel?.name == name }) { show(id) }
        }
    }

    /// The card the Lyra window should scroll to.
    var reveal: CardID?

    /// Shows a card, in front of the others and in view.
    func show(_ id: CardID) {
        if isHidden(id) { setHidden(id, false) }
        if let window = windows[id] { window.orderFront(nil); return }
        hub?.makeKeyAndOrderFront(nil)
        // A card that was hidden has to be on the board first: raised as it is added, it's still drawn under the others.
        DispatchQueue.main.async { [self] in
            _ = pickUp(id)
            reveal = id
        }
    }

    func resizeAll(_ size: CardSize) { for id in CardID.allCases { resize(id, width: size.width(id), height: size.height(id)) } }
    func floatAll() {
        // Every place first: the cards still docked close up as the others leave.
        let from = shown.filter { !place($0).floating }.map { ($0, onScreen($0)) }
        for (id, frame) in from { float(id, from: frame) }
    }
    func dockAll() { for id in CardID.allCases where place(id).floating { dock(id) } }

    func onScreen(_ id: CardID) -> CGRect? {
        guard let r = docked[id], let hub else { return nil }
        let height = hub.contentView?.bounds.height ?? 0
        return hub.convertToScreen(CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height))
    }

    func float(_ id: CardID, from cardFrame: CGRect? = nil) {
        if place(id).frame == nil, let cardFrame { update(id) { $0.frame = cardFrame.offsetBy(dx: 40, dy: -40) } }
        if !place(id).floating {
            // Held where it is, so that it comes back to the same spot.
            _ = pickUp(id)
            withAnimation(.snappy) { update(id) { $0.floating = true; $0.cross() } }
        }
        open(id)
    }

    func dock(_ id: CardID) {
        windows.removeValue(forKey: id)?.orderOut(nil)
        guard place(id).floating else { return }
        withAnimation(.snappy) { update(id) { $0.floating = false; $0.cross() } }
        watchWindows()
    }

    func togglePin(_ id: CardID) {
        update(id) { $0.pinned.toggle() }
        windows[id]?.level = place(id).pinned ? .floating : .normal
    }

    private func open(_ id: CardID) {
        guard windows[id] == nil else { return }
        let size = fit(id).size
        let window = CardWindow(contentRect: CGRect(origin: .zero, size: size),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = id.rawValue
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.level = place(id).pinned ? .floating : .normal
        window.contentView = NSHostingView(rootView: CardView(id: id, floating: true).environment(self))
        let saved = place(id).frame ?? CGRect(x: 200, y: 500, width: size.width, height: size.height)
        // The app's own screen rule: back on the screen it was on, or fully visible on another.
        let visibles = NSScreen.screens.map(\.visibleFrame)
        let i = WindowFrameRules.screenIndex(for: saved, among: visibles) ?? 0
        let wanted = CGRect(origin: saved.origin, size: size)
        window.setFrame(visibles.isEmpty ? wanted : WindowFrameRules.clamp(wanted, into: visibles[i], minSize: size),
                        display: true)
        windows[id] = window
        window.orderFront(nil)
        watchWindows()
    }

    /// Called when a header drag ends: snap, then remember.
    func dropped(_ window: NSWindow) {
        guard let id = windows.first(where: { $0.value === window })?.key else { return }
        let others = windows.values.filter { $0 !== window }.map(\.frame)
        if let screen = window.screen?.visibleFrame {
            let target = Snap.snapped(window.frame, others: others, screen: screen)
            if target != window.frame { window.setFrame(target, display: true, animate: true) }
            update(id) { $0.frame = target }
        } else {
            update(id) { $0.frame = window.frame }
        }
    }
}

enum Snap {
    static let reach: CGFloat = 8, gap: CGFloat = 8

    static func snapped(_ f: CGRect, others: [CGRect], screen: CGRect) -> CGRect {
        var xs = [screen.minX + gap, screen.maxX - gap - f.width]
        var ys = [screen.minY + gap, screen.maxY - gap - f.height]
        for o in others {
            let nearRow = f.minY < o.maxY + 2 * gap && f.maxY > o.minY - 2 * gap
            let nearColumn = f.minX < o.maxX + 2 * gap && f.maxX > o.minX - 2 * gap
            if nearRow { xs += [o.maxX + gap, o.minX - gap - f.width] }
            if nearColumn { ys += [o.maxY + gap, o.minY - gap - f.height] }
            if nearRow { ys += [o.minY, o.maxY - f.height] }
            if nearColumn { xs += [o.minX, o.maxX - f.width] }
        }
        func pick(_ v: CGFloat, _ c: [CGFloat]) -> CGFloat {
            // A window edge flush with the target counts too, so the reach includes the gap.
            guard let best = c.min(by: { abs($0 - v) < abs($1 - v) }), abs(best - v) <= reach + gap else { return v }
            return best
        }
        return CGRect(x: pick(f.minX, xs), y: pick(f.minY, ys), width: f.width, height: f.height)
    }
}

final class CardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The header strip: the only part of a floating card that moves its window.
struct DragStrip: NSViewRepresentable {
    let onDrop: @MainActor (NSWindow) -> Void
    func makeNSView(context: Context) -> Strip { let v = Strip(); v.onDrop = onDrop; return v }
    func updateNSView(_ v: Strip, context: Context) { v.onDrop = onDrop }

    final class Strip: NSView {
        var onDrop: (@MainActor (NSWindow) -> Void)?
        private var grab: CGPoint?   // pointer minus window origin, on screen
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let m = pointer(event)
            grab = CGPoint(x: m.x - window.frame.minX, y: m.y - window.frame.minY)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let window, let grab else { return }
            let m = pointer(event)
            window.setFrameOrigin(CGPoint(x: m.x - grab.x, y: m.y - grab.y))
        }
        /// The pointer when the event was made. A window-relative point would shift as the window moves.
        private func pointer(_ event: NSEvent) -> CGPoint {
            guard let p = event.cgEvent?.location, let primary = NSScreen.screens.first else { return NSEvent.mouseLocation }
            return CGPoint(x: p.x, y: primary.frame.height - p.y)
        }
        override func mouseUp(with event: NSEvent) {
            grab = nil
            if let window { onDrop?(window) }
        }
    }
}
