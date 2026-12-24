import Foundation
import simd

/// Where the audio terrain is viewed from: a camera on a sphere around the renderer's look-at
/// point (`TerrainRenderer.target`). `home` is the fixed front view the frequency labels were laid
/// out for; Orbit moves the camera around, above and closer to or further from the surface.
///
/// Yaw turns the camera around the vertical axis (0: in front, positive: toward the high-frequency
/// side), pitch raises it above the surface, and `zoom` scales its distance (below 1 is closer).
/// Values are kept in range by `clamped()`; yaw is wrapped into -pi...pi.
struct TerrainCamera: Equatable, Sendable {
    var yaw: Double
    var pitch: Double
    var zoom: Double

    /// The front view: `TerrainRenderer.eye` seen from `TerrainRenderer.target`.
    nonisolated static let home: TerrainCamera = {
        let o = TerrainRenderer.eye - TerrainRenderer.target
        return TerrainCamera(yaw: 0, pitch: Double(atan2f(o.y, hypotf(o.x, o.z))), zoom: 1)
    }()

    /// Distance from the look-at point at `zoom` 1.
    nonisolated static let homeDistance = Double(simd_length(TerrainRenderer.eye - TerrainRenderer.target))

    /// Just above the surface, so the camera never dips under it, up to almost straight down.
    nonisolated static let pitchRange = (8.0 * .pi / 180)...(88.0 * .pi / 180)
    nonisolated static let zoomRange = 0.7...1.8

    /// Radians of turn per point of drag (about half a degree): a drag across a typical pane
    /// turns the surface most of the way around.
    nonisolated static let radiansPerPoint = 0.008
    /// How quickly the drawn camera follows the asked-for one (seconds to close ~63 % of the gap).
    /// Short enough that a drag feels attached, long enough that a reset glides.
    nonisolated static let followSeconds = 0.08

    nonisolated init(yaw: Double, pitch: Double, zoom: Double) {
        self.yaw = yaw
        self.pitch = pitch
        self.zoom = zoom
    }

    /// Yaw wrapped into -pi...pi, pitch and zoom clamped to their ranges; non-finite values fall
    /// back to `home`'s.
    nonisolated func clamped() -> TerrainCamera {
        let h = TerrainCamera.home
        let y = yaw.isFinite ? remainder(yaw, 2 * .pi) : h.yaw
        let p = pitch.isFinite ? min(max(pitch, Self.pitchRange.lowerBound), Self.pitchRange.upperBound) : h.pitch
        let z = zoom.isFinite ? min(max(zoom, Self.zoomRange.lowerBound), Self.zoomRange.upperBound) : h.zoom
        return TerrainCamera(yaw: y, pitch: p, zoom: z)
    }

    /// Whether this is the front view, to within what a pixel would show.
    nonisolated var isHome: Bool {
        let h = TerrainCamera.home
        return abs(remainder(yaw - h.yaw, 2 * .pi)) < 1e-4 && abs(pitch - h.pitch) < 1e-4 && abs(zoom - h.zoom) < 1e-4
    }

    /// A drag of (`dx`, `dy`) points, AppKit's event deltas (right and down are positive), as if
    /// the surface were grabbed: dragging right turns it to the right, dragging down tips its top
    /// toward the viewer.
    nonisolated func dragged(dx: Double, dy: Double) -> TerrainCamera {
        TerrainCamera(yaw: yaw - dx * Self.radiansPerPoint, pitch: pitch + dy * Self.radiansPerPoint,
                      zoom: zoom).clamped()
    }

    /// The camera moved closer (`factor` below 1) or further away.
    nonisolated func zoomed(by factor: Double) -> TerrainCamera {
        guard factor.isFinite, factor > 0 else { return self }
        return TerrainCamera(yaw: yaw, pitch: pitch, zoom: zoom * factor).clamped()
    }

    /// The camera's position for a look-at point of `target`.
    nonisolated func eye(target: SIMD3<Float>) -> SIMD3<Float> {
        let d = Self.homeDistance * zoom
        let offset = SIMD3<Double>(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * d
        return target + SIMD3<Float>(offset)
    }

    /// One step of the drawn camera toward `goal` over `dt` seconds, along the shorter way round.
    /// Lands exactly on `goal` once the gap is too small to see.
    nonisolated func following(_ goal: TerrainCamera, dt: Double) -> TerrainCamera {
        let a = 1 - exp(-max(dt, 0) / Self.followSeconds)
        let dYaw = remainder(goal.yaw - yaw, 2 * .pi)
        let next = TerrainCamera(yaw: remainder(yaw + dYaw * a, 2 * .pi), pitch: pitch + (goal.pitch - pitch) * a,
                                 zoom: zoom + (goal.zoom - zoom) * a)
        let close = abs(remainder(goal.yaw - next.yaw, 2 * .pi)) < 1e-4 && abs(goal.pitch - next.pitch) < 1e-4
            && abs(goal.zoom - next.zoom) < 1e-4
        return close ? goal : next
    }

    /// How visible the frequency labels along the front (newest) edge are: fully while that edge
    /// faces the viewer, fading out as the camera swings round to the side, gone from behind.
    nonisolated var frontLabelOpacity: Double {
        min(max((cos(yaw) - 0.15) / 0.45, 0), 1)
    }
}
