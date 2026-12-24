import Foundation

/// Marks contacts confirmed from a service's report. Never adds a contact, and touches nothing on
/// one but its confirmation.
enum ConfirmationMerge {
    struct Report: Equatable, Sendable {
        var records = 0
        var matched = 0
        /// Confirmed now for the first time.
        var updated = 0
        var already = 0
        /// Contacts the report has and the log does not.
        var unmatched = 0
    }

    /// Services state a contact's time their own way, and some only its day.
    private static let window: TimeInterval = 26 * 3600

    static func run(_ data: Data, source: ConfirmationSource, into store: QsoStore) async throws -> Report {
        let index = Index(try await store.all())
        var report = Report(), confirmed: [String: Date?] = [:], ids: [String] = []
        for record in AdifParser(data) {
            try Task.checkCancellation()
            report.records += 1
            var ignored: [AdifFieldIssue] = []
            guard record["BAND"] != nil || record["FREQ"] != nil, record["MODE"] != nil,
                  let q = try? AdifMapper.qso(from: record, issues: &ignored) else {
                report.unmatched += 1
                continue
            }
            // QRZ's export has unconfirmed contacts too; the other services report only confirmed ones.
            if source == .qrz, !ConfirmationPolicy.received(q.qsl?.qrz?.rcvd) { continue }
            guard var target = index.match(q) else {
                report.unmatched += 1
                continue
            }
            report.matched += 1
            let date: Date? = switch source {
            case .lotw: q.qsl?.lotw?.rcvdDate ?? q.qsl?.rcvdDate
            case .card: q.qsl?.rcvdDate
            default: nil
            }
            if confirmed[target.id] == nil, ConfirmationPolicy.record(&target, source: source, rcvdDate: date) {
                confirmed[target.id] = .some(date)
                ids.append(target.id)
            } else {
                report.already += 1
            }
        }
        // Stamped onto each contact as it is now, so an edit made meanwhile survives.
        report.updated = try await store.applyConfirmations(source, ids.map { QsoConfirmation(id: $0, rcvdDate: confirmed[$0] ?? nil) })
        return report
    }

    /// The log by call and band, then by mode: the exact one first, then its ADIF family. LoTW
    /// reports an MSK144 contact as MODE MFSK.
    struct Index {
        private var exact: [String: [Qso]] = [:], family: [String: [Qso]] = [:]

        init(_ qsos: [Qso]) {
            for q in qsos where !q.callsign.isEmpty && !q.band.isEmpty && !q.mode.isEmpty {
                exact[Self.key(q, Self.plain(q.mode)), default: []].append(q)
                family[Self.key(q, Self.parent(q.mode)), default: []].append(q)
            }
        }

        func match(_ r: Qso) -> Qso? {
            let submode = r.adifExtra.trimmed("SUBMODE")
            if let submode, let q = nearest(exact[Self.key(r, Self.plain(submode))], to: r) { return q }
            if let q = nearest(exact[Self.key(r, Self.plain(r.mode))], to: r) { return q }
            var candidates = family[Self.key(r, Self.parent(r.mode))]
            // A known submode names the contact's mode, so a sibling mode is another contact.
            if let submode, let parent = Self.families[Self.plain(submode)] {
                candidates = candidates?.filter { [Self.plain(submode), parent].contains(Self.plain($0.mode)) }
            }
            return nearest(candidates, to: r)
        }

        private func nearest(_ qsos: [Qso]?, to r: Qso) -> Qso? {
            func gap(_ q: Qso) -> TimeInterval { abs(q.qsoDate.timeIntervalSince(r.qsoDate)) }
            guard let q = qsos?.min(by: { gap($0) < gap($1) }), gap(q) <= ConfirmationMerge.window else { return nil }
            return q
        }

        private static func key(_ q: Qso, _ mode: String) -> String {
            "\(q.callsign.uppercased())|\(AdifFieldNormalizer.canonicalBandKey(q.band))|\(mode)"
        }
        private static func plain(_ mode: String) -> String {
            switch mode.trimmed.uppercased() {
            case "USB", "LSB": "SSB"
            case "CWU", "CWL", "CWR", "CW-R": "CW"
            case "PSK31", "PSK63", "PSK125": "PSK"
            case let m: m
            }
        }
        private static func parent(_ mode: String) -> String { families[plain(mode)] ?? plain(mode) }
        private static let families = [
            "FT4": "MFSK", "MSK144": "MFSK", "JS8": "MFSK", "FST4": "MFSK", "Q65": "MFSK",
            "JT65A": "JT65", "JT65B": "JT65", "JT65C": "JT65",
        ]
    }
}
