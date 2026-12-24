import Foundation

/// What the logger needs to know about the radio right now. Frequencies are where the station is: in CW
/// the carrier, not the dial the radio offsets by the pitch.
struct RadioReading: Equatable, Sendable {
    var connected: Bool
    var frequencyHz: Int64
    /// The rig's own mode name: "LSB", "USB", "CWL", "CWU", "AM", "FM", "DIGL", "DIGU"...
    var mode: String
    var transmitting: Bool
    /// The received signal and its margin over the noise; nil when the radio gives none.
    var signalDbm: Double?
    var snrDb: Double?
    /// The solar flux and K index the console's propagation panel shows; nil when its feed has not said.
    var sfi: Double? = nil
    var kIndex: Double? = nil

    /// The logger's band ("20m"), or nil off the amateur bands.
    var band: String? {
        let b = BandHelper.band(hz: frequencyHz)
        return b == BandHelper.unknown ? nil : b
    }

    var frequencyKhz: Double { Double(frequencyHz) / 1000 }
}

/// The one radio the logger follows. Inside Lyra it wraps the console's radio backend; a
/// standalone logger would supply another.
@MainActor
protocol RadioLink: AnyObject {
    /// Observable: reading it inside a view or an observation follows the radio.
    var reading: RadioReading { get }
    /// Goes to the station at `hz` and sets the rig mode in one step; a nil mode is left alone.
    func tune(hz: Int64, mode: String?)
    func setMode(_ mode: String)
}

/// Rig modes to ADIF modes and back.
enum RadioModeMap {
    struct LogMode: Equatable, Sendable {
        var mode: String
        /// ADIF SUBMODE, kept in the QSO's extra fields.
        var submode: String?
    }

    /// CWL and CWU are CW; LSB and USB are SSB with the sideband as submode; DIGL and DIGU take
    /// `digital`, the mode the digital program reports, or DATA when none is running.
    static func logMode(rig: String, digital: String? = nil) -> LogMode {
        switch rig.uppercased() {
        case "CWL", "CWU", "CW": LogMode(mode: "CW")
        case "LSB": LogMode(mode: "SSB", submode: "LSB")
        case "USB": LogMode(mode: "SSB", submode: "USB")
        case "DIGL", "DIGU": LogMode(mode: digital ?? "DATA")
        case "AM", "SAM", "DSB": LogMode(mode: "AM")
        case "FM", "NFM", "WFM": LogMode(mode: "FM")
        case let other: LogMode(mode: other)
        }
    }

    /// The sideband phone uses on a frequency: LSB below 10 MHz, USB from there up, on 60 m (every
    /// country's allocation lies between 5.25 and 5.45 MHz) and when the frequency is not known.
    static func phoneSideband(hz: Int64) -> String {
        hz > 0 && hz < 10_000_000 && !(5_250_000...5_450_000).contains(hz) ? "LSB" : "USB"
    }

    /// A spot's mode with a bare "SSB" turned into its sideband; any other mode as it came.
    static func withSideband(_ mode: String?, hz: Int64) -> String? {
        "SSB".equalsIgnoringCase(mode?.trimmed) ? phoneSideband(hz: hz) : mode
    }

    /// The rig mode to set for a logged or spotted mode; nil when the mode says nothing.
    static func rigMode(log mode: String?, hz: Int64) -> String? {
        guard let m = mode?.trimmingCharacters(in: .whitespaces).uppercased(), !m.isEmpty else { return nil }
        switch m {
        case "CW", "CWU": return "CWU"
        case "CWL": return "CWL"
        case "LSB", "USB", "AM", "SAM", "DSB", "FM", "DIGL", "DIGU": return m
        case "SSB", "PH", "PHONE": return phoneSideband(hz: hz)
        default: return "DIGU"
        }
    }
}
