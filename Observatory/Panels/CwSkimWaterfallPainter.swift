import CoreGraphics
import Foundation

/// Draws the Live tab's waterfall (CONTEXT.md: CW Skim panel) into a bitmap: one pixel column per
/// waterfall column (newest at the right), one pixel row per bin of the slice (highest frequency
/// at the top: CGContext draws images bottom-up, so row 0 of the bitmap is the lowest).
///
/// A column's colours depend on that column alone, so a new one shifts the bitmap and is painted
/// beside it; everything is painted again only when the slice changes.
@MainActor
final class CwSkimWaterfallPainter {
    /// Columns painted so far, for the tests.
    private(set) var paintedColumns = 0

    private var slice: CwSkimSlice?
    private var binHz = 0.0
    private var rows = 0
    private var lastSerial: Int64?
    private var pixels: [UInt32] = []
    private var image: CGImage?

    /// `columns` oldest first, at most `CwSkimModel.waterfallColumns`.
    func image(_ columns: [CwSkimColumn], slice: CwSkimSlice) -> CGImage? {
        guard let newest = columns.last, newest.binHz > 0 else { return nil }
        let width = CwSkimModel.waterfallColumns
        var fresh = columns.count
        if slice == self.slice, newest.binHz == binHz,
           let painted = columns.lastIndex(where: { $0.serial == lastSerial }) {
            fresh = columns.count - 1 - painted
            if fresh == 0, let image { return image }
        } else {
            self.slice = slice
            binHz = newest.binHz
            rows = max(1, Int((slice.widthHz / binHz).rounded(.up)))
            pixels = [UInt32](repeating: 0, count: width * rows)
        }
        lastSerial = newest.serial
        paintedColumns += fresh
        let new = columns.suffix(fresh)
        pixels.withUnsafeMutableBufferPointer { px in
            guard let base = px.baseAddress else { return }
            for r in 0..<rows {
                let row = base + r * width
                memmove(row, row + fresh, (width - fresh) * MemoryLayout<UInt32>.stride)
            }
            // The rows fill the slice, which is seldom a whole number of bins.
            let rowHz = slice.widthHz / Double(rows)
            for (x, column) in zip((width - fresh)..<width, new) {
                column.db.withUnsafeBufferPointer { db in
                    for r in 0..<rows {
                        let hz = slice.lowHz + (Double(r) + 0.5) * rowHz
                        let i = Int(((hz - column.lowHz) / column.binHz).rounded())   // `lowHz` is bin 0's middle
                        base[r * width + x] = i >= 0 && i < db.count ? Self.colour(db: db[i]) : 0
                    }
                }
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        image = CGDataProvider(data: data as CFData).flatMap {
            CGImage(width: width, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        return image
    }

    // MARK: Colour

    /// The levels drawn, dB over the noise floor: black at the first (most of the noise itself), full
    /// at the second.
    nonisolated static let darkDb: Float = 2
    nonisolated static let fullDb: Float = 50
    /// Under 1 lifts the weak signals: 10 dB draws at 0.37 of the ramp, 20 dB at 0.58.
    nonisolated static let curve: Float = 0.55

    /// 0...1 along the colour ramp. Fixed, so a signal keeps its colour whatever else is in the picture.
    nonisolated static func brightness(db: Float) -> Float {
        let t = (db - darkDb) / (fullDb - darkDb)
        return t > 0 ? pow(min(t, 1), curve) : 0
    }

    private nonisolated static let stepsPerDb: Float = 4
    /// RGBA in memory order, a quarter dB apart.
    private nonisolated static let table: [UInt32] = {
        let ramp = WaterfallColorMap.customRamp(baseRGB: 0x30B0FF)
        return (0...Int((fullDb - darkDb) * stepsPerDb)).map { i in
            let k = Int(brightness(db: darkDb + Float(i) / stepsPerDb) * 255 + 0.5) * 3
            return UInt32(littleEndian: UInt32(ramp[k]) | UInt32(ramp[k + 1]) << 8 | UInt32(ramp[k + 2]) << 16 | 255 << 24)
        }
    }()

    private nonisolated static func colour(db: Float) -> UInt32 {
        let i = (db - darkDb) * stepsPerDb
        return table[i > 0 ? min(Int(i), table.count - 1) : 0]
    }
}
