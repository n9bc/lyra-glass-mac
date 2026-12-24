import SwiftUI

/// The marks both maps draw.
@MainActor enum WorldMarks {
    static func dot(at p: CGPoint, _ radius: CGFloat, _ color: Color, _ context: inout GraphicsContext) {
        let r = CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)
        context.fill(Path(ellipseIn: r.insetBy(dx: -1.2, dy: -1.2)), with: .color(.black.opacity(0.65)))
        context.fill(Path(ellipseIn: r), with: .color(color))
    }

    static func station(at p: CGPoint, _ context: inout GraphicsContext) {
        dot(at: p, 4, .white, &context)
        context.stroke(Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)), with: .color(LoggerStyle.blue), lineWidth: 2)
    }
}

/// The way the antenna points, as a beam from the station along its great circle, and dashed the way it is turning to.
@MainActor enum WorldBeam {
    /// Either side of the heading. A drawing of a beam, about as wide as a small Yagi's, not a measured pattern.
    static let half = 15.0
    /// Nearly to the far side of the world, where every heading meets.
    private static let reach = 19_000.0, step = 250.0

    static func draw(from home: Maidenhead.Point, heading: Double?, target: Double?, _ window: WorldWindow, _ context: inout GraphicsContext, _ size: CGSize) {
        if let target { context.stroke(line(home, target, window, size), with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])) }
        guard let heading else { return }
        let world = 180 * window.scale(in: size), kms = Array(stride(from: 0, through: reach, by: step))
        func edge(_ side: Double, _ km: Double) -> CGPoint { window.point(Maidenhead.place(from: home, bearing: heading + side, km: km), in: size) }
        var fan = Path()
        for (a, b) in zip(kms, kms.dropFirst()) {
            let corners = [edge(-half, a), edge(half, a), edge(half, b), edge(-half, b)], xs = corners.map(\.x)
            // A piece that lies over the map's seam, or over a pole, would be drawn right across the map.
            if xs.max()! - xs.min()! < world { fan.addLines(corners); fan.closeSubpath() }
        }
        context.fill(fan, with: .color(.white.opacity(0.2)))
        let path = line(home, heading, window, size)
        context.stroke(path, with: .color(.black.opacity(0.55)), lineWidth: 4.5)
        context.stroke(path, with: .color(.white), lineWidth: 2)
        // The heading beside the start of the beam, clear of the station.
        let at = window.point(home, in: size), away = (heading - 90) * .pi / 180
        let label = Text(verbatim: "\(Int(heading.rounded()) % 360)\u{00B0}").font(.system(size: 12, weight: .heavy, design: .rounded))
        let p = CGPoint(x: at.x + 38 * cos(away) - 14 * sin(away), y: at.y + 38 * sin(away) + 14 * cos(away))
        let words = context.resolve(label.foregroundStyle(.white)), room = words.measure(in: size)
        context.fill(Path(roundedRect: CGRect(x: p.x - room.width / 2 - 4, y: p.y - room.height / 2 - 1, width: room.width + 8, height: room.height + 2), cornerRadius: 5), with: .color(.black.opacity(0.65)))
        context.draw(words, at: p)
    }

    private static func line(_ home: Maidenhead.Point, _ bearing: Double, _ window: WorldWindow, _ size: CGSize) -> Path {
        var path = Path(), last: CGPoint?
        // Finer near home, where a zoomed-in map would show the corners.
        for km in Array(stride(from: 0, to: 1000, by: 20)) + Array(stride(from: 1000, through: reach, by: step / 2)) {
            let p = window.point(Maidenhead.place(from: home, bearing: bearing, km: km), in: size)
            if let last, abs(p.x - last.x) < 180 * window.scale(in: size) { path.addLine(to: p) } else { path.move(to: p) }
            last = p
        }
        return path
    }
}

