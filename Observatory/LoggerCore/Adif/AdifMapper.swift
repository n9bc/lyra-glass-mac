import Foundation

/// What a callsign says about where it is, for a record that does not say.
struct AdifEntity: Equatable, Sendable {
    var country: String
    var dxcc: Int?
    var continent: String?
}

typealias AdifEntityLookup = @Sendable (_ callsign: String) -> AdifEntity?

/// Turns ADIF records into contacts and back.
///
/// Every field of the record ends up on the contact: in its typed home when the value is understood,
/// otherwise in `adifExtra`, word for word. What standard ADIF has no field for goes out in
/// `APP_LYRA_` fields, so that Lyra's own export brings a contact back whole.
enum AdifMapper {
    /// Why a record cannot become a contact.
    struct Unusable: Error, Equatable {
        var reason: String
        var call: String?
    }

    // MARK: Record to contact

    /// Adds to `issues` what had to be corrected or could not be understood. A country, DXCC entity
    /// or continent the record lacks comes from `entity`. Zones do not: a prefix table's zone is
    /// wrong for much of a large country, and an award must be able to tell a stated zone from a guess.
    static func qso(from record: AdifRecord, entity: AdifEntityLookup = { _ in nil },
                    issues: inout [AdifFieldIssue]) throws -> Qso {
        var r = record
        guard let call = r.take("CALL")?.uppercased() else { throw Unusable(reason: "missing CALL field") }
        guard let day = r.take("QSO_DATE") else { throw Unusable(reason: "missing QSO_DATE field", call: call) }
        guard let midnight = UtcTime.parse(day: day) else { throw Unusable(reason: "invalid QSO_DATE '\(day)'", call: call) }

        var q = Qso(callsign: call, qsoDate: midnight, timeOn: "0000")
        if let time = r.take("TIME_ON") {
            if let start = UtcTime.parse(day: day, time: paddedTime(time)) {
                q.qsoDate = start
                q.timeOn = time
            } else {
                issues.append(AdifFieldIssue(field: "time_on", original: time, result: "0000", action: .flagged,
                                             note: "'\(time)' is not a time. Stored as 00:00 UTC."))
            }
        }
        q.timeOff = r.take("TIME_OFF")
        q.frequency = r.take("FREQ", mhzToKhz)
        (q.band, q.mode) = bandAndMode(&r, khz: q.frequency, issues: &issues)
        q.rstSent = r.take("RST_SENT")
        q.rstRcvd = r.take("RST_RCVD")
        q.name = r.take("NAME")
        q.grid = r.take("GRIDSQUARE")
        q.comment = r.take("COMMENT")
        q.notes = r.take("NOTES")
        q.radioSource = r.take("APP_LYRA_SOURCE")

        q.country = r.take("COUNTRY")
        q.dxcc = r.take("DXCC", wholeNumber)
        q.continent = r.take("CONT")
        fillEntity(&q, entity)
        q.station = station(&r, q)
        q.qsl = qsl(&r)
        if ConfirmationPolicy.received(q.qsl?.lotw?.sent) || ConfirmationPolicy.lotw(q) {
            q.lotwSyncStatus = .synced
            q.lotwSyncedAt = q.qsl?.lotw?.sentDate
        }
        q.contest = contest(&r)
        readQrzUploadState(&r, into: &q)

        for f in r.fields { q.adifExtra[f.name] = f.value }
        return q
    }

    /// Six digits. "945" is 09:45, and "1402" is 14:02:00.
    private static func paddedTime(_ time: String) -> String {
        let t = time.replacingOccurrences(of: ":", with: "")
        let even = t.count % 2 == 1 ? "0" + t : t
        return String((even + "000000").prefix(6))
    }

    /// Stored when a record says neither band nor frequency, or no mode. Both are guesses, and
    /// flagged as such.
    private static let assumedBand = "20m", assumedMode = "SSB"

    private static func bandAndMode(_ r: inout AdifRecord, khz: Double?, issues: inout [AdifFieldIssue]) -> (String, String) {
        func flagged(_ field: String, _ original: String, _ result: String, _ note: String) -> AdifFieldIssue {
            AdifFieldIssue(field: field, original: original, result: result, action: .flagged, note: note)
        }
        var band: String, bandIssue: AdifFieldIssue?
        if let stated = r.take("BAND") {
            let n = AdifFieldNormalizer.normalizeBand(stated)
            (band, bandIssue) = (n.value ?? stated, n.issue)
        } else if let khz {
            band = BandHelper.band(khz: khz)
            if band == BandHelper.unknown {
                bandIssue = flagged("band", "FREQ \(khz)", band,
                                    "No BAND field, and \(khz) kHz is outside every amateur band. Stored as '\(band)'.")
            }
        } else {
            band = assumedBand
            bandIssue = flagged("band", "(missing)", band, "The record has neither BAND nor FREQ. Stored as '\(band)', "
                                + "which is almost certainly wrong. Check the source log.")
        }
        var mode = assumedMode
        var modeIssue: AdifFieldIssue? = flagged("mode", "(missing)", mode, "The record has no MODE. Stored as '\(mode)'.")
        if let stated = r.take("MODE") {
            let n = AdifFieldNormalizer.normalizeMode(stated)
            (mode, modeIssue) = (n.value ?? stated, n.issue)
        }
        issues += [bandIssue, modeIssue].compactMap { $0 }
        return (band, mode)
    }

