import XCTest
@testable import Observatory

/// Transverter setup: what may be saved, what is asked first, and the buttons.
@MainActor
final class TransverterTests: XCTestCase {
    /// A 2 m transverter with a 28 MHz radio side.
    private func two() -> TransverterDraft {
        var d = TransverterDraft(index: 3)
        (d.name, d.enabled, d.lowMHz, d.highMHz, d.loMHz) = ("2 m", true, 144, 148, 116)
        return d
    }
    private func row(_ extra: [String: SettingValue] = [:]) -> SettingValue {
        .map(["index": .int(0), "enabled": .bool(true), "setUp": .bool(false), "name": .string("2m"), "low": .double(144e6), "high": .double(148e6),
              "lo": .double(116e6), "error": .double(0), "disablePa": .bool(true), "rxOnly": .bool(false)].merging(extra) { _, new in new })
    }

    func testANewSlotHasTheAmplifierOff() {
        let d = TransverterDraft(index: 5)
        XCTAssertTrue(d.paOff)
        XCTAssertFalse(d.enabled)
        // A lock the engine did not report is on.
        let bare = TransverterDraft(.map(["index": .int(1)]))
        XCTAssertEqual(bare?.paOff, true)
        XCTAssertNil(TransverterDraft(.map(["index": .int(8)])))
        XCTAssertNil(TransverterDraft(.string("no")))
    }

    func testReadsAndWritesTheEnginesSlot() throws {
        let d = try XCTUnwrap(TransverterDraft(row()))
        XCTAssertEqual(d.lowMHz, 144)
        XCTAssertEqual(d.radioMHz.low, 28)
        XCTAssertEqual(d.radioMHz.high, 32)
        XCTAssertFalse(d.isSetUp)
        let out = two().saved
        XCTAssertEqual(Set(out.mapValue.keys), ["index", "enabled", "name", "low", "high", "lo", "error", "disablePa", "rxOnly"], "the bridge refuses a save with any missing")
        XCTAssertEqual(out["low"], .double(144_000_000))
        XCTAssertEqual(out["disablePa"], .bool(true))
    }

    private func problem(_ change: (inout TransverterDraft) -> Void, others: [TransverterDraft] = []) -> String {
        var d = two()
        change(&d)
        return d.problem(others: others) ?? ""
    }

    func testChecksWhatWasTyped() {
        XCTAssertNil(two().problem(others: [two()]), "a slot does not overlap itself")
        XCTAssertTrue(problem { $0.name = "  " }.contains("name"))
        XCTAssertTrue(problem { $0.name = "a very long name" }.contains("12 characters"))
        XCTAssertTrue(problem { ($0.lowMHz, $0.highMHz) = (148, 144) }.contains("end above"))
        XCTAssertTrue(problem { $0.highMHz = 144 }.contains("end above"))
        XCTAssertTrue(problem { ($0.lowMHz, $0.highMHz, $0.loMHz) = (14, 14.35, 0) }.contains("by itself"))
        XCTAssertTrue(problem { $0.highMHz = 10_000 }.contains("dial stops"))
        XCTAssertTrue(problem { $0.loMHz = .nan }.contains("not a number"))
    }

    /// What the bridge refuses (src/bridge/transverter_check.h), the page says before Save.
    func testHoldsToTheBridgesLimits() {
        XCTAssertTrue(problem { ($0.loMHz, $0.errorHz) = (114, 1_000_001) }.contains("1 MHz at most"))
        XCTAssertTrue(problem { ($0.loMHz, $0.errorHz) = (118, -1_000_001) }.contains("1 MHz at most"))
        XCTAssertEqual(problem { ($0.loMHz, $0.errorHz) = (114, 1_000_000) }, "")
        XCTAssertEqual(problem { ($0.loMHz, $0.errorHz) = (114, 1_000_000.4) }, "", "as it is saved, to the hertz")
        // An error large enough to bring the radio back into its range.
        XCTAssertTrue(problem { ($0.lowMHz, $0.highMHz, $0.loMHz, $0.errorHz) = (38.4, 38.5, -0.5, 1_000_000) }.contains("below zero"))
        XCTAssertTrue(problem { ($0.enabled, $0.loMHz) = (false, .infinity) }.contains("not a number"), "off or on")
        XCTAssertTrue(problem { ($0.enabled, $0.highMHz) = (false, 2e7) }.contains("can\u{2019}t be used"))
    }

