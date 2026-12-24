import AppKit
import SwiftUI

/// What one pointer event over the terrain asks of the orbit camera.
enum TerrainOrbitInput: Equatable {
    /// Turn the camera by a drag (or a two-finger trackpad swipe) of (`dx`, `dy`) points,
    /// right and down positive.
    case orbit(dx: Double, dy: Double)
    /// Move the camera closer (below 1) or further away.
    case zoom(factor: Double)
    /// Back to the front view.
    case reset

    /// A scroll: a trackpad's two-finger swipe turns the surface as a drag would (`scrollingDelta`
    /// already follows the user's scroll-direction setting, so the surface moves with the fingers);
    /// a mouse wheel, which has no sideways axis worth using, zooms instead, wheel away from you
    /// moving closer.
    nonisolated static func scroll(dx: Double, dy: Double, precise: Bool) -> TerrainOrbitInput? {
        if precise {
            guard dx != 0 || dy != 0 else { return nil }
            return .orbit(dx: dx, dy: dy)
        }
        guard dy != 0 else { return nil }
        return .zoom(factor: pow(0.9, dy))
    }

    /// A trackpad pinch of `magnification` (positive spreads the fingers): spreading moves closer.
    nonisolated static func pinch(magnification: Double) -> TerrainOrbitInput? {
        guard magnification.isFinite, magnification != 0 else { return nil }
        return .zoom(factor: 1 / max(1 + magnification, 0.1))
    }
}

/// A transparent layer over the terrain that turns drags, trackpad swipes and pinches, the mouse
/// wheel and double-clicks into `TerrainOrbitInput`s. While Orbit is off it takes no events at all,
/// so the terrain behaves as it always has. Built as an `NSView` (as the spectrum's
/// `SpectrumInteractionView` is) because the hybrid app's Qt event loop delivers events through the
/// responder chain, and scroll and magnify events are only seen there.
struct TerrainOrbitInteraction: NSViewRepresentable {
    let enabled: Bool
    let onInput: (TerrainOrbitInput) -> Void

    func makeNSView(context: Context) -> TerrainOrbitNSView {
        let v = TerrainOrbitNSView()
        v.enabled = enabled
        v.onInput = onInput
        return v
    }

    func updateNSView(_ nsView: TerrainOrbitNSView, context: Context) {
        nsView.enabled = enabled
        nsView.onInput = onInput
    }
}

final class TerrainOrbitNSView: NSView {
    var enabled = false {
        didSet {
            guard enabled != oldValue else { return }
            guard !enabled else { return }
            dragging = false
            // Orbit turned off under the pointer: drop the hand.
            if let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                NSCursor.arrow.set()
            }
        }
    }
    var onInput: ((TerrainOrbitInput) -> Void)?
    private var dragging = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        enabled ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Hover cursor, as `SpectrumInteractionView` sets it: an open hand over the terrain while
    // Orbit is on, a closed one while dragging.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        guard enabled else { return super.mouseMoved(with: event) }
        (dragging ? NSCursor.closedHand : NSCursor.openHand).set()
    }

    override func mouseExited(with event: NSEvent) {
        guard enabled, !dragging else { return super.mouseExited(with: event) }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard enabled else { return super.mouseDown(with: event) }
        if event.clickCount == 2 {
            onInput?(.reset)
            return
        }
        dragging = true
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard enabled, dragging else { return super.mouseDragged(with: event) }
        onInput?(.orbit(dx: Double(event.deltaX), dy: Double(event.deltaY)))
    }

    override func mouseUp(with event: NSEvent) {
        guard enabled else { return super.mouseUp(with: event) }
        dragging = false
        NSCursor.openHand.set()
    }

    override func scrollWheel(with event: NSEvent) {
        guard enabled else { return super.scrollWheel(with: event) }
        let input = TerrainOrbitInput.scroll(dx: Double(event.scrollingDeltaX), dy: Double(event.scrollingDeltaY),
                                             precise: event.hasPreciseScrollingDeltas)
        if let input { onInput?(input) }
    }

    override func magnify(with event: NSEvent) {
        guard enabled else { return super.magnify(with: event) }
        if let input = TerrainOrbitInput.pinch(magnification: Double(event.magnification)) { onInput?(input) }
    }
}
