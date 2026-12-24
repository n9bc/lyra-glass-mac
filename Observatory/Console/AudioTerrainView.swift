import SwiftUI

/// Sample waterfall image cached per pixel size; regenerated only when the size changes.
struct SampleWaterfallImage: View {
    let axis: (_ width: CGFloat) -> FrequencyAxis
    let signals: [Int64]
    var traceWidthHz: Int64 = 5_000
    @State private var cached: (size: CGSize, image: CGImage)?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let cached {
                    Image(decorative: cached.image, scale: 1)
                        .resizable().interpolation(.none)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in
                let w = Int(size.width.rounded()), h = Int(size.height.rounded())
                guard w > 0, h > 0, cached?.size != size else { return }
                cached = (size, SampleImagery.waterfall(width: w, height: h, axis: axis(size.width), signals: signals,
                                                          traceWidthHz: traceWidthHz))
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// "Audio terrain" header and body: the received audio as one smooth, lit Metal surface
/// (`TerrainRenderer`), or the same surface drawn from the sample grid.
struct AudioTerrainView: View {
    @Environment(\.showsPanelTitles) private var showsTitle
    @Bindable var store: DisplayStore
    let focused: ReceiverID
    /// Shows the "Sample" marker in the terrain's top-right corner (see `DisplayAreaView.showsSampleMarker`).
    let sample: Bool
    /// The live feed; nil (or `sample`) draws the sample grid.
    var feed: TerrainFeed?
    /// Off in a card, which is hidden rather than folded.
    var folds = true
    /// The surface's five colours, low to high.
    var stops = TerrainPalette.stops
    /// Switches to the other colours; nil leaves the button out.
    var nextColors: (() -> Void)?

    @State private var renderer: TerrainRenderer?
    @State private var rendererFailed = false

    nonisolated static let rows = 30

    /// Where a label at `fraction` of the way across the axis (`TerrainAxis.fraction(ofHz:)`) is
    /// centred, on the line the renderer fits the surface's front (newest) edge to, so each label
    /// sits over its frequency on the surface.
    nonisolated static func labelX(fraction: Double, width: CGFloat) -> CGFloat {
        let inset = TerrainRenderer.axisInsetPt
        return inset + CGFloat(fraction) * (width - 2 * inset)
    }

    /// At least the advance of one character of the 11 pt monospaced label font (SF Mono: 0.6 em).
    nonisolated static let labelCharWidthPt: CGFloat = 6.8
    /// The least gap between a tick label and the pane's side.
    nonisolated static let labelMarginPt: CGFloat = 2

    /// Where a tick label reading `text` is centred: over its frequency (`labelX`), moved in only
    /// as far as keeps it inside the pane. An axis that ends on a tick ("1.15 k Hz" on a narrow
    /// filter) would otherwise put half its last label past the edge, where it is clipped.
    nonisolated static func labelCentreX(fraction: Double, text: String, width: CGFloat) -> CGFloat {
        let half = CGFloat(text.count) * labelCharWidthPt / 2
        let x = labelX(fraction: fraction, width: width)
        return min(max(x, half + labelMarginPt), max(width - half - labelMarginPt, half + labelMarginPt))
    }

    init(store: DisplayStore, focused: ReceiverID, sample: Bool, feed: TerrainFeed? = nil,
         folds: Bool = true, stops: [GradientStop] = TerrainPalette.stops, nextColors: (() -> Void)? = nil) {
        self.nextColors = nextColors
        self.folds = folds
        self.stops = stops
        self.store = store
        self.focused = focused
        self.sample = sample
        self.feed = feed
    }

    /// The terrain is fed from Main's received audio whichever receiver has focus, so it always
    /// says MAIN. `focused` stays in the signature for the callers that pass it. `axis` is the
    /// range drawn: the Main filter's live, 0-3 kHz for the sample grid.
    nonisolated static func detailText(focused: ReceiverID, axis: TerrainAxis = .fallback, voice: Bool = false) -> String {
        voice ? "your voice \u{00B7} after EQ and compression \u{00B7} \(axis.rangeText)"
            : "received audio \u{00B7} MAIN \u{00B7} \(axis.rangeText) \u{00B7} last 4 s"
    }

    /// Draws the engine's audio rather than the sample grid.
    private var liveFeed: TerrainFeed? { sample ? nil : feed }

    /// It draws the operator's own voice on the air.
    private var onVoice: Bool { liveFeed?.hearing == .voice }

    /// The range the surface and its labels span.
    private var axis: TerrainAxis { liveFeed?.axis ?? .fallback }

    private var expanded: Bool { !folds || store.terrainExpanded }

    private var chevron: some View {
        let title = store.terrainExpanded ? "Hide audio terrain" : "Show audio terrain"
        return Button { store.terrainExpanded.toggle() } label: {
            Image(systemName: store.terrainExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).help(title)
    }

    /// The Smooth control: how strongly the terrain is smoothed across frequency and over time.
    private var smoothControl: some View {
        HStack(spacing: 4) {
            Text("Smooth").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted).lineLimit(1)
            ConsoleSlimSlider(value: $store.terrainSmoothing, range: 0...1, step: 0)
                .frame(width: 80)
                .accessibilityLabel("Terrain smoothing")
                .accessibilityValue(Self.smoothingReadout(store.terrainSmoothing))
        }
        .help("Terrain smoothing: left is sharper, right is smoother")
    }

    /// The Orbit chip's tooltip, on and off.
    nonisolated static func orbitHelp(on: Bool) -> String {
        on ? "Orbit on: drag or swipe to turn the terrain, pinch or scroll the wheel to zoom, double-click for the front view. Click to go back to the front view."
           : "Orbit the terrain: turn it to view from other angles"
    }

    nonisolated static let frontViewHelp = "Back to the front view (or double-click the terrain)"

    /// The Orbit chip: on, the terrain is drawn from the operator's camera and drags turn it; off,
    /// it glides back to the front view (the camera is kept for the next time Orbit is on).
    private var orbitControl: some View {
        HStack(spacing: 4) {
            if let nextColors {
                ConsoleChip(title: "Colors", help: "Switch between red, white and blue and the color scheme's own colors", kind: .plain, action: nextColors)
            }
            if store.terrainOrbit && !store.terrainCamera.isHome {
                Button { store.terrainCamera = .home } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LyraDS.Palette.textMuted)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Front view").help(Self.frontViewHelp)
            }
            ConsoleChip(title: "Orbit", help: Self.orbitHelp(on: store.terrainOrbit),
                        kind: store.terrainOrbit ? .on : .plain) {
                store.terrainOrbit.toggle()
            }
            .accessibilityValue(store.terrainOrbit ? "On" : "Off")
        }
    }

    /// One orbit gesture, applied to the operator's camera.
    private func apply(_ input: TerrainOrbitInput) {
        switch input {
        case .orbit(let dx, let dy): store.terrainCamera = store.terrainCamera.dragged(dx: dx, dy: dy)
        case .zoom(let factor): store.terrainCamera = store.terrainCamera.zoomed(by: factor)
        case .reset: store.terrainCamera = .home
        }
    }

    /// The Smooth control's value as a percentage.
    nonisolated static func smoothingReadout(_ amount: Double) -> String {
        "\(Int((min(max(amount, 0), 1) * 100).rounded())) %"
    }

    private func header(showDetail: Bool) -> some View {
        HStack(spacing: 6) {
            if folds { chevron }
            if showsTitle {
                Text("AUDIO TERRAIN")
                    .font(.system(size: 11, weight: .semibold)).tracking(0.99)
                    .foregroundStyle(LyraDS.Palette.textMuted).lineLimit(1)
            }
            if showDetail {
                Text(Self.detailText(focused: focused, axis: axis, voice: onVoice))
                    .font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted).lineLimit(1)
            }
            Spacer(minLength: 6)
            if expanded {
                smoothControl
                orbitControl
            }
        }
        .padding(.horizontal, 10)
        .frame(height: DisplayAreaLayout.terrainHeaderHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                header(showDetail: true)
                header(showDetail: false)
            }
            .frame(height: DisplayAreaLayout.terrainHeaderHeight)
            if expanded {
                ZStack(alignment: .bottom) {
                    LyraDS.Palette.void
                    surface
                    TerrainAxisLabels(axis: axis, camera: renderer?.cameraState)
                        .accessibilityHidden(true)
                    TerrainOrbitInteraction(enabled: store.terrainOrbit, onInput: apply)
                        .accessibilityHidden(true)
                }
                .opacity(liveFeed.map { $0.isLive ? 1 : 0.35 } ?? 1)
                .overlay {
                    if let liveFeed, !liveFeed.isLive {
                        let label = liveFeed.hearing == .nothing ? "Paused \u{2014} transmitting" : "No audio"
                        Text(label).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(LyraDS.Palette.textMuted)
                            .accessibilityLabel(label)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if sample { SampleMarker(accessibilityName: "Sample audio terrain").padding(.top, 4).padding(.trailing, 8) }
                    if onVoice {
                        Text("TX").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.red, in: .capsule).padding(6)
                            .accessibilityLabel("Showing your voice on the air")
                    }
                }
                .clipped()
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(LyraDS.Palette.border).frame(height: 1) }
    }

