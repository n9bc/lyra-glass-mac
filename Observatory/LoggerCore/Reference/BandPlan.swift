import Foundation

/// The amateur band edges of each ITU region, for the out-of-band warning.
enum BandPlan {
    struct OutOfBand: Equatable, Sendable {
        var band: String
        var lowHz: Int64
        var highHz: Int64
    }

    /// The edges broken when `hz` lies next to a band but outside what the region allows; nil in
    /// band, and nil far from any band. An unknown region counts as region 2.
    static func outOfBand(hz: Int64, region: Int) -> OutOfBand? {
        guard let band = nearestBand(hz: hz), let edges = edges(band, region: region), !edges.contains(hz) else { return nil }
        return OutOfBand(band: band, lowHz: edges.lowerBound, highHz: edges.upperBound)
    }

    /// The band `hz` is in or just outside of.
    static func nearestBand(hz: Int64) -> String? { bands.first { $0.near.contains(hz) }?.name }

    static func edges(_ band: String, region: Int) -> ClosedRange<Int64>? {
        guard let b = bands.first(where: { $0.name == band }) else { return nil }
        return switch region {
        case 1: b.region1
        case 3: b.region3
        default: b.region2
        }
    }

    private struct Band {
        var name: String
        /// Wider than any region's edges.
        var near: ClosedRange<Int64>
        var region1, region2, region3: ClosedRange<Int64>

        /// All in kilohertz. Regions 1 and 3 are given only where they differ from 2.
        init(_ name: String, near: ClosedRange<Double>, _ two: ClosedRange<Double>,
             one: ClosedRange<Double>? = nil, three: ClosedRange<Double>? = nil) {
            func hz(_ r: ClosedRange<Double>) -> ClosedRange<Int64> { Int64(r.lowerBound * 1000)...Int64(r.upperBound * 1000) }
            self.name = name
            self.near = hz(near)
            region1 = hz(one ?? two)
            region2 = hz(two)
            region3 = hz(three ?? two)
        }
    }

    private static let bands = [
        Band("160m", near: 1_700...2_100, 1_800...2_000, one: 1_810...2_000),
        Band("80m", near: 3_400...4_100, 3_500...4_000, one: 3_500...3_800, three: 3_500...3_900),
        Band("60m", near: 5_200...5_500, 5_330.5...5_406.5, one: 5_351.5...5_366.5, three: 5_351.5...5_366.5),
        Band("40m", near: 6_900...7_400, 7_000...7_300, one: 7_000...7_200, three: 7_000...7_200),
        Band("30m", near: 9_900...10_500, 10_100...10_150),
        Band("20m", near: 13_900...14_400, 14_000...14_350),
        Band("17m", near: 18_000...18_300, 18_068...18_168),
        Band("15m", near: 20_900...21_500, 21_000...21_450),
        Band("12m", near: 24_800...25_100, 24_890...24_990),
        Band("10m", near: 27_900...29_800, 28_000...29_700),
        Band("6m", near: 49_500...54_500, 50_000...54_000, one: 50_000...52_000),
        Band("2m", near: 143_500...148_500, 144_000...148_000, one: 144_000...146_000),
        Band("70cm", near: 419_000...451_000, 420_000...450_000, one: 430_000...440_000),
    ]
}
