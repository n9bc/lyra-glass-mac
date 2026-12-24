import Foundation

/// A park activator on the air, from POTA's spot list.
struct PotaSpot: Equatable, Sendable, Identifiable {
    var id: Int
    var activator: String
    var frequencyKhz: Double?
    var mode: String
    /// The park, "US-0001".
    var reference: String
    var parkName: String
    var locationDesc: String
    var spotter: String
    var comments: String
    var spottedAt: Date?
    /// Where the park is.
    var place: Maidenhead.Point?

    var frequencyHz: Int64? { frequencyKhz.flatMap(SafeFrequency.hz(khz:)) }

    /// Reads POTA's activator spots. Fields it leaves out read as blank.
    static func parse(_ data: Data) throws -> [PotaSpot] {
        struct Wire: Decodable {
            var spotId: Int?
            var activator, frequency, mode, reference, parkName, spotTime, spotter, comments, name, locationDesc: String?
            var latitude, longitude: Double?
        }
        return try JSONDecoder().decode([Wire].self, from: data).compactMap { w in
            guard let call = w.activator?.nonBlank else { return nil }
            return PotaSpot(id: w.spotId ?? 0, activator: call.uppercased(), frequencyKhz: w.frequency.flatMap { Double($0.trimmed).flatMap(SafeFrequency.khz(_:)) },
                            mode: w.mode?.trimmed.uppercased() ?? "", reference: w.reference?.trimmed.uppercased() ?? "",
                            parkName: w.parkName?.nonBlank ?? w.name?.nonBlank ?? "", locationDesc: w.locationDesc?.trimmed ?? "",
                            spotter: w.spotter?.trimmed ?? "", comments: w.comments?.trimmed ?? "", spottedAt: w.spotTime.flatMap(utc),
                            place: Self.place(w.latitude, w.longitude))
        }
    }

    private static func place(_ latitude: Double?, _ longitude: Double?) -> Maidenhead.Point? {
        guard let latitude, let longitude, abs(latitude) <= 90, abs(longitude) <= 180, latitude != 0 || longitude != 0 else { return nil }
        return .init(latitude: latitude, longitude: longitude)
    }

    /// POTA writes UTC times without the "Z".
    private static func utc(_ text: String) -> Date? {
        let t = text.trimmed
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: t.hasSuffix("Z") ? t : t + "Z") { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: t.hasSuffix("Z") ? t : t + "Z")
    }
}

/// A DXpedition from NG3K's announced operations list.
struct Dxpedition: Equatable, Sendable, Identifiable {
    var id: String { callsign }
    var callsign: String
    var entity: String
    /// As NG3K writes it: "Jan 1-Feb 16, 2026".
    var dates: String
    var qsl: String
    var info: String
    var start: Date?
    var end: Date?
    var isActive: Bool
    var isUpcoming: Bool

