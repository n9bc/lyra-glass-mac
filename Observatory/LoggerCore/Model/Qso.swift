import Foundation

/// One contact.
struct Qso: Codable, Equatable, Sendable, Identifiable {
    /// 24 hex digits, minted by the machine that logs the contact. Empty until it is stored.
    var id = ""
    var callsign: String
    /// The UTC instant the contact started: the one truth for its date and time.
    var qsoDate: Date
    /// ADIF UTC time-on, "HHmm" or "HHmmss", as the sender spelled it.
    var timeOn = ""
    var timeOff: String?
    var band = ""
    var mode = ""
    /// The program or radio that made the contact ("Lyra", "STD", "WSJT-X"); nil when unknown.
    var radioSource: String?
    /// Kilohertz.
    var frequency: Double?
    var rstSent: String?
    var rstRcvd: String?
    var name: String?
    var country: String?
    var grid: String?
    var dxcc: Int?
    var continent: String?
    var station: StationInfo?
    var qsl: QslStatus?
    var contest: ContestInfo?
    var comment: String?
    var notes: String?
    var adifExtra = AdifExtra()
    var createdAt = Date(timeIntervalSince1970: 0)
    var updatedAt = Date(timeIntervalSince1970: 0)

    var qrzLogId: String?
    var qrzSyncedAt: Date?
    var qrzSyncStatus = SyncStatus.notSynced
    var lotwSyncedAt: Date?
    var lotwSyncStatus = SyncStatus.notSynced
    /// Nil for a QSO logged before upload tracking, or imported.
    var qslSync: QslSyncLedger?

    init(callsign: String, qsoDate: Date, timeOn: String = "", band: String = "", mode: String = "") {
        self.callsign = callsign
        self.qsoDate = qsoDate
        self.timeOn = timeOn
        self.band = band
        self.mode = mode
    }

    // Name, grid, country, DXCC and continent live both on the QSO and on `station`. These read
    // the QSO's own first, as every list and form does.
    var displayName: String? { name ?? station?.name }
    var displayGrid: String? { grid ?? station?.grid }
    var displayCountry: String? { country ?? station?.country }
    var displayDxcc: Int? { dxcc ?? station?.dxcc }
    var displayContinent: String? { continent ?? station?.continent }
}

/// The worked station.
struct StationInfo: Codable, Equatable, Sendable {
    var name: String?
    var qth: String?
    var grid: String?
    var country: String?
    var dxcc: Int?
    var cqZone: Int?
    var ituZone: Int?
    var state: String?
    /// The bare county name, without a "ST," prefix.
    var county: String?
    var continent: String?
    var latitude: Double?
    var longitude: Double?
}

/// Confirmations, as ADIF's one-letter flags ("Y" is the only one that confirms).
struct QslStatus: Codable, Equatable, Sendable {
    // The paper card.
    var sent: String?
    var sentDate: Date?
    var rcvd: String?
    var rcvdDate: Date?
    var lotw: Lotw?
    var eqsl: Channel?
    /// `rcvd` is "Y" once QRZ Logbook reports the QSO confirmed.
    var qrz: Channel?

    struct Lotw: Codable, Equatable, Sendable {
        var sent: String?
        var sentDate: Date?
        var rcvd: String?
        var rcvdDate: Date?
    }
    struct Channel: Codable, Equatable, Sendable {
        var sent: String?
        var rcvd: String?
    }
}

/// The contest side of a contact.
struct ContestInfo: Codable, Equatable, Sendable {
    /// The contest definition's id (ADIF CONTEST_ID).
    var contestId: String?
    var sessionId: String?
    /// The call this contact was made under when it is not the operator's own (a club or special
    /// event). Such a QSO stays out of personal uploads and awards; see `QsoOwnership`.
    var stationCallsign: String?
    /// The person at the key.
    var `operator`: String?
    var loggedByStation: String?
    var serialSent: String?
    var serialRcvd: String?
    /// The received exchange exactly as typed.
    var exchange: String?
    /// Every received field by the definition's keys.
    var rcvdFields: [String: String]?
    var rcvdZone: String?
    var rcvdState: String?
    var rcvdSection: String?
    var rcvdName: String?
    var rcvdPower: String?
    var rcvdGrid: String?
    // The scoring engine's verdict when the contact was logged.
    var qsoPoints: Int?
    var isDupe = false
    /// Multipliers claimed, by source ("CqZone:14@20M").
    var mults: [String]?
}
