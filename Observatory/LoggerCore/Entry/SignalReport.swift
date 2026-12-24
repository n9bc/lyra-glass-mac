import Foundation

/// A signal report, and one measured from the receiver's S-meter.
enum SignalReport {
    /// The HF scale, as the console's meter: S9 is −73 dBm and an S-unit is 6 dB.
    static let s9Dbm = -73.0
    /// Below this the meter reads noise, not the station.
    static let minimumSnrDb = 3.0

    /// "599" for CW and "59" for the rest.
    static func standard(mode: String) -> String { mode == "CW" ? "599" : "59" }

    /// "57", or "59+15" over S9 in 5 dB steps. CW has no over-S9 form.
    static func measured(dbm: Double, mode: String) -> String {
        let s = max(1, min(9, Int(((dbm - s9Dbm) / 6).rounded()) + 9))
        if mode == "CW" { return "5\(s)9" }
        let over = Int(((dbm - s9Dbm) / 5).rounded()) * 5
        return s == 9 && over >= 5 ? "59+\(over)" : "5\(s)"
    }

    /// Holds the strongest reading of one contact, so fading does not make the report flicker.
    struct Tracker: Sendable {
        private(set) var peakDbm: Double?

        /// The new report when this reading beats the ones before it.
        mutating func hear(_ r: RadioReading, mode: String) -> String? {
            guard !r.transmitting, let dbm = r.signalDbm, let snr = r.snrDb, snr >= minimumSnrDb,
                  dbm > peakDbm ?? -.infinity else { return nil }
            peakDbm = dbm
            return measured(dbm: dbm, mode: mode)
        }
    }
}
