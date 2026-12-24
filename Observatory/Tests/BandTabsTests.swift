import Foundation
import Testing
@testable import Observatory

/// The BC, Gen and Time band tabs, as the Qt Band panel's BC row and Gen row (GEN1-3, TIME) ran them.
@MainActor
struct BandTabsTests {
    private let forty = EngineBand(name: "40m", lowHz: 7_000_000, highHz: 7_300_000, defaultHz: 7_074_000)
    private let bc49 = EngineBand(name: "bc_49m", lowHz: 5_900_000, highHz: 6_200_000, defaultHz: 5_975_000)
    private let bc41 = EngineBand(name: "bc_41m", lowHz: 7_200_000, highHz: 7_450_000, defaultHz: 7_255_000)
    private let gens = [EngineGenSlot(slot: 1, hz: 10_000_000, mode: "AM"),
                        EngineGenSlot(slot: 2, hz: 15_000_000, mode: "AM", label: "WWV 15"),
                        EngineGenSlot(slot: 3, hz: 1_000_000, mode: "AM")]
    private let stations = [EngineTimeStation(id: "WWV", name: "WWV (Fort Collins, CO)", mode: "AM",
                                              freqsKhz: [2500, 5000, 10000]),
                            EngineTimeStation(id: "WWVH", name: "WWVH (Kekaha, HI)", mode: "AM",
                                              freqsKhz: [2500, 5000, 10000]),
                            EngineTimeStation(id: "CHU", name: "CHU (Ottawa, ON)", mode: "USB",
                                              freqsKhz: [3330, 7850, 14670])]

    private func state(_ edit: (inout EngineState) -> Void = { _ in }) -> EngineState {
        var e = EngineState.idle
        e.display.spanHz = 200_000
        e.bands = [forty]
        e.broadcastBands = [bc49, bc41]
        e.genSlots = gens
        e.timeStations = stations
        edit(&e)
        return e
    }

    private func band(_ edit: (inout EngineState) -> Void = { _ in }) -> BandSnapshot {
        LiveSnapshotMapper.snapshot(from: state(edit), phase: .streaming, vfoLocked: false,
                                    now: Date(timeIntervalSince1970: 0),
                                    timeZone: TimeZone(identifier: "UTC")!, overlays: EngineOverlays()).band
    }

    private func calls(_ c: RadioCommand, locked: Bool = false,
                       _ edit: (inout EngineState) -> Void = { _ in }) -> [EngineCall] {
        LiveCommandPlanner.calls(for: c, state: state(edit), vfoLocked: locked, lastSmoothing: nil)
    }

    // MARK: - BC

    @Test func broadcastChipsAreLabelledByMeterBandAndStayOffTheHamTab() {
        let b = band()
        #expect(b.broadcastBands == ["49m", "41m"])
        #expect(b.bands == ["40"])
    }

    @Test func theBroadcastChipHoldingTheFocusedReceiverLights() {
        #expect(band { $0.radio.rx1Hz = 5_975_000 }.selectedBroadcastBand == "49m")
        #expect(band { $0.radio.rx1Hz = 10_000_000 }.selectedBroadcastBand == "")
        // Sub focused: its frequency picks the chip, as it does on the Ham tab.
        let sub = band {
            $0.radio.rx1Hz = 5_975_000; $0.radio.rx2Hz = 7_255_000
            $0.radio.subEnabled = true; $0.radio.focusedRx = 2
        }
        #expect(sub.selectedBroadcastBand == "41m")
    }

    @Test func fortyOneMetresLightsOnBothTabsWhereItOverlapsFortyMetres() {
        let b = band { $0.radio.rx1Hz = 7_250_000 }
        #expect(b.selectedBand == "40")
        #expect(b.selectedBroadcastBand == "41m")
    }

    @Test func aBroadcastChipRecallsItsBandMemory() {
        #expect(calls(.selectBand("49m")) == [.recallBand(name: "bc_49m", defaultHz: 5_975_000, rx2: false)])
        let sub = calls(.selectBand("41m")) { $0.radio.subEnabled = true; $0.radio.focusedRx = 2 }
        #expect(sub == [.recallBand(name: "bc_41m", defaultHz: 7_255_000, rx2: true)])
        #expect(calls(.selectBand("49m"), locked: true).isEmpty)
        // A band change is never made under power.
        #expect(calls(.selectBand("49m")) { $0.transmit.txDisplayActive = true } == [.stopTxForBlockedJump])
    }

    // MARK: - Gen

    @Test func genChipsCarryTheSlotsAndTheActiveOne() {
        let b = band { $0.genActiveSlot = 2 }
        #expect(b.genSlots.map(\.title) == ["GEN1", "GEN2", "GEN3"])
        #expect(b.genSlots[1] == GenSlotChip(slot: 2, hz: 15_000_000, mode: "AM", label: "WWV 15"))
        #expect(b.activeGenSlot == 2)
        #expect(band().activeGenSlot == 0)
    }

