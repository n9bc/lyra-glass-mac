import Foundation

/// A contact as the operator enters it, before it becomes a `Qso`.
struct QsoDraft: Equatable, Sendable {
    var callsign: String
    var date: Date
    var band = ""
    var mode = ""
    /// ADIF SUBMODE, such as the sideband.
    var submode: String?
    var frequencyKhz: Double?
    var rstSent: String?
    var rstRcvd: String?
    var name: String?
    var qth: String?
    var state: String?
    var county: String?
    var grid: String?
    var country: String?
    var dxcc: Int?
    var continent: String?
    var cqZone: Int?
    var ituZone: Int?
    var latitude: Double?
    var longitude: Double?
    /// Free text naming a contest or event.
    var contest: String?
    var comment: String?
    var notes: String?
    /// The park the operator is activating, and the one worked.
    var myPark: String?
    var park: String?
    var satellite: Satellite?

    /// The nominal transponder frequencies, not the Doppler-corrected ones.
    struct Satellite: Equatable, Sendable {
        var name: String?
        var uplinkMhz: Double?
        var downlinkMhz: Double?
        var upMode: String?
        var downMode: String?
    }

    init(callsign: String, date: Date, band: String = "", mode: String = "") {
        self.callsign = callsign
        self.date = date
        self.band = band
        self.mode = mode
    }

    /// The contact to store. Country, grid and name go on the station and on the QSO: statistics
    /// and lists read the QSO's own first.
    func qso() -> Qso {
        var q = Qso(callsign: callsign.trimmed.uppercased(), qsoDate: UtcTime.stored(date), timeOn: UtcTime.hhmmss(date),
                    band: band, mode: mode)
        q.radioSource = "Lyra"
        q.frequency = frequencyKhz
        q.rstSent = rstSent?.nonBlank
        q.rstRcvd = rstRcvd?.nonBlank
        q.comment = comment?.nonBlank
        q.notes = notes?.nonBlank
        q.name = name?.nonBlank
        q.grid = grid?.nonBlank
        q.country = country?.nonBlank
        q.dxcc = dxcc
        q.continent = continent?.nonBlank
        q.station = StationInfo(
            name: q.name, qth: qth?.nonBlank, grid: q.grid, country: q.country, dxcc: dxcc, cqZone: cqZone, ituZone: ituZone,
            state: state?.nonBlank, county: CountyName.split(county).county.nonBlank, continent: q.continent,
            latitude: latitude, longitude: longitude)
        if let contest = contest?.nonBlank { q.contest = ContestInfo(contestId: contest) }
        if let submode = submode?.nonBlank { q.adifExtra["SUBMODE"] = submode }
        if let myPark = myPark?.nonBlank { q.adifExtra["MY_POTA_REF"] = myPark.uppercased() }
        if let park = park?.nonBlank { q.adifExtra["POTA_REF"] = park.uppercased() }
        if let satellite { satellite.apply(to: &q) }
        return q
    }
}

private extension QsoDraft.Satellite {
    /// The uplink is what was transmitted, so it is the QSO's own frequency and mode. The
    /// satellite and the downlink go in the ADIF fields LoTW gives satellite credit for.
    func apply(to q: inout Qso) {
        q.adifExtra["PROP_MODE"] = "SAT"
        if let name = name?.nonBlank { q.adifExtra["SAT_NAME"] = name.uppercased() }
        if let uplinkMhz {
            q.frequency = LogFrequency.khz(mhz: uplinkMhz)
            if q.band.isEmpty { q.band = BandHelper.band(mhz: uplinkMhz) }
        }
        if let upMode = upMode?.nonBlank {
            let m = RadioModeMap.logMode(rig: upMode)
            q.mode = m.mode
            q.adifExtra["SUBMODE"] = m.submode
        }
        if let downlinkMhz { q.adifExtra["FREQ_RX"] = String(format: "%.6f", downlinkMhz) }
        if let downMode = downMode?.nonBlank { q.adifExtra["DOWN_MODE"] = downMode }
    }
}

