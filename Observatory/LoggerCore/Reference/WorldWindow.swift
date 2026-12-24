import Foundation

/// The part of a flat world map that is on show. Longitude runs across and latitude down, both to the same
/// scale, and the map goes round and round sideways.
struct WorldWindow: Equatable, Sendable {
    /// Close enough for the 6-character squares to carry their names, however small the map is.
    static func zooms(in size: CGSize) -> ClosedRange<Double> { 1...max(24, 640 / WorldWindow().scale(in: size)) }
    var center = Maidenhead.Point(latitude: 0, longitude: 0)
    /// 1 is the world just covering the view.
    var zoom = 1.0

    /// Points for each degree.
    func scale(in size: CGSize) -> Double { max(size.width / 360, size.height / 180, 0.01) * zoom }

    /// Where a place is seen, on the copy of the world nearest the middle.
    func point(_ p: Maidenhead.Point, in size: CGSize) -> CGPoint {
        let s = scale(in: size)
        return CGPoint(x: size.width / 2 + Self.wrapped(p.longitude - center.longitude) * s, y: size.height / 2 - (p.latitude - center.latitude) * s)
    }

    func place(at p: CGPoint, in size: CGSize) -> Maidenhead.Point {
        let s = scale(in: size)
        return .init(latitude: min(90, max(-90, center.latitude - (p.y - size.height / 2) / s)),
                     longitude: Self.wrapped(center.longitude + (p.x - size.width / 2) / s))
    }

    func moved(by d: CGSize, in size: CGSize) -> WorldWindow {
        let s = scale(in: size)
        var w = self
        w.center = .init(latitude: center.latitude + d.height / s, longitude: Self.wrapped(center.longitude - d.width / s))
        return w.kept(in: size)
    }

    /// Zooms so that the place under `point` stays there.
    func zoomed(by factor: Double, at point: CGPoint, in size: CGSize) -> WorldWindow {
        let held = place(at: point, in: size)
        var w = self
        w.zoom = min(Self.zooms(in: size).upperBound, max(1, zoom * factor))
        let s = w.scale(in: size)
        w.center = .init(latitude: held.latitude + (point.y - size.height / 2) / s, longitude: Self.wrapped(held.longitude - (point.x - size.width / 2) / s))
        return w.kept(in: size)
    }

    /// How much a turn of the wheel zooms: up is in, and one event never jumps far.
    static func wheelFactor(_ points: Double) -> Double { exp(min(0.5, max(-0.5, points * 0.02))) }

    /// Moved so that nothing past the poles shows.
    func kept(in size: CGSize) -> WorldWindow {
        let reach = max(0, 90 - size.height / 2 / scale(in: size))
        var w = self
        w.center.latitude = min(reach, max(-reach, center.latitude))
        return w
    }

    /// The copies of the whole world that show, left to right.
    func worlds(in size: CGSize) -> [CGRect] {
        let s = scale(in: size), width = 360 * s
        let left = size.width / 2 - (center.longitude + 180) * s, top = size.height / 2 - (90 - center.latitude) * s
        return (-1...1).map { CGRect(x: left + Double($0) * width, y: top, width: width, height: 180 * s) }
            .filter { $0.maxX > 0 && $0.minX < size.width }
    }

    /// What is on show and `margin` points around it.
    func region(in size: CGSize, margin: CGSize = .zero) -> EarthRegion {
        let s = scale(in: size)
        return EarthRegion(west: center.longitude - (size.width / 2 + margin.width) / s, north: center.latitude + (size.height / 2 + margin.height) / s,
                           width: (size.width + 2 * margin.width) / s, height: (size.height + 2 * margin.height) / s)
    }

    /// Where a part of the world shows: more than once when the map goes round.
    func rects(of r: EarthRegion, in size: CGSize) -> [CGRect] {
        let s = scale(in: size)
        return (-2...2).map { copy in
            CGRect(x: size.width / 2 + (r.west + Double(copy) * 360 - center.longitude) * s, y: size.height / 2 - (r.north - center.latitude) * s,
                   width: r.width * s, height: r.height * s)
        }.filter { $0.intersects(CGRect(origin: .zero, size: size)) }
    }

    /// A longitude, or a difference of two, as -180 up to 180.
    static func wrapped(_ d: Double) -> Double {
        let r = (d + 180).truncatingRemainder(dividingBy: 360)
        return (r < 0 ? r + 360 : r) - 180
    }
}
