import Foundation
import Testing
@testable import Observatory

@MainActor
struct SettingsStoreTests {
    @Test func readsBackendValues() {
        let store = SettingsStore(backend: MockSettingsBackend())
        #expect(store.int("waterfallSpeed") == 20)
        #expect(store.bool("watermark"))
        #expect(store.string("traceColor") == "#00e5ff")
        #expect(store.double("dbMin") == -130)
    }

    @Test func writesGoToTheBackend() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        store.boolBinding("meteors").wrappedValue = true
        store.stringBinding("fillColor").wrappedValue = "#ff00aa"
        #expect(backend.values["meteors"] == .bool(true))
        #expect(backend.values["fillColor"] == .string("#ff00aa"))
        #expect(store.bool("meteors"))
    }

    @Test func keepsTheStoredKindOfANumber() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        // A Double-backed field writing an int setting stores an int, rounded.
        store.set("glow", .double(42.6))
        #expect(backend.values["glow"] == .int(43))
        store.set("dbMax", .int(-10))
        #expect(backend.values["dbMax"] == .double(-10))
    }

    @Test func coerceLeavesMatchingKindsAlone() {
        #expect(SettingsStore.coerce(.string("x"), like: .string("y")) == .string("x"))
        #expect(SettingsStore.coerce(.int(1), like: .bool(false)) == .bool(true))
        #expect(SettingsStore.coerce(.double(2), like: nil) == .double(2))
    }

    @Test func seesChangesMadeElsewhere() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        #expect(store.int("palette") == 0)
        backend.externalChange("palette", to: .int(3))
        #expect(store.int("palette") == 3)
    }

    @Test func readOnlyAndUnknownKeysAreRefused() {
        let backend = MockSettingsBackend()
        #expect(!backend.setSetting(.bool(true), for: "dualAdc"))
        #expect(!backend.setSetting(.int(1), for: "noSuchSetting"))
    }

    @Test func dspFilterTypeHasNoCwTransmit() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        store.setDspMinPhase(true, .phone, tx: true)
        store.setDspMinPhase(true, .cw, tx: true)
        #expect(store.dspMinPhase(.phone, tx: true))
        #expect(!store.dspMinPhase(.phone, tx: false))
        #expect(!store.dspMinPhase(.cw, tx: true))
    }

}

struct SettingsCatalogTests {
    /// The classic dialog's tab titles (SettingsDialog's addTab calls). Every one needs a page.
    static let classicTabs = [
        "Hardware", "Bands", "Audio", "DSP", "Noise", "Recording", "Visuals", "Meter",
        "Filters / BCD", "TX", "PA Gain", "Tuner", "VOX", "CW", "Calibration", "Network",
        "Remote", "CAT / Serial", "Apps", "Profiles", "Backup & Restore", "Weather",
    ]

    @Test func everyClassicTabHasAPage() {
        // Every classic tab has a page, or is one the Mac build leaves out on purpose; every other
        // page is one the classic dialog never had.
        let pages = Set(SettingsCatalog.all.map(\.title))
        let leftOut = Set(SettingsCatalog.leftOutOnMac)
        for tab in Self.classicTabs { #expect(pages.contains(tab) != leftOut.contains(tab), "\(tab)") }
        for page in pages where !Self.classicTabs.contains(page) {
            #expect(SettingsCatalog.nativeOnly.contains(page), "\(page)")
        }
        #expect(SettingsCatalog.all.count + leftOut.count
                == Self.classicTabs.count + SettingsCatalog.nativeOnly.count)
    }

