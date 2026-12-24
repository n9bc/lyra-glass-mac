import Foundation

/// NASA's photo of the world in tiles, 500 m to a pixel at its sharpest: the same Blue Marble and city
/// lights as the bundled pictures. They come from NASA's Global Imagery Browse Services, free to use.
struct EarthTile: Hashable, Sendable {
    enum Layer: String, Sendable {
        case day = "BlueMarble_ShadedRelief_Bathymetry", night = "VIIRS_CityLights_2012"
    }

    var layer: Layer, level: Int, row: Int, column: Int

    /// Pixels along each side.
    static let side = 512
    /// Level 0 is left out: at level 1 the world is already only 1,280 pixels wide.
    static let levels = 1...7

    static func degreesPerPixel(_ level: Int) -> Double { 0.5625 / Double(1 << level) }
    static func degrees(_ level: Int) -> Double { degreesPerPixel(level) * Double(side) }

    /// The coarsest level that is still as fine as asked, give or take what no eye would see.
    static func level(for degreesPerPixel: Double) -> Int {
        levels.first { Self.degreesPerPixel($0) <= degreesPerPixel * 1.1 } ?? levels.upperBound
    }

    var url: URL {
        URL(string: "https://gibs.earthdata.nasa.gov/wmts/epsg4326/best/\(layer.rawValue)/default/500m/\(level)/\(row)/\(column).jpeg")!
    }

    var west: Double { Double(column) * Self.degrees(level) - 180 }
    var north: Double { 90 - Double(row) * Self.degrees(level) }
}

/// A part of the flat world, in degrees. It may reach past 180°, where the map goes on round.
struct EarthRegion: Equatable, Sendable {
    var west: Double, north: Double, width: Double, height: Double
    var south: Double { north - height }
    var east: Double { west + width }

    /// The tiles that show in it, each with how many degrees east of its own place this copy of it lies.
    func tiles(_ layer: EarthTile.Layer, level: Int) -> [(tile: EarthTile, shift: Double)] {
        let d = EarthTile.degrees(level)
        let top = max(0, Int(((90 - min(90, north)) / d).rounded(.down)))
        let bottom = Int(((90 - max(-90, south)) / d).rounded(.up)) - 1
        guard top <= bottom, width > 0 else { return [] }
        let columns = Int((360 / d).rounded(.up))
        var found: [(EarthTile, Double)] = []
        for copy in Int(((west - 180) / 360).rounded(.down))...Int(((east + 180) / 360).rounded(.up)) {
            let shift = Double(copy) * 360
            for column in 0..<columns {
                // The coarse levels' last column reaches past 180°, where there is nothing on it.
                let left = Double(column) * d - 180 + shift, right = min(left + d, 180 + shift)
                guard right > west, left < east else { continue }
                for row in top...bottom { found.append((EarthTile(layer: layer, level: level, row: row, column: column), shift)) }
            }
        }
        return found
    }
}

/// Fetches tiles, and keeps them on disk so that a place once seen is there at once, and without the web.
actor EarthTileStore {
    private let http: any HttpTransport
    private let folder: URL?
    private let limit: Int
    private var memory: [EarthTile: Data] = [:]
    private var tidied = false

    /// `limit` is how much disk the tiles may take, in bytes. Without a folder they are kept in memory only.
    init(http: any HttpTransport, folder: URL?, limit: Int = 300_000_000) {
        (self.http, self.folder, self.limit) = (http, folder, limit)
    }

    /// The tiles as JPEG. One that cannot be had is left out: the bundled picture stands in for it.
    func tiles(_ wanted: Set<EarthTile>) async -> [EarthTile: Data] {
        tidy()
        var found: [EarthTile: Data] = [:], missing: [EarthTile] = []
        for t in wanted {
            if let d = memory[t] ?? file(t).flatMap({ try? Data(contentsOf: $0) }) { found[t] = d } else { missing.append(t) }
        }
        await withTaskGroup(of: (EarthTile, Data?).self) { group in
            var waiting = missing.makeIterator()
            func next() {
                guard !Task.isCancelled, let t = waiting.next() else { return }
                group.addTask { [http] in (t, await Self.fetch(t, http)) }
            }
            // A few at a time, to go easy on NASA.
            for _ in 0..<6 { next() }
            while let (tile, data) = await group.next() {
                if let data { found[tile] = data; save(tile, data) }
                next()
            }
        }
        if memory.count > 300 { memory = [:] }
        memory.merge(found) { $1 }
        return found
    }

    private static func fetch(_ tile: EarthTile, _ http: any HttpTransport) async -> Data? {
        var request = URLRequest(url: tile.url)
        request.timeoutInterval = 15
        guard let r = try? await http.send(request), r.isSuccess, r.body.count <= 2_000_000, r.body.starts(with: [0xFF, 0xD8]) else { return nil }
        return r.body
    }

    private func file(_ t: EarthTile) -> URL? { folder?.appending(path: "\(t.layer.rawValue)-\(t.level)-\(t.row)-\(t.column).jpeg") }

    private func save(_ tile: EarthTile, _ data: Data) {
        guard let folder, let file = file(tile) else { return }
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // They can always be fetched again.
            var values = URLResourceValues(), at = folder
            values.isExcludedFromBackup = true
            try? at.setResourceValues(values)
        }
        try? data.write(to: file, options: .atomic)
    }

    /// Once a run: when the tiles take too much disk, the oldest go until two thirds of it is left.
    private func tidy() {
        guard !tidied, let folder else { return }
        tidied = true
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.pathExtension == "jpeg" }
            .compactMap { u in (try? u.resourceValues(forKeys: keys)).map { (url: u, size: $0.fileSize ?? 0, at: $0.contentModificationDate ?? .distantPast) } }
        var total = all.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for f in all.sorted(by: { $0.at < $1.at }) where total > limit / 3 * 2 {
            try? FileManager.default.removeItem(at: f.url)
            total -= f.size
        }
    }
}
