import AppKit
import SwiftUI

/// The side columns' scroll bar: a slim, dim knob in the console's slate colour and no track, in
/// place of AppKit's bright one, which drew the eye away from the controls beside it.
final class ConsoleScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    /// The knob at rest, and while the pointer is on it or it is being dragged.
    static let knobColor = NSColor(LyraDS.Palette.textDim).withAlphaComponent(0.45)
    static let knobActiveColor = NSColor(LyraDS.Palette.textDim).withAlphaComponent(0.8)

    private var active = false {
        didSet { if active != oldValue { needsDisplay = true } }
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let slot = rect(for: .knob)
        let width: CGFloat = active ? 6 : 4
        let knob = NSRect(x: slot.midX - width / 2, y: slot.minY + 2, width: width, height: max(slot.height - 4, width))
        (active ? Self.knobActiveColor : Self.knobColor).setFill()
        NSBezierPath(roundedRect: knob, xRadius: width / 2, yRadius: width / 2).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { active = true }
    override func mouseExited(with event: NSEvent) { active = false }

    override func mouseDown(with event: NSEvent) {
        active = true
        super.mouseDown(with: event)
    }
}

/// Put in a `ScrollView`'s background: gives the scroll view behind it a `ConsoleScroller`. SwiftUI
/// does not nest this view inside the scroll view, so it finds the one that shares its frame.
struct ConsoleScrollerInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { InstallerView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class InstallerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }

        override func layout() {
            super.layout()
            install()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            install()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func install() {
            guard let root = window?.contentView else { return }
            let mine = convert(bounds, to: nil)
            guard mine.width > 0, mine.height > 0 else { return }
            func scrollViews(_ v: NSView) -> [NSScrollView] {
                (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrollViews)
            }
            guard let scroll = scrollViews(root).first(where: {
                let r = $0.convert($0.bounds, to: nil)
                return abs(r.minX - mine.minX) < 1 && abs(r.minY - mine.minY) < 1
                    && abs(r.width - mine.width) < 1 && abs(r.height - mine.height) < 1
            }), !(scroll.verticalScroller is ConsoleScroller) else { return }
            let scroller = ConsoleScroller()
            scroller.scrollerStyle = scroll.scrollerStyle
            scroll.verticalScroller = scroller
        }
    }
}
