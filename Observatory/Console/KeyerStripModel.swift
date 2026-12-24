import AppKit
import Observation

/// One button of the transmit deck's keyer strip: a voice clip or a CW macro.
struct KeyerClip: Identifiable, Equatable {
    enum Source: Hashable {
        /// A clip of the voice keyer's bank, by its id.
        case voice(String)
        /// A macro of the CW bank, by its index.
        case cw(Int)
    }

    var id: Source
    /// "F1"…"F12", or "" when no F-key is assigned.
    var key: String
    var name: String
    /// What it sends, for the tooltip: a clip's length, a macro's filled-in text.
    var detail: String
    /// Being sent (or reviewed) now.
    var active: Bool
}

/// The keyer strip's state and actions: the operator's voice clips, or their CW macros in CW mode.
/// It reads the same stores as the Voice Keyer and CW panels, so an edit there shows here at once,
/// and it sends CW through the CW console's model, so Repeat and Stop agree in both places.
///
/// Sending needs console TX on and, for voice, the keyer's own "TX enabled" switch and a voice
/// mode, as in the panels. The engine's key-down gate still has the last word.
@MainActor @Observable
final class KeyerStripModel {
    enum Kind { case voice, cw }

    @ObservationIgnored let voice: PanelObjectStore
    @ObservationIgnored let bank: PanelObjectStore
    @ObservationIgnored let cw: CwConsoleModel
    /// The console's TX switch.
    @ObservationIgnored private let txLive: @MainActor () -> Bool

    /// The engine at the moment of asking.
    struct Reasons {
        /// Why the key-down gate would refuse, for the operator; "" when it would not.
        var gate: @MainActor () -> String
        /// Why the last press was refused, or what stopped the sending; nil when nothing is in the way.
        var problem: @MainActor () -> String?
    }
    /// Only Lyra Glass sets it, and shows `problem`: its buttons aren't greyed.
    @ObservationIgnored var reasons: Reasons?
    /// For a few seconds after a press.
    private var tells = false
    @ObservationIgnored private var telling: Task<Void, Never>?

    init(voice: PanelObjectStore, clips: PanelObjectStore, cw: CwConsoleModel,
         txLive: @escaping @MainActor () -> Bool) {
        self.voice = voice
        self.bank = clips
        self.cw = cw
        self.txLive = txLive
    }

    var kind: Kind { cw.cwActive ? .cw : .voice }
    var title: String { kind == .cw ? "CW keyer" : "Voice keyer" }
    var shortTitle: String { kind == .cw ? "CW" : "Voice" }
    /// The panel that edits what the strip shows, by its tool name.
    var panelName: String { kind == .cw ? "CW" : "Voice Keyer" }

    /// The whole bank: F-key order first, then the ones without a key in bank order.
    var clips: [KeyerClip] {
        let rows: [(fkey: Int, clip: KeyerClip)]
        switch kind {
        case .voice:
            let playing = voice.string("playingId")
            rows = VoiceKeyerMath.clips(bank.value("clips")).map {
                ($0.fkey, KeyerClip(id: .voice($0.id), key: Self.key($0.fkey), name: $0.label,
                                    detail: VoiceKeyerMath.duration(ms: $0.durationMs), active: $0.id == playing))
            }
        case .cw:
            let sending = cw.macros.int("sendingIndex")
            rows = cw.bank.map {
                ($0.fkey, KeyerClip(id: .cw($0.index), key: Self.key($0.fkey), name: $0.name,
                                    detail: CwConsoleMath.line($0), active: $0.index == sending))
            }
        }
        return (rows.filter { $0.fkey > 0 }.sorted { $0.fkey < $1.fkey } + rows.filter { $0.fkey <= 0 }).map(\.clip)
    }

    private static func key(_ n: Int) -> String { n > 0 ? "F\(n)" : "" }

    // MARK: Sending

    /// Whether a clip can be sent now, or why not.
    var sendStatus: CapabilityStatus {
        guard txLive() else {
            let why = reasons?.gate() ?? ""
            return .unavailable(why.isEmpty ? "Console TX is off. Turn it on with the TX switch under MOX." : why)
        }
        guard kind == .voice else { return .available }
        guard txEnabled else {
            return .unavailable(reasons == nil ? "Turn on TX enabled first (verify on a dummy load)."
                                               : "Turn on Enable TX in the Voice Keyer first.")
        }
        guard VoiceKeyerMath.isVoiceMode(cw.engine.string("mode")) else {
            return .unavailable("Switch to a voice mode (SSB, AM or FM) or CW to send.")
        }
        return .available
    }

