import SwiftUI

/// A flat photo of the world to move and zoom, with the caller's drawing over it. It never turns a rotor or
/// tunes the radio: what a click means is the caller's to say.
struct WorldSurface: View {
    @Binding var window: WorldWindow
    let picture: CGImage?
    /// Where the button with the house goes back to.
    let home: Maidenhead.Point?
    /// Where the photo close up comes from. Without it there is only `picture`.
    var close: CloseUp?
    /// How far the photo is darkened, for drawings that need a quiet ground.
    var dim = 0.0
    let draw: (inout GraphicsContext, CGSize) -> Void
    var hovered: (CGPoint?, CGSize) -> Void = { _, _ in }
    var clicked: (CGPoint, CGSize) -> Void = { _, _ in }

    struct CloseUp {
        let tiles: EarthTileStore
        /// Lit by the sun as it is then. Nil is day everywhere.
        var sunAt: Date?
        var grayLine = false
    }

    /// The part on show, as sharp as the screen, over `picture`.
    @State private var sharp: EarthCloseUp?
    @Environment(\.displayScale) private var displayScale

    private struct Wanted: Equatable { let window: WorldWindow, size: CGSize, scale: Double, minute: Int?, grayLine: Bool }

    /// The window as a drag or pinch found it.
    @State private var held: WorldWindow?
    /// Where the pointer is, for the wheel to zoom at. Not state: nothing is drawn from it.
    @State private var pointer = Pointer()
    private final class Pointer { var at: CGPoint? }

    var body: some View {
        GeometryReader { g in
            let size = g.size
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: "#0B1A33")))
                if let picture {
                    let image = Image(decorative: picture, scale: 1)
                    // A hair wider, so that no line shows where two copies meet.
                    for world in window.worlds(in: size) { context.draw(image, in: world.insetBy(dx: -0.25, dy: 0)) }
                }
                if let sharp {
                    let image = Image(decorative: sharp.image, scale: 1)
                    for r in window.rects(of: sharp.region, in: size) { context.draw(image, in: r) }
                }
                if dim > 0 { context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(dim))) }
                draw(&context, size)
            }
            .contentShape(Rectangle())
            // One gesture for both, so that a drag can never count as a click too: a click may turn an antenna.
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard held != nil || hypot(v.translation.width, v.translation.height) >= 3 else { return }
                    let start = held ?? window
                    held = start
                    window = start.moved(by: v.translation, in: size)
                }
                .onEnded { v in
                    if held == nil { clicked(v.location, size) }
                    held = nil
                })
            .simultaneousGesture(MagnifyGesture()
                .onChanged { v in
                    let start = held ?? window
                    held = start
                    window = start.zoomed(by: v.magnification, at: v.startLocation, in: size)
                }
                .onEnded { _ in held = nil })
            .onContinuousHover { phase in
                if case .active(let p) = phase { pointer.at = p } else { pointer.at = nil }
                hovered(pointer.at, size)
            }
            .overlay {
                ScrollWheelCapture { dy in
                    window = window.zoomed(by: WorldWindow.wheelFactor(dy), at: pointer.at ?? CGPoint(x: size.width / 2, y: size.height / 2), in: size)
                }
            }
            .overlay(alignment: .topTrailing) {
                VStack(spacing: 5) {
                    button("plus", "Zoom in") { zoom(1.6, size) }
                    button("minus", "Zoom out") { zoom(1 / 1.6, size) }
                    button("house.fill", "The whole world, with your station in the middle") {
                        withAnimation(.snappy) { window = WorldWindow(center: .init(latitude: 0, longitude: home?.longitude ?? 0)).kept(in: size) }
                    }
                }
                .padding(8)
            }
            .onChange(of: size) { window = window.zoomed(by: 1, at: CGPoint(x: size.width / 2, y: size.height / 2), in: size) }
            .task(id: Wanted(window: window, size: size, scale: displayScale, minute: close?.sunAt.map { Int($0.timeIntervalSince1970 / 60) }, grayLine: close?.grayLine ?? false)) {
                guard let close, size.width > 1, size.height > 1 else { return }
                // Not at every step of a drag or a turn of the wheel.
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                let new = await EarthPictures.shared.closeUp(window, size: size, scale: displayScale, sunAt: close.sunAt, grayLine: close.grayLine, from: close.tiles)
                if !Task.isCancelled, let new { sharp = new }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func zoom(_ factor: Double, _ size: CGSize) {
        window = window.zoomed(by: factor, at: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
    }

    private func button(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).frame(width: 26, height: 26)
                .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

/// The words over a map: white on a dark strip, readable on day and night alike.
struct WorldCaption: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: title).font(LoggerStyle.text(12.5, .heavy))
            if let detail { Text(verbatim: detail).font(LoggerStyle.text(11, .semibold)).opacity(0.85) }
        }
        .monospacedDigit().lineLimit(2).foregroundStyle(.white)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A colour of the grid squares and what it means.
struct GridKey: View {
    let name: String, color: Color
    init(_ name: String, _ color: Color) { (self.name, self.color) = (name, color) }

    var body: some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 14, height: 10); Text(verbatim: name) }
    }
}

/// Drawing grid squares, for the Grid Tracker and the map's grid layer.
enum GridDrawing {
    /// Green Bay Packers green and gold. The team's green, #203731, is as dark as the night side, so this is a brighter
    /// one of the same hue. The gold is much the lighter, for the colour-blind.
    static let confirmed = Color(hex: "#1F9468"), worked = Color(hex: "#FFB612")

