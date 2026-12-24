import Foundation
import Testing
@testable import Observatory

struct VoiceKeyerMathTests {
    @Test func otaNeedsTheOptInAndAVoiceMode() {
        #expect(VoiceKeyerMath.canSend(live: true, mode: "usb"))
        #expect(VoiceKeyerMath.canSend(live: true, mode: "FM"))
        #expect(!VoiceKeyerMath.canSend(live: false, mode: "USB"))
        #expect(!VoiceKeyerMath.canSend(live: true, mode: "CWU"))
        #expect(!VoiceKeyerMath.canSend(live: true, mode: "DIGU"))
        #expect(VoiceKeyerMath.sendHelp(live: false, mode: "CWU").hasPrefix("Turn on Enable TX"))
        #expect(VoiceKeyerMath.sendHelp(live: true, mode: "CWU").hasPrefix("Switch to a voice mode"))
    }

    @Test func wording() {
        #expect(VoiceKeyerMath.duration(ms: 7_400) == "0:07")
        #expect(VoiceKeyerMath.duration(ms: 90_000) == "1:30")
        #expect(VoiceKeyerMath.recordTitle(recording: false, counting: false, countdownSec: 0, recordMs: 0) == "● REC")
        #expect(VoiceKeyerMath.recordTitle(recording: false, counting: true, countdownSec: 3, recordMs: 0) == "⏱ 3…")
        #expect(VoiceKeyerMath.recordTitle(recording: true, counting: false, countdownSec: 0, recordMs: 12_000) == "■ 0:12")
        #expect(VoiceKeyerMath.gainText(3) == "+3 dB")
        #expect(VoiceKeyerMath.gainText(-6) == "−6 dB")
        #expect(VoiceKeyerMath.fkeyTitle(0) == "—")
        #expect(VoiceKeyerMath.fkeyTitle(4) == "F4")
    }

    @Test func clipsParseTheBanksRows() {
        let v = SettingValue.list([
            .map(["id": .string("c1"), "label": .string("CQ contest"), "kind": .int(0), "fkey": .int(1),
                  "gainDb": .double(-2), "durationMs": .int(4200)]),
            .map(["label": .string("no id")]),
            .map(["id": .string("c2"), "kind": .int(1)])])
        let clips = VoiceKeyerMath.clips(v)
        #expect(clips.map(\.id) == ["c1", "c2"])
        #expect(clips[0] == VoiceClip(id: "c1", label: "CQ contest", kind: 0, fkey: 1, gainDb: -2, durationMs: 4200))
        #expect(clips[1].label == "c2")
        #expect(clips[1].kind == 1)
    }
}

/// The file pickers live in the console (NSOpenPanel); the clip bank only takes the chosen path.
@MainActor
struct VoiceKeyerPickerTests {
    @Test func importingAWavAddsAVoiceClipNamedAfterTheFile() {
        let backend = MockPanelObjectBackend()
        let clips = PanelObjectStore(object: "clips", backend: backend)
        VoiceKeyerMath.importClip(URL(fileURLWithPath: "/Users/op/Clips/CQ contest.wav"), into: clips)
        #expect(backend.calls.count == 1)
        #expect(backend.calls[0].object == "clips")
        #expect(backend.calls[0].method == "importWav")
        #expect(backend.calls[0].args == [.string("CQ contest"), .int(0), .string("/Users/op/Clips/CQ contest.wav")])
    }

    @Test func choosingAFolderSetsTheBanksFolder() {
        let backend = MockPanelObjectBackend()
        let clips = PanelObjectStore(object: "clips", backend: backend)
        VoiceKeyerMath.setClipsFolder(URL(fileURLWithPath: "/Users/op/Clips", isDirectory: true), on: clips)
        #expect(backend.calls.map(\.method) == ["setClipsDir"])
        #expect(backend.calls[0].args == [.string("/Users/op/Clips")])
    }

    @Test func thePanelNoLongerAsksTheEngineToOpenADialog() throws {
        let url = SwiftRangeSource.root.appendingPathComponent("Panels/VoiceKeyerPanelView.swift")
        let src = try String(contentsOf: url, encoding: .utf8)
        #expect(!src.contains("importClipDialog"))
        #expect(!src.contains("changeClipsFolderDialog"))
    }
}
