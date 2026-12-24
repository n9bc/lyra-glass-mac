import Foundation

/// What a layout keeps of the spots: whose the spectrum and the 2D map show, and what is laid over the map.
struct SpotSetup: Codable, Equatable, Sendable {
    var fromRbn: Bool
    /// `MapLayer`s by their raw values; one this version doesn't know is left out.
    var mapLayers: [String]

    init(fromRbn: Bool, mapLayers: [String]) { (self.fromRbn, self.mapLayers) = (fromRbn, mapLayers) }

    /// As they are now.
    @MainActor init(_ rbn: RbnSpots, _ map: WorldMapModel) {
        self.init(fromRbn: rbn.isShown, mapLayers: map.layers.map(\.rawValue).sorted())
    }

    /// Never switches a feed on or off: showing RBN's spots doesn't sign in to RBN.
    @MainActor func use(_ rbn: RbnSpots, _ map: WorldMapModel) {
        map.set(Set(mapLayers.compactMap(MapLayer.init)))
        rbn.show(fromRbn)
    }

    /// What a layout from before this was kept is given, once. One that sets the radio to CW gets RBN's spots, on the
    /// map too, and no lightning; any other keeps the radio's own spots and the map as it is now.
    static func first(mode: String?, layers: Set<MapLayer>) -> SpotSetup {
        let isCw = mode?.hasPrefix("CW") == true
        return SpotSetup(fromRbn: isCw, mapLayers: (isCw ? layers.union([.spots]).subtracting([.lightning]) : layers).map(\.rawValue).sorted())
    }
}
