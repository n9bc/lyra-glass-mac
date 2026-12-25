// Lyra Glass: the card shell, its sizes and the Lyra window. Faces are in GlassFaces.swift.
// Neutral smoked glass. At most one colour (Lyra's cyan), only on what is switched on:
// Brent turned down the blue and purple cards as too rainbow-like.
import SwiftUI

typealias P = LyraDS.Palette

/// The scheme's one accent, on what is switched on and nowhere else. Brent chose this rule 2026-12-21.
@MainActor var lit: Color { GlassDesk.shared.scheme.accent }

/// How a card is drawn at a given size: the full card, or when narrower than that a one-line strip.
/// A radio card's letters follow its height, and any width past its own shape gives its controls more room.
@MainActor
struct CardFit {
    /// The size of a hosted panel's letters beside those in a window, at the panel's own least size.
    static let panelScale: CGFloat = 1
    /// How far a panel's letters may shrink. Any smaller and Brent can't read them (2026-12-22), so the panel
    /// is squeezed instead, and scrolls sideways when it can't be.
    static let readable: CGFloat = 0.85

    /// The size of a hosted panel's letters in a card of this size. They grow only when the card is both wider
    /// and taller than the panel needs, and more slowly than the card, so that a big card also shows more.
    static func letters(in size: CGSize, least: CGSize) -> CGFloat {
        let w = size.width / least.width, h = size.height / least.height
        return min(w, h) > 1 ? min(min(w, h).squareRoot(), 1.6) : min(max(w, readable), 1)
    }

    /// The bar a card is dragged by. It holds the X and no title: Brent knows the cards (2026-12-22).
    static let header: CGFloat = 18
    let size: CGSize, base: CGSize, scale: CGFloat, compact: Bool

    static func full(_ id: CardID) -> CGSize {
        if let m = id.panel?.minSize { return CGSize(width: (m.width * panelScale).rounded(), height: (m.height * panelScale).rounded()) }
        if let m = id.tool?.minSize { return CGSize(width: (m.width * panelScale).rounded(), height: (m.height * panelScale).rounded() + header) }
        return switch id {
        case .vfob: CGSize(width: 340, height: 236)
        case .txmeters: CGSize(width: 270, height: 176)
        case .dsplevels: CGSize(width: 360, height: 320)
        case .morebands: CGSize(width: 300, height: 186)
        case .bandchart: CGSize(width: 300, height: 160)
        case .bandrewind: CGSize(width: 380, height: 300)
        case .frequency, .keyer, .log: CGSize(width: 340, height: 150)
        case .filter, .station: CGSize(width: 200, height: 150)
        case .meter, .band, .dsp, .receiver, .transmit, .levels: CGSize(width: 270, height: 150)
        default: CGSize(width: 548, height: 308)
        }
    }
    static func strip(_ id: CardID) -> CGSize {
        switch id {
        case .frequency, .spectrum, .vfob, .subspectrum: CGSize(width: 200, height: 40)
        case .filter, .band: CGSize(width: 110, height: 40)
        default: CGSize(width: 145, height: 40)
        }
    }

    init(_ id: CardID, width: CGFloat, height: CGFloat? = nil) {
        let full = Self.full(id), strip = Self.strip(id)
        // These show more as they grow, instead of getting bigger letters.
        // The smallest ones have so little width at 40 percent that they need the strip sooner.
        if id.isFree, width >= max(full.width * 0.4, strip.width * 1.3) {
            compact = false
            let tall = height ?? (id == .spectrum || id == .subspectrum ? full.height * width / full.width : full.height)
            size = CGSize(width: min(width, 4000).rounded(), height: min(max(tall, id == .spectrum ? 150 : 90), 2000).rounded())
            base = size
            scale = 1
            return
        }
        // The others shrink whole, letters too, until they are no wider than their strip.
        compact = id.isFree || width < strip.width + 1
        if compact {
            let w = min(max(width, strip.width * 0.8), id.isFree ? full.width * 0.8 : strip.width)
            size = CGSize(width: w.rounded(), height: (strip.height * w / strip.width).rounded())
            base = strip
            scale = size.width / base.width
            return
        }
        // Never taller than its own shape, which would only be empty glass.
        let natural = full.height * width / full.width
        let h = min(max(height ?? natural, full.height * 0.4), natural, full.height * 2.5)
        size = CGSize(width: min(width, 4000).rounded(), height: h.rounded())
        scale = min(size.height / full.height, size.width / full.width)
        base = CGSize(width: size.width / scale, height: size.height / scale)
    }
}