/// Changes to a stored contact. Nil means "not edited"; a blank text clears the field.
struct QsoEdit: Equatable, Sendable {
    var callsign: String?
    var date: Date?
    var band: String?
    var mode: String?
    var frequencyKhz: Double?
    var rstSent: String?
    var rstRcvd: String?
    var name: String?
    var qth: String?
    var grid: String?
    var country: String?
    var state: String?
    var county: String?
    var comment: String?
    var lotwRcvd: Bool?
    var eqslRcvd: Bool?
    var qrzRcvd: Bool?
    var cardRcvd: Bool?
    var cardSent: Bool?

    /// Applies the edit. True when it changed something QRZ holds, so the contact must go up
    /// again; marking a confirmation does not count.
    func apply(to q: inout Qso, now: Date) -> Bool {
        let before = Uploaded(q)
        if let callsign = callsign?.nonBlank { q.callsign = callsign.uppercased() }
        if let date {
            q.qsoDate = UtcTime.stored(date)
            q.timeOn = UtcTime.hhmmss(date)
        }
        if let band { q.band = band }
        if let mode, mode != q.mode {
            q.mode = mode
            // A submode belongs to the mode it came with.
            q.adifExtra["SUBMODE"] = nil
        }
        if let frequencyKhz { q.frequency = frequencyKhz }
        if let rstSent { q.rstSent = rstSent.nonBlank }
        if let rstRcvd { q.rstRcvd = rstRcvd.nonBlank }
        if let comment { q.comment = comment.nonBlank }
        var s = q.station ?? StationInfo()
        // These live both on the QSO and on its station. Writing one would leave the other to
        // show the old value.
        if let name { (q.name, s.name) = (name.nonBlank, name.nonBlank) }
        if let grid { (q.grid, s.grid) = (grid.nonBlank, grid.nonBlank) }
        if let country { (q.country, s.country) = (country.nonBlank, country.nonBlank) }
        if let qth { s.qth = qth.nonBlank }
        if let state { s.state = state.nonBlank }
        if let county { s.county = CountyName.split(county).county.nonBlank }
        if q.station != nil || s != StationInfo() { q.station = s }
        let uploadedChanged = Uploaded(q) != before

        mark(lotwRcvd, on: &q, flag: \.lotwOrNew.rcvd, date: \.lotwOrNew.rcvdDate, now: now)
        mark(eqslRcvd, on: &q, flag: \.eqslOrNew.rcvd, date: nil, now: now)
        mark(cardRcvd, on: &q, flag: \.rcvd, date: \.rcvdDate, now: now)
        mark(cardSent, on: &q, flag: \.sent, date: \.sentDate, now: now)
        if mark(qrzRcvd, on: &q, flag: \.qrzOrNew.rcvd, date: nil, now: now) {
            // QRZ writes its confirmation as this ADIF field; keep the two in step.
            q.adifExtra["APP_QRZLOG_STATUS"] = qrzRcvd == true ? "C" : nil
        }
        return uploadedChanged
    }

    /// Turns a flag on or off. One that already says so is left alone, so a stored "N" survives,
    /// and a date is stamped only when the "Y" is new.
    @discardableResult private func mark(
        _ wanted: Bool?, on q: inout Qso, flag: WritableKeyPath<QslStatus, String?>,
        date: WritableKeyPath<QslStatus, Date?>?, now: Date
    ) -> Bool {
        var qsl = q.qsl ?? QslStatus()
        guard let wanted, wanted != ConfirmationPolicy.received(qsl[keyPath: flag]) else { return false }
        qsl[keyPath: flag] = wanted ? "Y" : nil
        if let date { qsl[keyPath: date] = wanted ? qsl[keyPath: date] ?? now : nil }
        q.qsl = qsl
        return true
    }

    /// The fields QRZ holds.
    private struct Uploaded: Equatable {
        var texts: [String?]
        var date: Date
        var frequency: Double?
        init(_ q: Qso) {
            texts = [q.callsign, q.band, q.mode, q.rstSent, q.rstRcvd, q.comment, q.displayName, q.displayGrid,
                     q.displayCountry, q.station?.qth, q.station?.state, q.station?.county]
            date = q.qsoDate
            frequency = q.frequency
        }
    }
}

private extension QslStatus {
    var lotwOrNew: Lotw { get { lotw ?? .init() } set { lotw = newValue } }
    var eqslOrNew: Channel { get { eqsl ?? .init() } set { eqsl = newValue } }
    var qrzOrNew: Channel { get { qrz ?? .init() } set { qrz = newValue } }
}