    /// Fills only blanks, and nothing at all when the record names another entity than the callsign
    /// suggests, so that no contact ends up with one entity's number and another's name.
    private static func fillEntity(_ q: inout Qso, _ lookup: AdifEntityLookup) {
        guard q.country == nil || q.dxcc == nil || q.continent == nil, let e = lookup(q.callsign),
              q.dxcc == nil || e.dxcc == nil || q.dxcc == e.dxcc else { return }
        if q.dxcc == nil, q.country == nil || e.country.equalsIgnoringCase(q.country) { q.dxcc = e.dxcc }
        q.country = q.country ?? e.country
        q.continent = q.continent ?? e.continent
    }

    private static func station(_ r: inout AdifRecord, _ q: Qso) -> StationInfo? {
        var s = StationInfo()
        (s.name, s.grid, s.country, s.dxcc, s.continent) = (q.name, q.grid, q.country, q.dxcc, q.continent)
        s.qth = r.take("QTH")
        s.cqZone = r.take("CQZ", wholeNumber)
        s.ituZone = r.take("ITUZ", wholeNumber)
        s.state = r.take("STATE")
        s.county = r.take("APP_LYRA_COUNTY")
        if let cnty = r.take("CNTY") {
            let (state, county) = splitCounty(cnty)
            // A prefix that repeats the record's STATE is one too, whatever it looks like.
            let own = s.state.flatMap { cnty.uppercased().hasPrefix($0.uppercased() + ",") ? String(cnty.dropFirst($0.count + 1)).nonBlank : nil }
            s.county = own ?? county
            s.state = s.state ?? state
        }
        s.latitude = r.take("LAT") { degrees($0, limit: 90) }
        s.longitude = r.take("LON") { degrees($0, limit: 180) }
        return s == StationInfo() ? nil : s
    }

    /// ADIF writes a US county as "MN,Hennepin". The part before the comma is a state only when it
    /// is two letters.
    static func splitCounty(_ cnty: String) -> (state: String?, county: String) {
        guard let comma = cnty.firstIndex(of: ",") else { return (nil, cnty) }
        let state = String(cnty[..<comma]).trimmed, county = String(cnty[cnty.index(after: comma)...]).trimmed
        guard state.count == 2, state.allSatisfy(\.isLetter), !county.isEmpty else { return (nil, cnty) }
        return (state.uppercased(), county)
    }

    private static func qsl(_ r: inout AdifRecord) -> QslStatus? {
        func day(_ s: String) -> Date? { UtcTime.parse(day: s) }
        var lotw = QslStatus.Lotw()
        lotw.sent = r.take("LOTW_QSL_SENT")
        lotw.sentDate = r.take("LOTW_QSLSDATE", day)
        lotw.rcvd = r.take("LOTW_QSL_RCVD")
        lotw.rcvdDate = r.take("LOTW_QSLRDATE", day)
        let eqsl = QslStatus.Channel(sent: r.take("EQSL_QSL_SENT"), rcvd: r.take("EQSL_QSL_RCVD"))
        // "C" is how QRZ Logbook marks a contact as confirmed; its other values mean something else.
        let qrz = QslStatus.Channel(sent: r.take("APP_LYRA_QRZ_QSL_SENT"),
                                    rcvd: r.take("APP_QRZLOG_STATUS") { $0.equalsIgnoringCase("C") ? "Y" : nil })
        var s = QslStatus()
        s.sent = r.take("QSL_SENT")
        s.sentDate = r.take("QSLSDATE", day)
        s.rcvd = r.take("QSL_RCVD")
        s.rcvdDate = r.take("QSLRDATE", day)
        if lotw != .init() { s.lotw = lotw }
        if eqsl != .init() { s.eqsl = eqsl }
        if qrz != .init() { s.qrz = qrz }
        return s == QslStatus() ? nil : s
    }

    /// The log id stored for a contact that is on QRZ under an id this log was not told.
    static let unknownQrzLogId = "imported-adif"

