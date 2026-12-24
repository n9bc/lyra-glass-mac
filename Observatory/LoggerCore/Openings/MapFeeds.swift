import Foundation

/// The world map's live layers from the web. None of the requests says anything about the operator.
struct MapFeeds: Sendable {
    let http: any HttpTransport

    /// NOAA nowCOAST's lightning over the last 15 minutes, as a see-through picture of the whole world. It
    /// covers the Americas, the Atlantic and the Pacific, from 25° S to 80° N, and is free to use.
    /// (Blitzortung, which SDRLogger+ reads, forbids programs to fetch its strikes.)
    static let lightningUrl = URL(string: "https://nowcoast.noaa.gov/geoserver/lightning_detection/wms?service=WMS&version=1.1.1"
        + "&request=GetMap&layers=ldn_lightning_strike_density&styles=&srs=EPSG:4326&bbox=-180,-90,180,90&width=2048&height=1024"
        + "&format=image/png&transparent=true")!
    /// EUMETSAT's lightning over Europe, Africa and the Middle East in the last 5 minutes, laid out the same way.
    static let europeLightningUrl = URL(string: "https://view.eumetsat.int/geoserver/wms?service=WMS&version=1.1.1"
        + "&request=GetMap&layers=mtg_fd:li_afa&styles=&srs=EPSG:4326&bbox=-180,-90,180,90&width=2048&height=1024"
        + "&format=image/png&transparent=true")!
    static let auroraUrl = URL(string: "https://services.swpc.noaa.gov/json/ovation_aurora_latest.json")!
    static let satellitesUrl = URL(string: "https://celestrak.org/NORAD/elements/gp.php?GROUP=amateur&FORMAT=tle")!

    struct Aurora: Equatable, Sendable {
        /// The chance of aurora in percent for each whole degree: longitude 0 to 359 across, latitude 90 down to -90.
        var chance: [UInt8]
        static let width = 360, height = 181
    }

    func lightning() async throws -> Data { try await picture(Self.lightningUrl, "NOAA's lightning map") }
    func europeLightning() async throws -> Data { try await picture(Self.europeLightningUrl, "EUMETSAT's lightning map") }

    private func picture(_ url: URL, _ name: String) async throws -> Data {
        let body = try await fetch(url, name)
        // The map services report their troubles as XML, with a success code.
        guard body.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { throw DxFeeds.Failure(errorDescription: "\(name) is not available now") }
        return body
    }

    func aurora() async throws -> Aurora {
        guard let a = Self.aurora(from: try await fetch(Self.auroraUrl, "NOAA's aurora forecast")) else {
            throw DxFeeds.Failure(errorDescription: "NOAA's aurora forecast could not be read")
        }
        return a
    }

    func satellites() async throws -> [SkyPlaces.Orbit] {
        let orbits = SkyPlaces.Orbit.parse(String(decoding: try await fetch(Self.satellitesUrl, "Celestrak's satellite list"), as: UTF8.self))
        guard !orbits.isEmpty else { throw DxFeeds.Failure(errorDescription: "Celestrak's satellite list could not be read") }
        return orbits
    }

    static func aurora(from data: Data) -> Aurora? {
        struct Wire: Decodable { var coordinates: [[Double]] }
        guard let cells = try? JSONDecoder().decode(Wire.self, from: data).coordinates, !cells.isEmpty else { return nil }
        var chance = [UInt8](repeating: 0, count: Aurora.width * Aurora.height)
        for c in cells where c.count >= 3 && (0..<360).contains(c[0]) && abs(c[1]) <= 90 {
            chance[(90 - Int(c[1])) * Aurora.width + Int(c[0])] = UInt8(min(100, max(0, c[2])))
        }
        return Aurora(chance: chance)
    }

    private func fetch(_ url: URL, _ name: String) async throws -> Data {
        let r: HttpResponse
        do { r = try await http.get(url) } catch { throw DxFeeds.Failure(errorDescription: "\(name) could not be reached") }
        guard r.isSuccess else { throw DxFeeds.Failure(errorDescription: "\(name) answered \(r.status)") }
        guard r.body.count <= 5_000_000 else { throw DxFeeds.Failure(errorDescription: "\(name) sent more than expected") }
        return r.body
    }
}
