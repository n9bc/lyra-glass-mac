import Foundation

/// What makes two records the same contact: callsign, the UTC minute it started, and band. Every
/// path that adds or matches contacts uses this one rule.
///
/// The minute comes from the instant, never from the TimeOn text, which senders spell differently
/// ("2330", "233000"). Mode is not part of it: two programs export one contact as "DATA" and
/// "MFSK". Band is: one station worked on two bands in a minute is two contacts.
enum QsoIdentity {
    static func key(callsign: String, qsoDate: Date, band: String?) -> String {
        "\(callsign.trimmed.uppercased())|\(UtcTime.minuteKey(UtcTime.stored(qsoDate)))|\(AdifFieldNormalizer.canonicalBandKey(band))"
    }
    static func key(_ q: Qso) -> String { key(callsign: q.callsign, qsoDate: q.qsoDate, band: q.band) }
}

/// Whether a QSO belongs to the operator's personal identity: it may go to their own QRZ, LoTW,
/// eQSL and Club Log accounts, and it counts for their awards and worked-before.
enum QsoOwnership {
    /// Personal when it carries no contest operating call, or that call is the station's own.
    static func isPersonal(_ q: Qso, myCall: String?) -> Bool {
        guard let call = q.contest?.stationCallsign?.nonBlank else { return true }
        return call.equalsIgnoringCase(myCall?.nonBlank)
    }
}

enum ConfirmationSource: String, Sendable { case lotw, eqsl, qrz, card }

enum ConfirmationRule: String, Sendable, CaseIterable {
    /// Anyone confirmed it: LoTW, card, eQSL or QRZ.
    case any
    /// What ARRL awards accept: LoTW or a card.
    case awardRules
}

/// The one place that decides whether a QSO is confirmed.
enum ConfirmationPolicy {
    static func any(_ q: Qso) -> Bool {
        lotwOrCard(q) || received(q.qsl?.eqsl?.rcvd) || received(q.qsl?.qrz?.rcvd)
    }
    static func awardRules(_ q: Qso) -> Bool { lotwOrCard(q) }
    static func isConfirmed(_ q: Qso, by rule: ConfirmationRule) -> Bool {
        rule == .awardRules ? awardRules(q) : any(q)
    }
    static func lotw(_ q: Qso) -> Bool { received(q.qsl?.lotw?.rcvd) }
    static func card(_ q: Qso) -> Bool { received(q.qsl?.rcvd) }

    /// Stamps a confirmation; false when that channel had already confirmed the QSO. A nil
    /// `rcvdDate` means now. These are the only fields a confirmation merge may touch.
    static func record(_ q: inout Qso, source: ConfirmationSource, rcvdDate: Date?, now: Date = Date()) -> Bool {
        var qsl = q.qsl ?? QslStatus()
        defer { q.qsl = qsl }
        switch source {
        case .lotw:
            var l = qsl.lotw ?? .init()
            defer { qsl.lotw = l }
            guard !received(l.rcvd) else { return false }
            l.rcvd = "Y"
            l.rcvdDate = rcvdDate ?? now
            q.lotwSyncStatus = .synced
        case .eqsl:
            guard !received(qsl.eqsl?.rcvd) else { return false }
            qsl.eqsl = .init(sent: qsl.eqsl?.sent, rcvd: "Y")
        case .qrz:
            guard !received(qsl.qrz?.rcvd) else { return false }
            qsl.qrz = .init(sent: qsl.qrz?.sent, rcvd: "Y")
        case .card:
            guard !received(qsl.rcvd) else { return false }
            qsl.rcvd = "Y"
            qsl.rcvdDate = rcvdDate ?? now
        }
        return true
    }

    /// ADIF's V is a confirmation that has also been credited to an award.
    static func received(_ flag: String?) -> Bool { "Y".equalsIgnoringCase(flag) || "V".equalsIgnoringCase(flag) }
    private static func lotwOrCard(_ q: Qso) -> Bool { lotw(q) || card(q) }
}
