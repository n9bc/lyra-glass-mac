import Foundation
import Testing
@testable import Observatory

/// Ported from dxCoach.test.ts and propagationGate.test.ts. The live-ionosonde calibration and the
/// PSK Reporter reports are left out: Lyra has neither source.
@Suite("DX Coach")
struct DxCoachTests {
    // Ohio on a quiet mid-November midday at a declining-cycle flux: the conditions under which a
    // forecast-only filter would empty the coach.
    static let now = UtcTime.make(2026, 11, 15, 15)
    static let ohio = Maidenhead.Point(latitude: 39.7, longitude: -84.5)
    static let ctx = DxCoach.Context(qth: ohio, sfi: 110, kIndex: 0, rigBand: nil, now: now)
    static let germany = Maidenhead.Point(latitude: 51, longitude: 10)
    static let near = StationPlace(latitude: 40.0, longitude: -83.0, precise: true)

    static func spot(_ call: String = "DL1ABC", spotter: String = "G4XYZ", _ setup: (inout DxCoach.Spot) -> Void = { _ in }) -> DxCoach.Spot {
        var s = DxCoach.Spot(dxCall: call, spotter: spotter, frequencyKhz: 28025, time: UtcTime.make(2026, 11, 15, 14, 55),
                             need: .newBand, dx: germany, spotterContinent: "EU")
        setup(&s)
        return s
    }

    static func confidence(_ spots: [DxCoach.Spot], _ ctx: DxCoach.Context = ctx) -> DxCoach.Confidence? {
        DxCoach.opportunities(spots, options: .init(), ctx).first?.evidence.confidence
    }

    static func heardNear(_ s: inout DxCoach.Spot) {
        (s.heardFromMyContinent, s.spotterContinent, s.spotterPlace) = (true, "NA", near)
    }

    @Test func theModelAloneCallsThisOpenPathUnlikely() throws {
        let p = Propagation.assess(freqMHz: 28.025, me: Self.ohio, dx: Self.germany, sfi: 110, kIndex: 0, now: Self.now)
        #expect(try #require(p.reliability) < 20)
    }

    @Test func nothingIsHiddenByDefault() {
        let out = DxCoach.opportunities([Self.spot()], options: .init(), Self.ctx)
        #expect(out.count == 1)
        #expect(out[0].evidence.confidence == .unlikely && out[0].evidence.label == "Forecast: unlikely")
    }

    @Test func hidingUnlikelyHidesOnlyForecastUnlikelySpots() {
        var o = DxCoach.Options()
        o.hideUnlikely = true
        #expect(DxCoach.opportunities([Self.spot()], options: o, Self.ctx).isEmpty)
        #expect(DxCoach.opportunities([Self.spot { $0.heardFromMyContinent = true; $0.spotterContinent = "NA" }], options: o, Self.ctx).count == 1)
    }

    @Test func aSameContinentSpotterWithARoughPlaceIsRegional() {
        let s = Self.spot(spotter: "K6ABC") {
            ($0.heardFromMyContinent, $0.spotterContinent) = (true, "NA")
            $0.spotterPlace = StationPlace(latitude: 39.8, longitude: -98.6, precise: false)
        }
        let out = DxCoach.opportunities([s], options: .init(), Self.ctx)
        #expect(out[0].evidence.confidence == .heardRegion && out[0].evidence.label == "Heard in NA")
    }

    @Test func aPreciseSpotterWithin1500KmIsNearWithTheDistance() throws {
        let out = DxCoach.opportunities([Self.spot(spotter: "W8XX") { Self.heardNear(&$0) }], options: .init(), Self.ctx)
        #expect(out[0].evidence.confidence == .heardNear)
        #expect(out[0].evidence.detail.contains(try Regex("W8XX heard this station 5 min ago, 13\\d km from you")))
    }

    @Test func aPreciseButDistantSpotterIsOnlyRegional() {
        let s = Self.spot(spotter: "W6XX") {
            ($0.heardFromMyContinent, $0.spotterContinent) = (true, "NA")
            $0.spotterPlace = StationPlace(latitude: 37.3, longitude: -121.9, precise: true)
        }
        #expect(Self.confidence([s]) == .heardRegion)
    }

