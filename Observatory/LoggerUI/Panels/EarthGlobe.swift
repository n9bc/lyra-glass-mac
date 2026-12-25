import CoreGraphics
import ImageIO
import SwiftUI

/// The Earth seen from far above one place, lit by the sun. Seen this way every great circle through that
/// place is a straight line, so a compass heading from the middle of the globe points at what is really there.
struct EarthGlobe: Sendable {
    private let day: Map, night: Map

    /// Nil when the maps are missing or cannot be read.
    init?(folder: URL = ReferenceData.bundledFolder) {
        guard let day = Map(folder.appending(path: "earth-day.jpg")), let night = Map(folder.appending(path: "earth-night.jpg")) else { return nil }
        (self.day, self.night) = (day, night)
    }

    /// The place under a point of the globe: x to the right and y up, both -1...1. Nil off the globe.
    static func place(x: Double, y: Double, over center: Maidenhead.Point) -> Maidenhead.Point? {
        guard x * x + y * y <= 1 else { return nil }
        let v = Frame(center).world(x, y, (1 - x * x - y * y).squareRoot())
        return .init(latitude: asin(min(1, max(-1, v.z))) * 180 / .pi, longitude: atan2(v.y, v.x) * 180 / .pi)
    }

    /// How far from the middle, 0...1, a place this many kilometres away is seen. Nil past the horizon.
    static func reach(km: Double) -> Double? {
        let angle = km / 6371
        return angle < .pi / 2 ? sin(angle) : nil
    }