    @Test func aGenChipRecallsAndResetsItsSlot() {
        #expect(calls(.recallGenSlot(2)) == [.recallGenSlot(2)])
        #expect(calls(.recallGenSlot(0)).isEmpty)
        #expect(calls(.recallGenSlot(4)).isEmpty)
        #expect(calls(.recallGenSlot(1), locked: true).isEmpty)
        #expect(calls(.resetGenSlot(3)) == [.resetGenSlot(3)])
        // Resetting the active slot re-tunes, so the VFO lock holds it; any other slot resets.
        #expect(calls(.resetGenSlot(1), locked: true) { $0.genActiveSlot = 1 }.isEmpty)
        #expect(calls(.resetGenSlot(3), locked: true) { $0.genActiveSlot = 1 } == [.resetGenSlot(3)])
    }

    @Test func genCaptionAndHelpNameWhatTheSlotRecalls() {
        let g = GenSlotChip(slot: 2, hz: 15_000_000, mode: "AM", label: "WWV 15")
        #expect(BandModeColumnContent.genCaption(g) == "15.000 AM")
        #expect(BandModeColumnContent.genHelp(g).hasPrefix("GEN2 (WWV 15): 15.000 MHz AM."))
    }

    // MARK: - Time

    @Test func timeStationsKeepTheCycleOrderInHertz() {
        let b = band()
        #expect(b.timeStations.map(\.id) == ["WWV", "WWVH", "CHU"])
        #expect(b.timeStations[2] == TimeStationChip(id: "CHU", name: "CHU (Ottawa, ON)", mode: "USB",
                                                     frequenciesHz: [3_330_000, 7_850_000, 14_670_000]))
    }

    @Test func theStationRx1SitsOnLights() {
        #expect(band { $0.radio.rx1Hz = 7_850_000 }.tunedTimeStation == "CHU")
        // WWV and WWVH share carriers: the first in cycle order is named.
        #expect(band { $0.radio.rx1Hz = 10_000_000 }.tunedTimeStation == "WWV")
        #expect(band { $0.radio.rx1Hz = 10_000_001 }.tunedTimeStation == "")
    }

    @Test func timeCyclesAndTunesListedEntriesOnly() {
        #expect(calls(.cycleTimeStation) == [.cycleTimeStation])
        #expect(calls(.cycleTimeStation, locked: true).isEmpty)
        #expect(calls(.cycleTimeStation) { $0.timeStations = [] }.isEmpty)
        #expect(calls(.tuneTimeStation(station: 2, frequency: 1)) == [.tuneTimeStation(station: 2, frequency: 1)])
        #expect(calls(.tuneTimeStation(station: 3, frequency: 0)).isEmpty)
        #expect(calls(.tuneTimeStation(station: 2, frequency: 3)).isEmpty)
        #expect(calls(.tuneTimeStation(station: 0, frequency: 0), locked: true).isEmpty)
        // Restarting the cycle moves nothing, so the lock does not hold it.
        #expect(calls(.resetTimeCycle, locked: true) == [.resetTimeCycle])
    }

    // MARK: - Header and capabilities

    @Test func theHeaderDetailFollowsTheTabOnShow() {
        let b = band {
            $0.radio.rx1Hz = 7_250_000; $0.genActiveSlot = 3
        }
        #expect(BandModeColumnContent.bandDetail(tab: "Ham", b) == "40 m")
        #expect(BandModeColumnContent.bandDetail(tab: "BC", b) == "41m BC")
        #expect(BandModeColumnContent.bandDetail(tab: "Gen", b) == "GEN3")
        #expect(BandModeColumnContent.bandDetail(tab: "Time", b) == "")
        let wwv = band { $0.radio.rx1Hz = 5_000_000 }
        #expect(BandModeColumnContent.bandDetail(tab: "Time", wwv) == "WWV")
        #expect(BandModeColumnContent.bandDetail(tab: "BC", wwv) == "")
    }

    @Test func theLiveConsoleEnablesTheTabs() {
        for isP2 in [false, true] {
            #expect(BackendCapabilities.live(nnrAvailable: true, isP2: isP2).control(.bandTabs) == .available)
        }
    }

    @Test func theTabsStillOmitXvtrAndMem() {
        #expect(RadioSnapshot.sample.band.tabs == ["Ham", "BC", "Gen", "Time"])
    }

    // MARK: - Sample backend

    @Test func sampleGenRecallLightsTheSlotAndABandClickReleasesIt() {
        var s = MockRadioBackend.applying(.recallGenSlot(1), to: .sample)
        #expect(s.band.activeGenSlot == 1)
        #expect(s.main.frequencyHz == 10_000_000)
        s = MockRadioBackend.applying(.selectBand("31m"), to: s)
        #expect(s.band.activeGenSlot == 0)
        #expect(s.band.selectedBroadcastBand == "31m")
        #expect(s.main.frequencyHz == 9_580_000)
    }

    @Test func sampleTimeEntryTunesTheStationInItsMode() {
        let s = MockRadioBackend.applying(.tuneTimeStation(station: 2, frequency: 1), to: .sample)
        #expect(s.main.frequencyHz == 7_850_000)
        #expect(s.main.mode == .usb)
        #expect(s.band.tunedTimeStation == "CHU")
    }
}
