import Foundation

/// UTC calendar arithmetic. Every QSO time is an instant; only a view converts to local time.
enum UtcTime {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    static func milliseconds(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
    static func date(milliseconds ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    /// The instant as it will read back from the log (whole milliseconds).
    static func stored(_ d: Date) -> Date { date(milliseconds: milliseconds(d)) }

    /// 00:00 UTC on the instant's day.
    static func startOfDay(_ d: Date) -> Date {
        let day: Int64 = 86_400_000
        let ms = milliseconds(d)
        return date(milliseconds: (ms >= 0 ? ms / day : (ms - day + 1) / day) * day)
    }

    static func make(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    static func components(_ d: Date) -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        return (c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    private static func pad(_ n: Int, _ width: Int = 2) -> String {
        let s = String(n)
        return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
    }

    /// "20261121"
    static func yyyyMMdd(_ d: Date) -> String {
        let c = components(d)
        return pad(c.year, 4) + pad(c.month) + pad(c.day)
    }
    /// "2330"
    static func hhmm(_ d: Date) -> String {
        let c = components(d)
        return pad(c.hour) + pad(c.minute)
    }
    /// "233059"
    static func hhmmss(_ d: Date) -> String { hhmm(d) + pad(components(d).second) }
    /// "202611212330", the UTC minute.
    static func minuteKey(_ d: Date) -> String { yyyyMMdd(d) + hhmm(d) }
    /// "2026-11-21"
    static func isoDay(_ d: Date) -> String {
        let c = components(d)
        return "\(pad(c.year, 4))-\(pad(c.month))-\(pad(c.day))"
    }

    /// A strict yyyyMMdd day, plus an optional HHmm or HHmmss time; nil when either is malformed.
    static func parse(day: String, time: String? = nil) -> Date? {
        let d = day.trimmingCharacters(in: .whitespaces)
        guard d.count == 8, d.allSatisfy(\.isASCIIDigit), let n = Int(d) else { return nil }
        let (y, mo, da) = (n / 10000, n / 100 % 100, n % 100)
        guard y >= 1, (1...12).contains(mo), da >= 1 else { return nil }
        var h = 0, mi = 0, s = 0
        if let time {
            let t = time.trimmingCharacters(in: .whitespaces)
            guard t.count == 4 || t.count == 6, t.allSatisfy(\.isASCIIDigit), let n = Int(t) else { return nil }
            (h, mi, s) = t.count == 4 ? (n / 100, n % 100, 0) : (n / 10000, n / 100 % 100, n % 100)
            guard h < 24, mi < 60, s < 60 else { return nil }
        }
        let date = make(y, mo, da, h, mi, s)
        // Feb 30 rolls over in Calendar; that is a malformed day here.
        let c = components(date)
        return c.month == mo && c.day == da ? date : nil
    }
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
    var isASCIILetter: Bool { ("A"..."Z").contains(self) || ("a"..."z").contains(self) }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Trimmed, or nil when blank.
    var nonBlank: String? {
        let t = trimmed
        return t.isEmpty ? nil : t
    }
    func equalsIgnoringCase(_ other: String?) -> Bool {
        guard let other else { return false }
        return compare(other, options: [.caseInsensitive, .literal]) == .orderedSame
    }
}

extension Optional where Wrapped == String {
    var isBlank: Bool { self?.nonBlank == nil }
}
