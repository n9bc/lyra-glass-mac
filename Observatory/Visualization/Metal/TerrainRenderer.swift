import AppKit
import QuartzCore
import Metal
import MetalKit
import simd
import Observation

/// The camera the terrain was last drawn from, for the SwiftUI frequency labels that follow it.
/// Set only when it changes (while a drag or a reset glides), so the labels redraw only then.
@Observable @MainActor
final class TerrainCameraState {
    var drawn: TerrainCamera = .home
}

enum TerrainRendererError: Error {
    /// Linear filtering of the `r32Float` height texture is what keeps the surface free of steps;
    /// a device without it gets the "Metal unavailable" fallback rather than a stepped terrain.
    case no32BitFloatFiltering
}

/// Draws the audio terrain as one smooth, lit surface: the feed's rows are smoothed across
/// frequency (`TerrainSurface.shapeRow`) and blended over time in dB, upsampled with a monotone
/// cubic onto a 320 x 120 height texture, and
/// mapped through a following dB scale (`TerrainAutoRange`) in the shader, every frame, so a
/// rescale glides rather than jumping at each row. The surface is a static 320 x 140 mesh drawn
/// with 4x MSAA, per-pixel lighting, an inferno-style colour map and depth fog.
///
/// Main thread only. The renderer draws only what its source holds: an empty grid is a flat
/// surface at level 0, and missing (young) rows are flat at the back. The scroll runs only while
/// the feed is live; otherwise it freezes and the MTKView is paused after one frame,
/// until `wake()` (the feed went live again, the grid changed, or the size changed).
///
/// Orbit: `camera` is where the view asks to look from; the drawn camera follows it over a few
/// frames (`TerrainCamera.following`), and the view stays unpaused until it arrives.
@MainActor
final class TerrainRenderer: LyraMetalRenderer {
    nonisolated static let meshColumns = 320
    nonisolated static let meshRows = 140
    nonisolated static let textureWidth = TerrainSurface.width
    nonisolated static let textureHeight = TerrainSurface.height
    nonisolated static let sampleCount = 4
    nonisolated static let depthFormat: MTLPixelFormat = .depth32Float
    /// Points per feed row (`TerrainSTFT`'s default), evenly across the feed's axis
    /// (`TerrainAxis`: the Main filter's range; 15 Hz apart on the 0-3 kHz fallback).
    nonisolated static let points = 201

    // Camera and surface: the approved mockup's framing.
    nonisolated static let eye = SIMD3<Float>(0, 1.35, 2.35)
    nonisolated static let target = SIMD3<Float>(0, 0.05, -0.15)
    nonisolated static let fovY: Float = 0.62
    nonisolated static let surfaceWidth: Float = 2.6
    nonisolated static let surfaceDepth: Float = 2.0
    nonisolated static let heightScale: Float = 0.55

    // Fit to the pane (points). The front (newest) edge spans the frequency labels' axis, from
    // `axisInsetPt` to width - `axisInsetPt`, and sits `labelBandPt` above the bottom, just over
    // the label row; the back crest (full height at the back edge) reaches `topMarginPt` from the
    // top. The mockup's camera direction and perspective are kept; only the scale and offset of
    // the image change with the pane's size, so the labels read true at any aspect.
    nonisolated static let axisInsetPt: CGFloat = 24
    nonisolated static let labelBandPt: CGFloat = 18
    nonisolated static let topMarginPt: CGFloat = 6

    /// What the renderer draws: the live feed, or a fixed sample grid.
    enum Source {
        case feed(TerrainFeed)
        case sample([[Float]])
    }

    private let context: MetalContext
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let indices: MTLBuffer
    private let indexCount: Int
    private let heightTexture: MTLTexture
    private let semaphore = DispatchSemaphore(value: 1)
    private let clearColor: MTLClearColor
    private var uniforms: TerrainGPUUniforms
    private var framedSize: CGSize = .zero
    /// The camera the current `uniforms.viewProjection` was built for.
    private var framedCamera: TerrainCamera = .home
    private var lastCameraFrame: TimeInterval?

