import Foundation
import Testing
@testable import Observatory

/// The bundled files, parsed once for all the reference tests.
enum TestReference {
    static let data = try! ReferenceData.load(from: ReferenceData.bundledFolder)
}

/// Ported from CtyServiceTests, and the entity half of AwardsServiceDxccGlanceTests.
@Suite struct CtyDatabaseTests {
    let cty = TestReference.data.cty

    // Parsing

    @Test func theBundledFileHasEveryEntity() {
        #expect(cty.prefixCount > 1000)
        #expect(cty.entities.count == 346)
        #expect(cty.version == "2026-02-20")
    }

    @Test func parsesAnEntity() throws {
        let e = try #require(CtyDatabase(text: """
            Monaco:                   14:  27:  EU:   43.73:    -7.40:    -1.0:  3A:
                3A;
            """).lookup("3A2MD"))
        #expect(e == DxccEntity(name: "Monaco", primaryPrefix: "3A", dxcc: 260, continent: "EU", cqZone: 14, ituZone: 27,
                                latitude: 43.73, longitude: 7.4))
    }

    @Test(arguments: ["\n", "\r\n"]) func readsEitherLineEnding(ending: String) {
        let text = ["Tunisia:  33:  37:  AF:   35.40:    -9.32:    -1.0:  3V:", "    3V,TS;",
                    "China:    24:  44:  AS:   36.00:  -102.00:    -8.0:  BY:", "    3H0(23)[42],", "    3H9(23)[43];"]
        let cty = CtyDatabase(text: text.joined(separator: ending))
        #expect(cty.lookup("TS1A")?.name == "Tunisia")
        #expect(cty.lookup("3H0A")?.name == "China" && cty.lookup("3H9A")?.name == "China")
        #expect(cty.prefixCount == 5)
    }

    @Test func aListedCallIsNotAPrefix() {
        let cty = CtyDatabase(text: """
            Conway Reef:              32:  56:  OC:  -22.00:  -175.00:   -12.0:  3D2/c:
                =3D2CCC;
            """)
        #expect(cty.prefixCount == 1)
        #expect(cty.lookup("3D2/c")?.name == "Conway Reef" && cty.lookup("3D2CCC")?.name == "Conway Reef")
        #expect(cty.lookup("3D2CCCA") == nil)
    }

    @Test func theStarMarksAnAreaThatIsNotADxccEntity() throws {
        let e = try #require(CtyDatabase(text: """
            Vienna Intl Ctr:          15:  28:  EU:   48.20:   -16.30:    -1.0:  *4U1V:
                =4U0IARU;
            """).lookup("4U1VIC"))
        #expect(e.name == "Vienna Intl Ctr" && e.primaryPrefix == "4U1V" && e.waeOnly)
    }

    @Test func overridesApplyToTheirOwnPrefixOrCallOnly() throws {
        let cty = CtyDatabase(text: """
            Testland:  5:  8:  NA:  37.60:  91.87:  5.0:  K:
                K(4)[7],AA,AB(3)[6]<40.50/110.25>{oc}~7.0~,=W9XYZ(1)[2];
            """)
        let own = try #require(cty.lookup("AA1A"))
        #expect(own.cqZone == 5 && own.ituZone == 8 && own.longitude == -91.87)
        #expect(cty.lookup("K1A")?.cqZone == 4, "a prefix line refines its header")
        let moved = try #require(cty.lookup("AB1A"))
        #expect(moved.cqZone == 3 && moved.ituZone == 6 && moved.continent == "OC")
        #expect(moved.latitude == 40.5 && moved.longitude == -110.25)
        #expect(cty.lookup("w9xyz")?.cqZone == 1)
        #expect(cty.entity(primaryPrefix: "K")?.cqZone == 5)
    }

    @Test func junkIsNotAnEntity() {
        #expect(CtyDatabase(text: "").lookup("W1AW") == nil)
        #expect(CtyDatabase(text: "<html>\n  <body>: a: b</body>\n</html>").entities.isEmpty)
    }

    // Lookup

    @Test(arguments: [
        ("W1AW", "United States"), ("K3LR", "United States"), ("N5DX", "United States"), ("VE3ABC", "Canada"),
        ("DL1ABC", "Fed. Rep. of Germany"), ("G4ABC", "England"), ("M0ABC", "England"), ("JA1YXP", "Japan"),
        ("VK2ABC", "Australia"), ("ZL1ABC", "New Zealand"), ("PY2ABC", "Brazil"), ("EA1ABC", "Spain"),
        ("F5ABC", "France"), ("I2ABC", "Italy"), ("OH2ABC", "Finland"), ("SM5ABC", "Sweden"),
        ("ZS6ABC", "South Africa"), ("HL2ABC", "Republic of Korea"), ("CM8ABC", "Cuba"), ("OY1ABC", "Faroe Islands"),
        // The longest prefix wins.
        ("EA8TJ", "Canary Islands"), ("KH6ABC", "Hawaii"), ("KL7ABC", "Alaska"),
        ("w1aw", "United States"), (" W1AW ", "United States"),
        // Calls listed one by one.
        ("3D2CCC", "Conway Reef"), ("KC4AAA", "Antarctica"),
    ]) func countryOfACall(call: String, country: String) {
        #expect(cty.lookup(call)?.name == country)
    }

    @Test(arguments: [("W1AW", "NA"), ("VE3ABC", "NA"), ("DL1ABC", "EU"), ("JA1YXP", "AS"), ("VK2ABC", "OC"),
                      ("PY2ABC", "SA"), ("ZS6ABC", "AF"), ("EA8TJ", "AF"), ("KH6ABC", "OC")])
    func continentOfACall(call: String, continent: String) {
        #expect(cty.lookup(call)?.continent == continent)
    }

    @Test(arguments: [("W1AW", "K", 291), ("VE3ABC", "VE", 1), ("G0ABC", "G", 223), ("DL1ABC", "DL", 230), ("JA1YXP", "JA", 339)])
    func prefixAndNumberOfACall(call: String, prefix: String, dxcc: Int) {
        #expect(cty.lookup(call)?.primaryPrefix == prefix)
        #expect(cty.lookup(call)?.dxcc == dxcc)
    }

    @Test(arguments: [("W1AW", 5), ("JA1ABC", 25), ("VK2ABC", 30)]) func cqZoneOfACall(call: String, zone: Int) {
        #expect(cty.lookup(call)?.cqZone == zone)
    }

    @Test(arguments: ["", "   ", "QQ0ZZZ", "/", "///"]) func noEntity(call: String) {
        #expect(cty.lookup(call) == nil)
    }

    @Test(arguments: [
        ("W1AW/4", "United States"), ("W1AW/P", "United States"), ("DL/W1AW", "Fed. Rep. of Germany"),
        ("VP2E/W1AW", "Anguilla"), ("vp2e/w1aw/p", "Anguilla"), ("F/HB9GUX", "France"), ("DL1/W1AW", "Fed. Rep. of Germany"),
        ("HB9GUX/P", "Switzerland"), ("HB9GUX/MM", "Switzerland"), ("HB9GUX/QRP", "Switzerland"),
        ("KC4AAA/P", "Antarctica"), ("PA/DL1ABC/P", "Netherlands"),
        // Not Conway Reef, whose primary prefix is written "3D2/c".
        ("3D2/CX2ABC", "Fiji"), ("3D2/c", "Conway Reef"),
    ]) func compoundCalls(call: String, country: String) {
        #expect(cty.lookup(call)?.name == country)
    }

    @Test func everyBundledEntityIsUsable() {
        for e in cty.entities {
            #expect(e.dxcc != nil, "\(e.primaryPrefix)")
            #expect((1...40).contains(e.cqZone) && (1...90).contains(e.ituZone), "\(e.primaryPrefix)")
            #expect(["AF", "AN", "AS", "EU", "NA", "OC", "SA"].contains(e.continent), "\(e.primaryPrefix)")
            #expect(abs(e.latitude) <= 90 && abs(e.longitude) <= 180 && cty.lookup(e.primaryPrefix) != nil, "\(e.primaryPrefix)")
        }
        let dxcc = cty.entities.filter { !$0.waeOnly }
        #expect(dxcc.count == 340 && Set(dxcc.compactMap(\.dxcc)).count == 340)
    }

    @Test func findsAnEntityByNumberAndName() {
        #expect(cty.entity(dxcc: 291)?.name == "United States")
        #expect(cty.entity(dxcc: 248)?.name == "Italy", "not Sicily")
        #expect(cty.entity(dxcc: 206)?.name == "Austria", "not the Vienna centre")
        #expect(cty.entity(dxcc: 9999) == nil)
        for (name, continent) in [("United States", "NA"), ("England", "EU"), ("Japan", "AS"), ("Australia", "OC"),
                                  ("Brazil", "SA"), ("South Africa", "AF"), ("UAE", "AS"), ("ivory coast", "AF"),
                                  ("Trinidad and Tobago", "SA"), ("Trinidad & Tobago", "SA")] {
            #expect(cty.entity(named: name)?.continent == continent, "\(name)")
        }
        #expect(cty.entity(named: "") == nil && cty.entity(named: "Narnia") == nil)
    }

    @Test(arguments: ["", "   ", "K", "3D2", "VP8", "GM", "FX/W1AW", "QQ0ZZZ"]) func typingIsNotGuessed(text: String) {
        #expect(cty.entity(typing: text) == nil)
    }

    @Test(arguments: [("3D2C", "3D2/c"), ("3D2CCC", "3D2/c"), ("KH6", "KH6"), ("w1aw", "K"), ("HB9GUX/P", "HB"),
                      ("HB9GUX/MM", "HB"), ("HB9GUX/QRP", "HB"), ("HB9GUX", "HB"), ("F/HB9GUX", "F"), ("KC4AAA", "CE9")])
    func typingSettlesOnAnEntity(text: String, prefix: String) {
        #expect(cty.entity(typing: text)?.primaryPrefix == prefix)
    }

    /// Awards resolve the whole log at once.
    @Test func aLargeLogResolvesQuickly() {
        let calls = ["W1AW", "DL1ABC", "VK9XX", "F/HB9GUX", "JA1YXP/P", "QQ0ZZZ", "KC4AAA", "PY0FAA"]
        let took = ContinuousClock().measure {
            for i in 0..<25_000 { _ = cty.lookup(calls[i % calls.count]) }
        }
        print("25,000 lookups took \(took)")
        // Far above the real figure, because the tests are an unoptimised build on a busy machine.
        #expect(took < .seconds(5))
    }
}
