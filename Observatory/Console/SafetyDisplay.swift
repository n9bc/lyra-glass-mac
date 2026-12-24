import Foundation

/// The warning Lyra Glass shows over everything while an AI agent (an MCP client) has the radio
/// transmitting. The engine's guard (src/mcp/McpTxGuard.h) decides and stops; this only says what
/// the guard reports, and holds the warning through the gap between two key-downs. The console
/// shows the same states in its top bar (`McpBadgeModel`).
struct AgentTxWarning: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case hidden
        /// An agent holds a key-down, asked for or on the air.
        case keyed
        /// It let go a moment ago, and may key again.
        case ended
        /// Agents can't transmit until the operator re-arms them.
        case stopped
    }

    /// How long the warning outlasts a key-down, from its end. The guard makes an agent wait 1 s between two.
    static let hold: TimeInterval = 2
    /// Re-arm takes Stop's place, so it waits out the second press of a hurried double-click.
    static let rearmWait: TimeInterval = 1

    private(set) var phase = Phase.hidden
    private(set) var title = ""
    private(set) var detail = ""
    /// Whether the button may be pressed. Stop always may.
    private(set) var canPress = true
    private var endedAt: TimeInterval?
    private var stoppedAt: TimeInterval?
    private var closed = false

    var action: McpBadgeModel.Action? {
        switch phase {
        case .hidden: nil
        case .keyed, .ended: .stop
        case .stopped: .rearm
        }
    }

    var help: String {
        switch phase {
        case .hidden: ""
        case .keyed, .ended:
            "Take the radio off the air now, whoever is transmitting, and keep AI agents from transmitting until you re-arm them"
        case .stopped: "Let AI agents transmit again"
        }
    }

    /// Takes every reading as it changes, and the same one again as time passes. A key-down that one call
    /// brings and the next ends is shown for the whole hold. `now` is a clock that never jumps, such as the
    /// time since the Mac started. Nothing here changes unless what is shown, or what comes next, does.
    mutating func update(_ m: McpSnapshot, at now: TimeInterval) {
        canPress = true
        // A reported key-down comes before anything else the reading says or leaves out.
        if m.txKeyed {
            endedAt = nil
            stoppedAt = nil
            closed = false
            phase = .keyed
            title = m.txOnAir ? "AI agent on the air" : "AI agent keying the radio"
            let facts = [m.txKind, m.txSecondsLeft > 0 ? "\(m.txSecondsLeft) s left" : ""].filter { !$0.isEmpty }
            detail = facts.isEmpty ? "Transmitting" : facts.joined(separator: ", ")
        } else if McpBadgeModel(m, txLive: false).phase == .stopped {
            endedAt = nil
            let since = stoppedAt ?? now
            stoppedAt = since
            canPress = now - since >= Self.rearmWait
            phase = closed ? .hidden : .stopped
            title = "AI agents can\u{2019}t transmit"
            let why = m.txBlockReason
            detail = why.isEmpty ? "Stopped by the operator" : why.prefix(1).uppercased() + why.dropFirst()
        } else {
            stoppedAt = nil
            closed = false
            if phase == .keyed { endedAt = now }
            if let end = endedAt, now - end < Self.hold {
                phase = .ended
                title = "AI agent off the air"
                detail = "Just finished"
            } else {
                endedAt = nil
                phase = .hidden
            }
        }
    }

    /// Puts the stopped notice away. Agents stay stopped, and nothing else can be put away.
    mutating func close() {
        guard phase == .stopped else { return }
        closed = true
        phase = .hidden
    }
}

/// The receiver overload light in Lyra Glass's title bar: the console's ladder and words
/// (`ReceiverColumnContent.overloadText`), and nil while there is no overload to show. The console shows
/// A-ATT for as long as Auto is on; here sustained clipping is always called an overload.
struct OverloadLight: Equatable, Sendable {
    let text: String, label: String, help: String
    let tone: ReceiverColumnContent.OverloadTone

    init?(_ fe: FrontEndSnapshot, p2: Bool) {
        guard let tier = fe.overloadTier, tier != .quiet else { return nil }
        // Auto rides the edge of clipping, so a moment's clipping is it at work.
        if fe.autoLna, tier != .sustained { return nil }
        let t = ReceiverColumnContent.overloadText(tier, autoOn: false, p2: p2)
        (text, label, tone) = (t.lamp, t.detail, t.tone)
        help = fe.autoLna ? "ADC overload: Auto is turning the gain down. If this stays on, reduce the signal from the antenna."
            : p2 ? t.help + ". Add attenuation or enable Auto." : t.help
    }
}

/// Keeps the red light on for a moment after the clipping ends, so that Auto working at the edge can't make it flash.
struct OverloadHold: Equatable, Sendable {
    static let time: TimeInterval = 1.5

    private(set) var light: OverloadLight?
    /// When to look again although no reading changed.
    private(set) var until: TimeInterval?

    mutating func update(_ fe: FrontEndSnapshot, p2: Bool, at now: TimeInterval) {
        let next = OverloadLight(fe, p2: p2)
        // A radio that has stopped reporting has no overload to hold.
        if light?.tone == .sustained, next?.tone != .sustained, fe.overloadTier != nil {
            let end = until ?? now + Self.time
            until = end
            if now < end { return }
        }
        light = next
        until = nil
    }
}
