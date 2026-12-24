import XCTest
@testable import Observatory

/// The S-Meter card's reading of the engine's meter.
@MainActor
final class MeterCardTests: XCTestCase {
    private func row(_ extra: [String: SettingValue] = [:]) -> SettingValue {
        .map(["style": .int(1), "source": .int(1), "level": .double(0.4), "peak": .double(0.5), "maxPeak": .double(0.6), "maxPeakOn": .bool(true),
              "danger": .double(0.5), "text": .string("4.0 W"), "dbm": .string(""), "second": .string("1.20"), "third": .string("0.50 A"),
              "marks": .list([.map(["pos": .double(0.5), "label": .string("5.0"), "major": .bool(true)])])].merging(extra) { _, new in new })
    }

    /// Nobody who left Settings > Meters alone gets another card.
    func testThereIsNoneUntilAFaceIsPicked() {
        XCTAssertNil(MeterCardReading(nil))
        XCTAssertNil(MeterCardReading(.map([:])))
        XCTAssertNil(RadioSnapshot.sample.meterCard)
        XCTAssertNil(LiveSnapshotMapper.snapshot(from: .idle, phase: .streaming, vfoLocked: false, now: .now, timeZone: .gmt).meterCard)
    }

    func testReadsTheSourceReadoutsAndHeldPeaks() throws {
        let m = try XCTUnwrap(MeterCardReading(row()))
        XCTAssertEqual(m.style, .bar)
        XCTAssertEqual(m.name, "Power")
        XCTAssertEqual(m.text, "4.0 W")
        XCTAssertEqual(m.lines, ["1.20", "0.50 A"])
        XCTAssertEqual([m.level, m.peak, m.most, m.danger], [0.4, 0.5, 0.6, 0.5])
        XCTAssertEqual(m.marks, [.init(position: 0.5, label: "5.0", major: true)])
        XCTAssertNil(MeterCardReading(row(["maxPeakOn": .bool(false)]))?.most)
    }

    /// A meter tick brings the levels only; the marks are kept until the source or the face is another.
    func testATickKeepsTheMarks() throws {
        let last = try XCTUnwrap(MeterCardReading(row()))
        func levels(_ extra: [String: SettingValue]) -> SettingValue { .map(row(extra).mapValue.filter { $0.key != "marks" }) }
        var full = 0
        func tick(_ v: SettingValue?) -> MeterCardReading? { MeterCardReading.tick(after: last, v) { full += 1; return row(["source": .int(2)]) } }
        let next = try XCTUnwrap(tick(levels(["level": .double(0.7), "text": .string("7.0 W")])))
        XCTAssertEqual([next.level, next.danger], [0.7, 0.5])
        XCTAssertEqual(next.text, "7.0 W")
        XCTAssertEqual(next.marks, last.marks)
        XCTAssertEqual(full, 0)
        XCTAssertEqual(tick(levels(["source": .int(2)]))?.source, 2)
        XCTAssertEqual(full, 1)
        _ = tick(levels(["style": .int(0)]))
        XCTAssertEqual(full, 2)
        XCTAssertNil(tick(nil), "no face is picked any more")
        XCTAssertEqual(full, 2)
    }

    func testNothingItIsSentRunsOffTheScale() throws {
        let m = try XCTUnwrap(MeterCardReading(row(["level": .double(.nan), "peak": .double(7), "maxPeak": .double(-1), "text": .string("")])))
        XCTAssertEqual([m.level, m.peak, m.most], [0, 1, 0])
        XCTAssertEqual(m.text, "\u{2014}")
    }

    /// The engine's readouts carry their names, which a row has beside it.
    func testARowDoesNotSayItsNameTwice() throws {
        for (engine, shown) in [("MIC -6.0 dB", "-6.0 dB"), ("ALC G 1.0 dB", "1.0 dB"), ("V 12.8 V", "12.8 V"), ("SWR \u{2265}3.0:1", "\u{2265}3.0:1"),
                                ("T \u{2014}", "\u{2014}"), ("S9+20", "S9+20"), ("4.0 W", "4.0 W"), ("-112 dBm", "-112 dBm"), ("", "\u{2014}")] {
            let m = MeterCardReading(row(["rows": .list([.map(["label": .string("X"), "value": .string(engine)])])]))
            XCTAssertEqual(m?.rows.first?.value, shown, engine)
        }
        XCTAssertEqual(MeterCardReading(row(["second": .string("\u{2014}")]))?.lines, ["0.50 A"], "a readout with nothing to say takes no line")
    }

    func testARadioThatIsNotAnsweringShowsNothing() throws {
        var e = EngineState.idle
        e.meterCard = MeterCardReading(row(["style": .int(2), "rows": .list([.map(["label": .string("PWR"), "value": .string("4.0 W"), "level": .double(0.4), "danger": .double(0.5)])])]))
        func card(_ phase: ConnectionPhase) -> MeterCardReading? {
            LiveSnapshotMapper.snapshot(from: e, phase: phase, vfoLocked: false, now: .now, timeZone: .gmt).meterCard
        }
        XCTAssertEqual(card(.streaming)?.rows.first, .init(label: "PWR", value: "4.0 W", level: 0.4, danger: 0.5))
        let quiet = try XCTUnwrap(card(.stalled))
        XCTAssertEqual(quiet.text, "\u{2014}")
        XCTAssertEqual([quiet.level, quiet.peak, quiet.most], [0, 0, 0])
        XCTAssertEqual(quiet.rows.first?.value, "\u{2014}")
        XCTAssertEqual(quiet.style, .ladder)
    }

    /// Every source the page offers has a name on the card, and a face Lyra Glass can't draw reads as the first one.
    func testCoversEveryChoiceTheSettingsPageOffers() {
        for s in MeterSettingsPane.txSources { XCTAssertFalse(MeterCardReading(row(["source": .int(s.value)]))?.name.isEmpty ?? true, s.title) }
        for s in MeterCardStyle.allCases { XCTAssertTrue(MeterSettingsPane.styles.contains { $0.value == s.rawValue && $0.title == s.title }) }
        XCTAssertEqual(MeterCardStyle(engine: 18), .arc)
        XCTAssertEqual(MeterSettingsPane.glassStyles.map(\.value), [MeterSettingsPane.ownLook, 0, 1, 2], "its own look first, and nothing the card can't draw")
    }
}
