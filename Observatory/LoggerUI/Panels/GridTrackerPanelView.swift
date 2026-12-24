import SwiftUI

/// Every grid square worked and confirmed on a world map, with the squares WSJT-X hears now.
struct GridTrackerPanelView: View {
    @Bindable var model: GridTrackerModel
    let home: Maidenhead.Point?
    var earth: EarthTileStore?
    @AppStorage("gridTrackerShowsHeard") private var showsHeard = true
    @AppStorage("gridTrackerShowsLines") private var showsLines = true
    @State private var window = WorldWindow()
    @State private var picture: CGImage?
    @State private var pointer: Maidenhead.Point?

    var body: some View {
        LoggerPanelFrame {
            LoggerCard("Grid Tracker", icon: "square.grid.4x3.fill",
                       detail: model.isLoaded ? "\(model.grids.count.formatted()) grids worked" : nil) {
                HStack(spacing: 8) {
                    Picker("Band", selection: Binding(get: { model.filter.band }, set: { model.followsRadio = false; model.filter.band = $0 })) {
                        Text("All bands").tag(String?.none)
                        ForEach(model.bands, id: \.self) { Text($0).tag(Optional($0)) }
                        if let b = model.filter.band, !model.bands.contains(b) { Text(b).tag(Optional(b)) }
                    }
                    Picker("Mode", selection: $model.filter.mode) {
                        Text("All modes").tag(AwardFilter.Mode?.none)
                        ForEach(AwardModeGroup.allCases, id: \.self) { Text($0.name).tag(Optional(AwardFilter.Mode.group($0))) }
                        Text("FT8").tag(Optional(AwardFilter.Mode.exact("FT8")))
                    }
                    LoggerChip("Follow radio", isOn: model.followsRadio) { model.followsRadio.toggle() }
                    LoggerChip("Heard now", isOn: showsHeard) { showsHeard.toggle() }
                    LoggerChip("Grid lines", isOn: showsLines) { showsLines.toggle() }.help(MapLayer.gridLines.help)
                }
                .labelsHidden().fixedSize()
                if let p = model.problem { LoggerNote(p, kind: .problem) }
                TimelineView(.periodic(from: .now, by: 15)) { time in
                    let live = showsHeard ? model.live(at: time.date) : [:]
                    let confirmed = model.grids.keys.filter { model.status($0) == .confirmed }
                    let worked = model.grids.keys.filter { model.status($0) == .worked }
                    let window = window
                    WorldSurface(window: $window, picture: picture, home: home, close: earth.map { .init(tiles: $0) }, dim: 0.5) { context, size in
                        GridDrawing.fill(confirmed, GridDrawing.confirmed, window, &context, size)
                        GridDrawing.fill(worked, GridDrawing.worked, window, &context, size)
                        if showsLines { GridDrawing.lines(window, &context, size) } else { GridDrawing.names(of: model.grids.keys, window, &context, size) }
                        for (grid, l) in live {
                            guard let r = GridDrawing.rect(grid, window, size) else { continue }
                            // Round, as the log's are square. Still needed: with a ring around it.
                            let p = CGPoint(x: r.midX, y: r.midY)
                            WorldMarks.dot(at: p, l.needed ? 4 : 3, .white, &context)
                            if l.needed { context.stroke(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)), with: .color(.white), lineWidth: 1.5) }
                        }
                        if let home { WorldMarks.station(at: window.point(home, in: size), &context) }
                    } hovered: { p, size in
                        pointer = p.map { window.place(at: $0, in: size) }
                    }
                    .overlay(alignment: .bottomLeading) { caption(live).padding(8).allowsHitTesting(false) }
                }
                .frame(maxHeight: .infinity)
                legend
            }
        }
        .task { await model.follow() }
        .task { if picture == nil { picture = await EarthPictures.shared.flat(at: .now, daylight: false, grayLine: false) } }
        .onAppear { if window == WorldWindow() { window.center.longitude = home?.longitude ?? 0 } }
        .onChange(of: model.radioBand) { model.followRadio() }
    }

    @ViewBuilder private func caption(_ live: [String: GridTrackerModel.Live]) -> some View {
        if let pointer {
            let grid = String(Maidenhead.grid(pointer).prefix(4))
            let known = model.grids[grid].map { "\($0.qsos) contact\($0.qsos == 1 ? "" : "s"), \(model.status(grid) == .confirmed ? "confirmed" : "not confirmed")" } ?? "Not worked"
            WorldCaption(title: grid, detail: known + (live[grid].map { "  ·  \($0.call) heard now" } ?? ""))
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            GridKey("Confirmed \(model.confirmed.formatted())", GridDrawing.confirmed)
            GridKey("Worked, not confirmed \((model.grids.count - model.confirmed).formatted())", GridDrawing.worked)
            if showsHeard { HStack(spacing: 5) { Image(systemName: "smallcircle.filled.circle").foregroundStyle(.white); Text("Heard now, needed") } }
        }
        .font(LoggerStyle.text(11.5, .semibold)).foregroundStyle(LoggerStyle.secondary).lineLimit(1)
    }
}
