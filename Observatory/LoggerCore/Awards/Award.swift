import Foundation

/// The awards the logger keeps count of.
enum Award: String, CaseIterable, Sendable, Identifiable {
    case dxcc, was, waz, wpx, wac, vucc, ffma, counties, iota, pota, sat

    var id: String { rawValue }

    /// What is shown on the picker.
    var name: String {
        switch self {
        case .counties: "USA-CA"
        case .sat: "SAT"
        default: rawValue.uppercased()
        }
    }
    var title: String {
        switch self {
        case .dxcc: "DX Century Club"
        case .was: "Worked All States"
        case .waz: "Worked All Zones"
        case .wpx: "Worked Prefixes"
        case .wac: "Worked All Continents"
        case .vucc: "VHF/UHF Century Club"
        case .ffma: "Fred Fish Memorial Award"
        case .counties: "US Counties"
        case .iota: "Islands on the Air"
        case .pota: "Parks on the Air"
        case .sat: "Satellites"
        }
    }

    /// Whether the operator may choose which confirmations count. FFMA takes LoTW and cards only,
    /// USA-CA cards and eQSL only, and POTA needs no confirmation.
    var hasConfirmationChoice: Bool { ![.ffma, .counties, .pota].contains(self) }
    /// FFMA is 6 m in any mode, so only dates narrow it.
    var filtersByBandAndMode: Bool { ![.ffma, .pota].contains(self) }
    var filtersByContinent: Bool { self == .dxcc || self == .iota }
}

/// Phone, CW and digital, as DXCC groups them.
enum AwardModeGroup: String, CaseIterable, Sendable {
    case phone, cw, digital

    var name: String { self == .cw ? "CW" : rawValue.capitalized }

    /// Nil for a mode that is none of the three, which then counts for mixed only.
    init?(mode: String) {
        guard let group = Self.byMode[mode.trimmed.uppercased()] else { return nil }
        self = group
    }

    private static let byMode: [String: AwardModeGroup] = {
        let modes: [AwardModeGroup: String] = [
            .phone: "SSB USB LSB AM FM SAM NFM DSB PH PHONE VOICE DIGITALVOICE FREEDV",
            .cw: "CW CWU CWL CWR CW-R",
            .digital: """
                DIGU DIGL FT8 FT4 JS8 Q65 MSK144 RTTY PSK31 WSPR JT65 JT9 DIGI PSK PSK63 PSK125 FSK FSK-R FSKR DATA-U PKT-U
                USB-D USBD DATA-L PKT-L LSB-D LSBD JT65A JT65B JT65C FST4 DIG DATA DRM FT2 FST4W HELL QPSK OLIVIA CONTESTIA
                MFSK DOMINOEX THOR MT63 PACKET VARA VARAC VARAHF Q65C Q65D Q65E MSKMS JS8CX2 RTTYR
                """,
        ]
        var t: [String: AwardModeGroup] = [:]
        for (group, names) in modes {
            for name in names.split(whereSeparator: \.isWhitespace) { t[String(name)] = group }
        }
        return t
    }()
}

enum AwardBands {
    /// Longest wavelength first.
    static let all = glance + ["13cm", "9cm", "6cm", "3cm"]
    /// The bands the DXCC glance has room for.
    static let glance = ["2200m", "630m", "160m", "80m", "60m", "40m", "30m", "20m", "17m", "15m", "12m", "10m",
                         "6m", "2m", "1.25m", "70cm", "33cm", "23cm"]
    static let fiveBand = ["80m", "40m", "20m", "15m", "10m"]
    /// The DXCC Challenge counts these; 60 m earns no DXCC credit there.
    static let challenge = ["160m", "80m", "40m", "30m", "20m", "17m", "15m", "12m", "10m", "6m"]
    static let vucc = ["6m", "2m", "70cm", "23cm"]
    /// VUCC Satellite is an award of its own, shown as a column beside the bands.
    static let satellite = "sat"

    static func key(_ band: String) -> String { band.trimmed.lowercased() }
    /// Known bands in order, then any others by name.
    static func sorted(_ bands: some Sequence<String>) -> [String] {
        let order = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1, $0) })
        return bands.sorted { (order[$0] ?? .max, $0) < (order[$1] ?? .max, $1) }
    }
}

/// Which contacts to count. Band, mode and continent apply only to the awards that use them.
struct AwardFilter: Hashable, Sendable {
    enum Mode: Hashable, Sendable {
        case group(AwardModeGroup)
        /// As logged, "FT8".
        case exact(String)
    }
    var band: String?
    var mode: Mode?
    var continent: String?
    /// Whole UTC days, both included.
    var from: Date?
    var to: Date?
}

// MARK: - Counts

enum AwardStatus: Sendable { case needed, worked, confirmed }

/// Contacts counted for one thing, with the confirmed ones under each rule.
struct AwardTally: Equatable, Sendable {
    private(set) var qsos = 0
    private(set) var first: Date?
    private(set) var last: Date?
    private var any = 0
    private var awardRules = 0

    /// Whether a contact is confirmed, under each rule.
    struct Confirmation: Sendable {
        var any: Bool
        var awardRules: Bool

        init(_ q: Qso) {
            any = ConfirmationPolicy.any(q)
            awardRules = ConfirmationPolicy.awardRules(q)
        }
        /// For an award whose own rule is the only one.
        init(fixed confirmed: Bool) { (any, awardRules) = (confirmed, confirmed) }
    }

