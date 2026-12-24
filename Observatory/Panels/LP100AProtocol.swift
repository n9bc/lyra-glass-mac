import Foundation

// The TelePost LP-100A digital vector wattmeter's serial protocol, written from TelePost's
// operating manual ("Software Cont'd": firmware 1.2.0.0 and later). Commands are single ASCII
// bytes with no terminator: P polls, A steps the SWR alarm set point, F steps Average / Peak hold
// / Tune, M steps the mode selection. Only P answers, with one record:
//
//     ;1457.00,49.3,005.0,2,N8LP  ,0,2,61.6,1.02
//
// power W, |Z| ohms, phase degrees, alarm set point, callsign, power range, peak-hold mode, dBm,
// SWR. Firmware before 1.0.3 sent no dBm or SWR (seven fields).

/// One LP-100A poll reply.
struct LP100AReading: Equatable, Sendable {
    var forwardW: Double
    var impedanceOhm: Double
    /// Signed: positive is inductive reactance.
    var phaseDeg: Double
    /// 0 off, 1 = 1.5, 2 = 2.0, 3 = 2.5, 4 = 3.0, 5 = the user set point.
    var alarm: Int
    var callsign: String
    /// 0 High, 1 Mid, 2 Low.
    var range: Int
    /// 0 Average, 1 Peak hold, 2 Tune.
    var mode: Int
    /// Nil on firmware that did not report it.
    var dBm: Double?
    var swr: Double?

    var resistanceOhm: Double { impedanceOhm * cos(phaseDeg * .pi / 180) }
    var reactanceOhm: Double { impedanceOhm * sin(phaseDeg * .pi / 180) }

    /// |Γ| from the SWR the meter reports. Nil without a usable SWR.
    var gamma: Double? {
        guard let swr, swr >= 1, swr.isFinite else { return nil }
        return (swr - 1) / (swr + 1)
    }

    var reflectedW: Double? { gamma.map { forwardW * $0 * $0 } }

    /// Return loss in dB; nil for a perfect match (infinite) or no SWR.
    var returnLossDb: Double? {
        guard let g = gamma, g > 0 else { return nil }
        return -20 * log10(g)
    }

    var alarmText: String {
        ["Off", "1.5", "2.0", "2.5", "3.0", "User"][safe: alarm] ?? "?"
    }

    var rangeText: String { ["High", "Mid", "Low"][safe: range] ?? "?" }

    var modeText: String { ["Avg", "Peak", "Tune"][safe: mode] ?? "?" }

    /// The full scale of the power range the meter is on, in watts.
    var rangeFullScaleW: Double { [2500, 250, 25][safe: range] ?? 2500 }
}

enum LP100AProtocol {
    /// The single-byte commands.
    enum Command: UInt8, Sendable {
        case poll = 0x50          // P
        case stepAlarm = 0x41     // A
        case stepPeakMode = 0x46  // F
        case stepMode = 0x4D      // M
    }

    /// The meter's serial settings: 8N1, no flow control. 115200 since firmware 1.2.0.0, 38400
    /// before it, 19200 before 1.0.3.
    static let baudRates = [115_200, 38_400, 19_200]
    static let defaultBaud = 115_200
    /// The VCP's normal poll rate is 80 ms (12 a second); it allows 50 ms to 5 s.
    static let pollRangeMs = 50...5000
    static let defaultPollMs = 80
    /// A/F get no reply; the meter needs a moment before the next poll shows the new state.
    static let commandSettle: TimeInterval = 0.15
    /// How long past the poll interval a reply may take before the meter counts as silent.
    static let replyGrace: TimeInterval = 0.2

    enum ParseError: Error, Equatable {
        case noLeadingSemicolon
        case fieldCount(Int)
        case badField(String)
    }

    /// Parses one record, with or without its leading ";" stripped of surrounding whitespace.
    static func parse(_ line: String) -> Result<LP100AReading, ParseError> {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(";") else { return .failure(.noLeadingSemicolon) }
        let fields = trimmed.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.count == 7 || fields.count >= 9 else { return .failure(.fieldCount(fields.count)) }

        func number(_ i: Int, _ name: String) -> Result<Double, ParseError> {
            guard let v = Double(fields[i]), v.isFinite else { return .failure(.badField(name)) }
            return .success(v)
        }
        func index(_ i: Int, _ name: String, _ valid: ClosedRange<Int>?) -> Result<Int, ParseError> {
            guard let v = Int(fields[i]) else { return .failure(.badField(name)) }
            if let valid, !valid.contains(v) { return .failure(.badField(name)) }
            return .success(v)
        }

        do throws(ParseError) {
            var r = LP100AReading(
                forwardW: try number(0, "power").get(),
                impedanceOhm: try number(1, "impedance").get(),
                phaseDeg: try number(2, "phase").get(),
                alarm: try index(3, "alarm", 0...5).get(),
                callsign: fields[4],
                range: try index(5, "range", 0...2).get(),
                // The manual lists 0 and 1; the meter also reports 2 in Tune. Others show as "?".
                mode: try index(6, "mode", nil).get())
            if fields.count >= 9 {
                r.dBm = try number(7, "dBm").get()
                r.swr = try number(8, "SWR").get()
            }
            return .success(r)
        } catch {
            return .failure(error)
        }
    }
}

/// Splits the meter's byte stream into records. A record starts at ";" and ends at CR, LF or the
/// next ";". The manual does not say whether a terminator follows the SWR, so `flush()` also
/// hands over a pending record once all nine fields are in and the line has gone quiet.
struct LP100AFramer {
    private var buffer: [UInt8] = []
    /// Junk without a ";" is dropped past this, so a babbling line cannot grow the buffer.
    static let maxBuffer = 512

    private static let semicolon = UInt8(ascii: ";")
    private static let terminators: Set<UInt8> = [UInt8(ascii: "\r"), UInt8(ascii: "\n"), semicolon]

    /// Appends bytes and returns every record they complete.
    mutating func append(_ bytes: [UInt8]) -> [String] {
        buffer.append(contentsOf: bytes)
        var lines: [String] = []
        while let start = buffer.firstIndex(of: Self.semicolon) {
            if start > 0 { buffer.removeFirst(start) }
            guard let end = buffer.dropFirst().firstIndex(where: { Self.terminators.contains($0) }) else { break }
            lines.append(String(decoding: buffer[0..<end], as: UTF8.self))
            buffer.removeFirst(end)
            while let b = buffer.first, b != Self.semicolon, Self.terminators.contains(b) { buffer.removeFirst() }
        }
        if !buffer.contains(Self.semicolon) {
            buffer.removeAll()
        } else if buffer.count > Self.maxBuffer {
            buffer.removeAll()
        }
        return lines
    }

    /// The pending record if it already holds every field (eight commas), for a meter that sends
    /// no terminator after the SWR.
    mutating func flush() -> String? {
        guard buffer.first == Self.semicolon,
              buffer.lazy.filter({ $0 == UInt8(ascii: ",") }).count >= 8 else { return nil }
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll()
        return line
    }

    var hasPending: Bool { !buffer.isEmpty }
}

extension Array {
    fileprivate subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
