import Foundation

/// Finds a frequency that was stored in MHz where kHz belongs, and scales it. The band decides,
/// never the size of the number: 474 is a correct 630 m frequency in kHz. The ranges are frozen
/// here on purpose, so a later band-table edit cannot change what an old log is repaired to.
enum FrequencyRepair {
    private static let bandsKhz: [String: ClosedRange<Double>] = [
        "2200m": 135.7...137.8, "630m": 472...479, "160m": 1800...2000, "80m": 3500...4000,
        "60m": 5330.5...5405, "40m": 7000...7300, "30m": 10100...10150, "20m": 14000...14350,
        "17m": 18068...18168, "15m": 21000...21450, "12m": 24890...24990, "10m": 28000...29700,
        "6m": 50000...54000, "4m": 70000...71000, "2m": 144_000...148_000, "1.25m": 222_000...225_000,
        "70cm": 420_000...450_000, "33cm": 902_000...928_000, "23cm": 1_240_000...1_300_000,
    ]

    static func needsRepair(band: String?, frequencyKhz: Double?) -> Bool {
        guard let band = band?.nonBlank, let f = frequencyKhz, f > 0,
              let range = bandsKhz[band.lowercased()] else { return false }
        return !range.contains(f) && range.contains(f * 1000)
    }

    /// Clean kHz: 14.075287 × 1000 is 14075.286999999999 in binary floating point.
    static func repaired(_ mhz: Double) -> Double { (mhz * 1000 * 1_000_000).rounded() / 1_000_000 }

    struct Report: Equatable, Sendable {
        var examined = 0
        var details: [String] = []
        var changed: Int { details.count }
    }
}
