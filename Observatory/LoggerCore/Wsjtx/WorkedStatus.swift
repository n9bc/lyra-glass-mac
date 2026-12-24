import Foundation

/// What working a station would add to the operator's own log. Contest contacts made under another
/// call do not count.
struct WorkedVerdict: Equatable, Sendable {
    /// `newMode`: the entity is worked on this band, but not in this mode.
    enum Entity: Sendable { case newDxcc, newBand, newMode, worked }
    enum Award: Sendable { case new, newOnBand }

    /// Nil when there is no verdict: an unknown entity, band or mode, or a log not read yet.
    var entity: Entity?
    /// The CQ zone; nil when worked on this band, or unknown.
    var zone: Award?
    /// The four-character grid; nil when worked on this band, or unknown. A grid never worked is
    /// `new` even when the band is unknown.
    var grid: Award?

    /// Fills an award need.
    var isNeeded: Bool { badge?.isNeeded ?? false }

    /// The one thing to say about the station: the most valuable need first.
    var badge: WorkedBadge? {
        switch (entity, zone, grid) {
        case (.newDxcc, _, _): .newDxcc
        case (.newBand, _, _): .newBand
        case (_, .new, _): .newZone
        case (_, .newOnBand, _): .zoneOnBand
        case (_, _, .new): .newGrid
        case (_, _, .newOnBand): .gridOnBand
        case (.newMode, _, _): .newMode
        case (.worked, _, _): .worked
        case (nil, nil, nil): nil
        }
    }
}

enum WorkedBadge: Sendable, CaseIterable {
    case newDxcc, newBand, newZone, zoneOnBand, newGrid, gridOnBand, newMode, worked

    var isNeeded: Bool { self != .newMode && self != .worked }

    var label: String {
        switch self {
        case .newDxcc: "New DXCC"
        case .newBand: "New band"
        case .newZone: "New zone"
        case .zoneOnBand: "Zone + band"
        case .newGrid: "New grid"
        case .gridOnBand: "Grid + band"
        case .newMode: "New mode"
        case .worked: "Worked"
        }
    }

    /// The same colour in the logger's lists and in WSJT-X's own.
    var rgb: UInt32 {
        switch self {
        case .newDxcc: 0xE9382D
        case .newBand: 0x25B455
        case .newZone, .zoneOnBand: 0x1769F2
        case .newGrid, .gridOnBand: 0xFF9100
        case .newMode: 0x8E4BE0
        case .worked: 0x9AA1B2
        }
    }
}

/// Answers, at once and from memory, what a station heard on the air would add to the log. Asked
/// for every decode, dozens in a second.
protocol WorkedStatus: Sendable {
    func verdict(callsign: String, country: String?, frequencyHz: Int64?, mode: String?, grid: String?) -> WorkedVerdict
}
