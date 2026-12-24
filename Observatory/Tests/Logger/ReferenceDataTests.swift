import Foundation
import Testing
@testable import Observatory

@Suite struct CallsignHelperTests {
    @Test(arguments: [
        ("W1AW", "W1AW", false, nil), (" w1aw/4 ", "W1AW", true, nil), ("W1AW/P", "W1AW", true, nil),
        ("F/HB9GUX", "HB9GUX", true, "F"), ("PA/DL1ABC/P", "DL1ABC", true, "PA"), ("DL1ABC/QRP", "DL1ABC", true, nil),
        ("W1AW/", "W1AW", true, nil), ("AB/CDE", "CDE", true, "AB"), ("/", "/", false, nil), ("", "", false, nil),
    ] as [(String, String, Bool, String?)])
    func partsOfACall(call: String, base: String, compound: Bool, place: String?) {
        #expect(CallsignHelper.baseCall(call) == base)
        #expect(CallsignHelper.isCompound(call) == compound)
        #expect(CallsignHelper.operatingPrefix(call) == place)
    }

    @Test(arguments: [
        ("F/HB9GUX", "HB9GUX operating from France"), ("QQ/HB9GUX", "HB9GUX portable (QQ/…)"),
        ("HB9GUX/P", "HB9GUX (portable)"), ("HB9GUX/MM", "HB9GUX (maritime mobile)"), ("W1AW/4", "W1AW (in call area 4)"),
        ("W1AW/QRPP", "W1AW (low power)"), ("W1AW/KH6", "W1AW (/KH6)"), ("W1AW", nil),
    ] as [(String, String?)])
    func describesACompoundCall(call: String, note: String?) {
        #expect(CallsignHelper.describeCompound(call) { TestReference.data.cty.lookup($0)?.name } == note)
    }

    /// Ported from WpxPrefixExtractorTests.
    @Test(arguments: [
        ("N8ABC", "N8"), ("3DA0XYZ", "3DA0"), ("K5P", "K5"), ("W1AW/P", "W1"), ("N8SDR/QRP", "N8"), ("VK9/N8SDR", "VK9"),
        ("N8SDR/VK9", "VK9"), ("F/ON4UN/P", "F0"), ("RAEM", "R0"), ("KH6ABC", "KH6"), ("kh6abc", "KH6"), ("", nil), ("   ", nil),
    ] as [(String, String?)])
    func wpxPrefix(call: String, prefix: String?) {
        #expect(WpxPrefix.extract(call) == prefix)
    }
}

/// Ported from UsStateResolverTests.
@Suite struct UsStateResolverTests {
    @Test(arguments: [
        ("OH", nil, "United States", "OH"), ("Ohio", nil, "United States", "OH"), (nil, "Columbus, OH", "United States", "OH"),
        (nil, "Albany, New York", "United States", "NY"), (nil, "TX", "Japan", nil), ("TX", nil, "Japan", nil),
        (nil, nil, "Alaska", "AK"), (nil, nil, "Hawaii", "HI"), (nil, "somewhere nice", "United States", nil),
        ("ZZ", nil, "United States", nil), ("OH", nil, nil, nil), ("oh", nil, "UNITED STATES", "OH"),
        (nil, "Charleston, West Virginia", "United States", "WV"), (nil, "Little Rock Arkansas", "United States", "AR"),
    ] as [(String?, String?, String?, String?)])
    func resolves(state: String?, qth: String?, country: String?, expected: String?) {
        #expect(UsStateResolver.resolve(state: state, qth: qth, country: country) == expected)
    }
}

/// Ported from CountyResolverTests.
@Suite struct CountyDatabaseTests {
    let counties = TestReference.data.counties

    @Test(arguments: [("MN,Hennepin", "MN", "Hennepin"), ("  TX , Burnet ", "TX", "Burnet"), ("Hennepin", nil, "Hennepin"),
                      ("", nil, ""), (nil, nil, ""), ("Saint Louis, City of", nil, "Saint Louis, City of")] as [(String?, String?, String)])
    func splitsTheStatePrefix(raw: String?, state: String?, county: String) {
        let s = CountyName.split(raw)
        #expect(s.state == state && s.county == county)
    }

