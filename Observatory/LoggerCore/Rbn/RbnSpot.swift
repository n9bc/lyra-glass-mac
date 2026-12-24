import Foundation

/// One Reverse Beacon Network spot: a skimmer heard a station.
struct RbnSpot: Equatable, Sendable {
    /// As the network writes it, "W3OA-#".
    var skimmer: String
    var frequencyKhz: Double
    /// Upper case.
    var dxCall: String
    /// Upper case: CW, RTTY, FT8…
    var mode: String
    var snr: Int
    /// Words a minute (CW) or baud (digital), when given.
    var speed: Int?
    var time: Date
    /// The network says it is a beacon, not a station calling.
    var isBeacon = false
    /// "20m", or `BandHelper.unknown`.
    var band: String { BandHelper.band(khz: frequencyKhz) }

    /// Reads `DX de W3OA-#:  50125.1  K5XYZ  CW  24 dB  22 WPM  CQ  1830Z`. The speed and the
    /// "CQ" word are optional, and the report may be negative (FT8). Nil for anything else.
    static func parse(_ line: String, now: Date) -> RbnSpot? {
        let w = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard w.count >= 9, w[0].caseInsensitiveCompare("DX") == .orderedSame, w[1].caseInsensitiveCompare("de") == .orderedSame,
              w[7].caseInsensitiveCompare("dB") == .orderedSame else { return nil }
        var skimmer = w[2]
        while skimmer.hasSuffix(":") { skimmer.removeLast() }
        guard isCall(w[4]), isCall(skimmer, also: "-#"), let khz = Double(w[3]).flatMap(SafeFrequency.khz(_:)), let snr = Int(w[6]),
              let time = w.last.flatMap({ hhmmz($0, now: now) }) else { return nil }
        let speed = w.count > 9 && ["WPM", "BPS"].contains(w[9].uppercased()) ? Int(w[8]) : nil
        return RbnSpot(skimmer: skimmer, frequencyKhz: khz, dxCall: w[4].uppercased(), mode: w[5].uppercased(), snr: snr,
                       speed: speed, time: time, isBeacon: w.dropFirst(8).contains { ["BEACON", "NCDXF"].contains($0.uppercased()) })
    }

    /// Letters, digits and "/", at most 16 of them: what comes from outside is shown and matched, so nothing else passes.
    private static func isCall(_ s: String, also more: String = "") -> Bool {
        !s.isEmpty && s.count <= 16 && s.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "/" || more.contains($0) }
    }

    /// "1830Z" is today at 18:30 UTC, or yesterday when that is more than five minutes ahead.
    static func hhmmz(_ s: String, now: Date) -> Date? {
        let d = Array(s.utf8)
        guard d.count == 5, d[4] == UInt8(ascii: "Z") || d[4] == UInt8(ascii: "z"),
              let h = Int(s.prefix(2)), let m = Int(s.dropFirst(2).prefix(2)), h < 24, m < 60 else { return nil }
        let c = UtcTime.components(now)
        let t = UtcTime.make(c.year, c.month, c.day, h, m)
        return t > now.addingTimeInterval(300) ? t.addingTimeInterval(-86400) : t
    }

    /// The skimmer's own call without the network's suffixes ("-#", "-2", digits), for a callbook.
    static func skimmerCall(_ raw: String) -> String {
        var s = raw.uppercased()
        while let last = s.last, last == "-" || last == "#" || last.isNumber { s.removeLast() }
        return s
    }
}

/// Splits a telnet stream into lines with hard limits, so a server that never sends a line end
/// cannot grow memory: an over-long line is dropped whole.
struct BoundedLineSplitter: Sendable {
    let maxLine: Int
    private var pending: [UInt8] = []
    private var overflowed = false

    init(maxLine: Int = 512) { self.maxLine = maxLine }

    mutating func add(_ data: Data) -> [String] {
        var lines: [String] = []
        for byte in data {
            if byte == 0x0A || byte == 0x0D {
                if !overflowed, !pending.isEmpty {
                    // The network sends ASCII; anything else is read as Latin-1 rather than lost.
                    lines.append(String(bytes: pending, encoding: .utf8) ?? String(bytes: pending, encoding: .isoLatin1) ?? "")
                }
                pending.removeAll(keepingCapacity: true)
                overflowed = false
            } else if !overflowed {
                if pending.count >= maxLine {
                    overflowed = true
                    pending.removeAll(keepingCapacity: true)
                } else {
                    pending.append(byte)
                }
            }
        }
        return lines
    }
}
