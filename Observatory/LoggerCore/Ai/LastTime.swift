import Foundation

/// The operator's own contacts with one station, matched as Log Entry's worked-before check does.
struct PastContacts: Equatable, Sendable {
    /// Newest first.
    var contacts: [Qso] = []
    /// Contacts with the same home call from elsewhere: W1AW/4 when W1AW is typed.
    var elsewhere = 0
}

/// When the operator last worked a station and what they wrote about it, straight from the log.
struct LastTime: Equatable, Sendable {
    struct Note: Equatable, Sendable {
        var date: Date
        var text: String
    }

    static let maxNotes = 3, maxPlaces = 4

    /// Short sentences.
    var summary: [String]
    var notes: [Note]

    init(call: String, _ past: PastContacts, now: Date, calendar: Calendar = .current) {
        let home = CallsignHelper.baseCall(call)
        notes = Self.notes(past.contacts)
        guard let last = past.contacts.first, let first = past.contacts.last else {
            summary = [past.elsewhere == 0 ? "You haven't worked \(call) before."
                : "You haven't worked \(call) before, only \(home) from elsewhere (\(past.elsewhere)×)."]
            return
        }
        let ago = Self.ago(last.qsoDate, now, calendar).map { " (\($0))" } ?? "", place = Self.place(last)
        // The log's day is UTC's. Where the day here is another one, "yesterday" would seem wrong beside it.
        let isSameDay = calendar.dateComponents([.year, .month, .day], from: last.qsoDate) == UtcTime.calendar.dateComponents([.year, .month, .day], from: last.qsoDate)
        summary = ["You last worked \(call) on \(Self.day(last.qsoDate))\(isSameDay ? "" : " UTC")\(ago)" + (place.isEmpty ? "." : ", on \(place).")]
        let count = past.contacts.count, since = Self.day(first.qsoDate)
        let total = switch (count, past.elsewhere) {
        case (1, 0): "That was your only contact."
        case (1, let n): "That was your only contact with this call, but you also worked \(home) from elsewhere (\(n)×)."
        case (_, 0): "\(count) contacts in all, since \(since)."
        case (_, let n): "\(count) contacts with this call since \(since), and \(n) with \(home) from elsewhere."
        }
        summary.append(total)
        var others: [String] = []
        for p in past.contacts.map(Self.place) where !p.isEmpty && p != place && !others.contains(p) { others.append(p) }
        if !others.isEmpty {
            let more = others.count - Self.maxPlaces
            summary.append("Also on \(others.prefix(Self.maxPlaces).joined(separator: ", "))" + (more > 0 ? " and \(more) more." : "."))
        }
    }

    /// "40m CW"
    private static func place(_ q: Qso) -> String { [q.band, q.mode].compactMap { $0.nonBlank?.trimmed }.joined(separator: " ") }

    /// The newest remarks with words in them, each once. `notes` in the log are the operator's private ones.
    static func notes(_ contacts: [Qso], withPrivate: Bool = true) -> [Note] {
        var out: [Note] = [], seen = Set<String>()
        for q in contacts {
            for text in [q.comment, withPrivate ? q.notes : nil].compactMap({ $0?.nonBlank?.trimmed }) where hasWords(text) && seen.insert(text.lowercased()).inserted {
                out.append(Note(date: q.qsoDate, text: text))
                if out.count == maxNotes { return out }
            }
        }
        return out
    }

    /// What programs write by themselves: "FT8  Sent: -10  Rcvd: -05", "POTA US-0001".
    private static let machineWords: Set<String> = ["SENT", "RCVD", "RST", "DB", "CW", "SSB", "USB", "LSB", "AM", "FM", "RTTY", "PSK",
                                                    "DIGI", "DIGU", "DIGL", "POTA", "SOTA", "WWFF", "SAT", "GRID", "LOCATOR", "DISTANCE", "DIST", "KM",
                                                    "MI", "MILES", "QSL", "LOTW", "EQSL", "RECEIVED", "CONFIRMED", "UPLOADED", "SNR", "DBM", "PWR",
                                                    "FREQ", "MHZ", "KHZ", "HZ", "MODE", "BAND"]

    /// Whether anything is left once reports, modes and park numbers are taken away.
    static func hasWords(_ text: String) -> Bool {
        text.split { $0.isWhitespace || "/:=,;".contains($0) }.contains { part in
            let word = part.trimmingCharacters(in: .punctuationCharacters)
            return word.count >= 2 && !word.contains(where: \.isNumber) && word.contains(where: \.isLetter) && !machineWords.contains(word.uppercased())
        }
    }

    private static let dayStyle: Date.FormatStyle = {
        var s = Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: UtcTime.calendar, timeZone: UtcTime.calendar.timeZone)
        s = s.month(.abbreviated).day().year()
        return s
    }()

    /// "Mar 14, 2026", the UTC day the log shows.
    static func day(_ d: Date) -> String { d.formatted(dayStyle) }

    /// Hours for the first day, then days as they are counted here. Nil for a date still to come, from a clock that was wrong.
    static func ago(_ d: Date, _ now: Date, _ calendar: Calendar = .current) -> String? {
        let seconds = now.timeIntervalSince(d), hours = Int(seconds / 3600)
        guard seconds >= 0 else { return nil }
        if hours < 24 { return hours == 0 ? "less than an hour ago" : hours == 1 ? "1 hour ago" : "\(hours) hours ago" }
        let (from, to) = (calendar.startOfDay(for: d), calendar.startOfDay(for: now))
        let days = calendar.dateComponents([.day], from: from, to: to).day ?? 0, months = calendar.dateComponents([.month], from: from, to: to).month ?? 0
        return switch (days, months) {
        case (...1, _): "yesterday"
        case (..<14, _): "\(days) days ago"
        case (_, ..<2): "\(days / 7) weeks ago"
        case (_, ..<24): "\(months) months ago"
        default: "\(months / 12) years ago"
        }
    }
}