    private var source: Source = .sample([])
    private weak var view: MTKView?

    private var range = TerrainAutoRange()
    private var clock = TerrainScrollClock()
    /// The feed's pushed-row counter at the last ingest; nil before the first.
    private var lastSequence: Int?
    private var lastCount = -1
    /// The feed's axis at the last frame (nil: a sample grid, or none yet). The feed moves its rows
    /// onto a new axis without pushing one or changing their count, so a change rebuilds them.
    private var lastAxis: TerrainAxis?
    private var lastFrame: TimeInterval?
    /// The feed's `sourceChanges` at the last frame.
    private var lastSourceChange = 0
    /// Rows still to be scaled at once rather than glided to: a new source's first two seconds or
    /// so, where a glide would draw everything at full height. The receiver comes back from the
    /// key by degrees, so this outlasts its mute.
    private var settlingRows = 0
    nonisolated static let settleRows = 15
    /// The dB the height texture is measured from: the scale's floor when the rows were built.
    private var referenceDb: Float = -100
    /// The height rows (dB above `referenceDb`) upsampled across frequency, newest first, `TerrainHistory.rows` of them.
    private var columns: [[Float]] = []
    private var heights: [Float]

    init(context: MetalContext, stops: [GradientStop] = TerrainPalette.stops) throws {
        self.context = context
        uniforms = TerrainGPUUniforms(stops: stops)
        let device = context.device
        guard device.supports32BitFloatFiltering else { throw TerrainRendererError.no32BitFloatFiltering }

        let library = try context.library(named: "terrain", source: TerrainShaders.source)
        guard let vf = library.makeFunction(name: "terrain_vertex") else {
            throw NeonSpectrumRendererError.missingFunction("terrain_vertex")
        }
        guard let ff = library.makeFunction(name: "terrain_fragment") else {
            throw NeonSpectrumRendererError.missingFunction("terrain_fragment")
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "Audio terrain"
        desc.vertexFunction = vf
        desc.fragmentFunction = ff
        desc.colorAttachments[0].pixelFormat = context.colorPixelFormat
        desc.depthAttachmentPixelFormat = Self.depthFormat
        desc.rasterSampleCount = Self.sampleCount
        pipeline = try device.makeRenderPipelineState(descriptor: desc)

        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .less
        depthDesc.isDepthWriteEnabled = true
        guard let ds = device.makeDepthStencilState(descriptor: depthDesc) else {
            throw NeonSpectrumRendererError.commandEncoding
        }
        depthState = ds

        let mesh = Self.meshIndices(columns: Self.meshColumns, rows: Self.meshRows)
        guard let ib = mesh.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count,
                                                                 options: .storageModeShared) }) else {
            throw NeonSpectrumRendererError.bufferAllocation
        }
        ib.label = "Terrain mesh indices"
        indices = ib
        indexCount = mesh.count

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: Self.textureWidth,
                                                          height: Self.textureHeight, mipmapped: false)
        td.storageMode = .shared
        td.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: td) else {
            throw NeonSpectrumRendererError.textureAllocation
        }
        tex.label = "Terrain heights"
        heightTexture = tex
        heights = [Float](repeating: 0, count: Self.textureWidth * Self.textureHeight)

        clearColor = Self.voidClearColor()
        uniforms.light = SIMD4<Float>(simd_normalize(SIMD3<Float>(-0.45, 0.8, 0.4)), 0)
        uniforms.eye = SIMD4<Float>(Self.eye, 1)
        uniforms.fog = SIMD4<Float>(Float(clearColor.red), Float(clearColor.green), Float(clearColor.blue), 0.75)
        uniforms.surface = SIMD4<Float>(Self.surfaceWidth, Self.surfaceDepth, Self.heightScale, 0.06)
        uniforms.shading = SIMD4<Float>(0.35, 0.85, 0.35, 24)
        uniforms.grid = SIMD4<Float>(Float(Self.meshColumns), Float(Self.meshRows),
                                     1 / Float(Self.textureWidth), 1 / Float(Self.textureHeight))
    }

    // MARK: - Source and pausing

    /// Switches what is drawn. A sample grid's scale is settled at once (it never changes); the
    /// live feed starts from the scale's start values, not from whatever the last source left.
    func setSource(_ newSource: Source) {
        source = newSource
        lastSequence = nil
        lastCount = -1
        lastAxis = nil
        lastFrame = nil
        settlingRows = 0
        if case .feed(let feed) = newSource {
            lastSourceChange = feed.sourceChanges
            clock = TerrainScrollClock(expected: feed.pace.rowSeconds)
        }
        range = TerrainAutoRange()
        if case .sample(let grid) = newSource {
            settleSampleRange(grid)
        }
        wake()
    }

    /// The Smooth control's shaping. A change rebuilds the rows on the next frame; a sample grid's
    /// scale is settled again for the new shape.
    var shaping: TerrainShaping = .standard {
        didSet {
            guard shaping != oldValue else { return }
            // Forces the next ingest to rebuild the rows. `lastSequence` stays, so rows that
            // arrive while the slider moves still advance the scroll clock.
            lastCount = -1
            if case .sample(let grid) = source {
                range = TerrainAutoRange()
                settleSampleRange(grid)
            }
            wake()
        }
    }

    private func settleSampleRange(_ grid: [[Float]]) {
        for _ in 0..<20 {
            range.retarget(drawnGrid: grid,
                           referenceDb: min(range.floorDb, range.targetFloorDb) - Self.referenceMarginDb,
                           shaping: shaping)
            range.advance(dt: 1)
        }
    }

    /// Where the terrain is to be viewed from (`TerrainCamera.home` unless Orbit is on). The drawn
    /// camera glides there.
    var camera: TerrainCamera = .home {
        didSet {
            guard camera != oldValue else { return }
            wake()
        }
    }

    /// The camera as drawn, for the labels; it trails `camera` while it glides.
    let cameraState = TerrainCameraState()

    /// The scale the next frame maps through. Tests only.
    var autoRange: TerrainAutoRange { range }

    /// Resumes drawing; `draw` pauses again after one frame while the source is not live.
    func wake() {
        view?.isPaused = false
    }

    /// What to draw, whether it is live, the feed's pushed-row counter (0 for a sample) and the
    /// feed's axis (nil for a sample, which is always 0-3 kHz).
    private var current: (grid: [[Float]], live: Bool, sequence: Int, axis: TerrainAxis?) {
        switch source {
        case .feed(let feed): (feed.grid, feed.isLive, feed.rowsPushed, feed.axis)
        case .sample(let grid): (grid, false, 0, nil)
        }
    }

    // MARK: - Pure helpers

    /// `levels` (newest first) as exactly `rows` rows of `points`: missing rows are flat 0 at the
    /// back, and each row is cut or zero-padded to `points`.
    nonisolated static func padded(_ levels: [[Float]], rows: Int, points: Int) -> [[Float]] {
        var out: [[Float]] = []
        out.reserveCapacity(rows)
        for row in levels.prefix(rows) {
            if row.count == points { out.append(row); continue }
            var r = Array(row.prefix(points))
            r.append(contentsOf: [Float](repeating: 0, count: points - r.count))
            out.append(r)
        }
        while out.count < rows { out.append([Float](repeating: 0, count: points)) }
        return out
    }

    /// Two triangles per grid cell over a `columns` x `rows` vertex grid, 32-bit indices.
    nonisolated static func meshIndices(columns: Int, rows: Int) -> [UInt32] {
        var out: [UInt32] = []
        out.reserveCapacity((columns - 1) * (rows - 1) * 6)
        for r in 0..<(rows - 1) {
            for c in 0..<(columns - 1) {
                let a = UInt32(r * columns + c), b = a + 1
                let d = UInt32((r + 1) * columns + c), e = d + 1
                out.append(contentsOf: [a, d, b, b, d, e])
            }
        }
        return out
    }

    /// Right-handed perspective onto Metal's 0...1 depth range.
    nonisolated static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let ys = 1 / tanf(fovY / 2)
        let xs = ys / max(aspect, 1e-3)
        let zs = far / (near - far)
        return simd_float4x4(columns: (SIMD4<Float>(xs, 0, 0, 0), SIMD4<Float>(0, ys, 0, 0),
                                       SIMD4<Float>(0, 0, zs, -1), SIMD4<Float>(0, 0, zs * near, 0)))
    }

    nonisolated static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let f = simd_normalize(target - eye)
        let s = simd_normalize(simd_cross(f, up))
        let u = simd_cross(s, f)
        return simd_float4x4(columns: (SIMD4<Float>(s.x, u.x, -f.x, 0), SIMD4<Float>(s.y, u.y, -f.y, 0),
                                       SIMD4<Float>(s.z, u.z, -f.z, 0),
                                       SIMD4<Float>(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)))
    }

    /// How far below the floor the height texture's reference sits: one second of fall.
    nonisolated static let referenceMarginDb = TerrainAutoRange.fallDbPerSecond

    /// The shader's level mapping for `range`, relative to a height texture measured from
    /// `referenceDb`.
    nonisolated static func rangeUniform(_ range: TerrainAutoRange, referenceDb: Float) -> SIMD4<Float> {
        SIMD4<Float>(range.floorDb - referenceDb, range.ceilingDb - referenceDb, TerrainAutoRange.kneeLevel, 0)
    }

    /// The perspective and look-at for a pane of `viewSize` points, from `eye`.
    nonisolated static func baseProjection(viewSize: CGSize, eye: SIMD3<Float>) -> simd_float4x4 {
        let w = Float(max(viewSize.width, 1)), h = Float(max(viewSize.height, 1))
        return perspective(fovY: fovY, aspect: w / h, near: 0.1, far: 20)
            * lookAt(eye: eye, target: target, up: SIMD3<Float>(0, 1, 0))
    }

    /// The view-projection for a pane of `viewSize` points seen from `camera`. At `home` this is
    /// exactly the fixed front view the labels were laid out for. Orbited, the front view's
    /// clip-space fit (`homeFit`) is kept, so the surface keeps its on-screen proportions, and the
    /// image is then shrunk (never enlarged) and centred so the whole surface, as seen from that
    /// angle at zoom 1, fills the box it fills in the front view: turned side-on or seen from
    /// above, it stays inside the short, wide pane. Zoom then moves the camera in or out from there.
    nonisolated static func framing(viewSize: CGSize, camera: TerrainCamera = .home) -> simd_float4x4 {
        let fit = homeFit(viewSize: viewSize)
        let home = fit * baseProjection(viewSize: viewSize, eye: eye)
        if camera.isHome { return home }
        var level = camera
        level.zoom = 1
        let levelled = fit * baseProjection(viewSize: viewSize, eye: level.eye(target: target))
        let view = fit * baseProjection(viewSize: viewSize, eye: camera.eye(target: target))
        guard let want = surfaceBounds(home), let have = surfaceBounds(levelled),
              have.width > 1e-6, have.height > 1e-6 else { return view }
        let s = min(1, want.width / have.width, want.height / have.height)
        let tx = want.midX - s * have.midX, ty = want.midY - s * have.midY
        // Clip space: x' = s x + tx w, y' = s y + ty w, so in NDC x' = s x + tx.
        let adjust = simd_float4x4(columns: (SIMD4<Float>(s, 0, 0, 0), SIMD4<Float>(0, s, 0, 0),
                                             SIMD4<Float>(0, 0, 1, 0), SIMD4<Float>(tx, ty, 0, 1)))
        return adjust * view
    }

    /// The NDC box around the surface's eight corners (its full height above its footprint) under
    /// `m`; nil if any corner is behind the camera.
    nonisolated static func surfaceBounds(_ m: simd_float4x4) -> (midX: Float, midY: Float, width: Float, height: Float)? {
        var lo = SIMD2<Float>(.infinity, .infinity), hi = SIMD2<Float>(-.infinity, -.infinity)
        for x in [-surfaceWidth / 2, surfaceWidth / 2] {
            for y in [0, heightScale] {
                for z in [-surfaceDepth / 2, surfaceDepth / 2] {
                    let c = m * SIMD4<Float>(x, y, z, 1)
                    guard c.w > 1e-4 else { return nil }
                    let p = SIMD2<Float>(c.x, c.y) / c.w
                    lo = simd_min(lo, p)
                    hi = simd_max(hi, p)
                }
            }
        }
        return ((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, hi.x - lo.x, hi.y - lo.y)
    }

    /// Where a point on the front (newest) edge at `fraction` of the way across the axis lands in a
    /// pane of `viewSize` points (origin top-left), seen from `camera`; nil when it is behind the
    /// camera. At `home` this is (`AudioTerrainView.labelX`, height - `labelBandPt`).
    nonisolated static func frontEdgePoint(fraction: Double, viewSize: CGSize, camera: TerrainCamera) -> CGPoint? {
        let m = framing(viewSize: viewSize, camera: camera)
        let p = SIMD3<Float>((Float(fraction) - 0.5) * surfaceWidth, 0, surfaceDepth / 2)
        let c = m * SIMD4<Float>(p, 1)
        guard c.w > 1e-4 else { return nil }
        let x = CGFloat((c.x / c.w + 1) / 2) * viewSize.width
        let y = CGFloat((1 - c.y / c.w) / 2) * viewSize.height
        return CGPoint(x: x, y: y)
    }

    /// The clip-space scale and shift that, for the front view's camera, puts the front edge on the
    /// label axis and the back crest under the top.
    nonisolated static func homeFit(viewSize: CGSize) -> simd_float4x4 {
        let w = Float(max(viewSize.width, 1)), h = Float(max(viewSize.height, 1))
        let base = baseProjection(viewSize: viewSize, eye: eye)
        func ndc(_ p: SIMD3<Float>) -> SIMD2<Float> {
            let c = base * SIMD4<Float>(p, 1)
            return SIMD2<Float>(c.x, c.y) / c.w
        }
        let front = ndc(SIMD3<Float>(surfaceWidth / 2, 0, surfaceDepth / 2))
        let crest = ndc(SIMD3<Float>(0, heightScale, -surfaceDepth / 2))
        let wantX = 1 - 2 * Float(axisInsetPt) / w
        let wantFront = -1 + 2 * Float(labelBandPt) / h
        let wantCrest = 1 - 2 * Float(topMarginPt) / h
        let sx = wantX / front.x
        let sy = (wantCrest - wantFront) / (crest.y - front.y)
        let dy = wantFront - sy * front.y
        // Clip space: x' = sx x, y' = sy y + dy w (a lens shift), z and w unchanged.
        return simd_float4x4(columns: (SIMD4<Float>(sx, 0, 0, 0), SIMD4<Float>(0, sy, 0, 0),
                                       SIMD4<Float>(0, 0, 1, 0), SIMD4<Float>(0, dy, 0, 1)))
    }

    // MARK: - Frame preparation

    /// Whether a frame must rebuild the cached rows, and how many rows arrived since the last
    /// ingest. Both come from the feed's pushed-row counter (`sequence`) and the grid's row count,
    /// never from row contents: identical rows (silence, a closed squelch) still arrive. A changed
    /// count with the same counter (a restarted feed, or `lastCount` forced to -1) rebuilds
    /// without an arrival; the first ingest (`lastSequence` nil) counts none.
    nonisolated static func ingestStep(sequence: Int, count: Int, lastSequence: Int?,
                                       lastCount: Int) -> (rebuild: Bool, arrived: Int) {
        let arrived = lastSequence.map { max(sequence - $0, 0) } ?? 0
        return (sequence != lastSequence || count != lastCount, arrived)
    }

    /// Takes a new grid into the scale's targets and the cached rows. Only runs when a row was
    /// pushed or the grid's size changed. The scale itself moves per frame, in `prepare`.
    private func ingest(_ grid: [[Float]], sequence: Int, now: TimeInterval) {
        let step = Self.ingestStep(sequence: sequence, count: grid.count, lastSequence: lastSequence,
                                   lastCount: lastCount)
        guard step.rebuild else { return }
        let arrived = step.arrived
        lastCount = grid.count
        lastSequence = sequence

        if case .feed = source {
            // The peak is read from the heights as drawn, measured from the same reference the rows
            // below are built from (it moves only when the floor does, by a few dB at most).
            range.retarget(drawnGrid: grid,
                           referenceDb: min(range.floorDb, range.targetFloorDb) - Self.referenceMarginDb,
                           shaping: shaping)
            if settlingRows > 0, arrived > 0 {
                range.settle()
                settlingRows = max(0, settlingRows - arrived)
            }
        }
        // Measured from below both where the floor is and where it is heading (with a second of
        // fall to spare), so nothing the scale shows before the next row is clamped away and the
        // flat padding rows stay at level 0.
        referenceDb = min(range.floorDb, range.targetFloorDb) - Self.referenceMarginDb
        let heights = TerrainSurface.heightRows(grid: grid, referenceDb: referenceDb, shaping: shaping)
        columns = Self.padded(heights, rows: TerrainHistory.rows, points: Self.points)
            .map { TerrainSurface.upsampleRow($0, width: Self.textureWidth) }
        if arrived > 0 { clock.rowsArrived(arrived, at: now) }
    }

    /// Moves the drawn camera one frame toward `camera`; true while it is still on its way.
    private func advanceCamera(now: TimeInterval) -> Bool {
        // A long gap (the view was paused) counts as one frame, so a wake never jumps the camera.
        let dt = lastCameraFrame.map { min(max(now - $0, 0), 1.0 / 30) } ?? 1.0 / 60
        lastCameraFrame = now
        let drawn = cameraState.drawn
        guard drawn != camera else { return false }
        let next = drawn.following(camera, dt: dt)
        cameraState.drawn = next
        return next != camera
    }

    /// Prepares the next frame; `live` is the feed's, `moving` whether the camera is still gliding.
    private func prepare(now: TimeInterval, viewSize: CGSize) -> (live: Bool, moving: Bool) {
        let (grid, live, sequence, axis) = current
        if axis != lastAxis {
            // The rows were moved onto a new axis: rebuild them, without a row arrival.
            lastAxis = axis
            lastCount = -1
        }
        if case .feed(let feed) = source, feed.sourceChanges != lastSourceChange {
            lastSourceChange = feed.sourceChanges
            range = TerrainAutoRange()
            settlingRows = Self.settleRows
        }
        ingest(grid, sequence: sequence, now: now)
        // The scale glides only while live (a dim, paused terrain holds still). A long gap (the
        // view was paused) is capped at one row period, so waking never jumps the scale.
        let dt = lastFrame.map { min(max(now - $0, 0), TerrainScrollClock.nominalPeriod) } ?? 0
        lastFrame = now
        if live { range.advance(dt: dt) }
        uniforms.range = Self.rangeUniform(range, referenceDb: referenceDb)
        let lag = clock.advance(now: now, live: live)
        heights.withUnsafeMutableBufferPointer {
            TerrainSurface.upsampleTime(columns: columns, lag: lag, height: Self.textureHeight, into: $0)
        }
        heights.withUnsafeBytes {
            heightTexture.replace(region: MTLRegionMake2D(0, 0, Self.textureWidth, Self.textureHeight),
                                  mipmapLevel: 0, withBytes: $0.baseAddress!,
                                  bytesPerRow: Self.textureWidth * MemoryLayout<Float>.stride)
        }
        let moving = advanceCamera(now: now)
        let drawn = cameraState.drawn
        if viewSize != framedSize || drawn != framedCamera {
            framedSize = viewSize
            framedCamera = drawn
            uniforms.viewProjection = Self.framing(viewSize: viewSize, camera: drawn)
            uniforms.eye = SIMD4<Float>(drawn.isHome ? Self.eye : drawn.eye(target: Self.target), 1)
        }
        return (live, moving)
    }

    private func encode(_ encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<TerrainGPUUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<TerrainGPUUniforms>.stride, index: 0)
        encoder.setVertexTexture(heightTexture, index: 0)
        encoder.setFragmentTexture(heightTexture, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32,
                                      indexBuffer: indices, indexBufferOffset: 0)
    }

    // MARK: - LyraMetalRenderer

    func configure(_ view: MTKView) {
        view.sampleCount = Self.sampleCount
        view.depthStencilPixelFormat = Self.depthFormat
        self.view = view
    }

    func drawableSizeWillChange(_ size: CGSize) {
        // A paused view does not redraw on its own; one frame at the new size, then it pauses again.
        wake()
    }

    func draw(in view: MTKView, context: MetalContext) {
        semaphore.wait()
        let size = view.drawableSize
        guard size.width > 0, size.height > 0 else { semaphore.signal(); return }
        // Framed in points, the unit the SwiftUI label row is laid out in.
        let points = view.bounds.size.width > 0 && view.bounds.size.height > 0 ? view.bounds.size : size
        let frame = prepare(now: CACurrentMediaTime(), viewSize: points)

        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = context.queue.makeCommandBuffer() else {
            semaphore.signal()
            return
        }
        commandBuffer.label = "Audio terrain"
        let sem = semaphore
        commandBuffer.addCompletedHandler { _ in sem.signal() }
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encode(encoder)
            encoder.endEncoding()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        // Not live and the camera at rest: the scroll is frozen and nothing changes until `wake()`.
        if !frame.live && !frame.moving { view.isPaused = true }
    }

    // MARK: - Test support

    /// Prepares one frame as `draw` does, without drawing. Tests only.
    @discardableResult
    func prepareFrame(now: TimeInterval) -> (live: Bool, moving: Bool) {
        prepare(now: now, viewSize: CGSize(width: 320, height: 160))
    }

    /// The view-projection the next draw uses. Tests only.
    var viewProjection: simd_float4x4 { uniforms.viewProjection }

    /// The cached rows the next frame draws from, newest first. Tests only.
    var builtRows: [[Float]] { columns }

    /// Renders `grid` (newest first, dBFS; its scale settled) through the same MSAA + depth path
    /// into a new shared BGRA8 texture of `size` and waits. Tests only.
    func renderOffscreen(grid: [[Float]], size: MTLSize) throws -> MTLTexture {
        setSource(.sample(grid))
        let device = context.device
        func texture(_ format: MTLPixelFormat, multisample: Bool, shared: Bool) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width,
                                                             height: size.height, mipmapped: false)
            if multisample { d.textureType = .type2DMultisample; d.sampleCount = Self.sampleCount }
            d.storageMode = shared ? .shared : .private
            d.usage = .renderTarget
            guard let t = device.makeTexture(descriptor: d) else { throw NeonSpectrumRendererError.textureAllocation }
            return t
        }
        let msaa = try texture(context.colorPixelFormat, multisample: true, shared: false)
        let resolved = try texture(context.colorPixelFormat, multisample: false, shared: true)
        let depth = try texture(Self.depthFormat, multisample: true, shared: false)

        _ = prepare(now: CACurrentMediaTime(), viewSize: CGSize(width: size.width, height: size.height))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = msaa
        pass.colorAttachments[0].resolveTexture = resolved
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.colorAttachments[0].clearColor = clearColor
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let commandBuffer = context.queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw NeonSpectrumRendererError.commandEncoding
        }
        encode(encoder)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return resolved
    }

    private static func voidClearColor() -> MTLClearColor {
        guard let c = NSColor(LyraDS.Palette.void).usingColorSpace(.sRGB) else {
            return MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        }
        return MTLClearColor(red: Double(c.redComponent), green: Double(c.greenComponent),
                             blue: Double(c.blueComponent), alpha: 1)
    }
}
