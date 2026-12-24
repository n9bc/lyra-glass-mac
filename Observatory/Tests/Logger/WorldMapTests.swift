import CoreGraphics
import Foundation
import Testing
@testable import Observatory

@Suite("World window") struct WorldWindowTests {
    private let size = CGSize(width: 720, height: 360)
    private func near(_ a: Double, _ b: Double, _ slack: Double = 1e-6) -> Bool { abs(a - b) < slack }

    @Test func theWholeWorldFillsTheViewAndAPlaceComesBack() {
        let w = WorldWindow()
        #expect(w.point(.init(latitude: 0, longitude: 0), in: size) == CGPoint(x: 360, y: 180))
        #expect(w.point(.init(latitude: 90, longitude: -180), in: size) == .zero)
        #expect(w.worlds(in: size).first == CGRect(x: 0, y: 0, width: 720, height: 360))
        let p = w.place(at: CGPoint(x: 100, y: 50), in: size), back = w.point(p, in: size)
        #expect(near(back.x, 100) && near(back.y, 50))
    }

    @Test func itGoesRoundTheDateLine() {
        let w = WorldWindow(center: .init(latitude: 0, longitude: 170), zoom: 4)
        #expect(near(w.point(.init(latitude: 0, longitude: -175), in: size).x, 360 + 15 * 8))
        #expect(near(w.place(at: CGPoint(x: 480, y: 180), in: size).longitude, -175))
        #expect(WorldWindow.wrapped(190) == -170 && WorldWindow.wrapped(-190) == 170 && WorldWindow.wrapped(-180) == -180)
        #expect(WorldWindow(center: .init(latitude: 0, longitude: 170)).worlds(in: size).count == 2)
    }

    @Test func zoomingKeepsThePlaceUnderThePointer() {
        let p = CGPoint(x: 200, y: 120), w = WorldWindow(), before = w.place(at: p, in: size), after = w.zoomed(by: 5, at: p, in: size)
        #expect(near(after.place(at: p, in: size).latitude, before.latitude) && near(after.place(at: p, in: size).longitude, before.longitude))
        #expect(w.zoomed(by: 0.1, at: p, in: size) == w && w.zoomed(by: 1e6, at: p, in: size).zoom == WorldWindow.zooms(in: size).upperBound)
        // All the way in, a 6-character square is wide enough for its name, on a small map as on a big one.
        for small in [size, CGSize(width: 150, height: 90), CGSize(width: 3000, height: 1500)] {
            #expect(w.zoomed(by: 1e6, at: p, in: small).scale(in: small) / 12 >= 50)
        }
    }

    @Test func nothingPastThePolesShows() {
        #expect(WorldWindow().moved(by: CGSize(width: 0, height: 500), in: size).center.latitude == 0)
        let w = WorldWindow(zoom: 2).moved(by: CGSize(width: 0, height: 5000), in: size)
        #expect(w.center.latitude == 45 && near(w.place(at: .zero, in: size).latitude, 90))
        // A tall view shows part of the world, still without a gap.
        let tall = CGSize(width: 300, height: 600)
        #expect(near(WorldWindow().scale(in: tall) * 180, 600))
    }
}

@Suite("Sky places") struct SkyPlacesTests {
    static let elements = """
    ISS (ZARYA)             \r
    1 25544U 98067A   26355.96305320  .00003915  00000+0  76697-4 0  9995\r
    2 25544  51.6326  90.7088 0006854 153.8566 206.2770 15.49944934600860\r
    OSCAR 7 (AO-7)          \r
    1 07530U 74089B   26355.85242263 -.00000031  00000+0  94184-4 0  9990\r
    2 07530 101.9845  11.0102 0012411 132.6809  43.0448 12.53701124384035\r
    RS-44 & BREEZE-KM R/B   \r
    1 44909U 19096E   26355.55912918  .00000036  00000+0  93920-4 0  9997\r
    2 44909  82.5202 215.1923 0218404  66.3693 296.0171 12.79750944326311\r
    """

    /// Against satellite.js, a full SGP4, for the same elements.
    @Test(arguments: [("ISS (ZARYA)", 0, 13.79, 77.33), ("ISS (ZARYA)", 30, -42.01, 125.88), ("OSCAR 7 (AO-7)", 0, 10.27, 12.79),
                      ("OSCAR 7 (AO-7)", 72, 22.95, -174.46), ("RS-44 & BREEZE-KM R/B", 0, -57.84, 21.93),
                      ("RS-44 & BREEZE-KM R/B", 30, -61.71, -72.19)] as [(String, Double, Double, Double)])
    func satellitesAreWhereAFullModelPutsThem(name: String, hours: Double, latitude: Double, longitude: Double) throws {
        let orbit = try #require(SkyPlaces.Orbit.parse(Self.elements).first { $0.name == name })
        let p = orbit.place(at: UtcTime.make(2026, 12, 22, 6) + hours * 3600)
        let km = Maidenhead.distanceKm(from: p, to: .init(latitude: latitude, longitude: longitude))
        #expect(km < 100, "\(km) km off: under a pixel on a world map")
    }

