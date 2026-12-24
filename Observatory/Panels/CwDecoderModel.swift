import AppKit
import Observation
import SwiftUI

// The CW decoder panel's state: the decoded transcript the engine streams in, the receive speed
// and the decoder's knobs. The knobs live on the engine (WdspEngine's cwDecode* surface) and are
// persisted in Prefs, exactly as the Qt panel did; the transcript is the panel's own, as it was.
// Nothing here keys the radio: "match TX speed" only sets the keyer's speed.

/// What the engine's CW decoder produced (LyraCwDecodeEvent).
enum CwDecodeEvent: Equatable, Sendable {
    /// The classic decoder's next unit.
    case char(String)
    /// Deep CW's newly committed characters.
    case deepCw(String)
    case rxWpm(Int)
    case engineChanged
}

/// The decoder engines, in the engine's order.
enum CwEngine: Int, CaseIterable, Sendable {
    case classic = 0, deepCw = 1

    var title: String {
        switch self {
        case .classic: "Classic"
        case .deepCw: "Deep CW"
        }
    }

    /// The fldigi knobs (speed, bandwidth, squelch) drive the classic decoder.
    var usesClassicKnobs: Bool { self == .classic }
    /// Deep CW's sensitivity (CTC blank penalty).
    var usesSensitivity: Bool { self == .deepCw }
}

/// Decoded text and how it is marked up. Kept apart from the view so it can be tested.
enum CwTranscript {
    /// Kept to this many characters; trimmed back to `keep` when it grows past.
    static let cap = 6000
    static let keep = 4500

    static func append(_ text: String, to transcript: String) -> String {
        let t = transcript + text
        return t.count > cap ? String(t.suffix(keep)) : t
    }

    /// One run of the transcript as shown.
    enum Run: Equatable {
        case text(String)
        /// A word that might be a callsign (three or more of A–Z 0–9 /, with a digit).
        case call(String)
    }

    /// Splits the transcript into runs.
    static func runs(_ transcript: String) -> [Run] {
        var out: [Run] = []
        var plain = ""
        var word = ""
        func flushWord() {
            guard !word.isEmpty else { return }
            if word.count >= 3 && word.contains(where: \.isNumber) {
                if !plain.isEmpty { out.append(.text(plain)); plain = "" }
                out.append(.call(word))
            } else {
                plain += word
            }
            word = ""
        }
        func flushPlain() {
            flushWord()
            if !plain.isEmpty { out.append(.text(plain)); plain = "" }
        }
        for c in transcript {
            if isCallChar(c) {
                word.append(c)
            } else {
                flushWord()
                plain.append(c)
            }
        }
        flushPlain()
        return out
    }

    /// The characters a callsign token is made of (upper case, as the decoder sends them).
    static func isCallChar(_ c: Character) -> Bool {
        ("A"..."Z").contains(c) || ("0"..."9").contains(c) || c == "/"
    }

    /// Callsign shape: prefix, area digit, one to three letters, an optional /P-style tail.
    static func isCallShaped(_ w: String) -> Bool {
        w.wholeMatch(of: /(?:[A-Z][A-Z0-9]?|[0-9][A-Z])[0-9][A-Z]{1,3}(?:\/[A-Z0-9]{1,4})?/) != nil
    }

    /// The word (letters, digits, /) around character offset `offset` of the shown text.
    static func word(in text: String, at offset: Int) -> String {
        let chars = Array(text)
        guard offset >= 0, offset <= chars.count else { return "" }
        func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "/" }
        var a = offset, b = offset
        while a > 0 && isWordChar(chars[a - 1]) { a -= 1 }
        while b < chars.count && isWordChar(chars[b]) { b += 1 }
        return String(chars[a..<b]).trimmingCharacters(in: .whitespaces)
    }
}

/// How a callsign token is shown.
enum CwCallMark: Equatable {
    /// Spotted on RBN / the cluster near the dial: green and bold.
    case spotted
    /// A known call (confirmed here before, or callsign-shaped): amber.
    case known
    case none
}