    @Test func myOwnSignalHeardNearTheDxBeatsEverything() {
        var ctx = Self.ctx
        ctx.heardMe = [.init(receiver: "DK0XX", place: .init(latitude: 50.5, longitude: 9.0), band: "10m", ageMinutes: 4, source: "RBN")]
        let out = DxCoach.opportunities([Self.spot { Self.heardNear(&$0) }], options: .init(), ctx)
        #expect(out[0].evidence.confidence == .heardMe)
        #expect(out[0].evidence.detail.contains("DK0XX heard YOU on 10m 4 min ago (RBN)"))
    }

    @Test func aReportOnAnotherBandOrFarFromTheDxDoesNotCount() {
        var ctx = Self.ctx
        ctx.heardMe = [.init(receiver: "DK0XX", place: .init(latitude: 50.5, longitude: 9.0), band: "20m", ageMinutes: 4, source: "RBN"),
                       .init(receiver: "JA1XX", place: .init(latitude: 35.7, longitude: 139.7), band: "10m", ageMinutes: 4, source: "RBN")]
        #expect(Self.confidence([Self.spot()], ctx) == .unlikely)
    }

    @Test func repeatSpotsPoolTheirEvidence() {
        let out = DxCoach.opportunities([Self.spot(), Self.spot(spotter: "W8XX") { $0.spotterPlace = Self.near }, Self.spot()], options: .init(), Self.ctx)
        #expect(out.count == 1 && out[0].count == 3 && out[0].evidence.confidence == .heardNear)
    }

    @Test func withoutAQthItIsUnknownUnlessSomeoneHeardIt() {
        var ctx = Self.ctx
        ctx.qth = nil
        #expect(Self.confidence([Self.spot()], ctx) == .unknown)
        #expect(Self.confidence([Self.spot { ($0.heardFromMyContinent, $0.spotterContinent) = (true, "NA") }], ctx) == .heardRegion)
    }

    @Test func spotsFillingNoGapOrSwitchedOffAreSkipped() {
        #expect(DxCoach.opportunities([Self.spot { $0.need = nil }], options: .init(), Self.ctx).isEmpty)
        var o = DxCoach.Options()
        o.showDxcc = false
        #expect(DxCoach.opportunities([Self.spot()], options: o, Self.ctx).isEmpty)
        o = DxCoach.Options()
        o.showHf = false
        #expect(DxCoach.opportunities([Self.spot()], options: o, Self.ctx).isEmpty)
    }

    @Test func betterEvidenceRanksHigherInATier() {
        let out = DxCoach.opportunities([Self.spot("F5AAA"), Self.spot("G3BBB") { Self.heardNear(&$0) }], options: .init(), Self.ctx)
        #expect(out.map(\.spot.dxCall) == ["G3BBB", "F5AAA"])
    }

    @Test func anUnlikelyNewDxccOutranksAnUnconfirmedBandFill() {
        let zs = Self.spot("ZS1AAA") { ($0.need, $0.dx) = (.newDxcc, .init(latitude: -30, longitude: 25)) }
        let out = DxCoach.opportunities([Self.spot("G3BBB"), zs], options: .init(), Self.ctx)
        #expect(out.map(\.evidence.confidence) == [.unlikely, .unlikely])
        #expect(out.map(\.spot.dxCall) == ["ZS1AAA", "G3BBB"])
    }

    @Test func butABandFillHeardNearYouOutranksIt() {
        let zs = Self.spot("ZS1AAA") { ($0.need, $0.dx) = (.newDxcc, .init(latitude: -30, longitude: 25)) }
        let out = DxCoach.opportunities([Self.spot("G3BBB") { Self.heardNear(&$0) }, zs], options: .init(), Self.ctx)
        #expect(out.map(\.spot.dxCall) == ["G3BBB", "ZS1AAA"])
    }

