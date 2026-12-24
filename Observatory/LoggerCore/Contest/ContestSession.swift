import Foundation

/// One running of a contest, kept beside the log. Its contacts carry the session's id.
struct ContestSession: Codable, Equatable, Sendable, Identifiable {
    var id = UUID().uuidString
    var definitionId = ""
    /// "CQ WW DX CW 2026"
    var label = ""
    /// The call used on the air. A session keeps it for life: another call is another session.
    var callsign = ""
    var myExchange = ContestMyExchange()
    /// The operator's side, worked out when the session starts or their exchange changes.
    var role = ContestRole.all
    var startedAt = Date(timeIntervalSince1970: 0)
    var endedAt: Date?
    var active = false
    var nextSerial = 1
    /// By band, "20m".
    var nextSerialPerBand: [String: Int] = [:]

    // MARK: Serials

    /// The number the next contact gets; 0 when the contest has none.
    func peekSerial(_ mode: ContestSerialMode, band: String) -> Int {
        switch mode {
        case .none: 0
        case .allBand: nextSerial
        case .perBand: nextSerialPerBand[band] ?? 1
        }
    }

    mutating func takeSerial(_ mode: ContestSerialMode, band: String) -> Int {
        let n = peekSerial(mode, band: band)
        switch mode {
        case .none: break
        case .allBand: nextSerial = n + 1
        case .perBand: nextSerialPerBand[band] = n + 1
        }
        return n
    }

    static func serialText(_ n: Int) -> String { n < 1000 ? String(String(n + 1000).dropFirst()) : String(n) }

    /// Idle for longer than any contest lasts. The operator is asked before such a session goes on,
    /// so last year's calls do not reappear by themselves.
    static let staleAfter: TimeInterval = 72 * 3600

    /// A contact dated later than now, by a clock that was ahead or a correction, does not count. A time is kept to
    /// the millisecond, which can round it to just after now.
    static func isStale(startedAt: Date, contacts: [Date], now: Date, after limit: TimeInterval = staleAfter) -> Bool {
        now.timeIntervalSince(contacts.filter { $0 < now + 1 }.max() ?? startedAt) > limit
    }
}

/// What the operator sends, and where they are for scoring.
struct ContestMyExchange: Codable, Equatable, Sendable {
    var dxcc: Int?
    var country: String?
    var continent: String?
    var cqZone: Int?
    var ituZone: Int?
    var state: String?
    var county: String?
    var section: String?
    var grid: String?
    var name: String?
    /// "QRP", "LOW" or "HIGH", or the power itself where the exchange sends it.
    var power: String?
    /// The Field Day class, "1E".
    var `class`: String?
    /// Every other sent field, by its key.
    var sentFields: [String: String]?
    /// The side the operator chose; nil works it out from where they are.
    var roleOverride: ContestRole?
    /// Bonus points the operator claims, for the contests that have them.
    var bonusPoints: Int?

    /// The value sent for a field; "" when it is not set, or not the operator's to set.
    subscript(field: ContestField) -> String {
        get {
            switch field.type {
            case .rst, .serial: ""
            case .zone: cqZone.map(String.init) ?? ""
            case .state: state ?? ""
            case .section: section ?? ""
            case .grid: grid ?? ""
            case .name: name ?? ""
            case .power: power ?? ""
            case .text where field.key.equalsIgnoringCase("county"): county ?? ""
            case .text where field.key.equalsIgnoringCase("class"): `class` ?? ""
            case .text, .check, .precedence: sentFields?[field.key] ?? ""
            }
        }
        set {
            let value = newValue.uppercased().nonBlank
            switch field.type {
            case .rst, .serial: break
            case .zone: cqZone = value.flatMap(Int.init)
            case .state: state = value
            case .section: section = value
            case .grid: grid = value
            case .name: name = value
            case .power: power = value
            case .text where field.key.equalsIgnoringCase("county"): county = value
            case .text where field.key.equalsIgnoringCase("class"): `class` = value
            case .text, .check, .precedence:
                var fields = sentFields ?? [:]
                fields[field.key] = value
                sentFields = fields
            }
        }
    }

    /// Fills in the country, continent and zones the operator did not give.
    mutating func locate(_ entity: DxccEntity?) {
        guard country == nil, dxcc == nil, let entity else { return }
        (country, dxcc) = (entity.name, entity.dxcc)
        continent = continent ?? entity.continent
        cqZone = cqZone ?? entity.cqZone
        ituZone = ituZone ?? entity.ituZone
    }
}
