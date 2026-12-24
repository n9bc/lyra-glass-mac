import Foundation

/// Speaks and sounds the logger's alerts.
@MainActor protocol LoggerAnnouncer {
    /// Says it now, cutting off what was still being said: an old alert is not worth hearing out.
    func say(_ text: String)
    func chime()
}

/// A callsign as a voice should read it: "K 5 P", not "kup".
func spelledCallsign(_ call: String) -> String { call.uppercased().map(String.init).joined(separator: " ") }
