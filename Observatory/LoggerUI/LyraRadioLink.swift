import Foundation

/// The logger's radio, over Lyra's own backend: Lyra's snapshot in, Lyra's commands out.
@MainActor
final class LyraRadioLink: RadioLink {
    private let backend: any RadioBackend
    /// Lyra Glass logs VFO A whichever VFO the arrow keys tune: it is also the one the logger tunes.
    private let mainOnly: Bool

    init(backend: any RadioBackend, mainOnly: Bool = false) {
        self.backend = backend
        self.mainOnly = mainOnly
    }

    /// Follows the focused receiver, or VFO A alone with `mainOnly`. While an old stretch of the band plays the radio is still where it was,
    /// and a contact is logged there.
    var reading: RadioReading {
        let s = backend.snapshot
        let rx = mainOnly ? s.main : s.focusedReceiver, live = s.session.live
        // A reading without VFO A's own carrier gives the pair it has, never half of each.
        let main = mainOnly ? live.flatMap { l in l.mainCarrierHz.map { (hz: $0, mode: l.mainMode) } } : nil
        return RadioReading(connected: s.connection.phase == .streaming, frequencyHz: main?.hz ?? live?.carrierHz ?? rx.frequencyHz,
                            mode: main?.mode ?? live?.mode ?? rx.mode.rawValue, transmitting: s.transmit.state == .onAir,
                            signalDbm: rx.signalDbm, snrDb: rx.snrDb,
                            sfi: s.propagation.sfi < 0 ? nil : Double(s.propagation.sfi),
                            kIndex: s.propagation.kIndex < 0 ? nil : Double(s.propagation.kIndex))
    }

    /// `hz` is where the station is, as `reading` gives it. `tuneLandmark` sets the mode before the
    /// dial and allows for the CW pitch. It always tunes the main receiver. A station in CW is heard on
    /// either sideband, so the one in use stays; CWU is the one to come into CW with, as for a click on a spot.
    func tune(hz: Int64, mode: String?) {
        let isCw = mode.map { RadioModeMap.logMode(rig: $0).mode == "CW" } ?? false
        let cw: RadioMode = backend.snapshot.main.mode == .cwl ? .cwl : .cwu
        backend.send(.tuneLandmark(hz: hz, mode: isCw ? cw.rawValue : mode ?? ""))
    }

    func setMode(_ mode: String) {
        guard let m = RadioMode(rawValue: mode) else { return }
        backend.send(.setMode(.main, m))
    }
}