    @Test func idsAreUnique() {
        let ids = SettingsCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func searchMatchesTitlesAndKeywords() {
        let visuals = SettingsCatalog.category(id: "visuals")!
        #expect(visuals.matches(""))
        #expect(visuals.matches("WATERFALL"))
        #expect(visuals.matches("colour"))
        #expect(!visuals.matches("keyer"))
    }

    @Test func topicsMapToPages() {
        #expect(SettingsCatalog.category(forTopic: "panadapter")?.id == "visuals")
        #expect(SettingsCatalog.category(forTopic: "qrv")?.id == "network")
        #expect(SettingsCatalog.category(forTopic: "mcp")?.id == "mcp")
        #expect(SettingsCatalog.category(forTopic: "filters") == nil)
    }

    @Test func droppedMemoryAndBandsPagesAreGone() {
        #expect(SettingsCatalog.category(forTopic: "memory") == nil)
        #expect(SettingsCatalog.category(id: "bands") == nil)
        #expect(!SettingsCatalog.all.contains { $0.title == "Bands" })
    }
}

@MainActor
struct OneSettingsTests {
    @Test func everyPageOfBothSettingsHasAPlace() {
        let ids = SettingsCatalog.together.map(\.id)
        #expect(Set(ids).count == ids.count)
        for page in SettingsCatalog.all where page.id != "apps" { #expect(ids.contains(page.id), "\(page.title)") }
        // Station, Callbook, QSL, WSJT-X, Spots, Devices, Backups and AI.
        for id in ["station", "lookup", "qsl", "wsjtx", "spots", "devices", "backup", "ai"] { #expect(ids.contains(id), "\(id)") }
        #expect(LoggerSettingsPanelView.Page.allCases.count == 8, "a new logbook page needs a place here too")
    }

    @Test func aPageIsFoundByItsOldName() {
        for page in SettingsCatalog.all where page.id != "apps" {
            let new = SettingsCatalog.together.first { $0.id == page.id }!
            let old = page.title.components(separatedBy: CharacterSet(charactersIn: " /&"))[0]
            #expect(new.matches(old), "\(page.title)")
        }
        #expect(SettingsCatalog.together.first { $0.id == "network" }!.matches("apps"))
    }

    @Test func everyLogPageIsMadeEvenWithNoLogbook() {
        let pages = OneSettingsPages(store: SettingsStore(backend: MockSettingsBackend()), log: nil)
        for id in ["station", "devices", "lookup", "qsl", "spots", "wsjtx", "contest", "ai", "backup", "safety", "bandplan"] {
            #expect(pages(id) != nil, "\(id)")
        }
        #expect(pages("cw") == nil)
    }

    @Test func regionAndUnitsAreSetForTheRadioAndTheLogAtOnce() {
        let backend = MockSettingsBackend(), store = SettingsStore(backend: backend)
        backend.externalChange("bandPlanRegion", to: .string("US"))
        let log = LoggerSettingsModel(store: LoggerSettingsStore(url: nil), secrets: MemorySecretStore())
        StationSettingsPage.setRegion("IARU_R1", store, log)
        #expect(store.string("bandPlanRegion") == "IARU_R1" && log.value.station.ituRegion == 1)
        StationSettingsPage.setRegion("NONE", store, log)
        #expect(log.value.station.ituRegion == 1, "None says nothing about where the station is")
        StationSettingsPage.setMiles(false, store, log)
        #expect(!log.value.station.useMiles && store.page("qs:wx/distance_unit", .string("mi")).stringValue == "km")
    }

    @Test func aContestUsesLyrasCallWhenTheLogHasNone() throws {
        let app = LoggerApp(radio: FakeRadio(), paths: nil, secrets: MemorySecretStore(), http: FakeHttpTransport(status: 503, ""),
                            lyraStation: StationIdentity(callsign: "W1AW", grid: "FN31"))
        let services = try app.services.get()
        #expect(services.contest.station() == .init(callsign: "W1AW", grid: "FN31"))
    }
}

struct SettingsControlsTests {
    @Test func numberFormatting() {
        #expect(SettingsNumberField.format(0, decimals: 0, suffix: "%", zeroText: "Off") == "Off")
        #expect(SettingsNumberField.format(42, decimals: 0, suffix: "%", zeroText: "Off") == "42 %")
        #expect(SettingsNumberField.format(-120, decimals: 1, suffix: "dB", zeroText: nil) == "-120.0 dB")
        #expect(SettingsNumberField.parse(" -95.5 dB") == -95.5)
        #expect(SettingsNumberField.parse("Off") == nil)
    }

    @Test func hexColours() {
        #expect(SettingsColor.rgb(hex: "#00e5ff")! == (0, 0xE5, 0xFF))
        #expect(SettingsColor.rgb(hex: "00E5FF")! == (0, 0xE5, 0xFF))
        #expect(SettingsColor.rgb(hex: "#12345") == nil)
    }

    @Test func customRampRunsDarkToBright() {
        let ramp = SettingsPalettePreview.customRamp(base: (200, 100, 0))
        #expect(ramp.count == 768)
        #expect(Array(ramp[0..<3]) == [0, 0, 0])
        // At 65% the ramp reaches the base colour, then lifts toward white.
        let i = Int((0.65 * 255).rounded(.down))
        #expect(ramp[i * 3] <= 200 && ramp[i * 3] >= 195)
        #expect(ramp[255 * 3 + 2] > 150)
    }
}

struct SettingsPageModelTests {
    @Test func appRowRoundTrips() {
        let row = AppShortcutRow(name: "FLDigi", path: "/Applications/fldigi.app", args: "-x", autoStart: true)
        #expect(AppShortcutRow(row.value) == row)
        // A missing field reads as empty, as an unused classic row does.
        #expect(AppShortcutRow(.map(["name": .string("A")])) == AppShortcutRow(name: "A"))
    }

    @Test func appRowNamesItselfFromThePath() {
        #expect(AppShortcutRow(path: "/Applications/wsjtx.app").displayName == "wsjtx")
        #expect(AppShortcutRow(name: "FT8", path: "/x/wsjtx.app").displayName == "FT8")
    }

    @Test func meterPickersFallBackToTheirFirstOption() {
        // A TX-only source saved for the RX picker shows as the RX picker's first entry.
        #expect(MeterSettingsPane.shown(1, in: MeterSettingsPane.rxSources) == 0)
        #expect(MeterSettingsPane.shown(13, in: MeterSettingsPane.txSources) == 13)
        #expect(MeterSettingsPane.shown(-1, in: MeterSettingsPane.secondaryReadouts) == -1)
        // Retired meter faces are not offered.
        #expect(MeterSettingsPane.shown(5, in: MeterSettingsPane.styles) == 0)
    }

    @MainActor @Test func meterValuesBindToMeterModelProperties() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        store.pageDouble("meter:calDb", 0).wrappedValue = -3.5
        #expect(backend.pageValues["meter:calDb"] == .double(-3.5))
    }

    @Test func noiseProfilesReadFromTheList() {
        let item = NoiseProfileItem(.map(["name": .string("40m"), "info": .string("192 kHz")]))
        #expect(item == NoiseProfileItem(name: "40m", info: "192 kHz"))
        #expect(NoiseSettingsPane.deletePrompt(1) == "Delete 1 selected profile? This removes the file.")
        #expect(NoiseSettingsPane.deletePrompt(3) == "Delete 3 selected profiles? This removes the files.")
    }

    @Test func pageKeysAreToldApartFromPrefs() {
        #expect(SettingsStore.isPageKey("meter:style"))
        #expect(SettingsStore.isPageKey("noise.list"))
        #expect(SettingsStore.isPageKey("qs:wx/enabled"))
        #expect(!SettingsStore.isPageKey("waterfallSpeed"))
    }

    @Test func calibrationReadouts() {
        #expect(CalibrationSettingsPane.ppm(1.0) == "+0.00 ppm")
        #expect(CalibrationSettingsPane.ppm(1.0000012) == "+1.20 ppm")
        #expect(CalibrationSettingsPane.ppm(0.9999985) == "-1.50 ppm")
        #expect(CalibrationSettingsPane.errorTone(1.5) == 0)
        #expect(CalibrationSettingsPane.errorTone(-12) == 1)
        #expect(CalibrationSettingsPane.errorTone(40) == 2)
        let st = CalibrationStatus(.map(["valid": .bool(true), "suggested": .double(1.000001), "windows": .int(3)]))
        #expect(st.valid && st.windows == 3 && st.suggested == 1.000001 && !st.measuring)
    }

    @Test func recordingSizesAndSummary() {
        #expect(RecordingSettingsPane.size(1_572_864) == "1.5 MB")
        #expect(RecordingSettingsPane.size(2_415_919_104) == "2.25 GB")
        let under = RecordingSettingsPane.summary(count: 1, total: 1_048_576, capMB: 5120)
        #expect(under.text == "1 session · 1.0 MB of 5.00 GB cap" && !under.over)
        let over = RecordingSettingsPane.summary(count: 2, total: 3 * 1_048_576, capMB: 2)
        #expect(over.over && over.text == "2 sessions · 3.0 MB of 2.0 MB cap")
        #expect(RecordingSettingsPane.summary(count: 0, total: 0, capMB: 0).text == "0 sessions · 0.0 MB")
        #expect(RecordingSettingsPane.deletePrompt(["a", "b"]).hasPrefix("Permanently delete these 2 session folders?"))
    }

    @Test func profileEditsRoundTripAndLock() {
        var e = ProfileEdits()
        e.rxBandwidth = 2800; e.txBandwidth = 3000; e.micSource = "tci"; e.micGainDb = -3.5; e.agcMode = "slow"
        #expect(ProfileEdits(e.value) == e)
        e.setLow(150, tx: false)
        #expect(e.filterLow == 150 && e.txFilterLow == 0)
        e.bwLocked = true
        e.setLow(200, tx: true)
        #expect(e.filterLow == 200 && e.txFilterLow == 200)
        var c = CompanionConfig()
        c.enabled = true; c.name = "VarAC"; c.command = "/Applications/VarAC.app"; c.delayMs = 1500
        #expect(CompanionConfig(c.value) == c)
        #expect(CompanionConfig(.map([:])).delayMs == 2500)
    }

    @MainActor @Test func readDoesNotBumpRevision() {
        let backend = MockSettingsBackend()
        backend.actionResults["comp.get"] = .map(["enabled": .bool(true)])
        let store = SettingsStore(backend: backend)
        let before = store.revision
        #expect(store.read("comp.get", .string("FT8"))?["enabled"]?.boolValue == true)
        #expect(store.revision == before)
        store.perform("prof.load", .string("FT8"))
        #expect(store.revision != before)
    }

    @Test func backupSnapshotLabelsAndRestoreDefaults() {
        #expect(BackupSnapshot(name: "Before contest", when: "2026-11-26T14:05:00").label
                == "2026-11-26  14:05   Before contest")
        #expect(BackupSnapshot(automatic: true, when: "2026-11-20T08:00:00").label.hasSuffix("(automatic)"))
        #expect(BackupSnapshot(when: "2026-11-20T08:00:00").label.hasSuffix("(manual)"))
        let s = BackupSnapshot(path: "/x.lyra", name: "n", automatic: true, when: "2026-01-01T00:00:00")
        #expect(BackupSnapshot(s.value) == s)
        let sections = [BackupSection(.map(["id": .string("tx"), "label": .string("TX")])),
                        BackupSection(.map(["id": .string("layout"), "layout": .bool(true)]))]
        #expect(BackupSection.defaultChosen(sections) == ["tx"])
        #expect(sections[1].label == "layout")
    }

