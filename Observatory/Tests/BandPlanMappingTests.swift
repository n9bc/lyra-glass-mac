import XCTest
@testable import Observatory

final class BandPlanMappingTests: XCTestCase {
    private func map(_ o: EngineOverlays, _ edit: (inout EngineState.Display) -> Void = { _ in }) -> DisplaySnapshot {
        var e = EngineState.idle
        e.radio.rx1Hz = 7_100_000
        e.display.spanHz = 200_000
        edit(&e.display)
        return LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                           now: Date(timeIntervalSinceReferenceDate: 0),
                                           timeZone: TimeZone(identifier: "UTC")!, overlays: o).display
    }

    func testSpotsCarryTheirArrivalAndTheLabelMaximum() {
        var o = EngineOverlays(segments: [], landmarks: [],
                               spots: [EngineSpot(call: "DL1ABC", hz: 7_080_000, mine: false, mode: "CW",
                                                  addedMs: 1_700_000_000_000)])
        o.spotDisplayMax = 12
        let d = map(o)
        XCTAssertEqual(d.spots.first?.addedMs, 1_700_000_000_000)
        XCTAssertEqual(d.spotMaxLabels, 12)
    }

    func testSegmentKindFromLabel() {
        XCTAssertEqual(LiveSnapshotMapper.bandPlanKind(label: "CW", channel: false), .cw)
        XCTAssertEqual(LiveSnapshotMapper.bandPlanKind(label: "DIG", channel: false), .digital)
        XCTAssertEqual(LiveSnapshotMapper.bandPlanKind(label: "CW/DIG", channel: false), .cwDigital)
        XCTAssertEqual(LiveSnapshotMapper.bandPlanKind(label: "SSB", channel: false), .phone)
        XCTAssertEqual(LiveSnapshotMapper.bandPlanKind(label: "FM", channel: false), .fm)
        XCTAssertEqual(LiveSnapshotMapper.bandPlanKind(label: "CH3", channel: true), .channel)
        XCTAssertEqual(LiveSnapshotMapper.bandPlanKind(label: "", channel: false), .mixed)
    }

    func testSegmentsAreMappedWithChannelQsy() {
        let o = EngineOverlays(segments: [
            EngineSegment(lowHz: 7_000_000, highHz: 7_040_000, label: "CW", channel: false, qsyHz: nil),
            EngineSegment(lowHz: 5_332_000, highHz: 5_336_000, label: "CH1", channel: true, qsyHz: 5_330_500),
        ], landmarks: [], spots: [])
        let d = map(o)
        XCTAssertEqual(d.bandPlan.map(\.kind), [.cw, .channel])
        XCTAssertEqual(d.bandPlan.map(\.channelQsyHz), [nil, 5_330_500])
        XCTAssertEqual(d.bandPlan[1].lowHz, 5_332_000)
    }

    func testLandmarksBecomeSpots() {
        let o = EngineOverlays(segments: [], landmarks: [
            EngineLandmark(hz: 7_074_000, label: "FT8", mode: "DIGU", beacon: false),
            EngineLandmark(hz: 14_100_000, label: "NCDXF", mode: "CWU", beacon: true),
        ], spots: [])
        let s = map(o) { $0.bandPlanBeacons = true }.spots
        XCTAssertEqual(s[0].kind, .watering)
        XCTAssertEqual(s[0].label, "FT8"); XCTAssertEqual(s[0].mode, "DIGU")
        XCTAssertEqual(s[0].frequencyHz, 7_074_000)
        XCTAssertEqual(s[1].kind, .beacon)
        XCTAssertEqual(s[1].mode, "CWU")
    }

    func testOwnSpotIsOwnKind() {
        let o = EngineOverlays(segments: [], landmarks: [], spots: [
            EngineSpot(call: "K1ABC", hz: 7_100_000, mine: false, mode: "USB"),
            EngineSpot(call: "VE7XYZ", hz: 7_101_000, mine: true, mode: ""),
        ])
        let s = map(o).spots
        XCTAssertEqual(s.map(\.kind), [.dx, .own])
        XCTAssertEqual(s[0].call, "K1ABC"); XCTAssertEqual(s[0].label, "K1ABC")
        XCTAssertEqual(s[0].mode, "USB"); XCTAssertNil(s[1].mode)
    }

    func testLandmarksWithSameLabelHaveDistinctIDs() {
        let o = EngineOverlays(segments: [], landmarks: [
            EngineLandmark(hz: 7_074_000, label: "FT8", mode: "DIGU", beacon: false),
            EngineLandmark(hz: 14_074_000, label: "FT8", mode: "DIGU", beacon: false),
        ], spots: [])
        XCTAssertEqual(Set(map(o).spots.map(\.id)).count, 2)
    }

    func testOverlaysHiddenWhenFlagsOff() {
        let o = EngineOverlays(
            segments: [EngineSegment(lowHz: 1, highHz: 2, label: "CW", channel: false, qsyHz: nil)],
            landmarks: [EngineLandmark(hz: 7_074_000, label: "FT8", mode: "DIGU", beacon: false),
                        EngineLandmark(hz: 14_100_000, label: "NCDXF", mode: "CWU", beacon: true)],
            spots: [EngineSpot(call: "K1ABC", hz: 7_100_000, mine: false, mode: "USB")])
        let off = map(o) { $0.bandPlanSegments = false; $0.bandPlanLandmarks = false
                           $0.bandPlanBeacons = false; $0.showSpots = false }
        XCTAssertTrue(off.bandPlan.isEmpty); XCTAssertTrue(off.spots.isEmpty)
        let some = map(o) { $0.bandPlanLandmarks = false; $0.bandPlanBeacons = true; $0.showSpots = false }
        XCTAssertEqual(some.spots.map(\.kind), [.beacon])
        XCTAssertEqual(some.bandPlan.count, 1)
    }

    func testLabelClicksSendTheRightCommand() {
        XCTAssertEqual(SpectrumOverlayControls.command(for: Spot(call: "K1ABC", frequencyHz: 7_100_000, kind: .dx)),
                       .activateSpot(call: "K1ABC"))
        XCTAssertEqual(SpectrumOverlayControls.command(for: Spot(call: "FT8", frequencyHz: 7_074_000, kind: .watering, mode: "DIGU")),
                       .tuneLandmark(hz: 7_074_000, mode: "DIGU"))
        XCTAssertEqual(SpectrumOverlayControls.command(for: Spot(call: "NCDXF", frequencyHz: 14_100_000, kind: .beacon)),
                       .tuneLandmark(hz: 14_100_000, mode: ""))
    }
}

