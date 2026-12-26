import XCTest
import simd
@testable import Observatory

/// Terrain Orbit: the camera model, the pointer mapping, the labels that follow the front edge,
/// the renderer's glide, and the persisted camera.
final class TerrainCameraTests: XCTestCase {
    func testHomeIsTheFixedFrontView() {
        let home = TerrainCamera.home
        XCTAssertTrue(home.isHome)
        let eye = home.eye(target: TerrainRenderer.target)
        XCTAssertEqual(simd_distance(eye, TerrainRenderer.eye), 0, accuracy: 1e-5)
        XCTAssertEqual(home.clamped(), home)
        XCTAssertEqual(home.frontLabelOpacity, 1)
    }

    /// At `home`, `framing(viewSize:camera:)` is the front view the labels were laid out for.
    func testHomeFramingMatchesTheFrontView() {
        let size = CGSize(width: 1100, height: 260)
        let a = TerrainRenderer.framing(viewSize: size)
        let b = TerrainRenderer.framing(viewSize: size, camera: .home)
        for c in 0..<4 { XCTAssertEqual(a[c], b[c]) }
    }

    /// Orbited at zoom 1, the whole surface stays inside the box it fills in the front view, at
    /// any angle and pane shape, so steep or side-on views are never cut off.
    func testOrbitedSurfaceStaysInsideTheFrontViewBox() {
        for size in [CGSize(width: 1100, height: 260), CGSize(width: 600, height: 120), CGSize(width: 900, height: 90)] {
            guard let want = TerrainRenderer.surfaceBounds(TerrainRenderer.framing(viewSize: size)) else {
                return XCTFail("front view in front of the camera")
            }
            for yaw in stride(from: -3.0, through: 3.0, by: 0.5) {
                for pitch in [TerrainCamera.pitchRange.lowerBound, 0.6, 1.0, TerrainCamera.pitchRange.upperBound] {
                    let cam = TerrainCamera(yaw: yaw, pitch: pitch, zoom: 1)
                    guard let have = TerrainRenderer.surfaceBounds(TerrainRenderer.framing(viewSize: size, camera: cam)) else {
                        return XCTFail("\(cam) behind the camera")
                    }
                    let tol: Float = 1e-3
                    XCTAssertGreaterThanOrEqual(have.midX - have.width / 2, want.midX - want.width / 2 - tol, "\(size) \(cam)")
                    XCTAssertLessThanOrEqual(have.midX + have.width / 2, want.midX + want.width / 2 + tol, "\(size) \(cam)")
                    XCTAssertGreaterThanOrEqual(have.midY - have.height / 2, want.midY - want.height / 2 - tol, "\(size) \(cam)")
                    XCTAssertLessThanOrEqual(have.midY + have.height / 2, want.midY + want.height / 2 + tol, "\(size) \(cam)")
                }
            }
        }
    }

    func testDragTurnsLikeGrabbingTheSurface() {
        let h = TerrainCamera.home
        // Right: the camera swings to the low-frequency side, so the surface turns right.
        XCTAssertLessThan(h.dragged(dx: 50, dy: 0).yaw, h.yaw)
        // Down: the top tips toward the viewer, so the camera rises.
        XCTAssertGreaterThan(h.dragged(dx: 0, dy: 50).pitch, h.pitch)
        XCTAssertEqual(h.dragged(dx: 100, dy: 0).yaw, -100 * TerrainCamera.radiansPerPoint, accuracy: 1e-12)
        XCTAssertFalse(h.dragged(dx: 1, dy: 0).isHome)
    }

