import Foundation

/// A decode as the logger shows it.
struct WsjtxHeard: Equatable, Sendable, Identifiable {
    var id = 0
    /// 1 or 2.
    var source = 1
    var callsign: String
    var dxCall: String?
    var grid: String?
    /// "CQ" or "CQ POTA"; nil when it was not a CQ.
    var cq: String?
    var mode: String?
    /// Nil until the program has said where its dial is.
    var frequencyHz: Int64?
    var band: String?
    var country: String?
    var continent: String?
    var cqZone: Int?
    var verdict = WorkedVerdict()
    var heardAt: Date
    var decode: WsjtxDecode

    var isCq: Bool { cq != nil }
}

/// A rule that matched a decode.
struct DecodeAlert: Equatable, Sendable, Identifiable {
    var id: Int { heard.id }
    var need: String
    var heard: WsjtxHeard

    /// "New grid: K1ABC · FN42 · United States · 20m"
    var text: String {
        "\(need): " + [heard.callsign, heard.grid, heard.country, heard.band].compactMap(\.self).joined(separator: " · ")
    }
    var speech: String { "\(need). \(spelledCallsign(heard.callsign))." }
}

/// Picks the rule a decode sets off, and holds back a repeat of the same rule and call.
struct DecodeAlerts {
    typealias Rule = LoggerSettings.DecodeAlerts.Rule
    private(set) var fired: [String: Date] = [:]
    /// Calls come from the air and the network, so there is no end to them.
    static let limit = 2000

    /// The first rule that matches decides, even when it is still cooling down.
    mutating func alert(for heard: WsjtxHeard, settings: LoggerSettings.DecodeAlerts, now: Date) -> (alert: DecodeAlert, rule: Rule)? {
        guard settings.enabled, let (rule, need) = settings.rules.lazy.compactMap({ r in r.need(for: heard).map { (r, $0) } }).first else { return nil }
        let key = "\(rule.id):\(heard.callsign)"
        if let last = fired[key], now.timeIntervalSince(last) < Double(rule.cooldownMinutes) * 60 { return nil }
        if fired.count >= Self.limit {
            let longest = Double(settings.rules.map(\.cooldownMinutes).max() ?? 0) * 60
            fired = fired.filter { now.timeIntervalSince($0.value) < longest }
            if fired.count >= Self.limit, let oldest = fired.min(by: { $0.value < $1.value })?.key { fired[oldest] = nil }
        }
        fired[key] = now
        return (DecodeAlert(need: need, heard: heard), rule)
    }
}

extension LoggerSettings.DecodeAlerts.Rule {
    /// The need this rule found, or nil: off, nothing it asks for, or outside one of its lists.
    func need(for h: WsjtxHeard) -> String? {
        guard enabled else { return nil }
        let need: String? = if newDxcc, h.verdict.entity == .newDxcc { "New DXCC" }
            else if newBand, h.verdict.entity == .newBand { "New band" }
            else if newZone, h.verdict.zone != nil { "New zone" }
            else if newGrid, h.verdict.grid != nil { "New grid" }
            else { nil }
        guard let need else { return nil }
        func passes(_ wanted: [String], _ value: String?) -> Bool { wanted.isEmpty || wanted.contains { $0.equalsIgnoringCase(value) } }
        let base = CallsignHelper.baseCall(h.callsign), grid = h.grid?.uppercased() ?? ""
        guard passes(continents, h.continent), passes(dxccEntities, h.country), passes(bands, h.band), passes(modes, h.mode),
              callAreas.isEmpty || UsCallArea.of(h.callsign).map(callAreas.contains) == true,
              prefixes.isEmpty || prefixes.contains(where: { base.hasPrefix($0.uppercased()) }),
              gridFields.isEmpty || gridFields.contains(where: { grid.hasPrefix($0.uppercased()) }) else { return nil }
        return need
    }
}

/// The US call district, 0 to 9. "W1ABC/6" operates from the sixth.
enum UsCallArea {
    static func of(_ callsign: String) -> Int? {
        let base = CallsignHelper.baseCall(callsign)
        // AA to AL, K, N and W are American; AM to AZ are not.
        guard let first = base.first, "AKNW".contains(first), first != "A" || ("A"..."L").contains(base.dropFirst().first ?? "Z") else { return nil }
        let moved = callsign.split(separator: "/").first { $0.count == 1 && $0.first!.isASCIIDigit }
        return (moved?.first ?? base.first(where: \.isASCIIDigit))?.wholeNumberValue
    }
}
