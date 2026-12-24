import Foundation

/// ADIF text for files and for the services that take one record at a time.
enum AdifWriter {
    /// One contact, ending with `<EOR>`.
    ///
    /// - `stationCallsign`: the call to state for a contact that does not carry its own.
    /// - `fields`: only these, in this order; nil writes everything known about the contact.
    /// - `setting`: fields to add, or to give another value than the contact's, such as the account's
    ///   call in an upload.
    static func record(for q: Qso, stationCallsign: String? = nil, fields: [String]? = nil,
                       setting: KeyValuePairs<String, String> = [:]) -> String {
        var r = AdifMapper.record(from: q, stationCallsign: stationCallsign)
        if let fields {
            var chosen = AdifRecord()
            for name in fields { chosen.add(name, r[name]) }
            r = chosen
        }
        for (name, value) in setting where !value.isEmpty { r[name] = value }
        return r.text
    }

    /// The start of a file, through `<EOH>`.
    static func header(at date: Date = Date()) -> String {
        let c = UtcTime.components(date)
        let time = String(format: "%02d:%02d:%02d", c.hour, c.minute, c.second)
        return "Lyra ADIF Export\nGenerated: \(UtcTime.isoDay(date)) \(time) UTC\n\n"
            + AdifRecord.text("ADIF_VER", "3.1.4") + AdifRecord.text("PROGRAMID", "Lyra") + "<EOH>\n\n"
    }

    /// Contacts one to a line, as they follow the header. A file can be added to with this.
    static func records(for qsos: some Sequence<Qso>, stationCallsign: String? = nil) -> String {
        var s = ""
        for q in qsos { s += record(for: q, stationCallsign: stationCallsign) + "\n" }
        return s
    }

    static func file(for qsos: some Sequence<Qso>, stationCallsign: String? = nil, at date: Date = Date()) -> String {
        header(at: date) + records(for: qsos, stationCallsign: stationCallsign)
    }
}

/// Exports the log, or a part of it.
struct AdifExporter: Sendable {
    let store: QsoStore

    struct Export: Equatable, Sendable {
        var text: String
        var count: Int
        /// Contacts whose stored record is damaged and so are not in the text.
        var unreadable: Int
    }

    /// The contacts `search` finds, whatever its limit: an export that stops early would pass for a
    /// complete copy of the log. `ids` narrows it to chosen contacts.
    func export(_ search: QsoSearch = .everything, ids: Set<String>? = nil, stationCallsign: String?,
                at date: Date = Date()) async throws -> Export {
        var search = search
        (search.limit, search.skip) = (nil, 0)
        let page = try await store.search(search)
        let chosen = ids.map { ids in page.items.filter { ids.contains($0.id) } } ?? page.items
        return Export(text: AdifWriter.file(for: chosen, stationCallsign: stationCallsign, at: date),
                      count: chosen.count, unreadable: page.total - page.items.count)
    }

    /// Writes the export under its name only once it is complete.
    @discardableResult func export(_ search: QsoSearch = .everything, ids: Set<String>? = nil, stationCallsign: String?,
                                   to url: URL) async throws -> Export {
        let e = try await export(search, ids: ids, stationCallsign: stationCallsign)
        try Data(e.text.utf8).write(to: url, options: .atomic)
        return e
    }
}