    /// The Metal surface. Its MTKView exists only while the terrain is expanded; the renderer
    /// pauses it while the feed is not live and wakes it when the feed goes live or the grid changes.
    private var surface: some View {
        ZStack {
            Color.clear
            if let renderer {
                LyraMetalView(renderer: renderer)
            } else if rendererFailed {
                Text("Metal unavailable").font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
            }
        }
        .accessibilityHidden(true)
        .onAppear(perform: makeRendererIfNeeded)
        .onChange(of: store.terrainSmoothing) { applyShaping() }
        .onChange(of: liveFeed.map(ObjectIdentifier.init)) { applySource() }
        .onChange(of: liveFeed?.isLive) { renderer?.wake() }
        .onChange(of: liveFeed?.grid.count) { renderer?.wake() }
        // The renderer rebuilds the rows when the axis moves; a paused view needs a frame for it.
        .onChange(of: liveFeed?.axis) { renderer?.wake() }
        .onChange(of: store.terrainViewCamera) { applyCamera() }
    }

    private func applyCamera() {
        renderer?.camera = store.terrainViewCamera
    }

    private func makeRendererIfNeeded() {
        guard renderer == nil, !rendererFailed else { return }
        guard let ctx = MetalContext.shared, let r = try? TerrainRenderer(context: ctx, stops: stops) else {
            rendererFailed = true
            return
        }
        renderer = r
        applyShaping()
        applySource()
        applyCamera()
    }

