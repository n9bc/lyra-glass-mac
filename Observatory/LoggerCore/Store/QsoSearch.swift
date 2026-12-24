import Foundation

/// What Log History asks for. Text filters match in any case; callsign and name match anywhere.
struct QsoSearch: Equatable, Sendable {
    var callsign: String?
    var name: String?
    var band: String?
    var mode: String?
    /// Whole UTC days, both included.
    var fromDate: Date?
    var toDate: Date?
    var dxcc: Int?
    /// Nil returns every match, for whole-log work such as an export.
    var limit: Int? = 50
    var skip = 0

    static let everything = QsoSearch(limit: nil)
}

struct QsoPage: Equatable, Sendable {
    var items: [Qso]
    /// Every match, not only this page's.
    var total: Int
}

struct QsoStatistics: Equatable, Sendable {
    var totalQsos = 0
    var uniqueCallsigns = 0
    var uniqueCountries = 0
    var uniqueGrids = 0
    var qsosToday = 0
    var lotwConfirmed = 0
    var byBand: [String: Int] = [:]
    var byMode: [String: Int] = [:]
}

/// What changed in the log, for the views and services that follow it.
enum LogChange: Sendable {
    case added([Qso])
    case updated([Qso])
    case deleted([String])
    /// Too much changed to list: read the log again.
    case reset
}

struct QsoConfirmation: Equatable, Sendable {
    var id: String
    var rcvdDate: Date?
}

struct ContestScore: Equatable, Sendable {
    var id: String
    var qsoPoints: Int
    var isDupe: Bool
    var mults: [String]?
}
