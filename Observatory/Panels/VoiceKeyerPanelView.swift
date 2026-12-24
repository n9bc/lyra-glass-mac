import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The Voice Keyer (src/qml/VoiceKeyerPanel.qml): a bank of recorded voice messages, each sent over
// the air (▶ OTA, which keys the radio) or played locally (▶ Review). Bound to the keyer
// ("voicekeyer") and its clip bank ("clips"); the engine's mode gates OTA to voice modes, as in
// the Qt panel, and the keyer itself refuses to play until its "Enable TX" opt-in is on. The
// console opens this panel only while console TX is on.

struct VoiceClip: Equatable, Identifiable {
    var id: String
    var label: String
    /// 0 = a voice message, 1 = recorded receive audio.
    var kind: Int
    /// 1…12, or 0 when no F-key is assigned.
    var fkey: Int
    var gainDb: Double
    var durationMs: Int
}

enum VoiceKeyerMath {
    /// The modes a voice clip can be sent in.
    static func isVoiceMode(_ mode: String) -> Bool {
        ["USB", "LSB", "AM", "SAM", "DSB", "FM"].contains(mode.uppercased())
    }

    /// "0:07", "1:30".
    static func duration(ms: Int) -> String {
        let s = Int((Double(ms) / 1000).rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func clips(_ v: SettingValue?) -> [VoiceClip] {
        (v?.listValue ?? []).compactMap {
            guard let id = $0["id"]?.stringValue else { return nil }
            return VoiceClip(id: id, label: $0["label"]?.stringValue ?? id, kind: $0["kind"]?.intValue ?? 0,
                             fkey: $0["fkey"]?.intValue ?? 0, gainDb: $0["gainDb"]?.doubleValue ?? 0,
                             durationMs: $0["durationMs"]?.intValue ?? 0)
        }
    }

    /// Imports a WAV the operator picked into the clip bank as a voice message (kind 0), named
    /// after the file. The engine resamples it to 48 kHz mono.
    @MainActor static func importClip(_ url: URL, into clips: PanelObjectStore) {
        clips.call("importWav", .string(url.deletingPathExtension().lastPathComponent), .int(0),
                   .string(url.path))
    }

    /// Points the clip bank at the folder the operator picked; existing clips keep their files.
    @MainActor static func setClipsFolder(_ url: URL, on clips: PanelObjectStore) {
        clips.call("setClipsDir", .string(url.path))
    }

    /// ▶ OTA sends only with the keyer's transmit opt-in on and in a voice mode.
    static func canSend(live: Bool, mode: String) -> Bool { live && isVoiceMode(mode) }

    static func sendHelp(live: Bool, mode: String) -> String {
        if !live { return "Turn on Enable TX first (verify on a dummy load)." }
        if !isVoiceMode(mode) { return "Switch to a voice mode (SSB, AM or FM) to transmit." }
        return "Transmit this clip over the air."
    }

    /// The REC button: counting down, recording (with its length), or idle.
    static func recordTitle(recording: Bool, counting: Bool, countdownSec: Int, recordMs: Int) -> String {
        if counting { return "⏱ \(countdownSec)…" }
        if recording { return "■ " + duration(ms: recordMs) }
        return "● REC"
    }

    /// The REC button: starts recording `source` (0 = mic, 1 = receive audio), cancels the
    /// countdown, or stops and saves.
    @MainActor static func toggleRecord(_ keyer: PanelObjectStore, source: Int) {
        if keyer.bool("recording") { keyer.call("stopRecord", .string("")) }
        else if keyer.bool("counting") { keyer.call("cancelCountdown") }
        else { keyer.call("startRecord", .int(source)) }
    }

    /// "+3 dB", "−6 dB", "0 dB".
    static func gainText(_ db: Double) -> String {
        let r = Int(db.rounded())
        return (r > 0 ? "+" : r < 0 ? "−" : "") + "\(abs(r)) dB"
    }

    static func fkeyTitle(_ n: Int) -> String { n == 0 ? "—" : "F\(n)" }
}

struct VoiceKeyerPanelView: View {
    let keyer: PanelObjectStore
    let clips: PanelObjectStore
    let stream: PanelObjectStore
    let engine: PanelObjectStore
    /// Where the mic is chosen; nil leaves the picker out.
    var settings: SettingsStore? = nil

    @State private var editing = false
    /// What REC captures: 0 = the mic (a voice message), 1 = the receive audio.
    @State private var recSource = 0

    static let txColor = Color(hex: "#ff7a5c")
    static let reviewColor = Color(hex: "#7ee081")
    static let accent = Color(hex: "#00e5ff")

    var body: some View {
        let live = keyer.bool("live")
        let mode = engine.string("mode")
        let list = VoiceKeyerMath.clips(clips.value("clips"))
        let playing = keyer.string("playingId")
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader("Voice Keyer", subtitle: live ? "Transmit on" : "Transmit off") {
                Button(live ? "TX ● on" : "Enable TX") { keyer.set("live", .bool(!live)) }
                    .buttonStyle(ConsoleChipButtonStyle(live ? .warn : .plain))
                    .help("Enable voice-keyer transmit. Verify on a dummy load first. Off = build and manage clips only.")
                Button(editing ? "Done" : "Edit") { editing.toggle() }
                    .buttonStyle(ConsoleChipButtonStyle(editing ? .on : .plain))
            }
            if !live {
                Text("Transmit is off. Turn on Enable TX above (verify on a dummy load first) to key clips. You can build the bank now: import a WAV, rename, set F-keys and per-clip gain.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#e0b060"))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: "#231a10")))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(hex: "#7a5a20")))
            }
            if let settings { MicPicker(store: settings) }
            controls
            PanelSliderRow("Gain", value: Binding(get: { keyer.double("gainDb") },
                                                  set: { keyer.set("gainDb", .double($0.rounded())) }),
                           in: -20...10, unit: "dB", help: "Playback gain for every clip, on top of each clip's own trim.")
            if !playing.isEmpty {
                ProgressView(value: min(max(keyer.double("progress"), 0), 1))
                    .tint(Self.accent)
            }
            ScrollView {
                VStack(spacing: 8) {
                    if list.isEmpty {
                        Text("No clips yet. Import a WAV to start your bank.")
                            .font(.system(size: 11))
                            .foregroundStyle(LyraDS.Palette.textMuted)
                            .padding(.vertical, 10)
                    }
                    ForEach(list) { clip in
                        VoiceClipRow(clip: clip, active: playing == clip.id, editing: editing,
                                     canSend: VoiceKeyerMath.canSend(live: live, mode: mode),
                                     sendHelp: VoiceKeyerMath.sendHelp(live: live, mode: mode),
                                     keyer: keyer, clips: clips)
                    }
                    Button("+ Import WAV") { chooseClip() }
                        .buttonStyle(ConsoleChipButtonStyle(.plain))
                        .frame(maxWidth: .infinity)
                }
            }
            WhyNotSending()
            let error = clips.string("lastError")
            if !error.isEmpty {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(LyraDS.Palette.pink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(spacing: 6) {
                Text("Clips").font(.system(size: 10)).foregroundStyle(LyraDS.Palette.textMuted)
                Text(clips.string("clipsDir"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(LyraDS.Palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Open") { keyer.call("openClipsFolder") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                Button("Change…") { chooseFolder() }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
            }
        }
        .padding(14)
    }

    private func chooseClip() {
        let panel = NSOpenPanel()
        panel.title = "Import voice clip"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.wav]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        VoiceKeyerMath.importClip(url, into: clips)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose clips folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        let dir = clips.string("clipsDir")
        if !dir.isEmpty { panel.directoryURL = URL(fileURLWithPath: dir) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        VoiceKeyerMath.setClipsFolder(url, on: clips)
    }

    /// REC source, REC, Bypass DSP, Stop.
    private var controls: some View {
        let recording = keyer.bool("recording")
        let counting = keyer.bool("counting")
        let busy = recording || counting
        return HStack(spacing: 8) {
            Button(recSource == 1 ? "RX" : "Mic") { recSource = recSource == 1 ? 0 : 1 }
                .buttonStyle(ConsoleChipButtonStyle(recSource == 1 ? .armed : .plain))
                .disabled(busy)
                .help("What REC captures: Mic = a voice message; RX = the receive audio.")
            Button(VoiceKeyerMath.recordTitle(recording: recording, counting: counting,
                                              countdownSec: keyer.int("countdownSec"),
                                              recordMs: keyer.int("recordMs"))) {
                VoiceKeyerMath.toggleRecord(keyer, source: recSource)
            }
            .buttonStyle(ConsoleChipButtonStyle(counting ? .warn : .hot))
            .disabled(!(stream.bool("running") || busy))
            .help(stream.bool("running") || busy
                  ? "Record a new clip (no transmit). Click again to stop and save; rename it in Edit."
                  : "Connect the radio to record.")
            Button("Bypass DSP") { keyer.set("bypassDsp", .bool(!keyer.bool("bypassDsp"))) }
                .buttonStyle(ConsoleChipButtonStyle(keyer.bool("bypassDsp") ? .on : .plain))
                .help("Play clips as recorded: skip Lyra's TX rack (Speech, EQ, Combinator, Plating). WDSP stages (Leveler, PHROT, ALC) and the bandpass stay on. Off = run the full TX chain.")
            Spacer()
            Button("■ Stop") { keyer.call("stop") }
                .buttonStyle(ConsoleChipButtonStyle(.hot))
                .help("Stop the clip playing now.")
        }
    }
}

/// One clip: send view (▶ OTA, ▶ Review) or edit view (name, F-key, gain, delete).
private struct VoiceClipRow: View {
    let clip: VoiceClip
    let active: Bool
    let editing: Bool
    let canSend: Bool
    let sendHelp: String
    let keyer: PanelObjectStore
    let clips: PanelObjectStore
    @State private var name = ""

    var body: some View {
        HStack(spacing: 8) {
            if clip.fkey > 0 {
                Text("F\(clip.fkey)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(active ? VoiceKeyerPanelView.accent : Color(hex: "#8fb0bc"))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .stroke(active ? VoiceKeyerPanelView.accent : Color(hex: "#5b6b76")))
            }
            if editing { editView } else { sendView }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(active ? Color(hex: "#10303a") : Color(hex: "#1c252b")))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(active ? Color(hex: "#7fd6ef") : Color(hex: "#3a4750")))
    }

    private var sendView: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(clip.label)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if clip.kind == 1 {
                        Text("RX").font(.system(size: 9)).foregroundStyle(LyraDS.Palette.textMuted)
                            .padding(.horizontal, 4)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(hex: "#4a5a64")))
                    }
                }
                Text(VoiceKeyerMath.duration(ms: clip.durationMs) + (active ? "  ▮ playing…" : ""))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(active ? VoiceKeyerPanelView.accent : LyraDS.Palette.textMuted)
            }
            Spacer()
            Button("▶ OTA") { keyer.call("playOta", .string(clip.id)) }
                .buttonStyle(ConsoleChipButtonStyle(canSend ? .hot : .dim))
                .disabled(!canSend)
                .help(sendHelp)
            Button("▶ Review") { keyer.call("playReview", .string(clip.id)) }
                .buttonStyle(ConsoleChipButtonStyle(.armed))
                .help("Play locally on this Mac (default output). No transmit.")
        }
    }

    private var editView: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                TextField("clip name", text: $name, prompt: LoggerStyle.prompt("clip name"))
                    .textFieldStyle(.lyraBox)
                    .onSubmit { commitName() }
                    .onAppear { name = clip.label }
                    .onChange(of: clip.label) { _, v in name = v }
                HStack(spacing: 8) {
                    Text("F-key").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
                    Picker("F-key", selection: Binding(get: { clip.fkey },
                                                       set: { clips.call("setFkey", .string(clip.id), .int($0)) })) {
                        ForEach(0...12, id: \.self) { Text(VoiceKeyerMath.fkeyTitle($0)).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 70)
                    Text("Gain").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
                    SettingsNumberField("Clip gain", value: Binding(
                        get: { clip.gainDb.rounded() },
                        set: { clips.call("setGainDb", .string(clip.id), .double($0.rounded())) }),
                        range: -20...20, step: 1, decimals: 0, suffix: "dB")
                }
            }
            Spacer()
            Button {
                commitName()
                if SettingsDialogs.confirm("Delete “\(clip.label)”?", "The clip's WAV file is deleted too.",
                                           button: "Delete", destructive: true) {
                    clips.call("remove", .string(clip.id))
                }
            } label: { Image(systemName: "trash") }
                .buttonStyle(ConsoleChipButtonStyle(.hot))
                .help("Delete this clip")
        }
    }

    private func commitName() {
        if name != clip.label { clips.call("setLabel", .string(clip.id), .string(name)) }
    }
}
