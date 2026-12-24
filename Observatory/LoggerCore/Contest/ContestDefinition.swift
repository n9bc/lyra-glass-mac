import Foundation

/// A contest's rules as data, so one scoring engine runs every contest. The built-in ones are in
/// `ContestSeeds`; the operator's own are JSON files, in the format SDRLoggerPlus writes.
struct ContestDefinition: Codable, Equatable, Sendable, Identifiable {
    /// "cq-ww-cw"; also the operator's file name.
    var id = ""
    var name = ""
    /// The CONTEST: line of a Cabrillo log.
    var cabrilloName = ""
    var builtin = false
    /// Upper case, "20M".
    var bands: [String] = []
    var modes: [String] = []
    var sentExchange: [ContestField] = []
    var rcvdExchange: [ContestField] = []
    var qsoPoints = ContestPoints()
    var multiplierRules: [ContestMultRule] = []
    var dupeRule = ContestDupeRule.perBandMode
    var serial = ContestSerialMode.none
    /// Splits stations into two sides (W/VE and DX, or in and out of a state) with their own rules.
    var homeArea: ContestHomeArea?
    /// What differs for each side; anything missing falls back to the fields above.
    var roles: [ContestRole: ContestRoleRules]?
    /// Scales the final score by power class: "QRP", "LOW" or "HIGH".
    var powerMultipliers: [String: Double]?
    /// Set when the operator adds up bonus points by hand; the text says what they are.
    var bonusPointsHint: String?
    /// The word after CQ in the running message, when it is not TEST.
    var cqWord: String?
    /// Logs a standard received report where the exchange has none, for the ADIF and QSL services
    /// that expect one.
    var assumesReport: Bool?
    /// How long one session lasts, for a contest held every week. Its sessions are told apart by day
    /// and time, one is asked about before it goes on into the next, and a station is expected to
    /// send what it sent last time.
    var sessionHours: Int?

    /// What this side of the contest sends.
    func sentFields(as role: ContestRole) -> [ContestField] {
        (roles?[role]?.sentExchange ?? sentExchange).filter { $0.applies(to: role) }
    }
}

/// One item of an exchange.
struct ContestField: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case text = "Text", rst = "Rst", serial = "Serial", zone = "Zone", state = "State", section = "Section"
        case grid = "Grid", name = "Name", power = "Power", check = "Check", precedence = "Precedence"
    }
    var key: String
    var label = ""
    var type = Kind.text
    /// In characters.
    var width = 6
    var required = false
    /// The side that sends this field; nil when both do.
    var appliesTo: ContestRole?

    func applies(to role: ContestRole) -> Bool { appliesTo == nil || appliesTo == .all || appliesTo == role }
}

/// Points for one contact, by how the two stations relate. The closest match wins: country, zone,
/// continent, then `default`.
struct ContestPoints: Codable, Equatable, Sendable {
    var `default` = 1
    var sameCountry: Int?
    var sameZone: Int?
    var sameContinent: Int?
    /// Instead of `sameContinent` when both stations are in North America.
    var sameContinentNa: Int?
    var otherContinent: Int?
    /// Any station outside the W/VE home area, on whatever continent.
    var dxPoints: Int?
    /// Multiplies the points on 160, 80 and 40 m, except within one country.
    var lowBandFactor: Int?
    /// The received field that marks a member, and what a member is worth.
    var memberField: String?
    var memberPoints: Int?
    /// One point, and one more for each of these many kilometres between the grids.
    var distanceKmPerPoint: Int?
    /// By upper-case band; wins over everything else.
    var byBand: [String: Int]?
    /// By "CW", "PH", "RTTY" or "DIGI", when no relation above matched.
    var byMode: [String: Int]?
}

struct ContestMultRule: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        case dxcc = "Dxcc", cqZone = "CqZone", ituZone = "ItuZone", state = "State", section = "Section"
        case wpxPrefix = "WpxPrefix", grid = "Grid", continent = "Continent"
        /// Countries other than the USA and Canada, whose states and provinces count instead.
        case dxccExceptHome = "DxccExceptHome"
        /// The same, North America only: other DX earns points but no multiplier.
        case naCountryExceptHome = "NaCountryExceptHome"
        /// One for each mode class used on each band.
        case bandMode = "BandMode"
        /// One for each different call worked, a portable suffix making another call as it does for
        /// duplicates.
        case callsign = "Callsign"
    }
    var source: Source
    var perBand = false
    var perMode = false
    /// Counts the extra countries of the WAE list (Sicily, Shetland), as the CQ contests do.
    var wae: Bool?
}

struct ContestHomeArea: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case none = "None"
        /// A QSO party: the home side is in one of `states`.
        case stateCounty = "StateCounty"
        /// The home side is the USA and Canada.
        case wve = "WVE"
    }
    var kind = Kind.none
    var states: [String] = []
}

