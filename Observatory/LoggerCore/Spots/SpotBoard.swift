import Foundation

/// One spot on the radio's own spot list.
struct BoardSpot: Equatable, Sendable {
    var call: String
    /// The carrier frequency.
    var frequencyHz: Int64
    var mode: String
    var comment: String
    /// When it was last spotted.
    var spottedAt: Date
    /// Who last reported it ("W3LPL", "K1TTT-#"); blank when the source does not say.
    var spotter = ""
    /// The radio's own CW Skim hears it now, so it is heard at this station.
    var heardHere = false
}

/// What the logger tells the radio about a spot: what drawing it should say.
enum SpotMark: Int, Sendable {
    case none, newDxcc, newBand
    /// This station is in the log on this band (or a dupe in the running contest): drawn dimmed.
    case worked
}

/// The radio's spot list. The logger reads it and marks each spot; it never adds or removes one.
@MainActor protocol SpotBoard: AnyObject {
    /// Every spot the radio keeps, whatever its display shows.
    var spots: [BoardSpot] { get }
    /// The mark stays with the call on the band holding `frequencyHz` until it is changed, and
    /// covers a spot of that call that arrives later.
    func mark(call: String, frequencyHz: Int64, _ mark: SpotMark)
    /// Tunes to the spot the way a click on the panadapter does.
    func activate(call: String)
    /// Draws these on the panadapter in place of the radio's own list, which goes on as before; nil for the list.
    func showRbn(_ spots: [BoardSpot]?)
    /// Called on the main actor after the list changes.
    var onChange: (@MainActor () -> Void)? { get set }
}