    /// A square's rectangle, 2 degrees by 1.
    static func rect(_ square: String, _ window: WorldWindow, _ size: CGSize) -> CGRect? {
        guard let c = Maidenhead.center(of: square) else { return nil }
        let p = window.point(c, in: size), s = window.scale(in: size)
        let r = CGRect(x: p.x - s, y: p.y - s / 2, width: 2 * s, height: s)
        return r.intersects(CGRect(origin: .zero, size: size)) ? r : nil
    }

    @MainActor static func fill(_ squares: some Sequence<String>, _ color: Color, _ window: WorldWindow, _ context: inout GraphicsContext, _ size: CGSize) {
        var path = Path()
        // From far away a square is under a pixel wide: it is drawn big enough to see.
        for s in squares { if let r = rect(s, window, size) { path.addRect(r.insetBy(dx: min(0, (r.width - 3) / 2), dy: min(0, (r.height - 3) / 2))) } }
        // Close up the squares cover the map, so it and their names show through, and an edge keeps them clear.
        let width = window.scale(in: size) * 2, close = width >= 14
        // One square can fill the view, so its colour thins out as it grows.
        context.fill(path, with: .color(color.opacity(close ? max(0.18, 0.62 * min(1, 120 / width)) : 0.95)))
        // A black outline sets each square off. Thinner from far away, where the squares are hardly wider than it is.
        if width >= 3 { ink(path, min(0.95, max(0.45, width / 24)), close ? 1.2 : 0.5, &context) }
    }

    /// Black, with a little light behind it so that it still shows over the deep sea and the night.
    private static func ink(_ path: Path, _ strength: Double, _ width: CGFloat, _ context: inout GraphicsContext) {
        context.stroke(path, with: .color(.white.opacity(0.16 * strength)), lineWidth: width + 1.6)
        context.stroke(path, with: .color(.black.opacity(strength)), lineWidth: width)
    }

    /// The names of these squares alone, for a map without the grid's lines.
    @MainActor static func names(of squares: some Sequence<String>, _ window: WorldWindow, _ context: inout GraphicsContext, _ size: CGSize) {
        let width = window.scale(in: size) * 2
        guard width >= 36 else { return }
        let font = Font.system(size: min(15, max(10, width * 0.28)), weight: .semibold, design: .rounded)
        for s in squares { if let r = rect(s, window, size) { name(s, font, 0.85, at: CGPoint(x: r.midX, y: r.midY), &context) } }
    }

    private static func name(_ name: String, _ font: Font, _ strength: Double, at p: CGPoint, _ context: inout GraphicsContext) {
        let text = Text(verbatim: name).font(font)
        // Dark behind light, to read over snow and night alike.
        context.draw(text.foregroundStyle(.black.opacity(0.7 * strength)), at: CGPoint(x: p.x + 0.8, y: p.y + 0.8))
        context.draw(text.foregroundStyle(.white.opacity(strength)), at: p)
    }

    /// The lines between fields ("FN"), then squares ("FN31"), then the squares in those ("FN31pr") as each gets
    /// big enough, with their names.
    static func lines(_ window: WorldWindow, _ context: inout GraphicsContext, _ size: CGSize) {
        let s = window.scale(in: size), close = s * 2 >= 14
        func line(_ step: (Double, Double), _ opacity: Double) {
            let from = window.place(at: .zero, in: size)
            var path = Path()
            let west = window.center.longitude - size.width / 2 / s
            var lon = (west / step.0).rounded(.up) * step.0
            while (lon - west) * s < size.width {
                let x = (lon - west) * s
                path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                lon += step.0
            }
            var lat = (from.latitude / step.1).rounded(.down) * step.1
            while size.height / 2 - (lat - window.center.latitude) * s < size.height {
                let y = size.height / 2 - (lat - window.center.latitude) * s
                path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                lat -= step.1
            }
            ink(path, opacity, 0.8, &context)
        }
        let small = (1 / 12.0, 1 / 24.0), closest = s * small.0 >= 12
        if closest { line(small, 0.45) }
        if close { line((2, 1), closest ? 0.95 : 0.6) }
        line((20, 10), close ? 0.95 : 0.75)
        if s * small.0 >= 38 {
            names(step: small, 6, window, &context, size)
        } else if s * 2 >= 36 {
            names(step: (2, 1), 4, window, &context, size)
        } else if s * 20 >= 20 {
            names(step: (20, 10), 2, window, &context, size)
        }
    }

    private static func names(step: (Double, Double), _ letters: Int, _ window: WorldWindow, _ context: inout GraphicsContext, _ size: CGSize) {
        let s = window.scale(in: size)
        // As big as fits, between readable and loud.
        let font = Font.system(size: min(15, max(10, step.0 * s * 0.28)), weight: .semibold, design: .rounded)
        // Quieter from far away, where they are close together and the map is what matters.
        let strength = step.0 * s >= 45 ? 0.85 : 0.5
        let west = window.center.longitude - size.width / 2 / s, north = window.center.latitude + size.height / 2 / s
        var lon = (west / step.0).rounded(.down) * step.0 + step.0 / 2
        while (lon - west) * s < size.width + step.0 * s {
            var lat = (north / step.1).rounded(.up) * step.1 - step.1 / 2
            while (north - lat) * s < size.height + step.1 * s {
                if abs(lat) < 90 {
                    let square = String(Maidenhead.grid(.init(latitude: lat, longitude: WorldWindow.wrapped(lon))).prefix(letters))
                    name(square, font, strength, at: CGPoint(x: (lon - west) * s, y: (north - lat) * s), &context)
                }
                lat -= step.1
            }
            lon += step.0
        }
    }
}