    /// Whether the record says the contact is already in the QRZ logbook. Other loggers write
    /// QRZCOM_QSO_UPLOAD_STATUS; QRZ's own export carries its log id. A record that says neither
    /// stays "not synced".
    private static func readQrzUploadState(_ r: inout AdifRecord, into q: inout Qso) {
        let status = r.take("QRZCOM_QSO_UPLOAD_STATUS")?.uppercased()
        let date = r.take("QRZCOM_QSO_UPLOAD_DATE").flatMap { UtcTime.parse(day: $0) }
        let logId = r.take("APP_QRZLOG_LOGID").flatMap { isQrzLogId($0) ? $0 : nil }
        switch status {
        case "Y": q.qrzSyncStatus = .synced
        case "M": q.qrzSyncStatus = .modified
        case "N": return
        default:
            guard logId != nil else { return }
            q.qrzSyncStatus = .synced
        }
        q.qrzLogId = logId ?? unknownQrzLogId
        q.qrzSyncedAt = date
    }

    private static func isQrzLogId(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy(\.isASCIIDigit) }

    // MARK: Contests

    private static let packedContest = "APP_LYRA_CONTEST"

    private static func contest(_ r: inout AdifRecord) -> ContestInfo? {
        guard let whole = r.take(packedContest, unpackContest) else { return standardContest(&r) }
        // The standard fields repeat what the packed one says.
        for (name, value) in [("CONTEST_ID", whole.contestId), ("STATION_CALLSIGN", whole.stationCallsign),
                              ("STX", whole.serialSent), ("STX_STRING", whole.serialSent),
                              ("SRX", whole.serialRcvd), ("SRX_STRING", whole.serialRcvd), ("SRX_STRING", whole.exchange)] {
            if let value, r[name] == value { r[name] = nil }
        }
        return whole
    }

    /// What the standard fields alone say. Without CONTEST_ID there is no contest.
    private static func standardContest(_ r: inout AdifRecord) -> ContestInfo? {
        guard let id = r.take("CONTEST_ID") else { return nil }
        var c = ContestInfo()
        c.contestId = id
        c.serialSent = r.take("STX") ?? r.take("STX_STRING")
        c.exchange = r.take("SRX_STRING")
        c.serialRcvd = r.take("SRX") ?? c.exchange
        return c
    }

    private static func writeContest(_ c: ContestInfo, extra: AdifExtra, to r: inout AdifRecord) {
        var standard = AdifRecord()
        standard.add("CONTEST_ID", c.contestId)
        // An imported record may have had both a number and a string; the string is in the extras.
        standard.add(extra["STX_STRING"] == nil ? "STX_STRING" : "STX", c.serialSent)
        if let exchange = c.exchange, exchange != c.serialRcvd {
            // SRX holds a number only.
            standard.add("SRX", c.serialRcvd.flatMap { $0.allSatisfy(\.isASCIIDigit) ? $0 : nil })
            standard.add("SRX_STRING", exchange)
        } else {
            standard.add("SRX_STRING", c.serialRcvd)
        }
        for f in standard.fields { r.add(f.name, f.value) }
        // The scoring, the session and the operating call have no standard field that reads back.
        if standardContest(&standard) != c { r.add(packedContest, packContest(c)) }
    }