    @Test(arguments: [
        ("LOS ANGELES", "Los Angeles"), ("los angeles", "Los Angeles"), ("Los Angeles County", "Los Angeles"),
        ("  Los  Angeles  ", "Los Angeles"), ("St. Louis", "St Louis"), ("Miami-Dade", "Miami Dade"), ("O'Brien", "OBrien"),
        ("Aleutians East Borough", "Aleutians East"), ("St. Martin Parish", "St Martin"),
        ("Anchorage Municipality", "Anchorage"), ("Aleutians West Census Area", "Aleutians West"),
    ]) func spellingsOfOneCountyMatch(a: String, b: String) {
        #expect(CountyName.key(a) == CountyName.key(b))
    }

    @Test func differentCountiesDoNot() {
        #expect(CountyName.key("Kent") != CountyName.key("Kenton"))
        for nothing in [nil, "", "   ", "---"] { #expect(CountyName.key(nothing) == "") }
    }

    @Test func listsTheStatesAndTheirCounties() {
        #expect(counties.states.count == 50)
        #expect((3000...3200).contains(counties.total))
        // Connecticut has its historical counties, as amateur radio does, not the 2022 planning regions.
        for (state, n) in [("TX", 254), ("DE", 3), ("HI", 5), ("CT", 8), ("XX", 0)] { #expect(counties.counties(in: state).count == n) }
    }

    @Test(arguments: [
        ("CA", "Los Angeles", true), ("CA", "LOS ANGELES COUNTY", true), ("AK", "Aleutians East Borough", true),
        ("CT", "Hartford", true), ("CT", "Fairfield", true), ("CT", "Capitol", false), ("CA", "Kent", false), ("MI", "Kent", true),
        ("XX", "Anywhere", false), ("CA", "Notacounty", false), (nil, "Los Angeles", false), ("CA", nil, false),
    ] as [(String?, String?, Bool)])
    func knowsACounty(state: String?, county: String?, known: Bool) {
        #expect((counties.canonicalName(state: state, county: county) != nil) == known)
    }

    private func qso(county: String? = nil, extra: AdifExtra = [:]) -> Qso {
        LoggerTest.qso {
            $0.station = StationInfo(country: "United States", state: "MN", county: county)
            $0.adifExtra = extra
        }
    }

    @Test func readsTheCountyFieldAndThenTheAdifOne() {
        #expect(counties.placement(qso(county: "Hennepin"), state: "MN") == .init(state: "MN", county: "Hennepin"))
        #expect(counties.placement(qso(extra: ["cnty": "MN,Hennepin"]), state: "MN")?.county == "Hennepin")
        #expect(counties.placement(qso(county: "Ramsey", extra: ["cnty": "MN,Hennepin"]), state: "MN")?.county == "Ramsey")
        #expect(counties.placement(qso(county: "Los Angeles County"), state: "CA")?.county == "Los Angeles")
        #expect(counties.placement(qso(extra: ["CNTY": "CA,LOS ANGELES"]), state: "CA")?.county == "Los Angeles")
    }

    @Test func leavesOutWhatCannotCount() {
        #expect(counties.placement(qso(extra: ["CNTY": "MN,Hennepin"]), state: nil) == nil)
        #expect(counties.placement(qso(extra: ["CNTY": "MN,Hennipin"]), state: "MN") == nil, "a misspelling is not guessed")
        #expect(counties.placement(qso(extra: ["CNTY": "MI,Kent"]), state: "MN") == nil)
        for blank in [nil, "", "   "] { #expect(counties.placement(qso(county: blank), state: "MN") == nil) }
    }

    @Test func satelliteContactsDoNotCount() {
        let sat = qso(county: "Hennepin", extra: ["PROP_MODE": "SAT"])
        #expect(SatelliteContact.isSatellite(sat) && counties.placement(sat, state: "MN") == nil)
        let tropo = qso(county: "Hennepin", extra: ["PROP_MODE": "TROPO"])
        #expect(!SatelliteContact.isSatellite(tropo) && counties.placement(tropo, state: "MN") != nil)
        let named = qso(extra: ["sat_name": "io-117"])
        #expect(SatelliteContact.isSatellite(named) && SatelliteContact.name(named) == "IO-117")
    }

    @Test func aCardOrEqslConfirmsButLotwDoesNot() {
        var q = qso(county: "Hennepin")
        #expect(!CountyDatabase.isConfirmed(q))
        q.qsl = QslStatus(lotw: .init(rcvd: "Y"))
        #expect(!CountyDatabase.isConfirmed(q))
        q.qsl = QslStatus(rcvd: "Y")
        #expect(CountyDatabase.isConfirmed(q))
        q.qsl = QslStatus(eqsl: .init(rcvd: "Y"))
        #expect(CountyDatabase.isConfirmed(q))
    }
}

/// Ported from bandPlan.test.ts, sideband.test.ts and PhoneSidebandTests.
@Suite struct BandPlanTests {
    @Test func regionsDiffer() {
        #expect(BandPlan.edges("80m", region: 2) == 3_500_000...4_000_000 && BandPlan.edges("80m", region: 1) == 3_500_000...3_800_000)
        #expect(BandPlan.edges("2m", region: 1)?.upperBound == 146_000_000 && BandPlan.edges("2m", region: 3)?.upperBound == 148_000_000)
        #expect(BandPlan.edges("60m", region: 2) == 5_330_500...5_406_500 && BandPlan.edges("60m", region: 3) == 5_351_500...5_366_500)
    }

    @Test(arguments: [(14_074_000, "20m"), (7_200_000, "40m"), (50_313_000, "6m"), (146_520_000, "2m"), (7_350_000, "40m"),
                      (12_000_000, nil), (100_000_000, nil)] as [(Int64, String?)])
    func nearestBand(hz: Int64, band: String?) {
        #expect(BandPlan.nearestBand(hz: hz) == band)
    }

    @Test func warnsOutsideTheRegionsEdges() {
        #expect(BandPlan.outOfBand(hz: 14_200_000, region: 2) == nil)
        #expect(BandPlan.outOfBand(hz: 7_250_000, region: 2) == nil)
        #expect(BandPlan.outOfBand(hz: 7_250_000, region: 1) == .init(band: "40m", lowHz: 7_000_000, highHz: 7_200_000))
        #expect(BandPlan.outOfBand(hz: 1_795_000, region: 2)?.band == "160m")
        #expect(BandPlan.outOfBand(hz: 12_000_000, region: 2) == nil)
        #expect(BandPlan.outOfBand(hz: 7_250_000, region: 9) == nil, "an unknown region is region 2")
    }

    @Test(arguments: [
        (1_850_000, "LSB"), (3_790_000, "LSB"), (7_190_000, "LSB"), (5_330_500, "USB"), (5_357_000, "USB"), (5_403_500, "USB"),
        (14_250_000, "USB"), (28_400_000, "USB"), (50_125_000, "USB"), (0, "USB"),
    ] as [(Int64, String)])
    func phoneSideband(hz: Int64, sideband: String) {
        #expect(RadioModeMap.phoneSideband(hz: hz) == sideband)
    }

    @Test func onlyABareSsbBecomesASideband() {
        #expect(RadioModeMap.withSideband("SSB", hz: 7_190_000) == "LSB")
        #expect(RadioModeMap.withSideband(" ssb ", hz: 5_357_000) == "USB")
        #expect(RadioModeMap.withSideband("USB", hz: 7_190_000) == "USB")
        #expect(RadioModeMap.withSideband("CW", hz: 7_010_000) == "CW")
        #expect(RadioModeMap.withSideband(nil, hz: 7_190_000) == nil)
        #expect(RadioModeMap.rigMode(log: "SSB", hz: 5_357_000) == "USB")
    }
}

/// Ported from maidenhead.test.ts and LogHubCalculationTests.
@Suite struct MaidenheadTests {
    typealias Point = Maidenhead.Point
    private func near(_ a: Double, _ b: Double, _ by: Double) -> Bool { abs(a - b) <= by }

    @Test(arguments: ["", "FN3", "FN31p", "FN31prx", "ZZ00", "SS00", "FN31YY", "ÅN31"]) func malformedGrids(grid: String) {
        #expect(Maidenhead.center(of: grid) == nil)
    }

    @Test(arguments: [("IO63", 53.5, -7), ("AA00", -89.5, -179), ("RR99", 89.5, 179), ("FN31pr", 41.7292, -72.7083),
                      ("fn31PR", 41.7292, -72.7083)] as [(String, Double, Double)])
    func centers(grid: String, latitude: Double, longitude: Double) throws {
        let p = try #require(Maidenhead.center(of: grid))
        #expect(near(p.latitude, latitude, 0.0001) && near(p.longitude, longitude, 0.0001))
    }

    @Test func longGridsAreReadToSixCharacters() {
        #expect(Maidenhead.center(of: "EN61xl17") == Maidenhead.center(of: "EN61xl"))
    }

    @Test func aPlaceHasAGrid() throws {
        for g in ["FN31pr", "AA00aa", "RR99xx", "EN61xl", "JO20cx"] {
            #expect(Maidenhead.grid(try #require(Maidenhead.center(of: g))) == g)
        }
        #expect(Maidenhead.grid(Point(latitude: 90, longitude: 180)) == "RR99xx")
        #expect(Maidenhead.grid(Point(latitude: -90, longitude: -180)) == "AA00aa")
    }

    @Test func squares() {
        #expect(Maidenhead.square(" en82dk ") == "EN82")
        for bad in [nil, "", "EN8", "82EN", "SA00"] { #expect(Maidenhead.square(bad) == nil) }
    }

    @Test(arguments: [
        (40, -74, 40, -74, 0, 0.01), (40.7128, -74.006, 51.5074, -0.1278, 5570, 30), (90, 0, -90, 0, 20015, 5),
        (0, 0, 0, 180, 20015, 5), (0, 0, 1, 0, 111.19, 0.5), (0, 0, 0, 1, 111.19, 0.5),
        (-33.8688, 151.2093, 35.6762, 139.6503, 7800, 50),
    ] as [(Double, Double, Double, Double, Double, Double)])
    func distances(lat1: Double, lon1: Double, lat2: Double, lon2: Double, km: Double, tolerance: Double) {
        let a = Point(latitude: lat1, longitude: lon1), b = Point(latitude: lat2, longitude: lon2)
        #expect(near(Maidenhead.distanceKm(from: a, to: b), km, tolerance))
        #expect(near(Maidenhead.distanceKm(from: b, to: a), km, tolerance))
    }

    @Test(arguments: [
        (0, 0, 90, 0, 0, 0.1), (45, 0, -45, 0, 180, 0.1), (0, 0, 0, 90, 90, 0.1), (0, 0, 0, -90, 270, 0.1),
        (40.7128, -74.006, 51.5074, -0.1278, 51.5, 3.5), (51.5074, -0.1278, 40.7128, -74.006, 290, 5),
        (35.6762, 139.6503, -33.8688, 151.2093, 175, 10),
    ] as [(Double, Double, Double, Double, Double, Double)])
    func bearings(lat1: Double, lon1: Double, lat2: Double, lon2: Double, degrees: Double, tolerance: Double) {
        #expect(near(Maidenhead.bearing(from: .init(latitude: lat1, longitude: lon1), to: .init(latitude: lat2, longitude: lon2)),
                     degrees, tolerance))
    }

    @Test func bearingsStayInRange() {
        for (a, b, c, d) in [(0.0, 0.0, 90.0, 180.0), (-45, -170, 45, 170), (89, -179, -89, 179), (51.5, -0.1, -33.9, 151.2), (40, -74, 40, -74)] {
            #expect((0..<360).contains(Maidenhead.bearing(from: .init(latitude: a, longitude: b), to: .init(latitude: c, longitude: d))))
        }
    }

    /// The roster half of AwardsServiceFfmaTests.
    @Test func theFfmaListIsTheOfficialOne() {
        let ffma = TestReference.data.ffma
        #expect(ffma.required.count == 488 && ffma.isOfficial)
        #expect(Set(ffma.required.map { $0.prefix(2) }) == ["CM", "CN", "DL", "DM", "DN", "EL", "EM", "EN", "FM", "FN"])
        #expect(ffma.required.isSuperset(of: ["EM79", "EM00", "FN31"]))
        let short = FfmaGrids(text: "# EM99\nen82, FN31\tEN8 ZZ00 EN82dk")
        #expect(short.required == ["EN82", "FN31"] && !short.isOfficial)
    }
}

@Suite struct ReferenceDataTests {
    /// The bundled country file with one entity renamed, so that a test can tell the two apart.
    private func newerCty() throws -> Data {
        let text = try String(contentsOf: ReferenceData.bundledFolder.appending(path: "cty.dat"), encoding: .utf8)
        return Data(text.replacingOccurrences(of: "Monaco:", with: "Newname:").utf8)
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    @Test func missingFilesAreAnError() async throws {
        try await withFolder { folder in #expect(throws: (any Error).self) { try ReferenceData.load(from: folder) } }
    }

    @Test func theOperatorsOwnFilesWinWhenUsable() async throws {
        try await withFolder { folder in
            func load() throws -> ReferenceData { try .load(from: ReferenceData.bundledFolder, userFolder: folder) }
            #expect(try load().ctyStatus.updated == nil && load().masterCalls.contains("W1AW"))

            try newerCty().write(to: folder.appending(path: "cty.dat"))
            try Data("k1abc DL1ABC".utf8).write(to: folder.appending(path: "master.scp"))
            #expect(try load().cty.lookup("3A2MD")?.name == "Newname" && load().ctyStatus.updated != nil)
            #expect(try load().masterCalls == ["DL1ABC", "K1ABC"])

            try Data("<html>Sign in</html>".utf8).write(to: folder.appending(path: "cty.dat"))
            try Data("# nothing".utf8).write(to: folder.appending(path: "master.scp"))
            #expect(try load().cty.lookup("3A2MD")?.name == "Monaco" && load().ctyStatus.updated == nil)
            #expect(try load().masterCalls.contains("W1AW"))
        }
    }

    @Test func anUpdateIsUsedAtOnceAndKept() async throws {
        try await withFolder { root in
            let folder = root.appending(path: "Reference")
            let data = try ReferenceData.load(from: ReferenceData.bundledFolder, userFolder: folder)
            let before = data.cty, body = try newerCty(), when = UtcTime.make(2026, 6, 1)
            let http = FakeHttpTransport { _ in HttpResponse(status: 200, body: body) }
            let status = try await data.updateCty(using: http, now: { when })
            #expect(http.requests.map(\.url) == [ReferenceData.ctySource])
            #expect(status.updated == when && status.version == "2026-02-20" && status.prefixCount > 1000)
            #expect(data.cty !== before && data.cty.lookup("3A2MD")?.name == "Newname")
            #expect(try ReferenceData.load(from: ReferenceData.bundledFolder, userFolder: folder).cty.lookup("3A2MD")?.name == "Newname")
        }
    }

    @Test func aBadAnswerChangesNothing() async throws {
        try await withFolder { folder in
            let data = try ReferenceData.load(from: ReferenceData.bundledFolder, userFolder: folder)
            let before = data.cty, cut = try newerCty().prefix(20_000)
            let page = Data(String(repeating: "<p>United States: sign in</p>\n", count: 3000).utf8)
            await #expect(throws: ReferenceData.UpdateError.http(503)) { try await data.updateCty(using: FakeHttpTransport(status: 503, "")) }
            for body in [Data(), cut, page] {
                await #expect(throws: ReferenceData.UpdateError.notACountryFile) {
                    try await data.updateCty(using: FakeHttpTransport { _ in HttpResponse(status: 200, body: body) })
                }
            }
            await #expect(throws: URLError.self) {
                try await data.updateCty(using: FakeHttpTransport { _ in throw URLError(.notConnectedToInternet) })
            }
            #expect(data.cty === before)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
    }

    @Test func updatesDoNotOverlap() async throws {
        let data = try ReferenceData.load(from: ReferenceData.bundledFolder)
        let body = try newerCty()
        let outer = FakeHttpTransport { _ in
            await #expect(throws: ReferenceData.UpdateError.alreadyRunning) { try await data.updateCty(using: FakeHttpTransport("")) }
            return HttpResponse(status: 200, body: body)
        }
        _ = try await data.updateCty(using: outer)
        #expect(data.cty.lookup("3A2MD")?.name == "Newname")
    }

    /// Ported from ScpParseTests.
    @Test func knownCallsAreCleanAndSorted() {
        #expect(ReferenceData.parseMasterCalls("# master.scp sample\n\nk1abc\r\nDL1ABC\nn8sdr") == ["DL1ABC", "K1ABC", "N8SDR"])
        #expect(ReferenceData.parseMasterCalls("K1ABC\nk1abc\nHELLO\n12345\nVK9/N8SDR") == ["K1ABC", "VK9/N8SDR"])
    }
}