final class BeaconStationLabelTests: XCTestCase {
    private func spots(_ stations: [Int64: String], beacons: Bool = true) -> [Spot] {
        var e = EngineState.idle
        e.radio.rx1Hz = 14_100_000
        e.display.spanHz = 200_000
        e.display.bandPlanBeacons = beacons
        var o = EngineOverlays(segments: [], landmarks: [
            EngineLandmark(hz: 14_100_000, label: "NCDXF", mode: "CWU", beacon: true),
            EngineLandmark(hz: 14_074_000, label: "FT8", mode: "DIGU", beacon: false),
        ], spots: [])
        o.beaconStations = stations
        return LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                           now: Date(timeIntervalSinceReferenceDate: 0),
                                           timeZone: TimeZone(identifier: "UTC")!, overlays: o).display.spots
    }

    func testBeaconLabelCarriesTheStationCall() {
        let s = spots([14_100_000: "W6WX \u{2014} Mt Umunhum, CA"])
        XCTAssertEqual(s[0].label, "NCDXF W6WX")
        XCTAssertEqual(s[0].call, "NCDXF")
        XCTAssertEqual(s[0].detail, "W6WX \u{2014} Mt Umunhum, CA")
        XCTAssertEqual(SpectrumOverlayControls.help(for: s[0]),
                       "Tune to NCDXF W6WX at \(ConsoleFormat.frequency(14_100_000)) CWU\nNow: W6WX \u{2014} Mt Umunhum, CA")
    }

    func testBeaconWithoutAStationKeepsItsName() {
        for stations in [[:], [14_100_000: ""]] as [[Int64: String]] {
            let s = spots(stations)
            XCTAssertEqual(s[0].label, "NCDXF")
            XCTAssertNil(s[0].detail)
        }
    }

    func testOnlyBeaconsTakeAStation() {
        let s = spots([14_100_000: "W6WX \u{2014} Mt Umunhum, CA", 14_074_000: "XX1X \u{2014} Nowhere"])
        XCTAssertEqual(s[1].label, "FT8")
        XCTAssertNil(s[1].detail)
    }

    func testBeaconLabelHandlesACallOnly() {
        XCTAssertEqual(LiveSnapshotMapper.beaconLabel("NCDXF", station: "4U1UN"), "NCDXF 4U1UN")
        XCTAssertEqual(LiveSnapshotMapper.beaconLabel("NCDXF", station: " \u{2014} x"), "NCDXF")
    }
}