/// The world as a photo, lit as it is now, with SDRLogger+'s layers. Clicking a mark shows what it is; clicking
/// anywhere else turns the antenna there while its layer is on and the rotor is connected.
struct WorldMapPanelView: View {
    let services: LoggerServices
    @Bindable var model: WorldMapModel
    @State private var hovered: MapMark?
    @State private var pointer: Maidenhead.Point?
    @State private var chosen: MapMark?

    private var home: Maidenhead.Point? { services.station.position }

    var body: some View {
        LoggerPanelFrame {
            LoggerCard("2D Map", icon: "map.fill") {
                TimelineView(.periodic(from: .now, by: 10)) { time in map(at: time.date) }.frame(maxHeight: .infinity)
                FlowLayout(spacing: 5) {
                    ForEach(MapLayer.allCases.filter { $0 != .antenna || rotorIsUsed }) { l in LoggerChip(l.title, isOn: model.isOn(l)) { model.toggle(l) }.help(l.help) }
                }
                if model.isOn(.grid) {
                    let tracker = services.gridTracker
                    HStack(spacing: 14) {
                        GridKey("Confirmed \(tracker.confirmed.formatted())", GridDrawing.confirmed)
                        GridKey("Worked, not confirmed \((tracker.grids.count - tracker.confirmed).formatted())", GridDrawing.worked)
                    }
                    .font(LoggerStyle.text(11.5, .semibold)).foregroundStyle(LoggerStyle.secondary).lineLimit(1)
                }
                if let note { LoggerNote(note.0, kind: note.1) }
            }
        }
        .task(id: "\(model.isOn(.daylight))\(model.isOn(.grayLine))") {
            while !Task.isCancelled {
                await model.drawPicture(at: .now)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .task(id: model.layers) {
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .task(id: model.isOn(.lightning)) {
            while !Task.isCancelled, model.isOn(.lightning) {
                await model.refreshLive()
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .task { await services.gridTracker.follow() }
        .onAppear { if model.window == WorldWindow() { model.window.center.longitude = home?.longitude ?? 0 } }
    }

    private var canTurn: Bool { model.isOn(.antenna) && home != nil && services.devices.readings.rotator.link == .connected }
    private var rotorIsUsed: Bool { services.settings.current.rotator.enabled }

    /// Only trouble. What a layer sends is in its button's help.
    private var note: (String, LoggerNote.Kind)? {
        if let p = model.spotProblem { return (p, .warning) }
        if model.isOn(.lightning), let p = model.liveProblem { return (p, .warning) }
        if model.isOn(.antenna), rotorIsUsed, services.devices.readings.rotator.link != .connected { return ("The rotor is not connected, so the antenna's heading is not shown", .quiet) }
        if model.isOn(.antenna), let p = services.devices.problem, p.hasPrefix("Rotator") { return (p, .problem) }
        return MapLayer.allCases.lazy.filter { model.isOn($0) }.compactMap { model.problems[$0] }.first.map { ($0, .warning) }
    }

    private var marks: [MapMark] {
        (model.isOn(.pota) ? WorldMapModel.marks(parks: model.parks) : [])
            + (model.isOn(.spots) || model.isOn(.rbnSpots) ? WorldMapModel.marks(spots: services.spots.mapRows, cty: services.reference.cty) : [])
            + WorldMapModel.marks(heardMe: services.heardMe.reports, psk: model.isOn(.psk), rbn: model.isOn(.rbn))
    }

    private func map(at date: Date) -> some View {
        let marks = self.marks, window = model.window, home = home, entry = services.logEntry
        let there = entry.info?.position, tracker = services.gridTracker
        let grids = model.isOn(.grid) ? tracker.grids.keys.map { ($0, tracker.status($0)) } : []
        let strikes = model.isOn(.lightning) ? model.strikes : [], live = model.isOn(.lightning) ? model.live : [], aurora = model.isOn(.aurora) ? model.aurora : nil
        let rotor = services.devices.readings.rotator, beam = model.isOn(.antenna) && rotor.link == .connected ? rotor : nil
        let sky = model.isOn(.daylight) ? (sun: Propagation.subsolarPoint(date), moon: SkyPlaces.submoonPoint(date)) : nil
        return WorldSurface(window: $model.window, picture: model.picture, home: home,
                            close: .init(tiles: services.earth, sunAt: model.isOn(.daylight) ? date : nil, grayLine: model.isOn(.grayLine))) { context, size in
            if let aurora {
                for world in window.worlds(in: size) { context.draw(Image(decorative: aurora, scale: 1), in: world) }
            }
            if model.isOn(.grid) {
                GridDrawing.fill(grids.filter { $0.1 == .worked }.map(\.0), GridDrawing.worked, window, &context, size)
                GridDrawing.fill(grids.filter { $0.1 == .confirmed }.map(\.0), GridDrawing.confirmed, window, &context, size)
            }
            if model.isOn(.gridLines) { GridDrawing.lines(window, &context, size) } else { GridDrawing.names(of: grids.map(\.0), window, &context, size) }
            Self.lightning(strikes, Color(hex: "#FFC043"), window, &context, size)
            for (minutes, color) in [(10.0, "#B5651D"), (5, "#F29B2E"), (0, "#FFE25A")] {
                let end = date.addingTimeInterval(-LiveLightning.delay - minutes * 60)
                Self.lightning(live.lazy.filter { $0.at <= end && $0.at > end.addingTimeInterval(-300) }.map(\.place), Color(hex: color), window, &context, size)
            }
            if let sky {
                context.draw(Text(Image(systemName: "sun.max.fill")).font(.system(size: 20)).foregroundStyle(Color(hex: "#FFE27A")), at: window.point(sky.sun, in: size))
                context.draw(Text(Image(systemName: "moon.fill")).font(.system(size: 15)).foregroundStyle(Color(hex: "#E8ECF4")), at: window.point(sky.moon, in: size))
            }
            if let home, let beam { WorldBeam.draw(from: home, heading: beam.heading, target: beam.target, window, &context, size) }
            if let home {
                for m in marks where m.kind == .heardMe {
                    context.stroke(WorldMapModel.path(from: home, to: m.place, window, size), with: .color(.white.opacity(0.35)), lineWidth: 1)
                }
                if let there {
                    let path = WorldMapModel.path(from: home, to: there, window, size)
                    context.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: 4)
                    context.stroke(path, with: .color(LoggerStyle.blue), lineWidth: 2)
                }
            }
            for m in marks { Self.draw(m, at: window.point(m.place, in: size), &context) }
            if let there { WorldMarks.dot(at: window.point(there, in: size), 5, LoggerStyle.blue, &context) }
            if let home { WorldMarks.station(at: window.point(home, in: size), &context) }
        } hovered: { p, size in
            pointer = p.map { window.place(at: $0, in: size) }
            hovered = p.flatMap { WorldMapModel.nearest(marks, to: $0, window, size) }
        } clicked: { p, size in
            chosen = WorldMapModel.nearest(marks, to: p, window, size)
            if beam != nil, let home, let heading = WorldMapModel.heading(from: home, toClick: p, marks, window, size) { services.devices.turn(to: heading) }
        }
        .overlay { if !live.isEmpty { StrikeFlashes(strikes: live, window: window) } }
        .overlay(alignment: .topLeading) {
            if !live.isEmpty {
                WorldCaption(title: "Live lightning", detail: "\(model.strikesAMinute(at: date)) a minute").padding(8).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) { if let beam, beam.isMoving || beam.target != nil { turning(beam).padding(8) } }
        .overlay(alignment: .bottomLeading) { caption(at: date).padding(8) }
    }

    /// What the antenna is doing, and the way to stop it.
    private func turning(_ r: RotatorStatus) -> some View {
        func degrees(_ d: Double) -> String { "\(Int(d.rounded()) % 360)\u{00B0}" }
        return HStack(spacing: 8) {
            WorldCaption(title: r.target.map { "Turning to \(degrees($0))" } ?? "Turning", detail: r.heading.map { "Now \(degrees($0))" })
            Button { services.devices.stopRotator() } label: { Label("Stop", systemImage: "stop.fill") }
                .buttonStyle(.loggerBold(LoggerStyle.red)).help("Stop the antenna where it is").accessibilityLabel("Stop the antenna")
        }
    }

    @ViewBuilder private func caption(at date: Date) -> some View {
        if let mark = hovered ?? chosen {
            HStack(spacing: 8) {
                WorldCaption(title: mark.title, detail: [mark.detail, mark.isRough ? nil : way(to: mark.place)].compactMap(\.self).joined(separator: "  ·  "))
                if let row = chosen?.spot, chosen?.id == mark.id {
                    Button("Tune") { services.spots.pick(row) }.buttonStyle(.loggerBold()).help("Tunes the radio to \(row.call) and fills Log Entry")
                }
            }
        } else if let pointer {
            let sun = Propagation.solarElevation(latitude: pointer.latitude, longitude: pointer.longitude, at: date)
            WorldCaption(title: Maidenhead.grid(pointer),
                         detail: [way(to: pointer), sun > 0 ? "Day" : sun > -6 ? "Gray line" : "Night", canTurn ? "Click to turn the antenna" : nil].compactMap(\.self).joined(separator: "  ·  "))
                .allowsHitTesting(false)
        }
    }

    private func way(to place: Maidenhead.Point) -> String? {
        home.map { PathTo(from: $0, to: place) }.map { "\(Int($0.bearing.rounded()) % 360)°  ·  \($0.distanceText(miles: services.settings.current.station.useMiles))" }
    }

    private static func draw(_ m: MapMark, at p: CGPoint, _ context: inout GraphicsContext) {
        switch m.kind {
        case .heardMe: WorldMarks.dot(at: p, 3.5, .white, &context)
        case .spot: WorldMarks.dot(at: p, m.isNeeded ? 4.5 : 3, m.isNeeded ? LoggerStyle.blue : .white.opacity(0.8), &context)
        case .pota: context.draw(Text(Image(systemName: "tree.fill")).font(.system(size: 11)).foregroundStyle(.white), at: p)
        }
    }

    /// Each strike as a spark in a glow.
    private static func lightning(_ strikes: some Sequence<Maidenhead.Point>, _ color: Color, _ window: WorldWindow, _ context: inout GraphicsContext, _ size: CGSize) {
        var glow = Path(), spark = Path()
        let view = CGRect(origin: .zero, size: size).insetBy(dx: -8, dy: -8), r = max(1.3, window.scale(in: size) * 0.12)
        for s in strikes {
            let p = window.point(s, in: size)
            guard view.contains(p) else { continue }
            glow.addEllipse(in: CGRect(x: p.x - r * 2.8, y: p.y - r * 2.8, width: r * 5.6, height: r * 5.6))
            spark.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        context.fill(glow, with: .color(color.opacity(0.3)))
        context.fill(spark, with: .color(color))
    }
}

/// Each strike flashing at the moment it happened, a minute late.
private struct StrikeFlashes: View {
    let strikes: [LiveLightning.Strike]
    let window: WorldWindow
    private static let lasts: TimeInterval = 1.6

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15)) { time in
            Canvas { context, size in
                let end = time.date.addingTimeInterval(-LiveLightning.delay)
                for s in strikes.reversed() {
                    let age = end.timeIntervalSince(s.at) / Self.lasts
                    if age > 1 { break }
                    guard age >= 0 else { continue }
                    let p = window.point(s.place, in: size), r = 3 + 13 * age, core = 4.5 * (1 - age)
                    context.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(1 - age)), lineWidth: 1.5)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - core, y: p.y - core, width: 2 * core, height: 2 * core)), with: .color(.white))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