@MainActor
enum CardSize: String, CaseIterable {
    case small, medium, large
    func width(_ id: CardID) -> CGFloat {
        switch self {
        case .small: CardFit.strip(id).width
        case .medium: CardFit.full(id).width
        case .large: CardFit.full(id).width * 1.5
        }
    }
    func height(_ id: CardID) -> CGFloat { CardFit.full(id).height * (self == .large ? 1.5 : 1) }
}

/// The Lyra window's surface. A card that was put somewhere stays there; the others are packed into the
/// highest free spots, left first, so the window can be any width.
struct Board: Layout {
    struct Spot: LayoutValueKey { static let defaultValue: CGPoint? = nil }
    /// The visible width, which packed cards wrap to.
    let width: CGFloat
    var gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = frames(subviews)
        return CGSize(width: r.map(\.maxX).max() ?? 0, height: r.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, frames(subviews)) {
            v.place(at: CGPoint(x: b.minX + p.minX, y: b.minY + p.minY), proposal: .unspecified)
        }
    }
    private func frames(_ subviews: Subviews) -> [CGRect] {
        Self.pack(subviews.map { ($0.sizeThatFits(.unspecified), $0[Spot.self]) }, width: width, gap: gap)
    }

    static func pack(_ cards: [(size: CGSize, spot: CGPoint?)], width: CGFloat, gap: CGFloat) -> [CGRect] {
        var taken = cards.compactMap { c in c.spot.map { CGRect(origin: $0, size: c.size) } }
        return cards.map { card in
            if let spot = card.spot { return CGRect(origin: spot, size: card.size) }
            let s = card.size
            let xs = ([0] + taken.map { $0.maxX + gap }).filter { $0 == 0 || $0 + s.width <= width }.sorted()
            // Below everything is always free, so there is always a spot.
            for y in ([0] + taken.map { $0.maxY + gap }).sorted() {
                for x in xs {
                    let room = CGRect(x: x - gap, y: y - gap, width: s.width + 2 * gap, height: s.height + 2 * gap)
                    // Inset a little: cards exactly one gap apart don't collide.
                    if !taken.contains(where: { $0.intersects(room.insetBy(dx: 0.5, dy: 0.5)) }) {
                        let r = CGRect(origin: CGPoint(x: x, y: y), size: s)
                        taken.append(r)
                        return r
                    }
                }
            }
            return CGRect(origin: .zero, size: s)
        }
    }
}

extension ConnectionPhase {
    /// A few words for the operator.
    var glassLabel: String {
        switch self {
        case .disconnected: "Not connected"
        case .discovering: "Looking for the radio"
        case .connecting, .socketOpen: "Connecting"
        case .streaming: "Connected"
        case .stalled: "No data from the radio"
        case .error(let reason): reason
        }
    }
}

