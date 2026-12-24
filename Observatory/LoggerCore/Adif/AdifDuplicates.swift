import Foundation

/// Folds the copies of one contact into a single record.
///
/// Logbook exports, QRZ's in particular, often hold a contact twice: as it was logged ("SSB", or
/// "MFSK" with a submode) and as a LoTW sync added it ("PH", "DATA"), with the confirmation on only
/// one of them. The copy with the most specific mode is kept; it takes every confirmation, and any
/// detail it lacks, from the others. Nothing it already has is overwritten.
enum AdifDuplicates {
    /// Names for a group of modes, or for no mode at all.
    private static let vagueModes: Set<String> = ["DATA", "PH", "PHONE", "IMAGE", "DIGI", "29"]

    private static func modeDetail(_ q: Qso) -> Int {
        let mode = q.mode.trimmed.uppercased()
        if mode.isEmpty || vagueModes.contains(mode) { return 0 }
        return q.adifExtra.trimmed("SUBMODE") == nil ? 1 : 2
    }

    /// The contacts in their first order, grouped by `QsoIdentity`.
    static func groups(_ qsos: [Qso]) -> [[Qso]] {
        var places: [String: Int] = [:], groups: [[Qso]] = []
        for q in qsos {
            let key = QsoIdentity.key(q)
            if let i = places[key] {
                groups[i].append(q)
            } else {
                places[key] = groups.count
                groups.append([q])
            }
        }
        return groups
    }

    /// Which copy to keep: the most specific mode, the earliest on a tie.
    static func keeper(_ copies: [Qso]) -> Int {
        copies.indices.max { (modeDetail(copies[$0]), $1) < (modeDetail(copies[$1]), $0) } ?? 0
    }

    static func merged(_ copies: [Qso]) -> Qso {
        let k = keeper(copies)
        var kept = copies[k]
        for (i, other) in copies.enumerated() where i != k { merge(other, into: &kept) }
        return kept
    }

    static func merge(_ other: Qso, into q: inout Qso) {
        fill(&q.name, other.name)
        fill(&q.grid, other.grid)
        fill(&q.country, other.country)
        fill(&q.dxcc, other.dxcc)
        fill(&q.continent, other.continent)
        fill(&q.frequency, other.frequency)
        fill(&q.rstSent, other.rstSent)
        fill(&q.rstRcvd, other.rstRcvd)
        fill(&q.timeOff, other.timeOff)
        fill(&q.comment, other.comment)
        fill(&q.notes, other.notes)
        fill(&q.radioSource, other.radioSource)
        fill(&q.contest, other.contest)
        if let s = other.station {
            var k = q.station ?? StationInfo()
            fill(&k.name, s.name)
            fill(&k.qth, s.qth)
            fill(&k.grid, s.grid)
            fill(&k.country, s.country)
            fill(&k.dxcc, s.dxcc)
            fill(&k.cqZone, s.cqZone)
            fill(&k.ituZone, s.ituZone)
            fill(&k.state, s.state)
            fill(&k.county, s.county)
            fill(&k.continent, s.continent)
            fill(&k.latitude, s.latitude)
            fill(&k.longitude, s.longitude)
            q.station = k
        }
        // A submode describes the other copy's mode, not this one's.
        for f in other.adifExtra where !f.name.equalsIgnoringCase("SUBMODE") && q.adifExtra[f.name] == nil {
            q.adifExtra[f.name] = f.value
        }

        // If any copy is on QRZ, the contact is.
        if q.qrzSyncStatus == .notSynced, other.qrzSyncStatus != .notSynced {
            (q.qrzSyncStatus, q.qrzLogId, q.qrzSyncedAt) = (other.qrzSyncStatus, other.qrzLogId, other.qrzSyncedAt)
        }
        if q.lotwSyncStatus == .notSynced, other.lotwSyncStatus != .notSynced {
            (q.lotwSyncStatus, q.lotwSyncedAt) = (other.lotwSyncStatus, other.lotwSyncedAt)
        }
        for service in QslService.allCases where q.qslSync?[service]?.status != .synced {
            guard let theirs = other.qslSync?[service], theirs.status == .synced || q.qslSync?[service] == nil else { continue }
            var ledger = q.qslSync ?? QslSyncLedger()
            ledger[service] = theirs
            q.qslSync = ledger
        }
        if let theirs = other.qsl { q.qsl = merged(q.qsl ?? QslStatus(), theirs) }
    }

    private static func fill<T>(_ value: inout T?, _ other: T?) { if value == nil { value = other } }

    private static func merged(_ a: QslStatus, _ b: QslStatus) -> QslStatus {
        var k = a
        (k.sent, k.sentDate) = flag(a.sent, a.sentDate, b.sent, b.sentDate)
        (k.rcvd, k.rcvdDate) = flag(a.rcvd, a.rcvdDate, b.rcvd, b.rcvdDate)
        if let theirs = b.lotw {
            let own = a.lotw ?? .init()
            var l = QslStatus.Lotw()
            (l.sent, l.sentDate) = flag(own.sent, own.sentDate, theirs.sent, theirs.sentDate)
            (l.rcvd, l.rcvdDate) = flag(own.rcvd, own.rcvdDate, theirs.rcvd, theirs.rcvdDate)
            k.lotw = l
        }
        func channel(_ own: QslStatus.Channel?, _ theirs: QslStatus.Channel?) -> QslStatus.Channel? {
            guard let theirs else { return own }
            return .init(sent: flag(own?.sent, nil, theirs.sent, nil).0, rcvd: flag(own?.rcvd, nil, theirs.rcvd, nil).0)
        }
        k.eqsl = channel(a.eqsl, b.eqsl)
        k.qrz = channel(a.qrz, b.qrz)
        return k
    }

    /// "Y" beats anything else and brings its date; otherwise what is there stays, or a blank is filled.
    private static func flag(_ a: String?, _ aDate: Date?, _ b: String?, _ bDate: Date?) -> (String?, Date?) {
        if ConfirmationPolicy.received(a) { return (a, aDate ?? bDate) }
        if ConfirmationPolicy.received(b) { return (b, bDate ?? aDate) }
        return (a ?? b, aDate ?? bDate)
    }
}