    @Test func aDamagedElementSetIsLeftOut() {
        #expect(SkyPlaces.Orbit.parse(Self.elements).count == 3)
        #expect(SkyPlaces.Orbit.parse(Self.elements.replacingOccurrences(of: "51.6326", with: "51.6327")).count == 2)
        #expect(SkyPlaces.Orbit.parse("<html>busy</html>").isEmpty)
    }

    /// Meeus, Astronomical Algorithms, example 47.a: 12 April 1992, right ascension 134.688°, declination 13.768°.
    @Test func theMoonIsWhereMeeusPutsIt() {
        let date = UtcTime.make(1992, 4, 12), p = SkyPlaces.submoonPoint(date)
        let sidereal = (280.46061837 + 360.98564736629 * (date.timeIntervalSince1970 / 86400 - 10957.5)).truncatingRemainder(dividingBy: 360)
        #expect(abs(p.latitude - 13.768) < 0.5 && abs(WorldWindow.wrapped(p.longitude - (134.688 - sidereal))) < 0.5)
    }
}

@Suite("World map layers") @MainActor struct WorldMapLayerTests {
    private func model(_ http: any HttpTransport = FakeHttpTransport(status: 503, "")) -> (WorldMapModel, LoggerSettingsStore, UserDefaults) {
        let settings = LoggerSettingsStore(url: nil), defaults = UserDefaults(suiteName: "world-map-\(UUID().uuidString)")!
        return (WorldMapModel(http: http, settings: settings, defaults: defaults), settings, defaults)
    }

    @Test func layersThatSendTheCallWaitToBeSwitchedOn() {
        let (m, settings, defaults) = model()
        #expect(!m.isOn(.psk) && !m.isOn(.rbn) && m.isOn(.lightning) && m.isOn(.grayLine))
        m.toggle(.psk)
        #expect(m.isOn(.psk) && settings.current.rbn.pskReporter && !settings.current.rbn.enabled)
        m.toggle(.psk)
        #expect(!m.isOn(.psk) && settings.current.rbn.pskReporter, "hiding the layer leaves Who Hears Me alone")
        m.toggle(.aurora)
        #expect(WorldMapModel(http: FakeHttpTransport(""), settings: settings, defaults: defaults).isOn(.aurora), "remembered")
    }

    @Test func theAntennaShowsUntilItIsSwitchedOff() {
        let (_, settings, defaults) = model()
        // As saved before there was such a layer, with ones that are gone.
        defaults.set(["grayLine", "satellites", "photo"], forKey: "worldMapLayers")
        let m = WorldMapModel(http: FakeHttpTransport(""), settings: settings, defaults: defaults)
        #expect(m.layers == [.grayLine, .antenna])
        m.toggle(.antenna)
        #expect(!WorldMapModel(http: FakeHttpTransport(""), settings: settings, defaults: defaults).isOn(.antenna))
    }

    @Test func aClickTurnsTheShortWayButNotOnAMarkOrTheStation() throws {
        let size = CGSize(width: 800, height: 400), w = WorldWindow(center: .init(latitude: 0, longitude: -88)), home = Maidenhead.Point(latitude: 41.5, longitude: -88)
        let berlin = Maidenhead.Point(latitude: 52.5, longitude: 13.4), at = w.point(berlin, in: size)
        let h = try #require(WorldMapModel.heading(from: home, toClick: at, [], w, size))
        #expect(abs(h - Maidenhead.bearing(from: home, to: berlin)) < 0.01 && (40...50).contains(h))
        // Over the date line it is still the short way.
        let tokyo = try #require(WorldMapModel.heading(from: home, toClick: w.point(.init(latitude: 35.7, longitude: 139.7), in: size), [], w, size))
        #expect((315...330).contains(tokyo))
        let mark = MapMark(id: "x", kind: .spot, place: berlin, title: "", detail: "")
        #expect(WorldMapModel.heading(from: home, toClick: CGPoint(x: at.x + 5, y: at.y), [mark], w, size) == nil)
        #expect(WorldMapModel.heading(from: home, toClick: w.point(home, in: size), [], w, size) == nil)
    }