@MainActor
extension CardID {
    var title: String {
        // What hams look for by name.
        if self == .devices { return "Rotor and Satellites" }
        if let title = panel?.title ?? tool?.title { return title }
        return switch self {
        case .meter: "S-Meter"
        case .band: "Band and Mode"
        case .dsp: "DSP"
        case .keyer: "Keyer"
        case .vfob: "Second Receiver"
        case .subspectrum: "Second Spectrum"
        case .txmeters: "Transmit Meters"
        case .dsplevels: "Noise and Levels"
        case .morebands: "More Bands"
        case .bandchart: "Band Conditions"
        case .bandrewind: "Band Rewind"
        default: rawValue.capitalized
        }
    }
    var symbol: String {
        if let tool { return tool.symbol }
        return switch self {
        case .vfob: "2.circle"
        case .subspectrum: "waveform.path.ecg"
        case .txmeters: "gauge.with.needle"
        case .dsplevels: "slider.horizontal.3"
        case .morebands: "globe"
        case .bandchart: "chart.bar.fill"
        case .bandrewind: "gobackward.15"
        case .frequency: "dot.radiowaves.left.and.right"
        case .filter: "line.3.horizontal.decrease"
        case .meter: "gauge.with.needle"
        case .band: "square.grid.2x2"
        case .spectrum: "waveform.path.ecg"
        case .transmit: "antenna.radiowaves.left.and.right"
        case .levels: "slider.vertical.3"
        case .dsp: "wand.and.rays"
        case .receiver: "headphones"
        case .keyer: "keyboard"
        case .station: "sun.max"
        case .log: "square.and.pencil"
        case .qrzprofile: "person.crop.rectangle"
        case .statistics: "chart.bar"
        case .gridtracker: "square.grid.4x3.fill"
        case .map2d: "map"
        case .contests: "calendar"
        case .contestscore: "trophy"
        case .multipliers: "square.grid.3x3"
        default: "book.closed"
        }
    }
}

/// The View menu again, in the title bar: every card, ticked while it is open. The gear beside it opens Settings, and
/// What's wrong? on its left looks for the cause of a problem.
struct ViewControl: View {
    @Environment(GlassDesk.self) private var desk
    @State private var frame = CGRect.zero
    var body: some View {
        HStack(spacing: 6) {
            if desk.boardWidth >= HubView.roomy {
                Chip(title: WhatsWrongWindow.title, on: false) { WhatsWrongWindow.show() }.fixedSize().help(WhatsWrongWindow.help)
            } else if desk.boardWidth >= 520 {
                Button { WhatsWrongWindow.show() } label: {
                    Image(systemName: "questionmark.circle.fill").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 22).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
                .help(WhatsWrongWindow.help)
                .accessibilityLabel(WhatsWrongWindow.title)
            }
            Chip(title: "View \u{25BE}", on: false) { desk.openViewMenu?(frame) }
                .fixedSize()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                .help("Show and hide cards, and pick a layout or color scheme")
                .accessibilityLabel("View")
            Button { desk.openSettings?(nil) } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 13, weight: .semibold)).frame(width: 26, height: 22).contentShape(.rect)
            }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }
}

struct HubView: View {
    @Environment(GlassDesk.self) private var desk
    /// From this width on the title bar holds its buttons in the middle, clear of the radio's name.
    static let roomy: CGFloat = 1060
    /// The title bar's buttons as they are now, which what is on its left keeps clear of.
    @State private var middleWidth: CGFloat = 0
    @State private var rightWidth: CGFloat = 0
    @State private var overload = OverloadHold()
    private var reserved: CGFloat { (desk.boardWidth >= Self.roomy ? (desk.boardWidth + middleWidth) / 2 : rightWidth) + 8 }

