// Lyra Glass: whose spots a layout shows on the spectrum and the 2D map, and what it has on the map.
import SwiftUI

@MainActor
enum GlassSpots {
    private static var log: LoggerServices? { try? GlassDesk.shared.logbook?.get() }

    /// As they are now; nil without a logbook, whose RBN feed and map these are.
    static var now: SpotSetup? { log.map { SpotSetup($0.rbnSpots, $0.worldMap) } }

    /// A layout without any leaves them as they are.
    static func use(_ setup: SpotSetup?) {
        guard let setup, let log else { return }
        setup.use(log.rbnSpots, log.worldMap)
    }

    /// Once: the layouts from before they kept their spots are given some, by the mode they set. Nothing else in them
    /// changes, and they are kept as they were under "layoutsBeforeSpots".
    static func addToOlderLayouts(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "layoutsHaveSpots"), let log else { return }
        let old = GlassLayouts.all
        if old.contains(where: { $0.spots == nil }) {
            defaults.set(defaults.data(forKey: "layouts"), forKey: "layoutsBeforeSpots")
            GlassLayouts.all = old.map { layout in
                var new = layout
                new.spots = layout.spots ?? .first(mode: layout.radio?.mode, layers: log.worldMap.layers)
                return new
            }
        }
        defaults.set(true, forKey: "layoutsHaveSpots")
    }
}

/// Why the spectrum has no spots while it should have RBN's. A click opens the page that switches RBN on.
struct RbnSpotsNote: View {
    @Environment(GlassDesk.self) private var desk

    var body: some View {
        if let why = (try? desk.logbook?.get())?.rbnSpots.problem {
            Button { desk.openSettings?("spots") } label: {
                Text(why).font(glassFont(10.5, .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(2).multilineTextAlignment(.center)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: .capsule)
            }
            .buttonStyle(.plain).padding(8)
            .help("Opens Settings at Spots")
        }
    }
}
