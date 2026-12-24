import Foundation

/// Writes a session's log as Cabrillo 3.0, the format contest sponsors take.
enum ContestCabrillo {
    /// `operators` are the calls of the people at the key; blank means the station's own.
    static func log(_ definition: ContestDefinition, session: ContestSession, contacts: [Qso], callsign: String,
                    operators: String? = nil, grid: String? = nil) -> String {
        let me = session.myExchange, call = callsign.uppercased()
        var lines = [
            "START-OF-LOG: 3.0",
            "CONTEST: \(definition.cabrilloName)",
            "CALLSIGN: \(call)",
            "CATEGORY-OPERATOR: SINGLE-OP",
            "CATEGORY-BAND: ALL",
            "CATEGORY-MODE: \(categoryMode(definition))",
            "CATEGORY-POWER: \(categoryPower(me.power))",
            "CLAIMED-SCORE: \(ContestTally(definition, me: me, log: contacts).totals.score)",
            "OPERATORS: \(operators?.nonBlank?.uppercased() ?? call)",
        ]
        if let grid = grid?.nonBlank { lines.append("GRID-LOCATOR: \(grid.uppercased())") }
        lines.append("CREATED-BY: Lyra Mac Edition")

        let sent = definition.sentFields(as: session.role)
        let rcvd = definition.roles?[session.role]?.rcvdExchange ?? definition.rcvdExchange
        for q in contacts {
            let role = ContestTally.role(in: definition, worked: q)
            let columns = [["QSO:", frequency(q), mode(q.mode), UtcTime.isoDay(q.qsoDate), UtcTime.hhmm(q.qsoDate), pad(call, 13)],
                           sent.map { pad(self.sent($0, me: me, q), 6) },
                           [pad(q.callsign.uppercased(), 13)],
                           rcvd.filter { $0.applies(to: role) }.map { pad(received($0, q), 6) }]
            var line = columns.joined().joined(separator: " ")
            while line.last == " " { line.removeLast() }
            lines.append(line)
        }
        lines.append("END-OF-LOG:")
        return lines.joined(separator: "\n") + "\n"
    }

    static func sent(_ f: ContestField, me: ContestMyExchange, _ q: Qso) -> String {
        switch f.type {
        case .rst: q.rstSent ?? SignalReport.standard(mode: q.mode)
        case .serial: q.contest?.serialSent ?? ""
        case .power: sentPower(me.power)
        default: me[f]
        }
    }

    /// The exchange carries watts, not the power class.
    static func sentPower(_ power: String?) -> String {
        switch power?.nonBlank?.uppercased() {
        case nil: ""
        case "QRP": "5"
        case "LOW": "100"
        case "HIGH": "KW"
        case let watts?: watts
        }
    }

    private static func received(_ f: ContestField, _ q: Qso) -> String {
        let c = q.contest
        let typed: String? = switch f.type {
        case .rst: q.rstRcvd ?? SignalReport.standard(mode: q.mode)
        case .serial: c?.serialRcvd
        case .zone: c?.rcvdZone
        case .state: c?.rcvdState
        case .section: c?.rcvdSection
        case .name: c?.rcvdName
        case .grid: c?.rcvdGrid
        case .power: c?.rcvdPower
        case .text, .check, .precedence: nil
        }
        return typed ?? c?.rcvdFields?[f.key] ?? ""
    }

    /// QRP, LOW and HIGH are all the header takes, so a power in watts becomes its class.
    private static func categoryPower(_ power: String?) -> String {
        guard let p = power?.nonBlank?.uppercased() else { return "HIGH" }
        if ["QRP", "LOW", "HIGH"].contains(p) { return p }
        let digits = p.hasSuffix("W") ? String(p.dropLast()) : p
        guard let watts = Int(digits) else { return "HIGH" }
        return watts <= 5 ? "QRP" : watts <= 100 ? "LOW" : "HIGH"
    }

    private static func categoryMode(_ d: ContestDefinition) -> String {
        guard d.modes.count == 1 else { return "MIXED" }
        return switch mode(d.modes[0]) {
        case "CW": "CW"
        case "PH": "SSB"
        case "RY": "RTTY"
        default: "MIXED"
        }
    }

    private static func mode(_ mode: String) -> String {
        let m = mode.uppercased()
        if m.hasPrefix("CW") { return "CW" }
        return switch m {
        case "SSB", "USB", "LSB", "PH", "AM": "PH"
        case "RTTY", "RY": "RY"
        case "FM", "NFM": "FM"
        default: "DG"
        }
    }

    /// Stands in for a contact without a frequency. Cabrillo names 222 and 432 MHz by the band.
    private static let bandKhz = [
        "160m": 1830, "80m": 3530, "40m": 7030, "30m": 10120, "20m": 14030, "17m": 18080, "15m": 21030, "12m": 24900,
        "10m": 28030, "6m": 50100, "2m": 144100, "1.25m": 222, "70cm": 432,
    ]

    private static func frequency(_ q: Qso) -> String {
        if let khz = q.frequency.flatMap(SafeFrequency.khz(_:)) { return String(Int(khz.rounded())) }
        return String(bandKhz[q.band.lowercased()] ?? 0)
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
    }
}