    func testClampingKeepsTheCameraAboveTheSurfaceAndInRange() {
        let h = TerrainCamera.home
        XCTAssertEqual(h.dragged(dx: 0, dy: -10_000).pitch, TerrainCamera.pitchRange.lowerBound)
        XCTAssertEqual(h.dragged(dx: 0, dy: 10_000).pitch, TerrainCamera.pitchRange.upperBound)
        XCTAssertEqual(h.zoomed(by: 0.01).zoom, TerrainCamera.zoomRange.lowerBound)
        XCTAssertEqual(h.zoomed(by: 100).zoom, TerrainCamera.zoomRange.upperBound)
        XCTAssertEqual(h.zoomed(by: 0), h)
        XCTAssertEqual(h.zoomed(by: .nan), h)
        // Yaw wraps into -pi...pi.
        let spun = TerrainCamera(yaw: 7 * .pi / 2, pitch: h.pitch, zoom: 1).clamped()
        XCTAssertEqual(spun.yaw, -.pi / 2, accuracy: 1e-9)
        let bad = TerrainCamera(yaw: .infinity, pitch: .nan, zoom: .nan).clamped()
        XCTAssertEqual(bad, h)
    }

    func testFollowingGlidesTheShortWayAndLands() {
        let start = TerrainCamera(yaw: 3.0, pitch: 1.0, zoom: 1.5)
        let goal = TerrainCamera(yaw: -3.0, pitch: 0.5, zoom: 1.0)
        let step = start.following(goal, dt: 1.0 / 60)
        // The short way from 3.0 to -3.0 crosses pi, so yaw grows (or wraps), never sweeps through 0.
        XCTAssertGreaterThan(abs(step.yaw), 2.9)
        XCTAssertLessThan(step.pitch, start.pitch)
        XCTAssertGreaterThan(step.pitch, goal.pitch)
        var c = start
        var frames = 0
        while c != goal && frames < 300 { c = c.following(goal, dt: 1.0 / 60); frames += 1 }
        XCTAssertEqual(c, goal)
        // A reset glides over a few tenths of a second, not instantly and not sluggishly.
        XCTAssertGreaterThan(frames, 10)
        XCTAssertLessThan(frames, 120)
    }

    func testFrontLabelsFadeAsTheFrontEdgeTurnsAway() {
        let h = TerrainCamera.home
        XCTAssertEqual(TerrainCamera(yaw: 0.3, pitch: h.pitch, zoom: 1).frontLabelOpacity, 1)
        let side = TerrainCamera(yaw: .pi / 2, pitch: h.pitch, zoom: 1).frontLabelOpacity
        XCTAssertEqual(side, 0)
        XCTAssertEqual(TerrainCamera(yaw: .pi, pitch: h.pitch, zoom: 1).frontLabelOpacity, 0)
        let between = TerrainCamera(yaw: 1.1, pitch: h.pitch, zoom: 1).frontLabelOpacity
        XCTAssertGreaterThan(between, 0)
        XCTAssertLessThan(between, 1)
    }

    // MARK: Pointer mapping

    func testTrackpadSwipeOrbitsAndWheelZooms() {
        XCTAssertEqual(TerrainOrbitInput.scroll(dx: 4, dy: -2, precise: true), .orbit(dx: 4, dy: -2))
        XCTAssertNil(TerrainOrbitInput.scroll(dx: 0, dy: 0, precise: true))
        guard case .zoom(let closer)? = TerrainOrbitInput.scroll(dx: 0, dy: 1, precise: false),
              case .zoom(let further)? = TerrainOrbitInput.scroll(dx: 0, dy: -1, precise: false) else {
            return XCTFail("a wheel notch zooms")
        }
        XCTAssertLessThan(closer, 1)
        XCTAssertGreaterThan(further, 1)
        XCTAssertNil(TerrainOrbitInput.scroll(dx: 3, dy: 0, precise: false))
    }

    func testPinchOutMovesCloser() {
        guard case .zoom(let f)? = TerrainOrbitInput.pinch(magnification: 0.2) else { return XCTFail() }
        XCTAssertLessThan(f, 1)
        guard case .zoom(let g)? = TerrainOrbitInput.pinch(magnification: -0.2) else { return XCTFail() }
        XCTAssertGreaterThan(g, 1)
        XCTAssertNil(TerrainOrbitInput.pinch(magnification: 0))
        XCTAssertNil(TerrainOrbitInput.pinch(magnification: .nan))
    }

    // MARK: Labels

