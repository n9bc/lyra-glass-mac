import Foundation
import Testing
@testable import Observatory

/// The 11 m / CB band chip and the channel ticks (Prefs.cbBandEnabled), as the Qt Band panel and
/// panadapter showed them.
@MainActor
struct CbBandTests {
    private let cb = EngineBand(name: "cb_11m", lowHz: 26_965_000, highHz: 27_405_000, defaultHz: 27_185_000)
    private let ten = EngineBand(name: "10m", lowHz: 28_000_000, highHz: 29_700_000, defaultHz: 28_400_000)

    private func snapshot(_ edit: (inout EngineState) -> Void,
                          overlays: EngineOverlays = EngineOverlays()) -> RadioSnapshot {
        var e = EngineState.idle
        e.display.spanHz = 200_000
        edit(&e)
        return LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false,
                                           now: Date(timeIntervalSince1970: 0),
                                           timeZone: TimeZone(identifier: "UTC")!, overlays: overlays)
    }

    @Test func theChipIsLabelledCbAndSitsAfterTheHamBands() {
        #expect(LiveSnapshotMapper.bandLabel("cb_11m") == "CB")
        let s = snapshot { $0.bands = [ten, cb] }
        #expect(s.band.bands == ["10", "CB"])
    }

    @Test func theChipLightsWhileTunedInsideTheBand() {
        let s = snapshot { $0.bands = [ten, cb]; $0.radio.rx1Hz = 27_185_000 }
        #expect(s.band.selectedBand == "CB")
        #expect(s.main.bandName == "CB")
    }

    @Test func theChipRecallsTheCbBandMemory() {
        var e = EngineState.idle
        e.bands = [ten, cb]
        let calls = LiveCommandPlanner.calls(for: .selectBand("CB"), state: e, vfoLocked: false, lastSmoothing: nil)
        #expect(calls == [.recallBand(name: "cb_11m", defaultHz: 27_185_000, rx2: false)])
    }

    @Test func channelTicksFollowTheCbSetting() {
        let o = EngineOverlays(cbChannels: [
            EngineCbChannel(hz: 27_185_000, label: "Ch19", note: "Highway / truckers", mode: "AM")])
        let on = snapshot({ $0.display.cbBandEnabled = true }, overlays: o).display
        #expect(on.cbChannels == [CbChannelMarker(hz: 27_185_000, label: "Ch19",
                                                  note: "Highway / truckers", mode: "AM")])
        #expect(snapshot({ $0.display.cbBandEnabled = false }, overlays: o).display.cbChannels.isEmpty)
    }

    @Test func subStackDropsTheTicks() {
        let o = EngineOverlays(cbChannels: [EngineCbChannel(hz: 27_185_000, label: "Ch19", note: "", mode: "AM")])
        let d = snapshot({ $0.display.cbBandEnabled = true }, overlays: o).display
        #expect(d.view(for: .sub).cbChannels.isEmpty)
    }

    @Test func aTickTunesInTheChannelsMode() {
        let ch = CbChannelMarker(hz: 27_385_000, label: "Ch38", note: "SSB LSB", mode: "LSB")
        #expect(SpectrumOverlayControls.command(for: ch) == .tuneLandmark(hz: 27_385_000, mode: "LSB"))
        #expect(SpectrumOverlayControls.help(for: ch)
            == "Tune to CB Ch38 at \(ConsoleFormat.frequency(27_385_000)) LSB\nSSB LSB")
        let plain = CbChannelMarker(hz: 27_005_000, label: "Ch4", note: "", mode: "AM")
        #expect(!SpectrumOverlayControls.help(for: plain).contains("\n"))
    }
}