    @Test func zoneReasonsAndTheRigBand() {
        let s = Self.spot { ($0.need, $0.zoneNeed, $0.cqZone) = (.newBand, .newZone, 14) }
        var ctx = Self.ctx
        ctx.rigBand = "10m"
        let o = DxCoach.opportunities([s], options: .init(), ctx)[0]
        #expect(o.reasons.map(\.chip) == ["New zone 14", "New band"])
        #expect(o.onRigBand && o.score >= 85 - 25 + 15)
    }

    @Test func rbnReportsBecomeReceptions() {
        let r = HeardMeModel.Report(skimmer: "DK0XX", place: StationPlace(latitude: 50.5, longitude: 9, precise: true), path: nil,
                                    frequencyKhz: 28025, band: "10m", mode: "CW", snr: 20, time: Self.now, ageSeconds: 120)
        var unplaced = r
        unplaced.place = nil
        #expect(DxCoach.receptions([r, unplaced]) == [.init(receiver: "DK0XX", place: .init(latitude: 50.5, longitude: 9), band: "10m", ageMinutes: 2, source: "RBN")])
    }
}

@Suite("Propagation")
struct PropagationTests {
    @Test func sunspotsFromFlux() {
        #expect(Propagation.ssn(sfi: 67) == 0 && Propagation.ssn(sfi: 50) == 0)
        #expect(Propagation.ssn(sfi: 150) == ((150 - 67) / 0.97).rounded())
    }

    @Test func midpoint() {
        let m = Propagation.midpoint(.init(latitude: 40, longitude: -80), .init(latitude: 50, longitude: 0))
        #expect(m.latitude > 40 && m.latitude < 60 && m.longitude > -80 && m.longitude < 0)
        let same = Propagation.midpoint(.init(latitude: 30, longitude: 20), .init(latitude: 30, longitude: 20))
        #expect(abs(same.latitude - 30) < 1e-4 && abs(same.longitude - 20) < 1e-4)
    }

    @Test func reliability() {
        #expect(Propagation.reliability(freqMHz: 30, muf: 20, luf: 5, kIndex: 2, hops: 1) == 0)
        let atMuf = Propagation.reliability(freqMHz: 20, muf: 20, luf: 5, kIndex: 0, hops: 1)
        let above = Propagation.reliability(freqMHz: 22, muf: 20, luf: 5, kIndex: 0, hops: 1)
        #expect(atMuf > 40 && atMuf < 55 && above > 5 && above < atMuf)
        #expect(Propagation.reliability(freqMHz: 28, muf: 25.5, luf: 3.9, kIndex: 0, hops: 2) == 20)
        #expect(Propagation.reliability(freqMHz: 3, muf: 20, luf: 5, kIndex: 2, hops: 1) == 0)
        let fot = Propagation.reliability(freqMHz: 17, muf: 20, luf: 5, kIndex: 0, hops: 1)
        #expect(fot > 50 && fot <= 99)
        #expect(Propagation.reliability(freqMHz: 17, muf: 20, luf: 5, kIndex: 6, hops: 1) < fot)
    }

    @Test func mufAndLuf() {
        let ssn = Propagation.ssn(sfi: 140), noon = UtcTime.make(2025, 6, 21, 12)
        let muf = Propagation.pathMuf(ssn: ssn, .init(latitude: 51.5, longitude: -0.1), .init(latitude: 41.9, longitude: 12.5), noon)
        #expect(muf > Propagation.luf(ssn: ssn, distanceKm: 1430, zenith: 30, kIndex: 2))
        #expect(Propagation.luf(ssn: ssn, distanceKm: 3000, zenith: 100, kIndex: 1) < 1.8)
        let s120 = Propagation.ssn(sfi: 120)
        for z in stride(from: 80.0, to: 100, by: 0.25) {
            #expect(abs(Propagation.luf(ssn: s120, distanceKm: 3000, zenith: z + 0.25, kIndex: 1) - Propagation.luf(ssn: s120, distanceKm: 3000, zenith: z, kIndex: 1)) < 0.25)
        }
    }

