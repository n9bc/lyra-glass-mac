import Foundation

/// Who and where the operator is: the logger's own settings, with Lyra's filling the blanks.
struct StationIdentity: Equatable, Sendable {
    var callsign: String
    var grid: String
    var position: Maidenhead.Point?

    init(callsign: String = "", grid: String = "") {
        self.callsign = callsign.trimmed.uppercased()
        self.grid = grid.trimmed
        position = Maidenhead.center(of: grid)
    }

    init(_ s: LoggerSettings.Station, lyra: StationIdentity) {
        callsign = s.callsign.nonBlank?.trimmed.uppercased() ?? lyra.callsign
        grid = s.grid.nonBlank?.trimmed ?? lyra.grid
        if let lat = s.latitude, let lon = s.longitude { position = .init(latitude: lat, longitude: lon) } else { position = Maidenhead.center(of: grid) }
    }
}

/// The operator's station in use: the logger's own call and grid, else Lyra's. One per app, readable
/// from any thread; everything that needs the operator's call or place asks this.
final class OperatorStation: Sendable {
    /// Sent when `current` changes, whether the logger's settings or Lyra's changed it.
    let changes = Broadcaster<Void>()

    private struct State {
        var lyra: StationIdentity
        /// The station as last announced.
        var announced: StationIdentity
    }
    private let settings: LoggerSettingsStore
    private let state: Locked<State>
    private let follower = Locked<Task<Void, Never>?>(nil)

    init(settings: LoggerSettingsStore, lyra: StationIdentity = StationIdentity()) {
        self.settings = settings
        state = Locked(State(lyra: lyra, announced: StationIdentity(settings.current.station, lyra: lyra)))
        let settingChanges = settings.changes.stream()
        let task = Task { [weak self] in
            for await _ in settingChanges { self?.announce() }
        }
        follower.withLock { $0 = task }
    }

    deinit { follower.withLock { $0?.cancel() } }

    var current: StationIdentity { StationIdentity(settings.current.station, lyra: lyra) }

    /// The call and grid in Lyra's own settings.
    var lyra: StationIdentity {
        get { state.withLock { $0.lyra } }
        set {
            state.withLock { $0.lyra = newValue }
            announce()
        }
    }

    private func announce() {
        let changed = state.withLock { s in
            let now = StationIdentity(settings.current.station, lyra: s.lyra)
            defer { s.announced = now }
            return now != s.announced
        }
        if changed { changes.send(()) }
    }
}

/// How far and which way another station is.
struct PathTo: Equatable, Sendable {
    var km: Double
    var bearing: Double
    var longPath: Double { (bearing + 180).truncatingRemainder(dividingBy: 360) }

    init(from a: Maidenhead.Point, to b: Maidenhead.Point) {
        km = Maidenhead.distanceKm(from: a, to: b)
        bearing = Maidenhead.bearing(from: a, to: b)
    }

    func distanceText(miles: Bool) -> String {
        let v = Int((miles ? km / 1.609344 : km).rounded())
        return "\(v.formatted(.number.locale(Locale(identifier: "en_US")))) \(miles ? "mi" : "km")"
    }
}