@Observable @MainActor
final class CwDecoderModel {
    /// The decoded-text colour presets.
    nonisolated static let colorChoices = ["#39ff14", "#ffbe5a", "#00e5ff", "#e6edf3", "#ff9a3c", "#ff6b6b"]
    nonisolated static let spottedColor = "#5fffa8"
    nonisolated static let knownColor = "#ffbe5a"
    /// A spotted call is noted for learning at most this often.
    nonisolated static let learnInterval: TimeInterval = 600

    let engine: PanelObjectStore
    let prefs: PanelObjectStore
    let spots: PanelObjectStore
    let macros: PanelObjectStore
    let stream: PanelObjectStore

    private(set) var transcript = ""
    private(set) var rxWpm = 0
    /// Bumped when the spot bank changes, to re-mark the calls.
    private(set) var markRevision = 0
    var matchTxSpeed = false {
        didSet { if matchTxSpeed && rxWpm > 0 { applyWpmToKeyer(rxWpm) } }
    }

    @ObservationIgnored private var marks: [String: CwCallMark] = [:]
    @ObservationIgnored private var learned: [String: Date] = [:]
    @ObservationIgnored private var prepared = false
    @ObservationIgnored private let now: () -> Date

    init(engine: PanelObjectStore, prefs: PanelObjectStore, spots: PanelObjectStore,
         macros: PanelObjectStore, stream: PanelObjectStore, now: @escaping () -> Date = Date.init) {
        self.engine = engine
        self.prefs = prefs
        self.spots = spots
        self.macros = macros
        self.stream = stream
        self.now = now
    }

    var activeEngine: CwEngine { CwEngine(rawValue: engine.int("cwDecodeEngine")) ?? .classic }

    /// Decoding runs only in CW (the engine's tap is mode-gated).
    var cwActive: Bool { ["CWU", "CWL"].contains(engine.string("mode").uppercased()) }

    // MARK: Engine events

    func handle(_ event: CwDecodeEvent) {
        switch event {
        case .char(let s), .deepCw(let s):
            transcript = CwTranscript.append(s, to: transcript)
        case .rxWpm(let w):
            rxWpm = w
            if matchTxSpeed { applyWpmToKeyer(w) }
        case .engineChanged:
            // The operator A/Bs engines on one signal, so the copy stays; a seam marks the switch.
            if !transcript.isEmpty { transcript = CwTranscript.append(" • ", to: transcript) }
        }
    }

    func clear() {
        transcript = ""
        learned = [:]
    }

    /// The spot bank changed.
    func marksChanged() {
        marks = [:]
        markRevision &+= 1
    }

    // MARK: Opening

    /// The first time the panel opens, pushes the persisted knobs to the engine, as the Qt panel
    /// did when it loaded. A Deep CW model that fails to load leaves the engine on Classic.
    func prepare() {
        guard !prepared else { return }
        prepared = true
        engine.call("setCwDecodeBandwidthHz", .int(prefs.int("cwDecodeBandwidth")))
        engine.call("setCwDecodeSpeedWpm", .int(prefs.int("cwDecodeSpeed")))
        engine.call("setCwDecodeTracking", .bool(prefs.bool("cwDecodeTracking")))
        engine.call("setCwDecodeMatchedFilter", .bool(prefs.bool("cwDecodeMatchedFilter")))
        pushSquelch()
        engine.call("setCwBlankPenalty", .double(prefs.double("cwBlankPenalty")))
        if prefs.int("cwDecodeEngine") == CwEngine.deepCw.rawValue {
            engine.set("cwDecodeEngine", .int(CwEngine.deepCw.rawValue))
        }
    }

    // MARK: Knobs (each persisted, then applied)

    func selectEngine(_ e: CwEngine) {
        engine.set("cwDecodeEngine", .int(e.rawValue))
        // Persist only what engaged: a Deep CW model that did not load leaves the engine as it was.
        if e == .classic || activeEngine == e { prefs.set("cwDecodeEngine", .int(e.rawValue)) }
    }

    func setSpeed(_ wpm: Int) {
        let w = min(max(wpm, 5), 50)
        prefs.set("cwDecodeSpeed", .int(w))
        engine.call("setCwDecodeSpeedWpm", .int(w))
    }