/// Segment colours: the Qt strip coloured by kind (and by the operator's override), not by label.
final class BandPlanColourTests: XCTestCase {
    func testKindFollowsTheEngineColourKey() {
        func kind(_ k: String, _ label: String = "") -> BandPlanKind {
            LiveSnapshotMapper.bandPlanKind(engineKind: k, label: label, channel: false)
        }
        XCTAssertEqual(kind("CW"), .cw)
        XCTAssertEqual(kind("DIG"), .digital)
        XCTAssertEqual(kind("SSB"), .phone)
        XCTAssertEqual(kind("FM"), .fm)
        XCTAssertEqual(kind("MIX"), .mixed)
        XCTAssertEqual(kind("BC"), .broadcast)
        // The 160 m "CW/DIG" segment has the CW key, so the Qt strip drew it CW blue.
        XCTAssertEqual(kind("CW", "CW/DIG"), .cw)
        // No key reported: the label decides, as before.
        XCTAssertEqual(kind("", "CW/DIG"), .cwDigital)
        XCTAssertEqual(kind("", "SSB"), .phone)
        XCTAssertEqual(LiveSnapshotMapper.bandPlanKind(engineKind: "MIX", label: "CH2", channel: true), .channel)
    }

    func testSegmentsCarryKindAndOverride() {
        var e = EngineState.idle
        e.radio.rx1Hz = 7_100_000
        e.display.spanHz = 200_000
        let o = EngineOverlays(segments: [
            EngineSegment(lowHz: 7_000_000, highHz: 7_040_000, label: "CW", channel: false, qsyHz: nil,
                          kind: "CW", overrideRGB: 0x112233),
            EngineSegment(lowHz: 7_040_000, highHz: 7_125_000, label: "CW/DIG", channel: false, qsyHz: nil,
                          kind: "CW"),
        ])
        let d = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                            now: Date(timeIntervalSinceReferenceDate: 0),
                                            timeZone: TimeZone(identifier: "UTC")!, overlays: o).display
        XCTAssertEqual(d.bandPlan.map(\.kind), [.cw, .cw])
        XCTAssertEqual(d.bandPlan.map(\.colorRGB), [0x112233, nil])
    }

    func testOverrideWinsOverThePalette() {
        let plain = BandPlanSegment(lowHz: 1, highHz: 2, label: "SSB", kind: .phone)
        XCTAssertEqual(SpectrumOverlays.color(for: plain), SpectrumOverlays.color(for: BandPlanKind.phone))
        var custom = plain
        custom.colorRGB = 0xFF0000
        XCTAssertEqual(SpectrumOverlays.color(for: custom), NoiseFloorLine.color(rgb: 0xFF0000))
        XCTAssertNotEqual(SpectrumOverlays.color(for: custom), SpectrumOverlays.color(for: plain))
    }

    func testTheQtKindsKeepFiveDistinctColours() {
        // CW, DIG, SSB, FM and MIX were five different colours in Qt.
        let kinds: [BandPlanKind] = [.cw, .digital, .phone, .fm, .mixed]
        XCTAssertEqual(Set(kinds.map { "\(SpectrumOverlays.color(for: $0))" }).count, 5)
    }
}
