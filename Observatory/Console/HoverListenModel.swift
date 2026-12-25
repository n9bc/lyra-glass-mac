import CoreGraphics
import Foundation

/// Hover to listen: when the signal under a resting pointer starts to play, how it follows the
/// pointer, and what ends it. Pure: the gesture surface feeds it the pointer and the time, and
/// sends the engine what comes back.
struct HoverListenModel: Sendable {
    /// How long the pointer rests before the engine starts. The engine needs as long again before
    /// it is heard, so the signal plays after half a second.
    nonisolated static let dwell: TimeInterval = 0.25
    /// A hand at rest moves the pointer this many points and means nothing by it.
    nonisolated static let jitter = 4.0
    /// Without a move for this long, a pointer that was following a signal is at rest again.
    nonisolated static let settle: TimeInterval = 0.3
    /// The engine is told of a move at most this often.
    nonisolated static let moveInterval: TimeInterval = 0.04
    /// How long the engine has to say that it plays. It refuses on transmit and on mute.
    nonisolated static let answer: TimeInterval = 1

    enum Step: Equatable, Sendable { case start(Int64), move(Int64), stop(run: UInt32) }

    private enum Phase: Equatable {
        case idle
        case resting(at: CGPoint, hz: Int64, since: TimeInterval)
        case playing
        /// Ended with the pointer still there: nothing more until it moves on.
        case held(at: CGPoint?)
    }

    private var phase = Phase.idle
    private var last: CGPoint?
    /// Names what plays to the engine, which says whose it is that sounds. The surface gives every
    /// start a new one, never 0.
    var run: UInt32 = 0
    /// While it plays: what the engine was last sent, and when.
    private(set) var hz: Int64 = 0
    private var sentAt: TimeInterval = 0
    /// A move the throttle holds back.
    private var pending: Int64?
    private var anchor = CGPoint.zero
    private var movedAt: TimeInterval?
    private var startedAt: TimeInterval = 0
    private var confirmed = false

    var isPlaying: Bool { phase == .playing }

    /// It plays, or will once the pointer has rested.
    var isWanted: Bool {
        switch phase {
        case .idle, .held: false
        case .resting, .playing: true
        }
    }

    /// When `tick` has something to do; nil for never.
    var deadline: TimeInterval? {
        switch phase {
        case .idle, .held: return nil
        case .resting(_, _, let since): return since + Self.dwell
        case .playing:
            if pending != nil { return sentAt + Self.moveInterval }
            return confirmed ? nil : startedAt + Self.answer
        }
    }

    /// The pointer is at `p`, over `hz`; nil over what is not a signal (a notch, a filter edge,
    /// the dB scale) or with nothing to listen to.
    mutating func pointer(at p: CGPoint, hz new: Int64?, now: TimeInterval) -> Step? {
        last = p
        guard let new else { return end(.idle) }
        switch phase {
        case .idle:
            phase = .resting(at: p, hz: new, since: now)
        case .held(let at):
            if let at, !Self.far(p, at) { return nil }
            phase = .resting(at: p, hz: new, since: now)
        case .resting(let at, _, let since):
            phase = Self.far(p, at) ? .resting(at: p, hz: new, since: now) : .resting(at: at, hz: new, since: since)
        case .playing:
            // At rest it takes more than a jitter to move on; on the move every point counts.
            let following = movedAt.map { now - $0 < Self.settle } ?? false
            guard following || Self.far(p, anchor) else { return nil }
            anchor = p
            movedAt = now
            pending = new == hz ? nil : new
        }
        return tick(now: now)
    }

    /// Call at `deadline`.
    mutating func tick(now: TimeInterval) -> Step? {
        guard let deadline, now >= deadline else { return nil }
        switch phase {
        case .idle, .held:
            return nil
        case .resting(let at, let start, _):
            phase = .playing
            (hz, sentAt, startedAt, anchor) = (start, now, now, last ?? at)
            (pending, movedAt, confirmed) = (nil, nil, false)
            return .start(start)
        case .playing:
            guard let next = pending else { return cancel() }   // no answer: it was refused
            (hz, sentAt, pending) = (next, now, nil)
            return .move(next)
        }
    }

    /// The pointer left.
    mutating func leave() -> Step? {
        last = nil
        return end(.idle)
    }

    /// A button, the wheel, a new dial or band, the window's focus, transmit, the switch: it ends,
    /// and does not come back under a pointer that has not moved.
    mutating func cancel() -> Step? { end(.held(at: last)) }

    /// The run the engine says sounds, 0 for none. It ends by itself on transmit, mute and a new
    /// mode. One of another pane, or of the time before, says nothing of this one's start.
    mutating func engine(heard: UInt32) -> Step? {
        guard phase == .playing else { return nil }
        if heard == run { confirmed = true; return nil }
        return confirmed ? cancel() : nil
    }

    private mutating func end(_ next: Phase) -> Step? {
        defer { phase = next; pending = nil }
        return phase == .playing ? .stop(run: run) : nil
    }

    private nonisolated static func far(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) > jitter }
}