    /// Reads NG3K's plain-text page: active first, then upcoming by start, at most 50, one per call.
    static func parse(html: String, today: Date) -> [Dxpedition] {
        let day = UtcTime.startOfDay(today)
        var found: [Dxpedition] = [], seen = Set<String>()
        for entry in FeedPattern.all(entryPattern, in: plainText(html)).map({ $0[1].trimmed }) where !entry.isEmpty {
            if ["Last updated", "Copyright", "Expired Announcements", "Table Version", "ADXB=", "OPDX="].contains(where: entry.contains) { continue }
            var call = FeedPattern.first(#"Callsign:\s*([A-Z0-9/]+)"#, in: entry, caseless: true)?[1].uppercased()
            let entity = FeedPattern.first(#"DXCC:\s*(.+?)\s*(?=Callsign:|QSL:|Source:|Info:|$)"#, in: entry, caseless: true)?[1]
            if call == nil || entity == nil { call = FeedPattern.first(#"\b([A-Z]{1,2}\d[A-Z0-9]*[A-Z](?:/[A-Z0-9]+)?)\b"#, in: entry)?[1] }
            guard let call, call.count >= 3, !["DXCC", "QSL", "INFO", "SOURCE", "THE", "AND", "FOR"].contains(call.uppercased()),
                  seen.insert(call).inserted else { continue }
            let lead = FeedPattern.first(#"^([A-Za-z]{3}\s+\d{1,2}[^D]*?)(?=DXCC:)"#, in: entry, caseless: true)?[1].trimmed ?? ""
            // What comes before can include the entry above's announcement date and notes: the last dates are this one's.
            let dates = FeedPattern.all(datesPattern, in: lead).last?[0].trimmed ?? lead
            let range = dateRange(dates, year: UtcTime.components(today).year)
            let info = FeedPattern.first(#"Info:\s*(.+)"#, in: entry, caseless: true)?[1].trimmed ?? ""
            found.append(Dxpedition(
                callsign: call, entity: entity ?? "Unknown", dates: dates,
                qsl: FeedPattern.first(#"QSL:\s*([A-Za-z0-9]+)"#, in: entry, caseless: true)?[1] ?? "",
                info: String(info.prefix(100)), start: range?.start, end: range?.end,
                isActive: range.map { $0.start <= day && $0.end >= day } ?? false,
                isUpcoming: range.map { $0.start > day } ?? false))
        }
        let sorted = found.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if x.isActive != y.isActive { return x.isActive }
            if x.isUpcoming != y.isUpcoming { return x.isUpcoming }
            if let s = x.start, let t = y.start, s != t { return s < t }
            return a.offset < b.offset
        }
        return sorted.prefix(50).map(\.element)
    }

    private static let datesPattern =
        #"([A-Za-z]{3})\s+(\d{1,2})(?:,?\s*(\d{4}))?(?:\s*[-–]\s*([A-Za-z]{3})?\s*(\d{1,2})(?:,?\s*(\d{4}))?)?"#

    /// "Jan 1-Feb 16, 2026", "Mar 3-10", "Apr 2, 2027": a range with no end lasts two weeks; a
    /// range that ends before it starts, with no end year, ends the next year.
    static func dateRange(_ text: String, year: Int) -> (start: Date, end: Date)? {
        guard let m = FeedPattern.first(datesPattern, in: text), let startMonth = month(m[1]), let startDay = Int(m[2]) else { return nil }
        let endMonth = month(m[4]) ?? startMonth
        // "Jan 20-Feb 2, 2027" starts in 2027 too; "Dec 28-Jan 5, 2027" the year before.
        let startYear = Int(m[3]) ?? Int(m[6]).map { startMonth > endMonth ? $0 - 1 : $0 } ?? year
        let endYear = Int(m[6]) ?? startYear
        let endDay = Int(m[5]) ?? startDay + 14
        guard let start = day(startYear, startMonth, startDay) else { return nil }
        let lastDay = UtcTime.calendar.range(of: .day, in: .month, for: UtcTime.make(endYear, endMonth, 1))?.count ?? 28
        var end = UtcTime.make(endYear, endMonth, min(endDay, lastDay))
        if end < start, m[6].isEmpty { end = UtcTime.calendar.date(byAdding: .year, value: 1, to: end) ?? end }
        return (start, end)
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    static func month(_ name: String) -> Int? { months.firstIndex(of: name.lowercased()).map { $0 + 1 } }

    private static func day(_ y: Int, _ m: Int, _ d: Int) -> Date? {
        let date = UtcTime.make(y, m, max(1, d))
        return UtcTime.components(date).day == d ? date : nil
    }

    private static let entryPattern =
        #"((?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+\d{1,2}[^D]*?DXCC:[^·]+?)(?=(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+\d{1,2}|$)"#

    /// The page's words, with scripts, styles and tags gone and spaces collapsed.
    static func plainText(_ html: String) -> String {
        var t = FeedPattern.replace(#"<script[^>]*>[\s\S]*?</script>"#, in: html, with: "", caseless: true)
        t = FeedPattern.replace(#"<style[^>]*>[\s\S]*?</style>"#, in: t, with: "", caseless: true)
        t = FeedPattern.replace(#"<br\s*/?>"#, in: t, with: "\n", caseless: true)
        t = FeedPattern.replace(#"<[^>]+>"#, in: t, with: " ")
        t = decodeEntities(t)
        return FeedPattern.replace(#"\s+"#, in: t, with: " ").trimmed
    }

    private static let named: [Substring: String] = ["nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]

    /// Named and numbered character references (`&amp;`, `&#8217;`, `&#x2019;`) in one pass, so a decoded `&` never
    /// starts another. An unknown name or a number that is no character is left as written.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(12).firstIndex(of: ";"), let char = character(after[..<semi]) {
                out += char
                rest = after[after.index(after: semi)...]
            } else {
                out += "&"
                rest = after
            }
        }
        return out + rest
    }

    private static func character(_ ref: Substring) -> String? {
        if let n = named[ref] { return n }
        guard ref.first == "#" else { return nil }
        let digits = ref.dropFirst()
        let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
        guard let value, value > 0, let scalar = Unicode.Scalar(value) else { return nil }
        return String(Character(scalar))
    }
}

/// A DX news headline from the DX-World feed.
struct DxNewsItem: Equatable, Sendable, Identifiable {
    var id: String { link.isEmpty ? title : link }
    var title: String
    var summary: String
    var link: String
    var published: Date?

    /// The 20 newest, as the feed orders them.
    static func parse(_ data: Data) -> [DxNewsItem]? {
        RssItems.read(data)?.prefix(20).map {
            DxNewsItem(title: $0["title"].map { Dxpedition.decodeEntities($0).trimmed }?.nonBlank ?? "No title", summary: Dxpedition.plainText($0["description"] ?? ""),
                       link: $0["link"]?.trimmed ?? "", published: $0["pubdate"].flatMap(RssItems.date))
        }
    }
}

/// A contest from the WA7BNM contest calendar.
struct ContestEvent: Equatable, Sendable, Identifiable {
    var id: String { "\(name)@\(start.timeIntervalSince1970)" }
    var name: String
    /// "CW", "SSB", "RTTY", "Digital", "VHF" or "Mixed", from the name.
    var mode: String
    var start: Date
    var end: Date
    var url: String

    func isLive(at now: Date) -> Bool { start <= now && end >= now }
    func startsSoon(at now: Date) -> Bool { !isLive(at: now) && start > now && start <= now + 86_400 }

    /// "1d 4h", "3h 12m", "40m".
    func timeLeft(at now: Date) -> String {
        let s = max(0, Int(end.timeIntervalSince(now)))
        let (d, h, m) = (s / 86_400, s % 86_400 / 3_600, s % 3_600 / 60)
        return d >= 1 ? "\(d)d \(h)h" : s >= 3_600 ? "\(s / 3_600)h \(m)m" : "\(m)m"
    }

    /// The calendar's items. A contest with no time we can read is left out.
    static func parse(_ data: Data, now: Date) -> [ContestEvent]? {
        RssItems.read(data)?.compactMap { item in
            guard let name = item["title"]?.nonBlank, let text = item["description"]?.nonBlank,
                  let (start, end) = times(text, now: now) else { return nil }
            return ContestEvent(name: name, mode: mode(of: name), start: start, end: end, url: item["link"]?.trimmed ?? "")
        }
    }

    /// Those not over and starting within `days`, soonest first.
    static func upcoming(_ all: [ContestEvent], days: Int = 7, now: Date) -> [ContestEvent] {
        all.filter { $0.end >= now && $0.start <= now + Double(days) * 86_400 }.sorted { $0.start < $1.start }
    }

    /// "0000Z, Feb 7 to 2400Z, Feb 8" or "1400Z-2400Z, Feb 7"; of several sessions ("… and …"),
    /// the first. The feed gives no year: a date more than half a year gone is next year's, so a
    /// January contest still shows in December.
    static func times(_ description: String, now: Date) -> (Date, Date)? {
        guard let (start, end) = times(description, year: UtcTime.components(now).year) else { return nil }
        guard start < now - 183 * 86_400, let next = times(description, year: UtcTime.components(now).year + 1) else { return (start, end) }
        return next
    }

    private static func times(_ description: String, year: Int) -> (Date, Date)? {
        let text = description.components(separatedBy: " and ").first ?? description
        if let m = FeedPattern.first(#"(\d{4})Z,\s*(\w+)\s+(\d+)\s+to\s+(\d{4})Z,\s*(\w+)\s+(\d+)"#, in: text, caseless: true),
           let start = time(m[2], m[3], m[1], year), var end = time(m[5], m[6], m[4], year) {
            if end < start { end = UtcTime.calendar.date(byAdding: .year, value: 1, to: end) ?? end }
            return (start, end)
        }
        if let m = FeedPattern.first(#"(\d{4})Z-(\d{4})Z,\s*(\w+)\s+(\d+)"#, in: text, caseless: true),
           let start = time(m[3], m[4], m[1], year), var end = time(m[3], m[4], m[2], year) {
            if end <= start { end += 86_400 }
            return (start, end)
        }
        return nil
    }

    /// "2400Z" is midnight at the end of the day.
    private static func time(_ month: String, _ day: String, _ hhmm: String, _ year: Int) -> Date? {
        guard let mo = Dxpedition.month(month), let d = Int(day), let h = Int(hhmm.prefix(2)), let mi = Int(hhmm.suffix(2)),
              (1...31).contains(d), h <= 24, mi < 60 else { return nil }
        return UtcTime.make(year, mo, d) + Double(h * 3_600 + mi * 60)
    }

    static func mode(of name: String) -> String {
        let n = name.lowercased()
        if n.contains("cw") || n.contains("morse") { return "CW" }
        if n.contains("ssb") || n.contains("phone") || n.contains("sideband") { return "SSB" }
        if n.contains("rtty") { return "RTTY" }
        if n.contains("ft4") || n.contains("ft8") || n.contains("digi") { return "Digital" }
        if n.contains("vhf") || n.contains("uhf") { return "VHF" }
        return "Mixed"
    }
}

/// The items of an RSS feed: each one's child elements by lower-case name. External entities are
/// never fetched, and at most 500 items are read.
enum RssItems {
    static func read(_ data: Data) -> [[String: String]]? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() || reader.items.count >= Reader.limit else { return nil }
        return reader.items
    }

    /// RFC 822, as RSS writes dates.
    static func date(_ text: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z"] {
            f.dateFormat = format
            if let d = f.date(from: text.trimmed) { return d }
        }
        return nil
    }

    private final class Reader: NSObject, XMLParserDelegate {
        static let limit = 500
        var items: [[String: String]] = []
        private var item: [String: String]?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            if name.lowercased() == "item" { item = [:] }
            text = ""
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { text += String(decoding: data, as: UTF8.self) }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let name = name.lowercased()
            if name == "item", let done = item {
                items.append(done)
                item = nil
                if items.count >= Self.limit { parser.abortParsing() }
            } else if item != nil, item?[name] == nil {
                item?[name] = text.trimmed
            }
            text = ""
        }
    }
}

/// The few regular-expression calls the feed parsers make. Each match is its groups as text, "" for
/// a group that did not take part.
private enum FeedPattern {
    static func all(_ pattern: String, in text: String, caseless: Bool = false) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: caseless ? [.caseInsensitive] : []) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    static func first(_ pattern: String, in text: String, caseless: Bool = false) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: caseless ? [.caseInsensitive] : []) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    static func replace(_ pattern: String, in text: String, with template: String, caseless: Bool = false) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: caseless ? [.caseInsensitive] : []) else { return text }
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }
}