    /// The engine keeps 12 UTF-16 units, so an emoji takes two or more of them.
    func testCountsTheNameAsTheEngineDoes() {
        XCTAssertEqual(problem { $0.name = "  123456789012 " }, "")
        XCTAssertEqual(problem { $0.name = "\u{1F4E1}\u{1F4E1}\u{1F4E1}\u{1F4E1}\u{1F4E1}\u{1F4E1}" }, "")
        let text = problem { $0.name = "\u{1F4E1}\u{1F4E1}\u{1F4E1}\u{1F4E1}\u{1F4E1}\u{1F4E1}2" }
        XCTAssertTrue(text.contains("12 characters") && text.contains("emoji"), text)
        XCTAssertFalse(problem { $0.name = "a very long name" }.contains("emoji"))
    }

    func testTheRadioHasToReachIt() {
        XCTAssertTrue(problem { $0.loMHz = 172 }.contains("below the band"), "the engine can't use an oscillator above the band")
        XCTAssertTrue(problem { $0.loMHz = 144 }.contains("below the band"))
        XCTAssertTrue(problem { $0.loMHz = 100 }.contains("48.000 MHz"))
        XCTAssertEqual(problem { ($0.lowMHz, $0.highMHz, $0.loMHz) = (144, 146.4, 108) }, "", "38.4 MHz itself is in reach")
        XCTAssertTrue(problem { ($0.lowMHz, $0.highMHz, $0.loMHz, $0.errorHz) = (144, 146.4, 108, -10) }.contains("stops at"), "the correction counts")
    }

    func testTwoSlotsCantClaimOneFrequency() throws {
        var example = try XCTUnwrap(TransverterDraft(row()))
        let text = problem({ _ in }, others: [example])
        XCTAssertTrue(text.contains("slot 1") && text.contains("example"))
        example.isSetUp = true
        XCTAssertFalse(problem({ _ in }, others: [example]).contains("example"))
        example.enabled = false
        XCTAssertEqual(problem({ _ in }, others: [example]), "")
        example.enabled = true
        (example.lowMHz, example.highMHz) = (148, 149)
        XCTAssertTrue(problem({ _ in }, others: [example]).contains("overlaps"), "both ends are in the band")
    }

    func testAnythingCanBePutByWhileItIsOff() {
        XCTAssertEqual(problem { ($0.enabled, $0.lowMHz) = (false, 0) }, "")
    }

    func testAsksBeforeItCouldTransmit() {
        var d = two()
        XCTAssertTrue(d.risk(was: nil)?.contains("low-level drive") == true)
        d.receiveOnly = true
        XCTAssertNil(d.risk(was: nil))
        d.paOff = false
        XCTAssertNil(d.risk(was: nil), "it can't be transmitted into at all")

        // An example was on in the engine, but nobody chose that.
        var before = two()
        XCTAssertNotNil(two().risk(was: before))
        before.isSetUp = true
        XCTAssertNil(two().risk(was: before))
        var full = two()
        full.paOff = false
        XCTAssertTrue(full.risk(was: before)?.contains("full power") == true)
        XCTAssertNil(full.risk(was: { var o = full; o.isSetUp = true; return o }()))
        before.receiveOnly = true
        XCTAssertNotNil(two().risk(was: before))
        before = two(); before.isSetUp = true; before.enabled = false
        XCTAssertNotNil(two().risk(was: before))
        full.enabled = false
        XCTAssertNil(full.risk(was: nil))
    }