    private static func packContest(_ c: ContestInfo) -> String? {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(c)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func unpackContest(_ s: String) -> ContestInfo? {
        try? JSONDecoder().decode(ContestInfo.self, from: Data(s.utf8))
    }

    // MARK: Contact to record

    /// The whole contact. Date and time both come from the one instant, so they cannot disagree.
    /// `stationCallsign` is for a contact that does not itself say which call it was made under.
    static func record(from q: Qso, stationCallsign: String? = nil) -> AdifRecord {
        var r = AdifRecord()
        r.add("CALL", q.callsign.uppercased())
        r.add("QSO_DATE", UtcTime.yyyyMMdd(q.qsoDate))
        r.add("TIME_ON", UtcTime.hhmmss(q.qsoDate))
        // LoTW drops contacts whose band is in lower case.
        r.add("BAND", q.band.uppercased())
        r.add("MODE", exportMode(q.mode))
        r.add("TIME_OFF", q.timeOff.map(exportTime))
        r.add("FREQ", q.frequency.flatMap(khzToMhz))
        r.add("RST_SENT", q.rstSent)
        r.add("RST_RCVD", q.rstRcvd)
        r.add("NAME", q.displayName)
        r.add("GRIDSQUARE", q.displayGrid)
        r.add("COUNTRY", q.displayCountry)
        r.add("DXCC", q.displayDxcc.map { "\($0)" })
        r.add("CONT", q.displayContinent)
        if let s = q.station {
            r.add("QTH", s.qth)
            r.add("CQZ", s.cqZone.map { "\($0)" })
            r.add("ITUZ", s.ituZone.map { "\($0)" })
            r.add("STATE", s.state)
            // Two states can share a county name, so CNTY needs its state.
            if let county = s.county, !county.isEmpty {
                if let state = s.state, !state.isEmpty { r.add("CNTY", "\(state),\(county)") } else { r.add("APP_LYRA_COUNTY", county) }
            }
            r.add("LAT", s.latitude.map { String(format: "%.6f", $0) })
            r.add("LON", s.longitude.map { String(format: "%.6f", $0) })
        }
        r.add("COMMENT", q.comment)
        r.add("NOTES", q.notes)
        if let s = q.qsl {
            r.add("QSL_SENT", s.sent)
            r.add("QSLSDATE", s.sentDate.map(UtcTime.yyyyMMdd))
            r.add("QSL_RCVD", s.rcvd)
            r.add("QSLRDATE", s.rcvdDate.map(UtcTime.yyyyMMdd))
            r.add("LOTW_QSL_SENT", s.lotw?.sent)
            r.add("LOTW_QSLSDATE", s.lotw?.sentDate.map(UtcTime.yyyyMMdd))
            r.add("LOTW_QSL_RCVD", s.lotw?.rcvd)
            r.add("LOTW_QSLRDATE", s.lotw?.rcvdDate.map(UtcTime.yyyyMMdd))
            r.add("EQSL_QSL_SENT", s.eqsl?.sent)
            r.add("EQSL_QSL_RCVD", s.eqsl?.rcvd)
            r.add("APP_LYRA_QRZ_QSL_SENT", s.qrz?.sent)
            if ConfirmationPolicy.received(s.qrz?.rcvd) { r.add("APP_QRZLOG_STATUS", "C") }
        }
        switch q.qrzSyncStatus {
        case .synced: r.add("QRZCOM_QSO_UPLOAD_STATUS", "Y")
        case .modified: r.add("QRZCOM_QSO_UPLOAD_STATUS", "M")
        case .notSynced: r.add("QRZCOM_QSO_UPLOAD_STATUS", "N")
        }
        if q.qrzSyncStatus != .notSynced { r.add("QRZCOM_QSO_UPLOAD_DATE", q.qrzSyncedAt.map(UtcTime.yyyyMMdd)) }
        if let id = q.qrzLogId, isQrzLogId(id) { r.add("APP_QRZLOG_LOGID", id) }
        r.add("APP_LYRA_SOURCE", q.radioSource)
        if let c = q.contest { writeContest(c, extra: q.adifExtra, to: &r) }
        r.add("STATION_CALLSIGN", q.contest?.stationCallsign?.nonBlank ?? q.adifExtra.trimmed("STATION_CALLSIGN") ?? stationCallsign)
        // An extra never repeats a field already written: the contact's own value is the newer one.
        // QRZ's upload fields come only from the log's own state, which may since have changed.
        for f in q.adifExtra where !["QRZCOM_QSO_UPLOAD_DATE", "APP_QRZLOG_LOGID"].contains(f.name.uppercased()) {
            r.add(f.name, f.value)
        }
        return r
    }

    /// Radios have CW sidebands; ADIF, and so LoTW, has only CW. USB and LSB are accepted as they are.
    static func exportMode(_ mode: String) -> String {
        let m = mode.trimmed.uppercased()
        return ["CWU", "CWL", "CWR", "CW-R"].contains(m) ? "CW" : m
    }

    /// HHmm or HHmmss, zero-filled on the left: "945" is 09:45.
    private static func exportTime(_ time: String) -> String {
        let t = time.replacingOccurrences(of: ":", with: "")
        let width = t.count <= 4 ? 4 : 6
        return String((String(repeating: "0", count: max(0, width - t.count)) + t).prefix(6))
    }

    // MARK: Numbers

    private static func number(_ s: String) -> Double? { Double(s).flatMap { $0.isFinite ? $0 : nil } }

    private static func wholeNumber(_ s: String) -> Int? {
        number(s).flatMap { abs($0) < 1e9 ? Int($0) : nil }
    }

    private static func mhzToKhz(_ s: String) -> Double? {
        number(s).flatMap { SafeFrequency.khz(mhz: $0) == nil ? nil : FrequencyRepair.repaired($0) }
    }

    private static func khzToMhz(_ khz: Double) -> String? {
        SafeFrequency.khz(khz).map { String(format: "%.7f", $0 / 1000) }
    }

    /// Plain degrees, or ADIF's own "N041 42.000".
    private static func degrees(_ s: String, limit: Double) -> Double? {
        if let d = number(s) { return abs(d) <= limit ? d : nil }
        let parts = s.dropFirst().split(separator: " ")
        guard let side = s.first?.uppercased(), "NSEW".contains(side), parts.count == 2,
              let whole = number(String(parts[0])), let minutes = number(String(parts[1])),
              whole >= 0, (0..<60).contains(minutes) else { return nil }
        let d = whole + minutes / 60
        return d <= limit ? ("SW".contains(side) ? -d : d) : nil
    }
}
