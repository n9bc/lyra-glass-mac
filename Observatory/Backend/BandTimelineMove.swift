/// What a click or drag on the Band Rewind timeline does.
enum BandTimelineMove: Equatable {
    case stay
    case goLive
    /// Within the replay, in seconds from the start of the timeline.
    case seek(Double)
    /// Starts a replay this many seconds back.
    case rewind(Double)

    /// `near` is how close to now counts as now, in seconds. While live, now is where the radio already is: a
    /// replay started there would sound the same, with transmit off for no visible reason.
    static func to(_ seconds: Double, length: Double, near: Double, active: Bool, fromFile: Bool) -> Self {
        if !fromFile, length - seconds <= near { return active ? .goLive : .stay }
        return active ? .seek(seconds) : .rewind(length - seconds)
    }
}