    private func applyShaping() {
        renderer?.shaping = TerrainShaping.forSmoothing(store.terrainSmoothing)
    }

    private func applySource() {
        guard let renderer else { return }
        if let liveFeed {
            renderer.setSource(.feed(liveFeed))
        } else {
            renderer.setSource(.sample(SampleImagery.terrainGrid()))
        }
    }
}

/// The frequency labels along the terrain's front (newest) edge. In the front view they sit in the
/// band under the surface, each over its frequency; while Orbit turns the camera they follow the
/// edge as drawn (`TerrainRenderer.frontEdgePoint`), and fade out as that edge turns away.
struct TerrainAxisLabels: View {
    let axis: TerrainAxis
    /// The renderer's drawn camera; nil (no renderer) is the front view.
    let camera: TerrainCameraState?

    /// Where the label reading `text` at `fraction` of the axis is centred, in a pane of `size`,
    /// for `camera`: half the label band below the drawn front edge, kept inside the pane across.
    /// nil when that point of the edge is behind the camera.
    nonisolated static func centre(fraction: Double, text: String, size: CGSize, camera: TerrainCamera) -> CGPoint? {
        if camera.isHome {
            return CGPoint(x: AudioTerrainView.labelCentreX(fraction: fraction, text: text, width: size.width),
                           y: size.height - TerrainRenderer.labelBandPt / 2)
        }
        guard let p = TerrainRenderer.frontEdgePoint(fraction: fraction, viewSize: size, camera: camera) else {
            return nil
        }
        let half = CGFloat(text.count) * AudioTerrainView.labelCharWidthPt / 2
        let margin = AudioTerrainView.labelMarginPt
        let x = min(max(p.x, half + margin), max(size.width - half - margin, half + margin))
        return CGPoint(x: x, y: p.y + TerrainRenderer.labelBandPt / 2)
    }

    var body: some View {
        let cam = camera?.drawn ?? .home
        GeometryReader { geo in
            ForEach(axis.ticks(), id: \.hz) { tick in
                if let at = Self.centre(fraction: axis.fraction(ofHz: tick.hz), text: tick.label,
                                        size: geo.size, camera: cam) {
                    Text(tick.label).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.textMuted).lineLimit(1).fixedSize()
                        .position(at)
                }
            }
        }
        .opacity(cam.frontLabelOpacity)
        .allowsHitTesting(false)
    }
}
