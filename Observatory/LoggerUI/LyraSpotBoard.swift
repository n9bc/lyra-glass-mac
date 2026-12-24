import Foundation

/// The logger's view of Lyra's own spot list: the engine's spot bank in, the logbook's marks out.
@MainActor
final class LyraSpotBoard: SpotBoard {
    private let backend: LiveRadioBackend

    init(backend: LiveRadioBackend) {
        self.backend = backend
    }

    var spots: [BoardSpot] {
        backend.allSpots().map {
            BoardSpot(call: $0.call, frequencyHz: $0.hz, mode: $0.mode, comment: $0.text,
                      spottedAt: UtcTime.date(milliseconds: $0.addedMs), spotter: $0.spotter, heardHere: $0.skimHeard)
        }
    }

    var onChange: (@MainActor () -> Void)? {
        get { backend.onSpotsChanged }
        set { backend.onSpotsChanged = newValue }
    }

    func mark(call: String, frequencyHz: Int64, _ mark: SpotMark) {
        let status: SpotLogStatus = switch mark {
        case .none: .none
        case .newDxcc: .newDxcc
        case .newBand: .newBand
        case .worked: .worked
        }
        backend.setSpotLogStatus(call: call, hz: frequencyHz, status)
    }

    func showRbn(_ spots: [BoardSpot]?) {
        backend.showRbn(spots?.map {
            EngineSpot(call: $0.call, hz: $0.frequencyHz, mine: false, mode: $0.mode, addedMs: Int64($0.spottedAt.timeIntervalSince1970 * 1000),
                       text: $0.comment, spotter: $0.spotter)
        })
    }

    /// As a click on the panadapter: the engine tunes, and guards transmit.
    func activate(call: String) { backend.send(.activateSpot(call: call)) }
}