    @Test func aHeadingLeadsWhereItsBearingSays() {
        let home = Maidenhead.Point(latitude: 35, longitude: -97)
        for bearing in stride(from: 5.0, to: 360, by: 50) {
            for km in [300.0, 5000, 15000] {
                let p = Maidenhead.place(from: home, bearing: bearing, km: km)
                #expect(abs(Maidenhead.distanceKm(from: home, to: p) - km) < 0.5 && abs(Maidenhead.bearing(from: home, to: p) - bearing) < 0.01)
                #expect((-180...180).contains(p.longitude))
            }
        }
    }

    @Test func onlyLayersThatAreOnAskTheWeb() async throws {
        let png = try DxFeedTests.fixture("nowcoast-lightning.png")
        let http = FakeHttpTransport { _ in HttpResponse(status: 200, body: png) }
        let (m, _, _) = model(http)
        await m.refresh()
        await m.refresh()
        #expect(Set(http.requests.map(\.url)) == [MapFeeds.lightningUrl, MapFeeds.europeLightningUrl] && http.requests.count == 2, "each asked once in five minutes")
        #expect(!m.strikes.contains(where: LiveLightning.covers), "the satellites show those live")
        #expect(!m.strikes.isEmpty && m.strikes.allSatisfy { (-26...81).contains($0.latitude) })
        #expect(m.problems[.lightning] == nil)
    }

    @Test func aMapServiceErrorIsSaidAndNotDrawn() async {
        let (m, _, _) = model(FakeHttpTransport("<ServiceException>no</ServiceException>"))
        await m.refresh()
        #expect(m.strikes.isEmpty && m.problems[.lightning] == "NOAA's lightning map is not available now")
    }

    @Test func readsTheAuroraForecast() throws {
        let a = try #require(MapFeeds.aurora(from: Data(#"{"coordinates":[[0,90,4],[237,63,8],[359,-90,2],[400,0,9],[1]]}"#.utf8)))
        #expect(a.chance[0] == 4 && a.chance[27 * 360 + 237] == 8 && a.chance[180 * 360 + 359] == 2 && a.chance.reduce(0) { $0 + Int($1) } == 14)
        #expect(MapFeeds.aurora(from: Data("{}".utf8)) == nil && WorldMapModel.picture(of: a)?.width == 360)
    }

    @Test func spotsOfOneCountryShareAMarkLedByTheNeededOne() {
        func row(_ call: String, worked: Bool) -> SpotsModel.Row {
            var v = WorkedVerdict()
            v.entity = worked ? v.entity : .newDxcc
            return .init(call: call, frequencyHz: 14_025_000, mode: "CW", comment: "", band: "20m", verdict: v, workedHere: worked, hot: false)
        }
        let marks = WorldMapModel.marks(spots: [row("DL1ABC", worked: true), row("JA1XYZ", worked: true), row("DL2XYZ", worked: false)], cty: TestReference.data.cty)
        #expect(marks.map(\.title) == ["DL2XYZ", "JA1XYZ"] && marks.map(\.isNeeded) == [true, false])
        #expect(marks[0].detail.contains("1 more from Fed. Rep. of Germany"))
    }

    @Test func aPathOverTheDateLineIsCutNotDrawnAcrossTheMap() {
        let size = CGSize(width: 720, height: 360)
        let path = WorldMapModel.path(from: .init(latitude: 40, longitude: -100), to: .init(latitude: 36, longitude: 138), WorldWindow(), size)
        var moves = 0, last = CGPoint.zero, longest = 0.0
        path.forEach { e in
            switch e {
            case .move(let p): moves += 1; last = p
            case .line(let p): longest = max(longest, hypot(p.x - last.x, p.y - last.y)); last = p
            default: break
            }
        }
        #expect(moves == 2 && longest < 40)
    }

    @Test func theGrayLineIsWhereTheSunIsJustDown() async throws {
        let globe = try #require(EarthGlobe()), sun = Maidenhead.Point(latitude: 0, longitude: 0)
        let plain = try #require(globe.flat(sun: sun, grayLine: false, width: 720)), lined = try #require(globe.flat(sun: sun, grayLine: true, width: 720))
        #expect(plain.width == 720 && plain.height == 360)
        func red(_ i: CGImage, _ longitude: Double) -> Int {
            let d = i.dataProvider!.data! as Data
            return Int(d[180 * i.bytesPerRow + Int((longitude + 180) * 2) * 4])
        }
        #expect(red(lined, 93) > red(plain, 93) + 20 && red(lined, -93) > red(plain, -93) + 20)
        #expect(red(lined, 80) == red(plain, 80) && red(lined, 110) == red(plain, 110))
    }
}