    /// Beside View. While the band replays only its own buttons: Live must always be there, and Audio can't be used.
    @ViewBuilder private var narrow: some View {
        if desk.band?.active == true {
            BandControl(short: desk.boardWidth < 520)
        } else {
            ReplayControl()
            if desk.boardWidth >= 520 { BandControl() }
        }
        if desk.boardWidth >= 760 { RecordControl() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The overload light outlasts the names, and shrinks to a dot before it would reach the buttons.
            ViewThatFits(in: .horizontal) {
                HStack { connect; OverloadLamp(light: overload.light); title; radioName; Spacer(minLength: 0) }
                HStack { connect; OverloadLamp(light: overload.light); shortName }
                HStack { connect; OverloadLamp(light: overload.light); Spacer(minLength: 0) }
                // First, or Live would cover it in the narrowest window while the band replays.
                HStack(spacing: 4) { OverloadLamp(light: overload.light, short: true); connect; Spacer(minLength: 0) }
            }
            .modifier(OverloadWatch(hold: $overload))
            .padding(.leading, 66).padding(.trailing, reserved)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).frame(height: 22)
            // In the middle of the title bar, or beside View when the window is too narrow for that.
            .overlay {
                HStack(spacing: 14) { if desk.boardWidth >= Self.roomy { ReplayControl(); BandControl(); RecordControl() } }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { middleWidth = $0 }
            }
            .overlay(alignment: .trailing) {
                HStack(spacing: 14) {
                    if desk.boardWidth >= 340 {
                        if desk.boardWidth < Self.roomy { narrow }
                        ViewControl()
                    } else if desk.band?.active == true {
                        BandControl(short: true)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rightWidth = $0 }
            }
            GeometryReader { g in ScrollViewReader { scroller in
                ScrollView([.horizontal, .vertical]) {
                    Board(width: g.size.width) {
                        ForEach(desk.shown, id: \.self) { id in
                            Group {
                                if desk.place(id).floating { slot(id) } else { CardView(id: id, floating: false) }
                            }
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("board")) } action: { desk.onBoard[id] = $0 }
                            .layoutValue(key: Board.Spot.self, value: desk.place(id).spot)
                            .zIndex(Double(desk.place(id).order ?? 0))
                            .id(id)
                        }
                    }
                    .coordinateSpace(.named("board"))
                    .frame(minWidth: g.size.width, minHeight: g.size.height, alignment: .topLeading)
                }
                .scrollIndicators(.never)
                .onChange(of: g.size.width, initial: true) { desk.boardWidth = $1 }
                .onChange(of: desk.reveal) { _, id in
                    guard let id else { return }
                    desk.reveal = nil
                    // After the card is on the board, and again once the board has grown to hold it: until then
                    // it scrolls no further than the old bottom.
                    Task {
                        withAnimation(.snappy) { scroller.scrollTo(id) }
                        try? await Task.sleep(for: .milliseconds(450))
                        withAnimation(.snappy) { scroller.scrollTo(id) }
                    }
                }
            } }
        }
        .padding(.horizontal, 10).padding(.top, 5).padding(.bottom, 10)
        .frame(minWidth: 170, minHeight: 84)
        .background { Wallpaper() }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var title: some View {
        Text("Lyra Glass").font(.system(size: 13, weight: .heavy, design: .rounded)).foregroundStyle(.white).fixedSize()
    }

    private var radioName: some View {
        Text(desk.titleLine)
            .font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
    }

    /// The same cut to the room there is, where the app's name leaves too little.
    private var shortName: some View {
        let text = desk.titleLine
        return Text(text).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary).lineLimit(1)
            .frame(minWidth: 0, idealWidth: 70, maxWidth: .infinity, alignment: .leading).help(text)
    }

    /// Always in the window's top left corner, whichever cards are open.
    private var connect: some View {
        let phase = desk.backend.snapshot.connection.phase
        return Chip(title: phase.powerCommand == .connect ? "Connect" : "Disconnect", on: phase == .streaming) {
            desk.backend.send(phase.powerCommand)
        }
        .fixedSize()
    }

    /// Where a popped-out card belongs; click to bring it back.
    private func slot(_ id: CardID) -> some View {
        Button { desk.dock(id) } label: {
            Label(id.title, systemImage: "arrow.down.left").font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.7)).padding(.horizontal, 12).frame(height: 40).contentShape(.rect)
        }
        .buttonStyle(.plain).help("Bring \(id.title) back")
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

struct Wallpaper: View {
    var body: some View {
        if let picture = GlassDesk.shared.backdrop { BackdropView(picture: picture, scheme: GlassDesk.shared.scheme) } else { plain }
    }

    private var plain: some View {
        GeometryReader { g in
            RadialGradient(colors: [GlassDesk.shared.scheme.glassTop, GlassDesk.shared.scheme.glassBottom], center: .top,
                           startRadius: 0, endRadius: g.size.width * 0.75)
        }
    }
}