    /// Sends a clip over the air. A clip left over from the other mode is not sent.
    func press(_ clip: KeyerClip) {
        tell()
        guard sendStatus == .available else { return }
        switch clip.id {
        case .voice(let id): if kind == .voice { voice.call("playOta", .string(id)) }
        case .cw(let index): if kind == .cw { cw.send(index) }
        }
    }

    /// F1…F12: sends the clip whose badge shows that key. False when there is none, or it cannot send.
    @discardableResult func fire(fkey: Int) -> Bool {
        guard let clip = clips.first(where: { $0.key == Self.key(fkey) }) else { return false }
        let sends = sendStatus == .available
        press(clip)
        return sends
    }

    /// Why the last press sent nothing, or was cut short (Lyra Glass). It goes after a few seconds, or once it is
    /// no longer so.
    var problem: String? {
        blocked ?? (kind == .cw ? cw.problem : nil) ?? (tells ? reasons?.problem() : nil)
    }
    /// The same, for a press that was held back here, so that the engine was never asked.
    var blocked: String? {
        guard tells, reasons != nil, case .unavailable(let why) = sendStatus else { return nil }
        return why
    }

    /// Something was pressed, or stopped by itself.
    func tell() {
        guard reasons != nil else { return }
        tells = true
        telling?.cancel()
        telling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.tells = false }
        }
    }

    /// Always allowed: it only ends a transmission.
    func stop() {
        switch kind {
        case .voice: voice.call("stop")
        case .cw: cw.stop()
        }
    }

    // MARK: Voice keyer

    /// The voice keyer's own transmit switch, the panel's "Enable TX".
    var txEnabled: Bool { voice.bool("live") }
    func toggleTxEnabled() { voice.set("live", .bool(!txEnabled)) }

    var recording: Bool { voice.bool("recording") }
    var counting: Bool { voice.bool("counting") }
    var recordTitle: String {
        VoiceKeyerMath.recordTitle(recording: recording, counting: counting,
                                   countdownSec: voice.int("countdownSec"), recordMs: voice.int("recordMs"))
    }
    /// Recording taps the radio's audio, so it needs the radio running.
    var recordStatus: CapabilityStatus {
        cw.stream.bool("running") || recording || counting ? .available : .unavailable("Connect the radio to record.")
    }

    /// Records the mic into a new clip; again to cancel the countdown, or to stop and save.
    func toggleRecord() { VoiceKeyerMath.toggleRecord(voice, source: 0) }

    // MARK: CW keyer

    var wpm: Int { cw.stream.int("cwKeyerSpeedWpm") }
    func nudgeWpm(_ by: Int) { cw.stream.set("cwKeyerSpeedWpm", .int(min(max(wpm + by, 5), 60))) }

    // MARK: Keyboard

    /// Handles F1…F12 for a Lyra window; true when the event was used. A held key sends once.
    func handleKey(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown,
              let n = ConsoleKeyMap.functionKey(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                                textInputActive: window.firstResponder is NSText) else { return false }
        return event.isARepeat || fire(fkey: n)
    }
}

extension KeyerStripModel {
    /// In-memory clips and macros for sample data, previews and tests.
    static func sample(
        mode: String = "USB",
        voice: [String] = ["CQ contest", "CQ DX", "QRZ?", "Callsign", "Name and QTH", "Thanks, 73"]
    ) -> KeyerStripModel {
        let macros = ["CQ", "CQ contest", "His call", "Reply w/RST", "Exchange", "TU 73"]
        let b = MockPanelObjectBackend(values: [
            "voicekeyer": ["live": .bool(true), "playingId": .string("")],
            "clips": ["clips": .list(voice.enumerated().map { i, name in
                .map(["id": .string("\(i)"), "label": .string(name), "fkey": .int(i + 1), "durationMs": .int(5_000)])
            })],
            "cwmacros": ["macros": .list(macros.enumerated().map { i, name in
                .map(["index": .int(i), "name": .string(name), "text": .string(name), "fkey": .int(i + 1)])
            }), "sendingIndex": .int(-1)],
            "stream": ["cwKeyerSpeedWpm": .int(22), "running": .bool(true)],
            "engine": ["mode": .string(mode)]])
        func store(_ name: String) -> PanelObjectStore { PanelObjectStore(object: name, backend: b) }
        return KeyerStripModel(
            voice: store("voicekeyer"), clips: store("clips"),
            cw: CwConsoleModel(macros: store("cwmacros"), stream: store("stream"), engine: store("engine")),
            txLive: { true })
    }
}