struct ContestRoleRules: Codable, Equatable, Sendable {
    enum Target: String, Codable, Sendable {
        case everyone = "Everyone", inAreaOnly = "InAreaOnly", outAreaOnly = "OutAreaOnly"
    }
    var sentExchange: [ContestField]?
    var rcvdExchange: [ContestField]?
    var qsoPoints: ContestPoints?
    var multiplierRules: [ContestMultRule]?
    /// The stations that count at all for this side.
    var worksForPoints = Target.everyone
}

/// Which side of a contest a station is on.
enum ContestRole: String, Codable, Sendable, CodingKeyRepresentable {
    /// The contest has no sides.
    case all = "All"
    case inArea = "InArea"
    /// A US or Canadian station outside the QSO party's state.
    case outArea = "OutArea"
    case dx = "Dx"
}

enum ContestDupeRule: String, Codable, Sendable {
    case perBand = "PerBand", perBandMode = "PerBandMode", perContest = "PerContest"
}

enum ContestSerialMode: String, Codable, Sendable {
    case none = "None", perBand = "PerBand", allBand = "AllBand"
}

// MARK: - Reading

// A contest file written by hand may leave out whatever has a default.

private extension KeyedDecodingContainer {
    func read<T: Decodable>(_ key: Key, or fallback: T) throws -> T { try decodeIfPresent(T.self, forKey: key) ?? fallback }
}

extension ContestDefinition {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.read(.id, or: "")
        name = try c.read(.name, or: "")
        cabrilloName = try c.read(.cabrilloName, or: "")
        builtin = try c.read(.builtin, or: false)
        bands = try c.read(.bands, or: [])
        modes = try c.read(.modes, or: [])
        sentExchange = try c.read(.sentExchange, or: [])
        rcvdExchange = try c.read(.rcvdExchange, or: [])
        qsoPoints = try c.read(.qsoPoints, or: ContestPoints())
        multiplierRules = try c.read(.multiplierRules, or: [])
        dupeRule = try c.read(.dupeRule, or: .perBandMode)
        serial = try c.read(.serial, or: .none)
        homeArea = try c.decodeIfPresent(ContestHomeArea.self, forKey: .homeArea)
        roles = try c.decodeIfPresent([ContestRole: ContestRoleRules].self, forKey: .roles)
        powerMultipliers = try c.decodeIfPresent([String: Double].self, forKey: .powerMultipliers)
        bonusPointsHint = try c.decodeIfPresent(String.self, forKey: .bonusPointsHint)
        cqWord = try c.decodeIfPresent(String.self, forKey: .cqWord)
        assumesReport = try c.decodeIfPresent(Bool.self, forKey: .assumesReport)
        sessionHours = try c.decodeIfPresent(Int.self, forKey: .sessionHours)
    }
}

extension ContestField {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.read(.key, or: "")
        label = try c.read(.label, or: "")
        type = try c.read(.type, or: .text)
        width = try c.read(.width, or: 6)
        required = try c.read(.required, or: false)
        appliesTo = try c.decodeIfPresent(ContestRole.self, forKey: .appliesTo)
    }
}

extension ContestPoints {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.default = try c.read(.default, or: 1)
        sameCountry = try c.decodeIfPresent(Int.self, forKey: .sameCountry)
        sameZone = try c.decodeIfPresent(Int.self, forKey: .sameZone)
        sameContinent = try c.decodeIfPresent(Int.self, forKey: .sameContinent)
        sameContinentNa = try c.decodeIfPresent(Int.self, forKey: .sameContinentNa)
        otherContinent = try c.decodeIfPresent(Int.self, forKey: .otherContinent)
        dxPoints = try c.decodeIfPresent(Int.self, forKey: .dxPoints)
        lowBandFactor = try c.decodeIfPresent(Int.self, forKey: .lowBandFactor)
        memberField = try c.decodeIfPresent(String.self, forKey: .memberField)
        memberPoints = try c.decodeIfPresent(Int.self, forKey: .memberPoints)
        distanceKmPerPoint = try c.decodeIfPresent(Int.self, forKey: .distanceKmPerPoint)
        byBand = try c.decodeIfPresent([String: Int].self, forKey: .byBand)
        byMode = try c.decodeIfPresent([String: Int].self, forKey: .byMode)
    }
}

extension ContestMultRule {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(Source.self, forKey: .source)
        perBand = try c.read(.perBand, or: false)
        perMode = try c.read(.perMode, or: false)
        wae = try c.decodeIfPresent(Bool.self, forKey: .wae)
    }
}

extension ContestHomeArea {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.read(.kind, or: .none)
        states = try c.read(.states, or: [])
    }
}

extension ContestRoleRules {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sentExchange = try c.decodeIfPresent([ContestField].self, forKey: .sentExchange)
        rcvdExchange = try c.decodeIfPresent([ContestField].self, forKey: .rcvdExchange)
        qsoPoints = try c.decodeIfPresent(ContestPoints.self, forKey: .qsoPoints)
        multiplierRules = try c.decodeIfPresent([ContestMultRule].self, forKey: .multiplierRules)
        worksForPoints = try c.read(.worksForPoints, or: .everyone)
    }
}
