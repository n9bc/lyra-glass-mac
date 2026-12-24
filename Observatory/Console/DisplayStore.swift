import Foundation
import Observation

/// Which of the display's two traces are shown. Screen-only state; the engine has no such concept.
enum DisplayLayout: String, CaseIterable, Sendable {
    case spectrumAndWaterfall, spectrumOnly, waterfallOnly

    var title: String {
        switch self {
        case .spectrumAndWaterfall: "Spectrum and Waterfall"
        case .spectrumOnly: "Spectrum Only"
        case .waterfallOnly: "Waterfall Only"
        }
    }
}

/// Screen-only display choices (layout, audio terrain shown, sized, smoothed and orbited), persisted in `UserDefaults`.
/// The retired terrain view and mix keys are no longer read or written; any values a user already
/// stored under them are left alone.
@Observable @MainActor
final class DisplayStore {
    private enum Key {
        static let layout = "console.display.layout"
        static let terrainExpanded = "console.display.terrainExpanded"
        static let terrainSmoothing = "console.display.terrainSmoothing"
        static let terrainOrbit = "console.display.terrainOrbit"
        static let terrainHeight = "console.display.terrainHeight"
        static let terrainYaw = "console.display.terrainCamera.yaw"
        static let terrainPitch = "console.display.terrainCamera.pitch"
        static let terrainZoom = "console.display.terrainCamera.zoom"
    }

    /// The Smooth control's default: the standard terrain shaping.
    nonisolated static let defaultTerrainSmoothing = 0.5

    @ObservationIgnored private let defaults: UserDefaults

    var layout: DisplayLayout { didSet { defaults.set(layout.rawValue, forKey: Key.layout) } }
    var terrainExpanded: Bool { didSet { defaults.set(terrainExpanded, forKey: Key.terrainExpanded) } }
    /// The audio terrain's Smooth control, 0 (sharp) ... 1 (smooth); see `TerrainShaping.forSmoothing`.
    var terrainSmoothing: Double { didSet { defaults.set(terrainSmoothing, forKey: Key.terrainSmoothing) } }
    /// The audio terrain's height from the divider above it, in points; nil keeps the automatic
    /// split. `DisplayAreaLayout.compute` clamps it to what the window can honour.
    var terrainHeight: CGFloat? {
        didSet {
            if let terrainHeight { defaults.set(Double(terrainHeight), forKey: Key.terrainHeight) }
            else { defaults.removeObject(forKey: Key.terrainHeight) }
        }
    }
    /// Orbit on: the terrain is drawn from `terrainCamera` and drags turn it. Off: the front view.
    var terrainOrbit: Bool { didSet { defaults.set(terrainOrbit, forKey: Key.terrainOrbit) } }
    /// Where Orbit last left the camera, kept while Orbit is off so turning it back on returns there.
    /// Always stored clamped (`TerrainCamera.clamped`).
    var terrainCamera: TerrainCamera {
        didSet {
            // Assigning inside its own `didSet` does not call it again, so this stores the clamped value.
            let c = terrainCamera.clamped()
            if c != terrainCamera { terrainCamera = c }
            defaults.set(c.yaw, forKey: Key.terrainYaw)
            defaults.set(c.pitch, forKey: Key.terrainPitch)
            defaults.set(c.zoom, forKey: Key.terrainZoom)
        }
    }

    /// The camera the terrain is drawn from.
    var terrainViewCamera: TerrainCamera { terrainOrbit ? terrainCamera : .home }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Assigned directly in init, so `didSet` does not write the loaded values back.
        layout = defaults.string(forKey: Key.layout).flatMap(DisplayLayout.init(rawValue:)) ?? .spectrumAndWaterfall
        terrainExpanded = defaults.object(forKey: Key.terrainExpanded) as? Bool ?? true
        // A stored value that is missing, not a number, or outside 0...1 falls back to the default.
        let stored = (defaults.object(forKey: Key.terrainSmoothing) as? NSNumber)?.doubleValue
        terrainSmoothing = stored.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
            ?? Self.defaultTerrainSmoothing
        terrainOrbit = defaults.object(forKey: Key.terrainOrbit) as? Bool ?? false
        // Missing, not a number, or not a positive height: automatic.
        terrainHeight = (defaults.object(forKey: Key.terrainHeight) as? NSNumber)
            .map { CGFloat($0.doubleValue) }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        // Each part that is missing or not a number takes the front view's; out of range is clamped.
        let home = TerrainCamera.home
        func part(_ key: String, _ fallback: Double) -> Double {
            (defaults.object(forKey: key) as? NSNumber)?.doubleValue ?? fallback
        }
        terrainCamera = TerrainCamera(yaw: part(Key.terrainYaw, home.yaw), pitch: part(Key.terrainPitch, home.pitch),
                                      zoom: part(Key.terrainZoom, home.zoom)).clamped()
    }
}
