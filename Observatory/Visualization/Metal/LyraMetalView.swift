import SwiftUI
import MetalKit

/// Hosts a `LyraMetalRenderer` in an MTKView; shows a muted fallback when Metal is unavailable.
struct LyraMetalView: View {
    let renderer: any LyraMetalRenderer
    /// The operator's frame rate (Settings → Visuals); the display's own maximum still applies.
    let preferredFPS: Int

    init(renderer: any LyraMetalRenderer, preferredFPS: Int = 60) {
        self.renderer = renderer
        self.preferredFPS = preferredFPS
    }

    /// The preferred rate, at least 1, and at most 30 in Low Power Mode.
    nonisolated static func targetFPS(lowPower: Bool, preferred: Int = 60) -> Int {
        let fps = max(1, preferred)
        return lowPower ? min(fps, 30) : fps
    }

    var body: some View {
        if MetalContext.shared != nil {
            MetalHost(renderer: renderer, preferredFPS: preferredFPS)
        } else {
            Text("Metal unavailable")
                .foregroundStyle(LyraDS.Palette.textMuted)
        }
    }
}

private struct MetalHost: NSViewRepresentable {
    let renderer: any LyraMetalRenderer
    let preferredFPS: Int

    private var fps: Int {
        LyraMetalView.targetFPS(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, preferred: preferredFPS)
    }

    func makeCoordinator() -> Coordinator { Coordinator(renderer: renderer) }

    func makeNSView(context: Context) -> NSView {
        guard let ctx = MetalContext.shared else { return NSView() }
        let view = MTKView()
        view.device = ctx.device
        view.colorPixelFormat = ctx.colorPixelFormat
        if let c = NSColor(LyraDS.Palette.void).usingColorSpace(.sRGB) {
            view.clearColor = MTLClearColor(red: Double(c.redComponent), green: Double(c.greenComponent),
                                            blue: Double(c.blueComponent), alpha: Double(c.alphaComponent))
        }
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = fps
        renderer.configure(view)
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.renderer = renderer
        if let view = nsView as? MTKView, view.preferredFramesPerSecond != fps {
            view.preferredFramesPerSecond = fps
        }
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        var renderer: any LyraMetalRenderer
        init(renderer: any LyraMetalRenderer) { self.renderer = renderer }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            renderer.drawableSizeWillChange(size)
        }

        func draw(in view: MTKView) {
            guard let ctx = MetalContext.shared else { return }
            renderer.draw(in: view, context: ctx)
        }
    }
}