struct CardView: View {
    @Environment(GlassDesk.self) private var desk
    let id: CardID
    let floating: Bool
    @State private var startSize: CGSize?
    @State private var startRight: CGFloat?
    @State private var startSpot: CGPoint?
    @State private var hovering = false

    var body: some View {
        let fit = desk.fit(id)
        let shell = RoundedRectangle(cornerRadius: (fit.compact ? 13 : 18) * fit.scale, style: .continuous)
        Group {
            if fit.compact { strip } else { full }
        }
        .foregroundStyle(.white)
        .frame(width: fit.base.width, height: fit.base.height)
        .scaleEffect(fit.scale, anchor: .topLeading)
        .frame(width: fit.size.width, height: fit.size.height, alignment: .topLeading)
        .background(alignment: .top) {
            let height = fit.compact ? fit.size.height : CardFit.header * fit.scale
            if floating { DragStrip { desk.dropped($0) }.frame(height: height) } else { Color.clear.contentShape(.rect).frame(height: height).gesture(slide) }
        }
        .background { shell.fill(sheen) }
        .glassEffect(.clear, in: shell)
        .overlay { shell.strokeBorder(rim, lineWidth: 1).allowsHitTesting(false) }
        .overlay(alignment: .trailing) { edge(fit, .trailing) }
        .overlay(alignment: .leading) { edge(fit, .leading) }
        .overlay(alignment: .bottom) { if id.isFree && !fit.compact { edge(fit, .bottom) } }
        .overlay(alignment: .bottomTrailing) { grip(fit) }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel(id.title)
        .contextMenu { menu }
        .environment(\.colorScheme, .dark)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if !floating { desk.docked[id] = $0 } }
        // Desktop cards are nearly always in the background, where glass goes grey by default.
        .environment(\.appearsActive, true)
    }

    private var full: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Spacer(minLength: 0).allowsHitTesting(false)
                buttons
            }
            .padding(.trailing, 6).padding(.top, 2).frame(height: CardFit.header)
            // Shows where to take hold of the card.
            .overlay { Capsule().fill(.white.opacity(hovering ? 0.45 : 0.15)).frame(width: 30, height: 3).allowsHitTesting(false) }
            CardFace(id: id)
                .environment(\.cardWidth, desk.fit(id).base.width)
                .environment(\.showsPanelTitles, false)
                .padding(.horizontal, 12).padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The smallest form: the card's reading or main control, on one line.
    private var strip: some View {
        HStack(spacing: 6) {
            StripFace(id: id).frame(maxWidth: .infinity, alignment: .leading)
            if hovering { buttons }
        }
        .padding(.leading, 11).padding(.trailing, 10)
    }

    /// Moves a docked card around the Lyra window by its header, or by any plain part of a strip.
    private var slide: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { g in
                let start = startSpot ?? desk.pickUp(id)
                startSpot = start
                desk.move(id, to: CGPoint(x: start.x + g.translation.width, y: start.y + g.translation.height))
            }
            .onEnded { _ in startSpot = nil; desk.putDown(id) }
    }

    /// A card being resized comes to the front, or it would grow unseen under the one beside it.
    private func raise() { if !floating { _ = desk.pickUp(id) } }

    private func grip(_ fit: CardFit) -> some View {
        Image(systemName: "line.3.horizontal.decrease").font(.system(size: 8, weight: .bold))
            .rotationEffect(.degrees(-45)).foregroundStyle(.white.opacity(hovering ? 0.7 : 0.25))
            .frame(width: 16, height: 16).contentShape(.rect)
            .pointerStyle(.frameResize(position: .bottomTrailing))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let start = startSize ?? fit.size
                    if startSize == nil { raise() }
                    startSize = start
                    desk.resize(id, width: start.width + g.translation.width, height: fit.compact ? nil : start.height + g.translation.height)
                }
                .onEnded { _ in startSize = nil })
            .help("Drag to resize").accessibilityLabel("Resize \(id.title)")
    }

    /// An edge that resizes: either side, and the bottom of a card that takes any shape. The top is the header.
    private func edge(_ fit: CardFit, _ side: Edge) -> some View {
        Color.clear
            .frame(width: side == .bottom ? nil : 7, height: side == .bottom ? 7 : nil)
            .padding(side == .bottom ? .horizontal : .vertical, 18 * min(fit.scale, 1))
            .contentShape(.rect)
            .pointerStyle(.frameResize(position: side == .bottom ? .bottom : side == .leading ? .leading : .trailing))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let start = startSize ?? fit.size
                    // A side changes only the width, until a radio card is too narrow for its height.
                    let height = fit.compact || id.isFree ? nil : start.height
                    if startSize == nil { raise() }
                    if startSize == nil, side == .leading { startRight = desk.rightEdge(id) }
                    startSize = start
                    switch side {
                    case .leading:
                        // A popped-out card's window moves as it is resized, so the pointer is read on the screen.
                        let left = floating ? NSEvent.mouseLocation.x : (startRight ?? 0) - start.width + g.translation.width
                        desk.resize(id, width: (startRight ?? 0) - left, height: height, right: startRight)
                    case .bottom: desk.resize(id, width: start.width, height: start.height + g.translation.height)
                    default: desk.resize(id, width: start.width + g.translation.width, height: height)
                    }
                }
                .onEnded { _ in startSize = nil; startRight = nil })
            .accessibilityHidden(true)
    }

    @ViewBuilder private var menu: some View {
        ForEach(CardSize.allCases, id: \.self) { c in
            Button(c.rawValue.capitalized) { desk.resize(id, width: c.width(id), height: c.height(id)) }
        }
        if !floating { Button("Full Width") { desk.fillWidth(id) } }
        Divider()
        if floating {
            Toggle("Keep Above Other Windows", isOn: Binding(get: { desk.place(id).pinned }, set: { _ in desk.togglePin(id) }))
            Button("Put Back in Lyra") { desk.dock(id) }
        } else {
            Button("Pop Out") { desk.float(id, from: desk.onScreen(id)) }
        }
        Divider()
        Button("Hide Card") { desk.setHidden(id, true) }.disabled(desk.holdsTransmit(id))
    }

    /// Smoked, colourless glass: dark enough that the desktop behind can't tint the card. One flat shade, so that
    /// cards of any height match: a gradient left the tall ones light at the top beside the short ones' dark ends.
    private var sheen: Color { desk.scheme.card.opacity(0.75 * desk.cardShare) }

    private var rim: LinearGradient {
        LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.1), .white.opacity(0.08), .white.opacity(0.3)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    @ViewBuilder private var buttons: some View {
        if floating {
            headerButton(desk.place(id).pinned ? "pin.fill" : "pin", "Keep above other windows") { desk.togglePin(id) }
        }
        let held = desk.holdsTransmit(id)
        headerButton("xmark", held ? "Stop transmitting to hide this card" : "Hide \(id.title). The View menu brings it back") { desk.setHidden(id, true) }
            .disabled(held).opacity(held ? 0.35 : 1)
    }

    private func headerButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold))
                .frame(width: 15, height: 15).background(.white.opacity(0.14), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

extension EnvironmentValues {
    /// The width a card's face is laid out in, before scaling, for faces that arrange themselves differently when wide.
    @Entry var cardWidth: CGFloat = 270
}

/// A tappable pill; lit is the look's single accent.
struct Chip: View {
    let title: String, on: Bool
    var fill = false
    /// Lit in red, for a recording under way.
    var alert = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(glassFont(10.5)).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, fill ? 2 : 7).padding(.vertical, 4)
                .frame(maxWidth: fill ? .infinity : nil)
                .foregroundStyle(alert ? AnyShapeStyle(.white) : on ? AnyShapeStyle(.black) : AnyShapeStyle(.foreground))
                .background(alert ? AnyShapeStyle(Color(red: 0.84, green: 0.1, blue: 0.13)) : on ? AnyShapeStyle(lit) : AnyShapeStyle(.foreground.opacity(0.1)),
                            in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(on ? 0.4 : 0.12)))
                .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }
}