    mutating func add(_ date: Date, _ confirmation: Confirmation) {
        qsos += 1
        if confirmation.any { any += 1 }
        if confirmation.awardRules { awardRules += 1 }
        first = min(first ?? date, date)
        last = max(last ?? date, date)
    }

    func confirmedQsos(by rule: ConfirmationRule) -> Int { rule == .any ? any : awardRules }
    /// One confirmed contact is enough.
    func status(by rule: ConfirmationRule) -> AwardStatus {
        qsos == 0 ? .needed : confirmedQsos(by: rule) > 0 ? .confirmed : .worked
    }
}

/// One entity, state, zone, grid, park or satellite.
struct AwardRow: Equatable, Sendable, Identifiable {
    enum Standing: Sendable {
        /// On the award's list, or the award has no list.
        case listed
        /// Counts, but is not on today's list: a deleted DXCC entity, or a name nobody knows.
        case unlisted
        /// Shown and never counted: Antarctica for WAC.
        case extra
    }

    var id: String
    var name: String
    /// The prefix, or examples of what was worked.
    var detail = ""
    /// The continent, state or grid field it is shown under.
    var group = ""
    var standing = Standing.listed
    var total = AwardTally()
    /// By column.
    var cells: [String: AwardTally] = [:]
    var modes: [AwardModeGroup: AwardTally] = [:]
}

/// What an award counts, and how each stands.
struct AwardTable: Equatable, Sendable {
    /// A column with a number of its own to reach, such as 100 grids on 6 m.
    struct Goal: Equatable, Sendable {
        var column: String
        var target: Int
    }

    /// Bands for most awards; "Hunted" and "Activated" for POTA.
    var columns: [String] = []
    var rows: [AwardRow] = []
    /// How many there are to work; nil when there is no end to them.
    var target: Int?
    var goals: [Goal] = []
    /// Contacts left out because they carry no country.
    var withoutCountry = 0

    func worked(in column: String? = nil) -> Int { counted(column).count { $0.qsos > 0 } }
    func confirmed(in column: String? = nil, by rule: ConfirmationRule) -> Int {
        counted(column).count { $0.status(by: rule) == .confirmed }
    }
    func worked(in mode: AwardModeGroup) -> Int { counting.count { $0.modes[mode] != nil } }
    func confirmed(in mode: AwardModeGroup, by rule: ConfirmationRule) -> Int {
        counting.count { $0.modes[mode]?.status(by: rule) == .confirmed }
    }
    func qsos(in column: String? = nil) -> Int { counted(column).reduce(0) { $0 + $1.qsos } }

    /// Whether every column with a goal has reached it, as 5-Band DXCC and WAS ask.
    func reachedEveryGoal(by rule: ConfirmationRule) -> Bool {
        !goals.isEmpty && goals.allSatisfy { confirmed(in: $0.column, by: rule) >= $0.target }
    }

    /// The DXCC Challenge: confirmed band slots of current entities, 160 m to 6 m without 60 m.
    func challengeScore(by rule: ConfirmationRule) -> Int {
        rows.filter { $0.standing == .listed }.reduce(0) { sum, row in
            sum + AwardBands.challenge.count { row.cells[$0]?.status(by: rule) == .confirmed }
        }
    }

    private var counting: [AwardRow] { rows.filter { $0.standing != .extra } }
    private func counted(_ column: String?) -> [AwardTally] {
        counting.compactMap { row in column.map { row.cells[$0] } ?? row.total }
    }
}

/// One award's numbers.
struct AwardResult: Equatable, Sendable {
    var award: Award
    /// For satellites, the grids worked through them.
    var table: AwardTable
    var satellites: Satellites?

    struct Satellites: Equatable, Sendable {
        /// Most worked first. A contact that names no satellite counts for the rest but is in none of these.
        var birds: [Bird]
        var states: Int
        var entities: Int
    }
    struct Bird: Equatable, Sendable, Identifiable {
        var name: String
        var total = AwardTally()
        var grids = 0
        var id: String { name }
    }
}

/// Where one DXCC entity stands, by band and mode group.
struct DxccGlance: Equatable, Sendable {
    struct Cell: Equatable, Sendable {
        var tally = AwardTally()
        /// The contacts with this very station.
        var station = AwardTally()
        var callWorked: Bool { station.qsos > 0 }
    }
    struct Row: Equatable, Sendable {
        var mode: AwardModeGroup
        /// One for each band.
        var cells: [Cell]
    }
    var entity: DxccEntity
    /// The bands the operator has used, or every band for an empty log.
    var bands: [String]
    var rows: [Row]
    /// The call as typed, without /P and the like.
    var call = ""
    /// Every contact with this station, whatever the band, mode or country logged.
    var contacts = 0
    /// Contacts with the same home call from elsewhere: W1AW/4 when W1AW is typed.
    var elsewhere = 0
    /// The operator typed their own call.
    var isMine = false

    /// The bands its entity was worked on, by any station.
    var entityBands: [String] { bands.indices.filter { i in rows.contains { $0.cells[i].tally.qsos > 0 } }.map { bands[$0] } }
    /// Contacts with its entity, by any station.
    var entityContacts: Int { rows.reduce(0) { $0 + $1.cells.reduce(0) { $0 + $1.tally.qsos } } }

    /// Where this very station was worked, "20m Phone"; the cells themselves are for its whole entity.
    var workedHere: [String] {
        rows.flatMap { row in zip(bands, row.cells).filter(\.1.callWorked).map { "\($0.0) \(row.mode.name)" } }
    }
}
