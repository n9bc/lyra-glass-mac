import Foundation

/// The log in numbers: how many contacts, with whom, and on what.
struct LogTotals: Equatable, Sendable {
    struct Count: Equatable, Sendable, Identifiable {
        var name: String
        var contacts: Int
        var id: String { name }
    }

    var contacts = 0
    var today = 0
    var thisYear = 0
    var calls = 0
    var countries = 0
    var grids = 0
    /// Contacts confirmed by LoTW or a card, and by anything.
    var confirmedForAwards = 0
    var confirmed = 0
    /// Longest wavelength first.
    var bands: [Count] = []
    /// Most used first, as are the continents and countries.
    var modes: [Count] = []
    /// Oldest first, with the empty years between.
    var years: [Count] = []
    var continents: [Count] = []
    var topCountries: [Count] = []
}

/// How far along one award is.
struct AwardProgress: Equatable, Sendable, Identifiable {
    var award: Award
    var worked: Int
    var confirmed: Int
    /// Nil when there is no end to them.
    var target: Int?
    var id: Award { award }
}