@Suite("NASA's map tiles") struct EarthTileTests {
    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])

    @Test func theLevelIsAsFineAsTheScreen() {
        #expect(EarthTile.level(for: 0.5) == 1 && EarthTile.level(for: 0.0703) == 3 && EarthTile.level(for: 0.0001) == 7)
        #expect(EarthTile.degreesPerPixel(EarthTile.level(for: 0.02)) <= 0.022)
    }

    @Test func theTilesCoverTheRegionAndGoRoundPast180() {
        let whole = EarthRegion(west: -180, north: 90, width: 360, height: 180)
        #expect(whole.tiles(.day, level: 3).count == 50 && whole.tiles(.day, level: 5).count == 40 * 20)
        #expect(whole.tiles(.day, level: 3).allSatisfy { $0.shift == 0 })
        let fiji = EarthRegion(west: 175, north: 0, width: 20, height: 10).tiles(.day, level: 5)
        #expect(Set(fiji.map(\.tile.column)) == [39, 0, 1] && fiji.allSatisfy { $0.tile.column == 39 ? $0.shift == 0 : $0.shift == 360 })
        // Past the poles there is nothing to fetch.
        #expect(EarthRegion(west: 0, north: 120, width: 10, height: 40).tiles(.day, level: 4).allSatisfy { $0.tile.row == 0 })
        #expect(EarthTile(layer: .day, level: 5, row: 7, column: 11).url.absoluteString
            == "https://gibs.earthdata.nasa.gov/wmts/epsg4326/best/BlueMarble_ShadedRelief_Bathymetry/default/500m/5/7/11.jpeg")
    }

    @Test func aTileIsFetchedOnceAndABadAnswerIsNotKept() async throws {
        let folder = LoggerTest.temporaryFolder().appending(path: "Earth")
        let good = EarthTile(layer: .day, level: 3, row: 1, column: 2), bad = EarthTile(layer: .day, level: 3, row: 0, column: 0)
        let http = FakeHttpTransport { r in HttpResponse(status: 200, body: r.url == good.url ? Self.jpeg : Data("<html>".utf8)) }
        #expect(await EarthTileStore(http: http, folder: folder).tiles([good, bad]) == [good: Self.jpeg])
        // Another run finds it on disk.
        #expect(await EarthTileStore(http: http, folder: folder).tiles([good]) == [good: Self.jpeg])
        #expect(http.requests.count == 2)
    }

    @Test func theOldestTilesGoWhenThereAreTooMany() async throws {
        let folder = LoggerTest.temporaryFolder().appending(path: "Earth")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<10 {
            let f = folder.appending(path: "t-\(i).jpeg")
            try Data(count: 100).write(to: f)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i) * 1000)], ofItemAtPath: f.path)
        }
        _ = await EarthTileStore(http: FakeHttpTransport(""), folder: folder, limit: 600).tiles([])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == (6..<10).map { "t-\($0).jpeg" })
    }

    @Test func theCloseUpLiesWhereTheMapDoes() {
        let size = CGSize(width: 800, height: 400), w = WorldWindow(center: .init(latitude: 30, longitude: 175), zoom: 6)
        let r = w.region(in: size, margin: CGSize(width: 50, height: 20))
        #expect(w.rects(of: r, in: size).map { [$0.minX, $0.minY, $0.width, $0.height].map { $0.rounded() } } == [[-50, -20, 900, 440]])
        // Moved across 180°, it is still where it was drawn for.
        let moved = w.moved(by: CGSize(width: -200, height: 0), in: size)
        #expect(moved.center.longitude < 0 && moved.rects(of: r, in: size).map { $0.minX.rounded() } == [-250])
    }

    /// With no tiles at all, the bundled map stands in, in the same place and light.
    @Test func withoutTilesTheBundledMapIsDrawnInTheRightPlace() throws {
        let globe = try #require(EarthGlobe()), sun = Maidenhead.Point(latitude: 0, longitude: 0)
        let whole = try #require(globe.flat(sun: sun, grayLine: true, width: 720))
        let part = try #require(globe.closeUp(.init(west: -20, north: 50, width: 60, height: 60), width: 120, height: 120, level: 2, tiles: [:], sun: sun, grayLine: true))
        func rgb(_ i: CGImage, _ x: Int, _ y: Int) -> [Int] {
            let d = i.dataProvider!.data! as Data
            return (0..<3).map { Int(d[y * i.bytesPerRow + x * 4 + $0]) }
        }
        // The Sahara and the Atlantic, at 2 pixels a degree in both.
        for (longitude, latitude) in [(10, 25), (-15, 5), (25, 0)] {
            let a = rgb(whole, (longitude + 180) * 2, (90 - latitude) * 2), b = rgb(part, (longitude + 20) * 2, (50 - latitude) * 2)
            #expect(zip(a, b).allSatisfy { abs($0 - $1) < 30 }, "\(longitude) \(latitude): \(a) \(b)")
        }
    }
}
