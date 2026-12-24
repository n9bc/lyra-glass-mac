import Foundation
import Testing
@testable import Observatory

@Suite("Logger radio link") @MainActor
struct RadioLinkTests {
    @Test func readsFrequencyAndModeFromTheRadio() {
        let backend = MockRadioBackend()
        let link = LyraRadioLink(backend: backend)
        backend.send(.tuneLandmark(hz: 14_225_000, mode: "USB"))
        #expect(link.reading.frequencyHz == 14_225_000)
        #expect(link.reading.frequencyKhz == 14225)
        #expect(link.reading.mode == "USB")
        #expect(link.reading.band == "20m")
    }

    @Test func tunesTheDialAndModeTogether() {
        let backend = MockRadioBackend()
        let link = LyraRadioLink(backend: backend)
        link.tune(hz: 7_030_000, mode: "CWU")
        #expect(backend.snapshot.main.frequencyHz == 7_030_000)
        #expect(backend.snapshot.main.mode == .cwu)
        link.tune(hz: 7_031_000, mode: nil)
        #expect(backend.snapshot.main.frequencyHz == 7_031_000)
        #expect(backend.snapshot.main.mode == .cwu, "no mode leaves the radio's own")
        link.setMode("LSB")
        #expect(backend.snapshot.main.mode == .lsb)
    }

    /// A park, a contest spot or the map: the radio stays on the CW sideband it is on.
    @Test(arguments: [("CWL", "CW", RadioMode.cwl), ("CWU", "CW", .cwu), ("CWU", "CWL", .cwu), ("USB", "CW", .cwu), ("LSB", "CWL", .cwu),
                      ("CWL", "SSB", .lsb), ("CWL", "FT8", .digu), ("CWL", "AM", .am), ("CWL", "", .cwl)])
    func aCwSpotKeepsTheSidebandInUse(from: String, spot: String, now: RadioMode) throws {
        let backend = MockRadioBackend()
        backend.send(.setMode(.main, try #require(RadioMode(rawValue: from))))
        LyraRadioLink(backend: backend).tune(hz: 7_011_000, mode: RadioModeMap.rigMode(log: spot, hz: 7_011_000))
        #expect(backend.snapshot.main.mode == now)
        #expect(backend.snapshot.main.frequencyHz == 7_011_000)
    }

    @Test func aBandReplayIsNotWhereAContactIsLogged() {
        var s = RadioSnapshot.sample
        s.main.frequencyHz = 14_225_000
        s.main.mode = .usb
        s.session.live = LiveReceiver(carrierHz: 7_030_000, mode: "CWU")
        let reading = LyraRadioLink(backend: MockRadioBackend(snapshot: s)).reading
        #expect(reading.frequencyHz == 7_030_000)
        #expect(reading.mode == "CWU")
        #expect(reading.band == "40m")
    }

    @Test func lyraGlassLogsVfoAWhicheverVfoTheKeysTune() {
        var s = RadioSnapshot.sample
        s.session.live = nil
        s.session.focused = .sub
        s.main.frequencyHz = 14_225_000
        s.main.mode = .usb
        s.sub.frequencyHz = 7_030_000
        s.sub.mode = .cwu
        let backend = MockRadioBackend(snapshot: s)
        let glass = LyraRadioLink(backend: backend, mainOnly: true).reading
        #expect(glass.frequencyHz == 14_225_000)
        #expect(glass.mode == "USB")
        #expect(LyraRadioLink(backend: backend).reading.frequencyHz == 7_030_000, "Lyra Mac Edition follows the chosen VFO")
    }

    /// Both at once: a band replay, with VFO B the one the radio itself was left on.
    @Test func lyraGlassLogsTheRadiosOwnVfoAWhileTheBandReplays() {
        var s = RadioSnapshot.sample
        s.main.frequencyHz = 14_020_000
        s.main.mode = .cwu
        s.session.live = LiveReceiver(carrierHz: 7_030_000, mode: "CWU", mainMode: "USB", mainFilterHz: 2700,
                                      mainCarrierHz: 14_225_000)
        let backend = MockRadioBackend(snapshot: s)
        let glass = LyraRadioLink(backend: backend, mainOnly: true).reading
        #expect(glass.frequencyHz == 14_225_000)
        #expect(glass.mode == "USB")
        #expect(glass.band == "20m")
        let mac = LyraRadioLink(backend: backend).reading
        #expect(mac.frequencyHz == 7_030_000, "Lyra Mac Edition follows the chosen VFO")
        #expect(mac.mode == "CWU")
    }

    @Test(arguments: [("CWL", "CW", nil),("CWU", "CW", nil), ("LSB", "SSB", "LSB"), ("USB", "SSB", "USB"),
                      ("DIGU", "DATA", nil), ("SAM", "AM", nil), ("FM", "FM", nil)] as [(String, String, String?)])
    func rigModesBecomeAdifModes(rig: String, mode: String, submode: String?) {
        #expect(RadioModeMap.logMode(rig: rig) == .init(mode: mode, submode: submode))
    }

    @Test func digitalModeComesFromTheDigitalProgram() {
        #expect(RadioModeMap.logMode(rig: "DIGU", digital: "FT8").mode == "FT8")
    }

    @Test func theLogPanelIsAConsoleTool() {
        #expect(LoggerPanels.all.map(\.name) == LoggerPanels.names)
        for name in LoggerPanels.names {
            #expect(NativePanels.nativeNames.contains(name))
            #expect(NativePanels.swiftOnlyTools.contains(name))
        }
        let panels = NativePanels()
        panels.installLogger(LoggerApp(radio: LyraRadioLink(backend: MockRadioBackend())))
        #expect(panels.handles("Log"))
    }

    /// The core must stay usable outside Lyra.
    @Test func theCoreImportsNoUIAndNothingOfLyras() throws {
        let core = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "LoggerCore")
        let files = FileManager.default.enumerator(at: core, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!files.isEmpty)
        let allowed: Set<String> = ["Foundation", "Network", "SQLite3", "Security", "Synchronization", "Observation", "Compression"]
        for f in files {
            for line in try String(contentsOf: f, encoding: .utf8).split(separator: "\n") where line.hasPrefix("import ") {
                let module = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
                #expect(allowed.contains(module), "\(f.lastPathComponent) imports \(module)")
            }
        }
    }
}
