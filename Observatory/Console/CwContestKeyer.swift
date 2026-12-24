import Foundation
import Observation

/// Sends contest messages through the CW Console's keyer, by the same engine call as its free-hand line, so
/// the engine's key-down gate has the last word and any of the console's Stops ends them. Only Lyra Glass
/// makes one (`installNativePanels(contestKeys:)`).
@MainActor @Observable
final class CwContestKeyer: ContestKeyer {
    /// The engine at the moment of asking.
    struct Engine {
        /// Why the key-down gate would refuse the CW keyer, in its own words; "" when it would not.
        var refusal: @MainActor () -> String
        /// The software keyer is sending, whoever gave it the text.
        var keyerBusy: @MainActor () -> Bool
        var moxKeyed: @MainActor () -> Bool
    }

    /// From the press until the engine's keyer is done.
    private(set) var isSending = false
    private(set) var problem: String?
    /// The keyer has begun on it.
    @ObservationIgnored private var hasBegun = false
    /// The sender's own reason not to send it.
    @ObservationIgnored private var refusedBy: @MainActor () -> String? = { nil }
    @ObservationIgnored private let console: CwConsoleModel
    @ObservationIgnored private let radio: @MainActor () -> RadioSnapshot?
    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    @ObservationIgnored private var sentAt = -TimeInterval.infinity
    @ObservationIgnored private var endedAt = -TimeInterval.infinity
    @ObservationIgnored private var watch: Task<Void, Never>?

    /// The keyer's thread takes a moment to begin on a text, and reports busy only then. This is ample for it.
    private static let startTime: TimeInterval = 1
    /// After a message the engine goes on showing transmit: it counts messages as one transmission that ends
    /// with 2 seconds of silence.
    private static let lightTime: TimeInterval = 3

    init(console: CwConsoleModel, radio: @escaping @MainActor () -> RadioSnapshot?, engine: Engine,
         now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.console = console
        self.radio = radio
        self.engine = engine
        self.now = now
    }

    var refusal: String? {
        guard let radio = radio(), radio.connection.phase == .streaming else { return "Connect the radio to send." }
        if radio.session.live != nil { return "Transmit is off while the band replays. Click Live first." }
        let gate = engine.refusal()
        if !gate.isEmpty { return radio.transmit.withTrip(Self.sentence(gate)) }
        guard radio.transmit.txLive else { return "The TX switch is off." }
        guard console.cwActive else { return "Switch the radio to CW to send." }
        return isOthers(radio) ? "Something else is transmitting." : nil
    }

    /// Why the engine refused, dropped or cut short what it was given, in its own words. A stop lets CW go again in
    /// its own time, or when text is sent, so `refusal` doesn't wait for it.
    private var dropped: String? {
        guard let t = radio()?.transmit else { return nil }
        return t.keyRefusedText == nil && t.cwStopText == nil ? nil : t.problem
    }

    /// Something other than these messages is on the air.
    private func isOthers(_ radio: RadioSnapshot) -> Bool {
        let mox = engine.moxKeyed()
        // The HL2 sends CW without MOX; for a Protocol 2 radio the engine raises it itself.
        if isSending { return mox && radio.connection.protocolVersion == 1 }
        // A macro of the console shows at once, before the keyer has begun on it and is busy.
        return mox || engine.keyerBusy() || console.macros.value("sendingIndex")?.intValue ?? -1 >= 0
            || (MOXPresentation(state: radio.transmit.state).isLit && now() - endedAt > Self.lightTime)
    }

    func send(text: String, refusedBy: @escaping @MainActor () -> String? = { nil }) {
        guard !isSending, refusal == nil, refusedBy() == nil, let text = text.nonBlank, CwText.unsendable(in: text) == nil else { return }
        // The console's next CQ would go out over the contact.
        console.setRepeat(false)
        console.stream.call("sendCw", .string(text))
        // The engine answers before the call returns: whatever it takes also ends what it said before.
        problem = dropped
        guard problem == nil else { return }
        (self.refusedBy, isSending, hasBegun, sentAt) = (refusedBy, true, false, now())
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled || self?.look() ?? true { return }
            }
        }
    }

    /// Notices the end of the message, whoever ended it. Ends it when the radio may no longer send: out of CW,
    /// say, the engine only holds the key, and back in CW the rest would go out with no press. True once there
    /// is nothing more to wait for.
    @discardableResult func look() -> Bool {
        guard isSending else { return true }
        let why = dropped
        if refusal != nil || refusedBy() != nil {
            stop()
            problem = why
        } else if engine.keyerBusy() {
            hasBegun = true
        } else if hasBegun {
            ended()
            problem = why
        } else if now() - sentAt >= Self.startTime {
            // Were it still to come, it must not follow the next one.
            stop()
            problem = why ?? "The keyer did not start."
        }
        return !isSending
    }

    private func ended() { (isSending, endedAt) = (false, now()) }

    /// Always passed on: it only ends a transmission.
    @discardableResult func stop() -> Bool {
        let was = isSending || engine.keyerBusy() || console.repeatOn
        console.stop()
        problem = nil
        if isSending { ended() }
        return was
    }

    private static func sentence(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst() + (text.hasSuffix(".") ? "" : ".")
    }
}
