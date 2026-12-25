import Foundation
import Testing
@testable import Observatory

@Suite("Live lightning") @MainActor struct LiveLightningTests {
    /// A file with one header, one link and one contiguous array for each variable, as HDF5 lays them out.
    private static func file(lat: [Float], lon: [Float]) -> Data {
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        var out: [UInt8] = [0x89, 0x48, 0x44, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]
        for (name, values) in [("flash_lat", lat), ("flash_lon", lon)] {
            let data = out.count
            out += values.flatMap { le(Int($0.bitPattern), 4) }
            let header = out.count
            func message(_ type: Int, _ body: [UInt8]) -> [UInt8] { le(type, 1) + le(body.count, 2) + [0] + body }
            let messages = message(1, [2, 1, 0, 1] + le(values.count, 8)) + message(3, [0x11, 0x20, 0x1F, 0] + le(4, 4))
                + message(8, [3, 1] + le(data, 8) + le(values.count * 4, 8))
            out += Array("OHDR".utf8) + [2, 1] + le(messages.count, 2) + messages + le(0, 4)
            // The name alone comes first, as an attribute's text does in the real files.
            out += [UInt8(name.utf8.count)] + name.utf8 + le(3, 8)
            out += [UInt8(name.utf8.count)] + name.utf8 + le(header, 8)
        }
        return Data(out)
    }
    private static let key = "GLM-L2-LCFA/2026/356/14/OR_GLM-L2-LCFA_G19_s20263561418400_e20263561419000_c20263561419015.nc"

    @Test func readsTheFlashesAndSkipsMissingOnes() {
        let p = LightningFile.flashes(in: Self.file(lat: [10.5, -999, -30], lon: [-60.25, -999, -55]))
        #expect(p?.map(\.latitude) == [10.5, -30] && p?.map(\.longitude) == [-60.25, -55])
        #expect(LightningFile.flashes(in: Self.file(lat: [], lon: [])) == [])
    }

    @Test func everyByteOfAValueCounts() {
        // Four different bytes each, so that no two can change places unseen.
        let lat = Float(bitPattern: 0x4227_8233), lon = Float(bitPattern: 0xC2AF_41F6)
        let p = LightningFile.flashes(in: Self.file(lat: [lat], lon: [lon]))
        #expect(p?.map(\.latitude) == [Double(lat)] && p?.map(\.longitude) == [Double(lon)])
    }

    @Test func aDamagedFileIsRefusedAndNeverCrashes() {
        let good = Self.file(lat: [10.5, 20], lon: [-60.25, -70])
        #expect(LightningFile.flashes(in: Data("<html>busy</html>".utf8)) == nil && LightningFile.flashes(in: Data()) == nil)
        for n in 0..<good.count { _ = LightningFile.flashes(in: good.prefix(n)) }
        for i in 8..<good.count { for v in [UInt8(0), 0x7F, 0xFF] { var bad = good; bad[i] = v; _ = LightningFile.flashes(in: bad) } }
        #expect(LightningFile.flashes(in: good.prefix(good.count - 9)) == nil)
    }

    @Test func knowsAFilesTimeAndTakesOnlyNoaasNames() {
        #expect(LiveLightning.start(of: Self.key) == UtcTime.make(2026, 12, 22, 14, 18, 40))
        #expect(LiveLightning.keys(in: "<Key>\(Self.key)</Key><Key>GLM-L2-LCFA/../../x.nc</Key><Key>http://a/b.nc</Key>") == [Self.key])
        #expect(LiveLightning.listUrl("noaa-goes19", hour: UtcTime.make(2026, 1, 9, 3), after: nil).absoluteString
            == "https://noaa-goes19.s3.amazonaws.com/?list-type=2&prefix=GLM-L2-LCFA/2026/009/03/")
    }

    @Test func aFileIsReadOnceAndItsStrikesSpreadOverIts20Seconds() async throws {
        let body = Self.file(lat: [10, 20], lon: [-60, -70]), key = Self.key
        let http = FakeHttpTransport { r in
            HttpResponse(status: 200, body: r.url!.query() == nil ? body : Data((r.url!.host()!.contains("19") ? "<Key>\(key)</Key>" : "").utf8))
        }
        let feed = LiveLightning(http: http) { UtcTime.make(2026, 12, 22, 14, 19, 20) }
        let strikes = try await feed.new(), start = UtcTime.make(2026, 12, 22, 14, 18, 40)
        #expect(strikes.map(\.at) == [start + 5, start + 15] && strikes.map(\.place.latitude) == [10, 20])
        #expect(try await feed.new().isEmpty, "nothing new")
        #expect(http.requests.filter { $0.url!.query() == nil }.count == 1)
    }

    @Test func saysWhenTheSatellitesCannotBeReached() async {
        await #expect(throws: DxFeeds.Failure.self) { try await LiveLightning(http: FakeHttpTransport(status: 503, "")).new() }
    }

    @Test func theWheelZoomsInAndOutAroundThePointer() {
        let size = CGSize(width: 400, height: 200), at = CGPoint(x: 300, y: 60), w = WorldWindow(zoom: 3), place = w.place(at: at, in: size)
        let closer = w.zoomed(by: WorldWindow.wheelFactor(8), at: at, in: size), now = closer.place(at: at, in: size)
        #expect(closer.zoom > 3 && WorldWindow.wheelFactor(-8) < 1 && WorldWindow.wheelFactor(5000) < 1.7)
        #expect(abs(now.latitude - place.latitude) < 0.001 && abs(now.longitude - place.longitude) < 0.001)
    }
}