    @Test func aLongPathIsLimitedByItsWeakestControlPoint() {
        let ssn = Propagation.ssn(sfi: 110), t = UtcTime.make(2026, 11, 15, 13, 30)
        let a = Maidenhead.Point(latitude: 39.7, longitude: -84.5), b = Maidenhead.Point(latitude: 51, longitude: 10)
        let points = Propagation.controlPoints(a, b)
        #expect(points.count == 2)
        #expect(abs(Maidenhead.distanceKm(from: a, to: points[0]) - 2000) < 10)
        #expect(abs(Maidenhead.distanceKm(from: b, to: points[1]) - 2000) < 10)
        #expect(Propagation.controlPoints(a, .init(latitude: 42.4, longitude: -71.1)).count == 1)
        let weakest = points.map { Propagation.foF2(ssn: ssn, at: $0, t) }.min()!
        let expected = weakest * Propagation.hopMFactor(Maidenhead.distanceKm(from: a, to: b) / 2)
        #expect(abs(Propagation.pathMuf(ssn: ssn, a, b, t) - expected) < 1e-9)
    }

    @Test func aQuietNightTopBandPathIsWorkable() throws {
        let a = Propagation.assess(freqMHz: 1.83, me: .init(latitude: 40, longitude: -84), dx: .init(latitude: 47, longitude: -53),
                                   sfi: 120, kIndex: 1, now: UtcTime.make(2026, 1, 15, 5))
        #expect(try #require(a.reliability) > 20)
    }

    @Test func states() {
        #expect([80, 50, 35, 20, 5].map(Propagation.state) == [.open, .open, .marginal, .marginal, .closed])
    }

    @Test func withoutPositionsOrIndicesNothingIsMadeUp() {
        let none = Propagation.assess(freqMHz: 14.2, me: nil, dx: nil, sfi: nil, kIndex: nil, now: UtcTime.make(2026, 7, 13, 15))
        #expect(none.state == .unknown && none.reliability == nil && none.grayLine == nil && none.summary == "No propagation data")
        let me = Maidenhead.Point(latitude: 40, longitude: -83), dx = Maidenhead.Point(latitude: 52, longitude: 13)
        let full = Propagation.assess(freqMHz: 14.2, me: me, dx: dx, sfi: 150, kIndex: 2, now: UtcTime.make(2026, 7, 13, 15))
        #expect(full.state != .unknown && (0...99).contains(full.reliability ?? -1))
        let noIndex = Propagation.assess(freqMHz: 7.1, me: me, dx: dx, sfi: nil, kIndex: nil, now: UtcTime.make(2026, 7, 13, 15))
        #expect(noIndex.state == .unknown && noIndex.reliability == nil)
    }

    @Test func sunTimesAndGrayLine() throws {
        // Greenwich at the June solstice: sunrise about 03:43, sunset about 20:21 UTC.
        let t = try #require(Propagation.sunTimes(latitude: 51.48, longitude: 0, on: UtcTime.make(2026, 6, 21, 12)))
        #expect(abs(t.sunrise.timeIntervalSince(UtcTime.make(2026, 6, 21, 3, 43))) < 600)
        #expect(abs(t.sunset.timeIntervalSince(UtcTime.make(2026, 6, 21, 20, 21))) < 600)
        #expect(Propagation.sunTimes(latitude: 80, longitude: 0, on: UtcTime.make(2026, 6, 21)) == nil)
        let soon = Propagation.assess(freqMHz: 7, me: .init(latitude: 51.48, longitude: 0), dx: nil, sfi: nil, kIndex: nil, now: UtcTime.make(2026, 6, 21, 20))
        #expect(soon.grayLine?.label.hasPrefix("You sunset ~") == true)
        let now = Propagation.assess(freqMHz: 7, me: .init(latitude: 51.48, longitude: 0), dx: nil, sfi: nil, kIndex: nil, now: UtcTime.make(2026, 6, 21, 20, 40))
        #expect(now.grayLine == .init(active: true, atMyEnd: true, minutesToEvent: 0, label: "Gray line now (you)"))
    }
}