    /// The same slot on another band, or behind another oscillator, is another transverter.
    func testAsksAgainWhenASlotThatSendsMoves() {
        for paOff in [true, false] {
            var before = two()
            (before.isSetUp, before.paOff) = (true, paOff)
            for change in [{ $0.lowMHz = 145 }, { $0.highMHz = 146 }, { $0.loMHz = 118 }] as [(inout TransverterDraft) -> Void] {
                var d = before
                change(&d)
                let text = d.risk(was: before) ?? ""
                XCTAssertTrue(text.contains(paOff ? "somewhere new" : "full power"), text)
                d.receiveOnly = true
                XCTAssertNil(d.risk(was: before))
            }
            var same = before
            (same.name, same.errorHz) = ("VHF", 120)
            XCTAssertNil(same.risk(was: before), "a name, or a correction, moves nothing")
            same.lowMHz = 144.0000000001
            XCTAssertNil(same.risk(was: before), "the same to the hertz")
        }
    }

    // MARK: The page

    func testThePageIsOnlyInLyraGlass() {
        XCTAssertFalse(SettingsCatalog.all.contains { $0.id == "transverters" })
        XCTAssertTrue(SettingsCatalog.together.contains { $0.id == "transverters" && $0.matches("xvtr") })
        XCTAssertNotNil(OneSettingsPages(store: SettingsStore(backend: MockSettingsBackend()), log: nil)("transverters"))
    }

    func testAnExampleIsNotShownAsOn() throws {
        var d = try XCTUnwrap(TransverterDraft(row()))
        XCTAssertFalse(TransverterSettingsPane.shown(d).enabled)
        XCTAssertEqual(TransverterSettingsPane.title(d), "1  2m (example)")
        d.isSetUp = true
        XCTAssertTrue(TransverterSettingsPane.shown(d).enabled)
        XCTAssertEqual(TransverterSettingsPane.title(d), "1  2m (on)")
        d.receiveOnly = true
        XCTAssertEqual(TransverterSettingsPane.title(d), "1  2m (on, receive only)")
        XCTAssertEqual(TransverterSettingsPane.title(TransverterDraft(index: 4)), "5  (empty)")
    }

    // MARK: Buttons

    private func state() -> EngineState {
        var e = EngineState.idle
        e.transverters = [Transverter(slot: 3, name: "2 m", lowHz: 144_000_000, highHz: 148_000_000)]
        return e
    }
    private func snap(_ e: EngineState) -> BandSnapshot {
        LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false, now: .now, timeZone: .gmt).band
    }

    func testAButtonForEachOneSetUp() {
        var e = state()
        XCTAssertEqual(snap(e).transverters.map(\.name), ["2 m"])
        XCTAssertNil(snap(e).activeTransverter)
        e.radio.rx1Hz = 144_200_000
        XCTAssertEqual(snap(e).activeTransverter, 3)
        XCTAssertEqual(snap(.idle).transverters, [])
        XCTAssertNil(Transverter(.map(["index": .int(0)])))
        XCTAssertEqual(Transverter(row()), Transverter(slot: 0, name: "2m", lowHz: 144_000_000, highHz: 148_000_000))
    }

    func testAButtonTunesTheReceiverInFocus() {
        func plan(_ e: EngineState, _ slot: Int = 3, locked: Bool = false) -> [EngineCall] {
            LiveCommandPlanner.calls(for: .tuneTransverter(slot), state: e, vfoLocked: locked)
        }
        var e = state()
        XCTAssertEqual(plan(e), [.tuneTransverter(3, rx2: false)])
        XCTAssertEqual(plan(e, 0), [], "not one of ours")
        XCTAssertEqual(plan(e, locked: true), [])
        e.radio.focusedRx = 2
        XCTAssertEqual(plan(e), [.setFocusedRx(1), .tuneTransverter(3, rx2: false)])
        e.radio.subEnabled = true
        XCTAssertEqual(plan(e), [.tuneTransverter(3, rx2: true)])
        e.transmit.txDisplayActive = true
        XCTAssertEqual(plan(e), [.stopTxForBlockedJump], "never a band change under power")
    }
}