    /// The front edge as projected for the labels is the front view's label axis at `home`.
    func testFrontEdgePointAtHomeIsTheLabelAxis() {
        let size = CGSize(width: 1100, height: 260)
        for f in [0.0, 0.25, 0.5, 1.0] {
            guard let p = TerrainRenderer.frontEdgePoint(fraction: f, viewSize: size, camera: .home) else {
                return XCTFail("front edge in view")
            }
            XCTAssertEqual(p.x, AudioTerrainView.labelX(fraction: f, width: size.width), accuracy: 0.5)
            XCTAssertEqual(p.y, size.height - TerrainRenderer.labelBandPt, accuracy: 0.5)
        }
    }

    /// Orbited, the labels follow the edge: a slight turn moves them off the fixed row, and the
    /// home case keeps exactly the fixed row.
    func testLabelsFollowTheTurnedEdge() {
        let size = CGSize(width: 1100, height: 260)
        let home = TerrainAxisLabels.centre(fraction: 0.5, text: "1.5 k", size: size, camera: .home)
        XCTAssertEqual(home?.y, size.height - TerrainRenderer.labelBandPt / 2)
        let raised = TerrainCamera.home.dragged(dx: 0, dy: 60)
        let turned = TerrainAxisLabels.centre(fraction: 1.0, text: "3 k", size: size,
                                              camera: TerrainCamera.home.dragged(dx: -60, dy: 0))
        let atHome = TerrainAxisLabels.centre(fraction: 1.0, text: "3 k", size: size, camera: .home)
        guard let turned, let atHome else { return XCTFail("front edge in view") }
        XCTAssertGreaterThan(hypot(turned.x - atHome.x, turned.y - atHome.y), 1)
        // Orbited, a label sits half the label band under the edge as drawn.
        let edge = TerrainRenderer.frontEdgePoint(fraction: 0.5, viewSize: size, camera: raised)
        let label = TerrainAxisLabels.centre(fraction: 0.5, text: "1.5 k", size: size, camera: raised)
        XCTAssertEqual(label?.y ?? 0, (edge?.y ?? 0) + TerrainRenderer.labelBandPt / 2, accuracy: 1e-6)
        // Every label stays inside the pane across.
        for f in stride(from: 0.0, through: 1.0, by: 0.25) {
            if let p = TerrainAxisLabels.centre(fraction: f, text: "1.25 k", size: size, camera: raised) {
                XCTAssertGreaterThanOrEqual(p.x, 0)
                XCTAssertLessThanOrEqual(p.x, size.width)
            }
        }
    }
}

@MainActor
final class TerrainOrbitRendererTests: XCTestCase {
    /// A new camera wakes the renderer, glides over several frames (the view stays unpaused while
    /// it does), lands, and the view-projection is the one for the new camera.
    func testCameraGlidesThenRests() throws {
        guard let ctx = MetalContext.shared else { throw XCTSkip("No Metal device") }
        let r = try TerrainRenderer(context: ctx)
        r.setSource(.sample(SampleImagery.terrainGrid()))
        XCTAssertFalse(r.prepareFrame(now: 1).moving)
        let goal = TerrainCamera.home.dragged(dx: -120, dy: 40)
        r.camera = goal
        var now = 1.0
        var frames = 0
        var moving = true
        while moving && frames < 300 {
            now += 1.0 / 60
            moving = r.prepareFrame(now: now).moving
            frames += 1
            if frames == 1 {
                XCTAssertNotEqual(r.cameraState.drawn, goal)
                XCTAssertNotEqual(r.cameraState.drawn, .home)
            }
        }
        XCTAssertFalse(moving)
        XCTAssertGreaterThan(frames, 5)
        XCTAssertEqual(r.cameraState.drawn, goal)
        let want = TerrainRenderer.framing(viewSize: CGSize(width: 320, height: 160), camera: goal)
        for c in 0..<4 { XCTAssertEqual(r.viewProjection[c], want[c]) }
    }

