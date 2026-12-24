import Foundation

/// Maps a frequency to its amateur band, by the name ADIF uses ("20m", "70cm").
enum BandHelper {
    static let unknown = "Unknown"

    private static let ranges: [(low: Int64, high: Int64, band: String)] = [
        (135_700, 137_800, "2200m"),
        (472_000, 479_000, "630m"),
        (1_800_000, 2_000_000, "160m"),
        (3_500_000, 4_000_000, "80m"),
        (5_330_500, 5_405_000, "60m"),
        (7_000_000, 7_300_000, "40m"),
        (10_100_000, 10_150_000, "30m"),
        (14_000_000, 14_350_000, "20m"),
        (18_068_000, 18_168_000, "17m"),
        (21_000_000, 21_450_000, "15m"),
        (24_890_000, 24_990_000, "12m"),
        (28_000_000, 29_700_000, "10m"),
        (50_000_000, 54_000_000, "6m"),
        (144_000_000, 148_000_000, "2m"),
        (222_000_000, 225_000_000, "1.25m"),
        (420_000_000, 450_000_000, "70cm"),
        (902_000_000, 928_000_000, "33cm"),
        (1_240_000_000, 1_300_000_000, "23cm"),
        // 13cm and 3cm are the QO-100 (Es'hail-2) uplink and downlink.
        (2_300_000_000, 2_450_000_000, "13cm"),
        (3_300_000_000, 3_500_000_000, "9cm"),
        (5_650_000_000, 5_925_000_000, "6cm"),
        (10_000_000_000, 10_500_000_000, "3cm"),
    ]

    static func band(hz: Int64) -> String {
        ranges.first { hz >= $0.low && hz <= $0.high }?.band ?? unknown
    }

    /// The band's edges in hertz; nil for a band not listed.
    static func range(_ band: String) -> ClosedRange<Int64>? {
        ranges.first { $0.band == band }.map { $0.low...$0.high }
    }

    static func band(khz: Double) -> String { SafeFrequency.hz(khz: khz).map(band(hz:)) ?? unknown }
    /// Truncates to whole hertz, as the reference does.
    static func band(mhz: Double) -> String { SafeFrequency.khz(mhz: mhz) == nil ? unknown : band(hz: Int64(mhz * 1_000_000)) }
    static func isAmateur(hz: Int64) -> Bool { band(hz: hz) != unknown }
}

/// The one check for a frequency that came from outside: a file, a feed, a program or a typed
/// field. A number parser accepts "inf", "nan" and "1e300", and turning one of those into whole
/// hertz traps, so anything that is not a plausible radio frequency is treated as no frequency.
enum SafeFrequency {
    /// Above every amateur allocation; the top of the radio spectrum.
    static let maxKhz = 300_000_000.0

    /// The value, when it is finite, positive and below 300 GHz.
    static func khz(_ khz: Double) -> Double? { khz.isFinite && khz > 0 && khz < maxKhz ? khz : nil }
    static func khz(mhz: Double) -> Double? { khz(mhz * 1000) }
    /// Whole hertz, rounded.
    static func hz(khz value: Double) -> Int64? { khz(value).flatMap { Int64(exactly: ($0 * 1000).rounded()) } }
}
