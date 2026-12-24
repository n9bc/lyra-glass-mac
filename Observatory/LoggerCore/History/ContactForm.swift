import Foundation

struct ContactEditProblem: Error, Equatable, LocalizedError {
    var text: String
    var errorDescription: String? { text }
}

/// The edit card's fields for one contact.
struct ContactForm: Equatable, Sendable {
    var callsign, band, mode, mhz, rstSent, rstRcvd: String
    var name, qth, grid, country, state, county, comment: String
    var date: Date
    var lotwRcvd, eqslRcvd, qrzRcvd, cardRcvd, cardSent: Bool

    init(_ q: Qso) {
        callsign = q.callsign
        band = LogFieldOptions.choices(LogFieldOptions.bands, stored: q.band).value
        mode = LogFieldOptions.choices(LogFieldOptions.modes, stored: q.mode).value
        mhz = LogFrequency.text(khz: q.frequency)
        rstSent = q.rstSent ?? ""
        rstRcvd = q.rstRcvd ?? ""
        name = q.displayName ?? ""
        qth = q.station?.qth ?? ""
        grid = q.displayGrid ?? ""
        country = q.displayCountry ?? ""
        state = q.station?.state ?? ""
        county = q.station?.county ?? ""
        comment = q.comment ?? ""
        date = q.qsoDate
        lotwRcvd = ConfirmationPolicy.lotw(q)
        eqslRcvd = ConfirmationPolicy.received(q.qsl?.eqsl?.rcvd)
        qrzRcvd = ConfirmationPolicy.received(q.qsl?.qrz?.rcvd)
        cardRcvd = ConfirmationPolicy.card(q)
        cardSent = ConfirmationPolicy.received(q.qsl?.sent)
    }

    /// Only what the operator changed since `original`, so a confirmation or an upload that
    /// arrived while the card was open is not undone. An empty frequency leaves the stored one.
    func edit(from original: ContactForm) throws -> QsoEdit {
        func changed<T: Equatable>(_ field: KeyPath<ContactForm, T>) -> T? {
            self[keyPath: field] == original[keyPath: field] ? nil : self[keyPath: field]
        }
        var e = QsoEdit()
        if let call = changed(\.callsign) {
            guard let call = call.nonBlank else { throw ContactEditProblem(text: "A contact needs a callsign") }
            e.callsign = call
        }
        e.date = changed(\.date)
        e.band = changed(\.band)
        e.mode = changed(\.mode)
        // Band and frequency are checked together, whichever of them changed.
        if mhz.nonBlank != nil, mhz != original.mhz || band != original.band {
            let khz = try LogFrequency.fill(mhz, band: band)
            if mhz != original.mhz { e.frequencyKhz = khz }
        }
        e.rstSent = changed(\.rstSent)
        e.rstRcvd = changed(\.rstRcvd)
        e.name = changed(\.name)
        e.qth = changed(\.qth)
        e.grid = changed(\.grid)
        e.country = changed(\.country)
        e.state = changed(\.state)
        e.county = changed(\.county)
        e.comment = changed(\.comment)
        e.lotwRcvd = changed(\.lotwRcvd)
        e.eqslRcvd = changed(\.eqslRcvd)
        e.qrzRcvd = changed(\.qrzRcvd)
        e.cardRcvd = changed(\.cardRcvd)
        e.cardSent = changed(\.cardSent)
        return e
    }

    /// The field a list column edits in place; nil for a column that is not edited there.
    static func field(_ column: LogColumn) -> WritableKeyPath<ContactForm, String>? {
        switch column {
        case .call: \.callsign
        case .frequency: \.mhz
        case .sent: \.rstSent
        case .received: \.rstRcvd
        case .grid: \.grid
        case .name: \.name
        case .country: \.country
        case .remarks: \.comment
        default: nil
        }
    }
}