    func image(side: Int, over center: Maidenhead.Point, sun: Maidenhead.Point) -> CGImage? {
        let frame = Frame(center), light = Frame.vector(sun), half = Double(side) / 2
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        pixels.withUnsafeMutableBufferPointer { out in
            // Each row writes only its own pixels.
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: side) { row in
                let y = (half - Double(row) - 0.5) / half
                for column in 0..<side {
                    let x = (Double(column) + 0.5 - half) / half, d = x * x + y * y
                    // A pixel past the edge is faded, so that the edge is smooth.
                    let cover = min(1, max(0, (1 - d.squareRoot()) * half + 0.5))
                    guard cover > 0 else { continue }
                    let z = max(0, 1 - d).squareRoot(), v = frame.world(x, y, z)
                    let u = (atan2(v.y, v.x) / .pi + 1) / 2, w = 0.5 - asin(min(1, max(-1, v.z))) / .pi
                    let color = shade(day.at(u, w), night.at(u, w), sun: v.x * light.x + v.y * light.y + v.z * light.z, toViewer: z)
                    let i = (row * side + column) * 4
                    out[i] = UInt8(min(255, max(0, color.x * cover))); out[i + 1] = UInt8(min(255, max(0, color.y * cover)))
                    out[i + 2] = UInt8(min(255, max(0, color.z * cover))); out[i + 3] = UInt8(255 * cover)
                }
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The whole world flat, longitude across from -180 and latitude down from the north pole, as sharp as the maps unless `width` says otherwise.
    /// Without a sun it is day everywhere. `grayLine` picks out the band where the sun is up to 6 degrees below the horizon.
    func flat(sun: Maidenhead.Point?, grayLine: Bool, width: Int? = nil) -> CGImage? {
        let w = width ?? day.width
        return flat(EarthRegion(west: -180, north: 90, width: 360, height: 180), width: w, height: w / 2, day: day, night: night, sun: sun, grayLine: grayLine)
    }

    /// A part of the flat world from NASA's tiles, which are all of one level. The bundled maps fill in for the missing ones.
    func closeUp(_ region: EarthRegion, width: Int, height: Int, level: Int, tiles: [EarthTile: Data], sun: Maidenhead.Point?, grayLine: Bool) -> CGImage? {
        guard let day = Map(region, .day, level: level, tiles: tiles, under: day) else { return nil }
        // Nothing of the night map shows when it is day everywhere.
        guard let night = sun == nil ? night : Map(region, .night, level: level, tiles: tiles, under: night) else { return nil }
        return flat(region, width: width, height: height, day: day, night: night, sun: sun, grayLine: grayLine)
    }

    private func flat(_ region: EarthRegion, width w: Int, height h: Int, day: Map, night: Map, sun: Maidenhead.Point?, grayLine: Bool) -> CGImage? {
        let light = sun.map(Frame.vector), low = sin(-6 * Double.pi / 180)
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        pixels.withUnsafeMutableBufferPointer { out in
            // Each row writes only its own pixels.
            nonisolated(unsafe) let out = out
            DispatchQueue.concurrentPerform(iterations: h) { row in
                let north = region.north - (Double(row) + 0.5) / Double(h) * region.height
                let latitude = north * .pi / 180, (up, across) = (sin(latitude), cos(latitude))
                for column in 0..<w {
                    let east = region.west + (Double(column) + 0.5) / Double(w) * region.width, longitude = east * .pi / 180
                    let height = light.map { (s: SIMD3<Double>) -> Double in across * (cos(longitude) * s.x + sin(longitude) * s.y) + up * s.z } ?? 0.55
                    var color = shade(day.at(longitude: east, latitude: north), night.at(longitude: east, latitude: north), sun: height, toViewer: 1, moonlight: 0.45)
                    if grayLine, light != nil {
                        // Strongest in the middle and nothing at its edges, like the light itself.
                        let into = sin(.pi * min(1, max(0, height / low)))
                        color += (SIMD3(255, 170, 100) - color) * (0.42 * into)
                    }
                    let i = (row * w + column) * 4
                    out[i] = UInt8(min(255, max(0, color.x))); out[i + 1] = UInt8(min(255, max(0, color.y))); out[i + 2] = UInt8(min(255, max(0, color.z)))
                }
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// `sun` is the sine of the sun's height: 0 at sunrise and sunset.
    /// `moonlight` is how much of the land shows at night: less on the flat map, where the edge of night must stand out.
    private func shade(_ day: SIMD3<Double>, _ night: SIMD3<Double>, sun: Double, toViewer z: Double, moonlight: Double = 1) -> SIMD3<Double> {
        // Full night from 6 degrees below the horizon, as in the grey line.
        let t = min(1, max(0, (sun + 0.105) / 0.21)), lit = t * t * (3 - 2 * t)
        let sunny = day * (0.85 + 0.75 * max(0, sun)) + SIMD3(6, 10, 16)
        // Moonlit land, and the city lights, which are the only parts of the night map with much red.
        // On the flat map the brightest are held back, or close up they would drown the grid squares and their names.
        let raw = max(0, night.x - 32), lights = moonlight < 1 ? raw * 0.75 / (1 + raw / 110) : raw
        let dark = (day * SIMD3(0.34, 0.40, 0.52) + SIMD3(6, 11, 24)) * moonlight + SIMD3(2.3, 1.85, 1.1) * lights
        let edge = 1 - z, haze = edge * edge * edge
        return (dark + (sunny - dark) * lit) * (0.55 + 0.45 * z) + SIMD3(70, 130, 215) * (haze * (0.35 + 0.65 * lit))
    }

    /// The directions right, up and toward the viewer over a place. In the world, z is north and x is 0° 0°.
    private struct Frame {
        let right: SIMD3<Double>, up: SIMD3<Double>, out: SIMD3<Double>

        init(_ p: Maidenhead.Point) {
            let r = Double.pi / 180, (lat, lon) = (p.latitude * r, p.longitude * r)
            right = SIMD3(-sin(lon), cos(lon), 0)
            up = SIMD3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat))
            out = Self.vector(p)
        }

        static func vector(_ p: Maidenhead.Point) -> SIMD3<Double> {
            let r = Double.pi / 180
            return SIMD3(cos(p.latitude * r) * cos(p.longitude * r), cos(p.latitude * r) * sin(p.longitude * r), sin(p.latitude * r))
        }

        func world(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> { right * x + up * y + out * z }
    }

    /// A picture of the world or a part of it, longitude across and latitude down.
    private struct Map: Sendable {
        let width: Int, height: Int, pixels: [UInt8]
        let region: EarthRegion
        /// The whole world as it was read, to draw under tiles.
        let image: CGImage?

        init?(_ url: URL) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let (w, h) = (image.width, image.height)
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes in
                guard let c = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard drawn else { return nil }
            (width, height, self.pixels) = (w, h, pixels)
            region = EarthRegion(west: -180, north: 90, width: 360, height: 180)
            self.image = image
        }

        /// The tiles laid pixel for pixel, so that no seam shows, over the whole-world map where one is missing.
        init?(_ wanted: EarthRegion, _ layer: EarthTile.Layer, level: Int, tiles: [EarthTile: Data], under world: Map) {
            let d = EarthTile.degreesPerPixel(level)
            // Out to whole pixels of the tiles, with one to spare on each side for blending.
            let left = Int((wanted.west / d).rounded(.down)) - 1, right = Int((wanted.east / d).rounded(.up)) + 1
            let top = min(Int((90 / d).rounded()), Int((wanted.north / d).rounded(.up)) + 1), bottom = max(-Int((90 / d).rounded()), Int((wanted.south / d).rounded(.down)) - 1)
            let (w, h) = (right - left, top - bottom)
            guard w > 0, h > 0, w * h <= 100_000_000, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let region = EarthRegion(west: Double(left) * d, north: Double(top) * d, width: Double(w) * d, height: Double(h) * d)
            let placed = region.tiles(layer, level: level).map { p in
                (p.tile, p.shift, tiles[p.tile].flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            }
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes in
                guard let c = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                func rect(west: Double, north: Double, width: Double, height: Double) -> CGRect {
                    CGRect(x: ((west - region.west) / d).rounded(), y: ((north - height - region.south) / d).rounded(), width: (width / d).rounded(), height: (height / d).rounded())
                }
                if placed.contains(where: { $0.2 == nil }), let image = world.image {
                    c.interpolationQuality = .high
                    for shift in Set(placed.map(\.1)) { c.draw(image, in: rect(west: -180 + shift, north: 90, width: 360, height: 180)) }
                }
                c.interpolationQuality = .none
                for (tile, shift, image) in placed {
                    guard let image else { continue }
                    c.saveGState()
                    // The coarse levels' tiles reach past the edge of the world.
                    c.clip(to: rect(west: -180 + shift, north: 90, width: 360, height: 180))
                    c.draw(image, in: rect(west: tile.west + shift, north: tile.north, width: EarthTile.degrees(level), height: EarthTile.degrees(level)))
                    c.restoreGState()
                }
                return true
            }
            guard drawn else { return nil }
            (width, height, self.pixels, self.region, image) = (w, h, pixels, region, nil)
        }

        func at(longitude: Double, latitude: Double) -> SIMD3<Double> {
            at((longitude - region.west) / region.width, (region.north - latitude) / region.height)
        }

        /// The colour at a part of the way across and down, blended from the four nearest pixels.
        func at(_ u: Double, _ v: Double) -> SIMD3<Double> {
            let x = u * Double(width) - 0.5, y = min(Double(height - 1), max(0, v * Double(height) - 0.5))
            let (x0, y0) = (Int(x.rounded(.down)), Int(y)), (fx, fy) = (x - x.rounded(.down), y - Double(Int(y)))
            func pixel(_ x: Int, _ y: Int) -> SIMD3<Double> {
                let i = (min(y, height - 1) * width + (x + width) % width) * 4
                return SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
            }
            let top = pixel(x0, y0) * (1 - fx) + pixel(x0 + 1, y0) * fx, bottom = pixel(x0, y0 + 1) * (1 - fx) + pixel(x0 + 1, y0 + 1) * fx
            return top * (1 - fy) + bottom * fy
        }
    }
}

/// A sharp picture of a part of the flat world.
struct EarthCloseUp: Sendable {
    let image: CGImage
    let region: EarthRegion
}

/// Draws globes away from the main thread and keeps the last one, so a card being resized is never blank.
@MainActor @Observable
final class EarthPictures {
    static let shared = EarthPictures()
    private(set) var image: CGImage?
    @ObservationIgnored private var globe: Task<EarthGlobe?, Never>?
    @ObservationIgnored private var asked = 0

    /// The flat world as it is lit at `date`.
    func flat(at date: Date, daylight: Bool, grayLine: Bool) async -> CGImage? {
        let loading = globe ?? Task.detached { EarthGlobe() }
        globe = loading
        guard let earth = await loading.value else { return nil }
        let sun = Propagation.subsolarPoint(date)
        return await Task.detached { earth.flat(sun: daylight ? sun : nil, grayLine: grayLine) }.value
    }

    /// What `window` shows and a little around it, one pixel for each of the screen's.
    func closeUp(_ window: WorldWindow, size: CGSize, scale: Double, sunAt date: Date?, grayLine: Bool, from store: EarthTileStore) async -> EarthCloseUp? {
        // Whole pixels of margin, so that the picture's pixels fall on the screen's.
        let margin = CGSize(width: (size.width * 0.12 * scale).rounded() / scale, height: (size.height * 0.12 * scale).rounded() / scale)
        let region = window.region(in: size, margin: margin)
        let (w, h) = (Int(((size.width + 2 * margin.width) * scale).rounded()), Int(((size.height + 2 * margin.height) * scale).rounded()))
        let level = EarthTile.level(for: region.width / Double(w))
        let wanted = region.tiles(.day, level: level) + (date == nil ? [] : region.tiles(.night, level: level))
        let tiles = await store.tiles(Set(wanted.map(\.tile)))
        let loading = globe ?? Task.detached { EarthGlobe() }
        globe = loading
        guard !Task.isCancelled, let earth = await loading.value else { return nil }
        let sun = date.map(Propagation.subsolarPoint)
        return await Task.detached {
            earth.closeUp(region, width: w, height: h, level: level, tiles: tiles, sun: sun, grayLine: grayLine).map { EarthCloseUp(image: $0, region: region) }
        }.value
    }

    func draw(side: Int, over center: Maidenhead.Point, at date: Date) async {
        asked += 1
        let turn = asked
        let loading = globe ?? Task.detached { EarthGlobe() }
        globe = loading
        let sun = Propagation.subsolarPoint(date)
        guard let earth = await loading.value, turn == asked else { return }
        let picture = await Task.detached { earth.image(side: side, over: center, sun: sun) }.value
        if turn == asked, let picture { image = picture }
    }
}

/// The live globe over a place, with day and night as they are now.
struct EarthView: View {
    let center: Maidenhead.Point
    @State private var pictures = EarthPictures.shared
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { g in
            // In steps, so that resizing the card does not redraw it at every point.
            let side = min(1600, max(128, Int((min(g.size.width, g.size.height) * scale / 64).rounded(.up)) * 64))
            TimelineView(.everyMinute) { time in
                Group {
                    if let image = pictures.image { Image(decorative: image, scale: 1).resizable().interpolation(.high) } else { Circle().fill(Color(hex: "#0B1A33")) }
                }
                .task(id: Wanted(side: side, center: center, minute: Int(time.date.timeIntervalSince1970 / 60))) {
                    await pictures.draw(side: side, over: center, at: time.date)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private struct Wanted: Equatable { let side: Int, center: Maidenhead.Point, minute: Int }
}