    @Test func onlyAnMcpOnlyRestoreSkipsTheRestart() {
        #expect(!BackupSection.needsRestart(["mcp"]))
        #expect(BackupSection.needsRestart(["mcp", "tx"]))
        #expect(BackupSection.needsRestart(["radio"]))
        #expect(!BackupSection.needsRestart([]))
    }

    @Test func tciStatusLine() {
        #expect(NetworkSettingsPane.tciStatus(.map(["running": .bool(true), "clients": .int(1)])).text
                == "Listening, 1 client connected.")
        #expect(NetworkSettingsPane.tciStatus(.map(["running": .bool(true), "clients": .int(3)])).text
                == "Listening, 3 clients connected.")
        let failed = NetworkSettingsPane.tciStatus(.map(["running": .bool(false), "error": .string("port in use")]))
        #expect(failed.error && failed.text == "Couldn't start: port in use")
        #expect(NetworkSettingsPane.tciStatus(.map([:])) == ("Stopped.", false))
        #expect(NetworkSettingsPane.colorModes.map(\.value) == [0, 1, 2, 3, 4])
    }

    @Test func tunerPointCells() {
        #expect(TunerPoint.mhz(14_100_000) == "14.100000")
        #expect(TunerPoint.hz(fromMHz: " 7.0745 ") == 7_074_500)
        #expect(TunerPoint.hz(fromMHz: "abc") == nil && TunerPoint.hz(fromMHz: "0") == nil)
        let p = TunerPoint(freqHz: 3_573_000, band: "80 M", input: "12", note: "FT8")
        #expect(TunerPoint(.map(["freqHz": .double(3_573_000), "band": .string("80 M"), "input": .string("12"),
                                 "note": .string("FT8")])) == p)
        #expect(p.edit(2)["index"]?.intValue == 2 && p.edit(2)["freqHz"]?.doubleValue == 3_573_000)
    }

    @Test func voxMeter() {
        #expect(VoxSettingsPane.fraction(-60) == 0 && VoxSettingsPane.fraction(0) == 1)
        #expect(VoxSettingsPane.fraction(-30) == 0.5 && VoxSettingsPane.fraction(-200) == 0 && VoxSettingsPane.fraction(6) == 1)
        #expect(VoxSettingsPane.levelText(-35.4) == "-35 dBFS")
        #expect(VoxSettingsPane.levelText(nil) == "—" && VoxSettingsPane.levelText(-200) == "—")
    }

    @MainActor @Test func voxSwitchGoesThroughTheConsolePress() {
        // The page never writes VOX on directly; it asks for the console's gated press.
        let backend = MockSettingsBackend()
        backend.actionResults["vox.toggle"] = .bool(false)
        let store = SettingsStore(backend: backend)
        store.perform("vox.toggle")
        #expect(backend.actions.map(\.name) == ["vox.toggle"])
    }
    @Test func cwBreakInAndHang() {
        #expect(CwSettingsPane.breakInOptions.map(\.value) == [0, 1, 2])
        #expect(CwSettingsPane.hangApplies(breakIn: 0) && CwSettingsPane.hangApplies(breakIn: 1))
        #expect(!CwSettingsPane.hangApplies(breakIn: 2))
    }

    @MainActor @Test func cwSettingsAreEngineValues() {
        // CW settings are page values on the stream, never Prefs keys, and a write reaches the backend.
        #expect(SettingsStore.isPageKey("cw.speedWpm") && SettingsStore.isPageKey("cw.breakIn"))
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        store.pageInt("cw.speedWpm", 25).wrappedValue = 30
        #expect(backend.pageValues["cw.speedWpm"] == .int(30))
    }

    @Test func paCalibrationReadiness() {
        // Split and CW stop a calibration; less than full drive is a caution; else ready.
        let base: [String: SettingValue] = ["drivePct": .int(100), "driveSource": .string("Tune drive"),
                                            "rxBand": .string("20m"), "txBand": .string("40m")]
        var st = base
        #expect(PaGainSettingsPane.readiness(.map(st)).tone == .ready)
        st["drivePct"] = .int(40)
        #expect(PaGainSettingsPane.readiness(.map(st)).tone == .caution)
        #expect(PaGainSettingsPane.readiness(.map(st)).detail.contains("Tune drive is at 40%"))
        st["inCw"] = .bool(true)
        #expect(PaGainSettingsPane.readiness(.map(st)).chip == "IN CW")
        st["split"] = .bool(true)
        #expect(PaGainSettingsPane.readiness(.map(st)).chip == "SPLIT ON: TX 40m")
    }

    @Test func paReadingLine() {
        #expect(PaGainSettingsPane.readingLine(.map([:])).hasPrefix("Tune to an amateur band"))
        #expect(PaGainSettingsPane.readingLine(.map(["rxBand": .string("20m")])) == "On 20m. TUN a full-drive carrier to capture a reading.")
        let live = PaGainSettingsPane.readingLine(.map(["rxBand": .string("20m"), "keyed": .bool(true),
                                                        "liveW": .double(5.04), "fullDrive": .bool(true)]))
        #expect(live == "Transmitting on 20m: Lyra reads 5.0 W raw, full drive.")
        let held = PaGainSettingsPane.readingLine(.map(["rxBand": .string("20m"), "capturedW": .double(4.9)]))
        #expect(held.contains("Captured 4.9 W raw on 20m, not at full drive"))
    }

    @Test func paCalibrationResults() {
        let ok = PaGainSettingsPane.calibrationMessage(.map(["result": .string("ok"), "band": .string("20m"),
                                                             "watts": .double(5), "fullOutputSet": .bool(true)]))
        #expect(ok.ok && ok.text.contains("Full Output is set to 5.0 W"))
        for code in ["noBand", "split", "cw", "capArmed", "noReading", "badValue"] {
            #expect(!PaGainSettingsPane.calibrationMessage(.map(["result": .string(code)])).ok)
        }
        #expect(!PaGainSettingsPane.calibrationMessage(nil).ok)
    }

    @Test func paCapArmGate() {
        // A fresh arm needs the cap on and a measured band; an armed cap can always be disarmed.
        #expect(!PaGainSettingsPane.canToggleArm(capOn: false, armed: false, anyMeasured: true))
        #expect(!PaGainSettingsPane.canToggleArm(capOn: true, armed: false, anyMeasured: false))
        #expect(PaGainSettingsPane.canToggleArm(capOn: true, armed: false, anyMeasured: true))
        #expect(PaGainSettingsPane.canToggleArm(capOn: true, armed: true, anyMeasured: false))
        #expect(PaGainSettingsPane.trimText(1.0) == nil && PaGainSettingsPane.trimText(1.0421) == "×1.042")
    }

    @Test func paBandRowsReadFromTheList() {
        let r = PaBandRow(.map(["band": .int(11), "name": .string("11m"), "gain": .double(90), "fullW": .double(4),
                                "trim": .double(0.95), "tuned": .bool(true)]))
        #expect(r == PaBandRow(band: 11, name: "11m", gain: 90, fullW: 4, trim: 0.95, tuned: true))
    }

    @Test func txCtcssAndDeviation() {
        // The tone menu snaps a stored tone to the table; 0 (or noise near it) is None.
        #expect(TxSettingsPane.ctcssOptions.first?.value == 0 && TxSettingsPane.ctcssOptions.count == 51)
        #expect(TxSettingsPane.ctcssSelection(0) == 0 && TxSettingsPane.ctcssSelection(0.3) == 0)
        #expect(TxSettingsPane.ctcssSelection(100.0) == 100.0 && TxSettingsPane.ctcssSelection(88.4) == 88.5)
        #expect(TxSettingsPane.deviationName(kHz: 5) == "Wide (US)")
        #expect(TxSettingsPane.deviationName(kHz: 2.5) == "Narrow (US / EU)" && TxSettingsPane.deviationName(kHz: 3) == nil)
        #expect(TxSettingsPane.micSources.map(\.value) == ["mic1", "tci", "micpc"])
        #expect(TxSettingsPane.tuneDriveModes.map(\.value) == [0, 1, 2])
    }

    @MainActor @Test func txInhibitIsAPageValueNotAKeyingCall() {
        // The page writes the inhibit lockout as a stream setting; it never runs a TX press.
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        store.setPage("tx.inhibit", .bool(true))
        #expect(backend.pageValues["tx.inhibit"] == .bool(true) && backend.actions.isEmpty)
    }

    @Test func ocRowsAndPins() {
        let r = OcRow(.map(["kind": .string("swl"), "index": .int(3), "name": .string("31m BC"), "rx": .int(0b1001000),
                            "tx": .int(0), "enabled": .bool(true)]))
        #expect(r.id == "swl3" && OcRow.has(r.rx, pin: 4) && OcRow.has(r.rx, pin: 7) && !OcRow.has(r.rx, pin: 1))
        #expect(r.pin(7, tx: false, on: false) == .map(["kind": .string("swl"), "index": .int(3), "pin": .int(7),
                                                       "tx": .bool(false), "on": .bool(false)]))
        #expect(FiltersSettingsPane.pinActions.map(\.value) == Array(0...6))
        #expect(FiltersSettingsPane.n2adrPins.count == 7)
    }

    @Test func ocLiveRowText() {
        let rows = [OcRow(kind: "hf", index: 5, name: "20m"), OcRow(kind: "xvtr", index: 0, name: "2m"),
                    OcRow(kind: "swl", index: 2, name: "41m BC")]
        #expect(FiltersSettingsPane.liveText(.map(["kind": .string("hf"), "index": .int(5)]), rows: rows) == "Live J16: 20m.")
        #expect(FiltersSettingsPane.liveText(.map(["kind": .string("swl"), "index": .int(2)]), rows: rows) == "Live J16: 41m BC (SWL row).")
        #expect(FiltersSettingsPane.liveText(.map(["kind": .string("xvtr"), "index": .int(0)]), rows: rows).hasPrefix("Live J16: 2m."))
        #expect(FiltersSettingsPane.liveText(.map(["kind": .string(""), "index": .int(-1)]), rows: rows).hasPrefix("Live J16: none"))
        #expect(FiltersSettingsPane.ioStatusText("detected") == "Detected" && FiltersSettingsPane.ioStatusText("x") == "Not detected")
    }

    @Test func hardwareRadioRows() {
        let row = RadioRow(.map(["ip": .string("192.168.1.50"), "mac": .string("aa:bb"), "board": .string("HermesLite"),
                                 "firmware": .string("gw v73.2, 4 rx"), "protocol": .int(1), "busy": .bool(true),
                                 "connected": .bool(true), "activeRig": .bool(true)]))
        #expect(row.id == "aa:bb" && row.connected && row.activeRig && row.protocolVersion == 1)
        #expect(row.detail == "HermesLite · gw v73.2, 4 rx · BUSY")
        // A manual row has no MAC until its probe answers, so it is keyed by address.
        let manual = RadioRow(.map(["ip": .string("10.0.0.9"), "board": .string("manual"), "firmware": .string("not probed")]))
        #expect(manual.id == "10.0.0.9" && manual.detail == "manual · not probed" && !manual.connected)
    }

    @Test func hardwareConnectionAndScanText() {
        #expect(HardwareSettingsPane.connectionText(state: "p1", ip: "192.168.1.50") == "Connected to 192.168.1.50")
        #expect(HardwareSettingsPane.connectionText(state: "p2", ip: "10.0.0.2").contains("Protocol 2"))
        #expect(HardwareSettingsPane.connectionText(state: "off", ip: "") == "Not connected")
        #expect(HardwareSettingsPane.scanText(scanning: true, lastCount: 3) == "Scanning…")
        #expect(HardwareSettingsPane.scanText(scanning: false, lastCount: -1) == nil)
        #expect(HardwareSettingsPane.scanText(scanning: false, lastCount: 1) == "Scan complete: 1 radio found.")
        #expect(HardwareSettingsPane.scanText(scanning: false, lastCount: 2) == "Scan complete: 2 radios found.")
    }

    @Test func hardwareOpenAndSwitchResults() {
        // The page handles these itself: opening shows progress, another rig asks to switch.
        #expect(HardwareSettingsPane.openMessage("opening") == nil && HardwareSettingsPane.openMessage("otherRig") == nil)
        #expect(HardwareSettingsPane.openMessage("busy")?.alert == false)
        #expect(HardwareSettingsPane.openMessage("p1Anan")?.alert == true)
        #expect(HardwareSettingsPane.openMessage("unknown")?.text.contains("Discover") == true)
        let ok = HardwareSettingsPane.switchMessage("ok", label: "HL2")
        #expect(!ok.warning && ok.text.contains("Quit and reopen"))
        // A switch refused for transmit, or for an unreadable transmit state, is a warning.
        #expect(HardwareSettingsPane.switchMessage("transmitting", label: "HL2").warning)
        #expect(HardwareSettingsPane.switchMessage("unknownTx", label: "HL2").warning)
    }

    @Test func hardwareManualCoordinates() {
        typealias C = HardwareSettingsPane.Coordinates
        #expect(HardwareSettingsPane.coordinateProblem(C(lat: "", lon: "")) == nil)        // clears the fallback
        #expect(HardwareSettingsPane.coordinateProblem(C(lat: "41.5", lon: "-83.6")) == nil)
        #expect(HardwareSettingsPane.coordinateProblem(C(lat: "41.5", lon: "")) == "Enter both a latitude and a longitude.")
        #expect(HardwareSettingsPane.coordinateProblem(C(lat: "91", lon: "0")) != nil)
        #expect(HardwareSettingsPane.coordinateProblem(C(lat: "0", lon: "-181")) != nil)
        #expect(HardwareSettingsPane.coordinateProblem(C(lat: "north", lon: "1")) != nil)
        #expect(HardwareSettingsPane.regions.map(\.value) == ["US", "IARU_R1", "IARU_R3", "NONE"])
        #expect(HardwareSettingsPane.countries.map(\.value) == ["AUTO", "UK", "CA"])
    }

    @Test func hardwareSampleRates() {
        #expect(HardwareSettingsPane.sampleRates.map(\.value) == [96_000, 192_000, 384_000])
        #expect(HardwareSettingsPane.sampleRateSelection(384_000) == 384_000)
        // 48 kHz isn't offered, so a stored 48 k (or anything else) shows as 192 kHz.
        #expect(HardwareSettingsPane.sampleRateSelection(48_000) == 192_000)
        #expect(HardwareSettingsPane.sampleRateSelection(0) == 192_000)
    }

    @MainActor @Test func sampleRateSwitchGoesThroughTheEngine() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        #expect(store.sampleRate == 192_000)
        store.applySampleRate(384_000)
        #expect(store.sampleRate == 384_000 && backend.values["sampleRate"] == .int(384_000))
        // A rate the radio doesn't stream at is refused and leaves the stored rate alone.
        #expect(!backend.applySampleRate(48_000))
        store.applySampleRate(48_000)
        #expect(store.sampleRate == 384_000)
    }

    @Test func visualsGridAndFrameRate() {
        // 35 (the Prefs default) is the console's 8 % border; 0 hides the grid; out of range clamps.
        #expect(abs(NeonSpectrumView.gridOpacity(level: 35) - 0.08) < 1e-9)
        #expect(NeonSpectrumView.gridOpacity(level: 0) == 0 && NeonSpectrumView.gridOpacity(level: -5) == 0)
        #expect(NeonSpectrumView.gridOpacity(level: 200) == NeonSpectrumView.gridOpacity(level: 100))
        #expect(VisualsSettingsPane.frameRateOptions(current: 60).map(\.value) == [30, 60, 120])
        // A stored rate the menu doesn't offer stays selectable.
        #expect(VisualsSettingsPane.frameRateOptions(current: 45).map(\.value) == [30, 45, 60, 120])
        #expect(LyraMetalView.targetFPS(lowPower: false, preferred: 120) == 120)
        #expect(LyraMetalView.targetFPS(lowPower: true, preferred: 120) == 30)
        #expect(LyraMetalView.targetFPS(lowPower: true, preferred: 24) == 24)
        #expect(LyraMetalView.targetFPS(lowPower: false, preferred: 0) == 1)
    }

    @MainActor @Test func gridAndFrameRateReachTheSpectrum() {
        var e = EngineState.idle
        e.display.gridLevel = 70
        e.display.targetFps = 30
        let snap = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                               now: Date(timeIntervalSince1970: 0),
                                               timeZone: TimeZone(identifier: "UTC")!)
        #expect(snap.display.gridLevel == 70 && snap.display.targetFps == 30)
        let bridge = SpectrumBridge.mock()
        bridge.apply(snap.display)
        #expect(bridge.gridLevel == 70 && bridge.targetFps == 30)
    }
}
