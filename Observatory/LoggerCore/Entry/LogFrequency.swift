import Foundation

/// Conversions between the megahertz the operator reads and the kilohertz a QSO stores. Rounded,
/// because 14.074 × 1000 is 14074.000000000002 in binary.
enum LogFrequency {
    static func khz(mhz: Double) -> Double { rounded(mhz * 1000) }
    static func khz(hz: Int64) -> Double { rounded(Double(hz) / 1000) }
    static func mhz(khz: Double) -> Double { rounded(khz / 1000) }

    /// MHz with at least three decimals and finer only when the value has it; blank for none.
    static func text(khz: Double?) -> String {
        guard let khz, khz.isFinite, khz > 0 else { return "" }
        var s = String(format: "%.6f", mhz(khz: khz))
        for _ in 0..<3 where s.hasSuffix("0") { s.removeLast() }
        return s
    }

    /// A typed MHz value, with a comma or a point; nil when it is not a usable frequency.
    static func parseMhz(_ text: String) -> Double? {
        guard let v = Double(text.trimmed.replacingOccurrences(of: ",", with: ".")), SafeFrequency.khz(mhz: v) != nil else { return nil }
        return v
    }

    enum FillError: Error, Equatable, LocalizedError {
        case notANumber
        case outsideBand(String, lowMhz: Double, highMhz: Double)
        var errorDescription: String? {
            switch self {
            case .notANumber: "Enter a frequency in MHz"
            case .outsideBand(let band, let low, let high): "Not in \(band) (\(low.formatted())–\(high.formatted()) MHz)"
            }
        }
    }

    /// Checks a frequency typed for a contact against the band it was logged on: one outside it is
    /// almost always a typing slip. An unknown band accepts any frequency.
    static func fill(_ text: String, band: String) throws(FillError) -> Double {
        guard let mhz = parseMhz(text) else { throw .notANumber }
        let khz = khz(mhz: mhz)
        if let r = BandHelper.range(band.trimmed.lowercased()), !r.contains(Int64((khz * 1000).rounded())) {
            throw .outsideBand(band.trimmed, lowMhz: Double(r.lowerBound) / 1e6, highMhz: Double(r.upperBound) / 1e6)
        }
        return khz
    }

    private static func rounded(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }
}