    /// The orbited surface still renders (off-screen), and differs from the front view.
    func testOrbitedSurfaceRenders() throws {
        guard let ctx = MetalContext.shared else { throw XCTSkip("No Metal device") }
        let r = try TerrainRenderer(context: ctx)
        let size = MTLSize(width: 320, height: 160, depth: 1)
        func pixels(_ t: MTLTexture) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: t.width * t.height * 4)
            t.getBytes(&out, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
            return out
        }
        let front = pixels(try r.renderOffscreen(grid: SampleImagery.terrainGrid(), size: size))
        r.camera = TerrainCamera.home.dragged(dx: -150, dy: 80)
        // Let the glide land before the off-screen frame.
        var now = 10.0
        for _ in 0..<200 { now += 1.0 / 60; r.prepareFrame(now: now) }
        let orbited = pixels(try r.renderOffscreen(grid: SampleImagery.terrainGrid(), size: size))
        XCTAssertNotEqual(front, orbited)
        // Not an empty frame: the surface still covers a good part of the pane.
        let lit = stride(from: 0, to: orbited.count, by: 4).filter { (at: Int) -> Bool in
            let sum: Int = Int(orbited[at]) + Int(orbited[at + 1]) + Int(orbited[at + 2])
            return sum > 60
        }
        XCTAssertGreaterThan(lit.count, 320 * 160 / 40)
    }
}

@MainActor
final class TerrainOrbitStoreTests: XCTestCase {
    private var names: [String] = []
    private func suite() -> UserDefaults {
        let name = "lyra-test-\(UUID().uuidString)"
        names.append(name)
        return UserDefaults(suiteName: name)!
    }
    override func tearDown() {
        for n in names { UserDefaults(suiteName: n)?.removePersistentDomain(forName: n) }
        names = []
        super.tearDown()
    }

    func testOrbitDefaultsOffAtTheFrontView() {
        let s = DisplayStore(defaults: suite())
        XCTAssertFalse(s.terrainOrbit)
        XCTAssertEqual(s.terrainCamera, .home)
        XCTAssertEqual(s.terrainViewCamera, .home)
    }

    /// Orbit off draws the front view but keeps the operator's camera for the next time it is on;
    /// both persist.
    func testCameraIsKeptWhileOrbitIsOffAndPersists() {
        let d = suite()
        let a = DisplayStore(defaults: d)
        a.terrainOrbit = true
        a.terrainCamera = TerrainCamera.home.dragged(dx: -80, dy: 30).zoomed(by: 0.8)
        let turned = a.terrainCamera
        XCTAssertEqual(a.terrainViewCamera, turned)
        a.terrainOrbit = false
        XCTAssertEqual(a.terrainViewCamera, .home)
        XCTAssertEqual(a.terrainCamera, turned)
        let b = DisplayStore(defaults: d)
        XCTAssertFalse(b.terrainOrbit)
        XCTAssertEqual(b.terrainCamera.yaw, turned.yaw, accuracy: 1e-12)
        XCTAssertEqual(b.terrainCamera.pitch, turned.pitch, accuracy: 1e-12)
        XCTAssertEqual(b.terrainCamera.zoom, turned.zoom, accuracy: 1e-12)
    }

    func testStoredCameraIsClampedAndBadValuesFallBack() {
        let d = suite()
        d.set("sideways", forKey: "console.display.terrainCamera.yaw")
        d.set(99.0, forKey: "console.display.terrainCamera.pitch")
        d.set(Double.nan, forKey: "console.display.terrainCamera.zoom")
        let s = DisplayStore(defaults: d)
        XCTAssertEqual(s.terrainCamera.yaw, TerrainCamera.home.yaw)
        XCTAssertEqual(s.terrainCamera.pitch, TerrainCamera.pitchRange.upperBound)
        XCTAssertEqual(s.terrainCamera.zoom, TerrainCamera.home.zoom)
        // Setting an out-of-range camera stores it clamped.
        s.terrainCamera = TerrainCamera(yaw: 0, pitch: -1, zoom: 5)
        XCTAssertEqual(s.terrainCamera.pitch, TerrainCamera.pitchRange.lowerBound)
        XCTAssertEqual(s.terrainCamera.zoom, TerrainCamera.zoomRange.upperBound)
    }
}