    func setTracking(_ on: Bool) {
        prefs.set("cwDecodeTracking", .bool(on))
        engine.call("setCwDecodeTracking", .bool(on))
    }

    func setMatchedFilter(_ on: Bool) {
        prefs.set("cwDecodeMatchedFilter", .bool(on))
        engine.call("setCwDecodeMatchedFilter", .bool(on))
    }

    func setBandwidth(_ hz: Int) {
        prefs.set("cwDecodeBandwidth", .int(hz))
        engine.call("setCwDecodeBandwidthHz", .int(hz))
    }

    func setSquelch(on: Bool) {
        prefs.set("cwDecodeSquelchOn", .bool(on))
        pushSquelch()
    }

    func setSquelch(level: Double) {
        prefs.set("cwDecodeSquelchValue", .double(level))
        pushSquelch()
    }

    func setSensitivity(_ p: Double) {
        prefs.set("cwBlankPenalty", .double(p))
        engine.call("setCwBlankPenalty", .double(p))
    }

    private func pushSquelch() {
        engine.call("setCwDecodeSquelch", .bool(prefs.bool("cwDecodeSquelchOn")),
                    .double(prefs.double("cwDecodeSquelchValue")))
    }

    /// The keyer follows the receive speed, within 5–60 WPM, ignoring a change under 2 WPM.
    nonisolated static func keyerSpeed(forRxWpm w: Int, current: Int) -> Int? {
        let c = min(max(w, 5), 60)
        return abs(c - current) < 2 ? nil : c
    }

    private func applyWpmToKeyer(_ w: Int) {
        guard let c = Self.keyerSpeed(forRxWpm: w, current: stream.int("cwKeyerSpeedWpm")) else { return }
        stream.set("cwKeyerSpeedWpm", .int(c))
    }

    // MARK: Grabbing calls into the CW console

    func grab(hisCall word: String) {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !w.isEmpty { macros.set("hisCall", .string(w)) }
    }

    func grab(name word: String) {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if !w.isEmpty { macros.set("opName", .string(w)) }
    }

    // MARK: Marking calls

    /// How the token `w` shows. A spotted call is also noted for the decoder to learn: what the
    /// operator saw green is a real station, noted when it is shown (at most every ten minutes).
    func mark(_ w: String) -> CwCallMark {
        _ = markRevision
        let m: CwCallMark
        if let cached = marks[w] {
            m = cached
        } else if spots.read("isSpottedHere", .string(w))?.boolValue == true {
            m = .spotted
        } else if engine.read("cwCallKnown", .string(w))?.boolValue == true
                    || CwTranscript.isCallShaped(w) {
            m = .known
        } else {
            m = .none
        }
        marks[w] = m
        if m == .spotted { learn(w) }
        return m
    }

    private func learn(_ w: String) {
        guard engine.bool("cwLearnEnabled") else { return }
        let t = now()
        if let last = learned[w], t.timeIntervalSince(last) < Self.learnInterval { return }
        learned[w] = t
        // Straight to the engine: noting a call changes nothing the panel shows, so the panel
        // need not re-read (this runs while the transcript is drawn).
        engine.backend.invokePanel("engine", "cwNoteConfirmedCall", [.string(w)])
    }

    /// The transcript as shown, calls marked.
    func attributed(_ transcript: String, color hex: String, size: CGFloat) -> NSAttributedString {
        let base = NSColor(Color(hex: hex))
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
        let out = NSMutableAttributedString()
        for run in CwTranscript.runs(transcript) {
            switch run {
            case .text(let s):
                out.append(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: base]))
            case .call(let w):
                switch mark(w) {
                case .spotted:
                    out.append(NSAttributedString(string: w, attributes: [
                        .font: bold, .foregroundColor: NSColor(Color(hex: Self.spottedColor))]))
                case .known:
                    out.append(NSAttributedString(string: w, attributes: [
                        .font: font, .foregroundColor: NSColor(Color(hex: Self.knownColor))]))
                case .none:
                    out.append(NSAttributedString(string: w, attributes: [.font: font, .foregroundColor: base]))
                }
            }
        }
        return out
    }
}
