import Observation
import SwiftUI

/// Where the pointer is over one display pane, for the cursor frequency readout. The pane's
/// gesture surface writes it from AppKit hover events; only `CursorReadoutLabel` reads it, so a
/// mouse move redraws the label and nothing else in the stack.
@Observable @MainActor
final class CursorReadoutModel {
    /// The pointer in the pane's (top-left origin) coordinates; nil while it is outside, a
    /// button is held, or it sits over the dB scale (the Qt panadapter hid the readout then).
    var point: CGPoint?

    func update(_ p: CGPoint?) {
        if point != p { point = p }
    }
}

/// The Qt panadapter's cursor readout: the frequency under the pointer ("14.074.000"), floating
/// just up and right of it. It flips to the pointer's left near the right edge and drops below
/// it near the top, so it never leaves the pane or sits under the pointer.
struct CursorReadoutLabel: View {
    let model: CursorReadoutModel
    let axis: FrequencyAxis
    let height: CGFloat

    nonisolated static let offset = CGSize(width: 12, height: 18)
    nonisolated static let labelHeight: CGFloat = 17
    /// 11 pt monospaced digits plus the capsule's padding.
    nonisolated static func labelWidth(_ text: String) -> CGFloat { CGFloat(text.count) * 6.7 + 10 }

    /// The text for the pointer at `x`, or nil with no span to read.
    nonisolated static func text(atX x: CGFloat, axis: FrequencyAxis) -> String? {
        guard axis.highHz > axis.lowHz, axis.width > 0 else { return nil }
        return ConsoleFormat.frequency(axis.hz(at: min(max(x, 0), axis.width)))
    }

    /// The label's top-left corner for the pointer at `p` in a `width` x `height` pane.
    nonisolated static func origin(for p: CGPoint, label: CGSize, width: CGFloat, height: CGFloat) -> CGPoint {
        var x = p.x + offset.width
        if x + label.width > width - 2 { x = p.x - offset.width - label.width }
        var y = p.y - offset.height
        if y < 2 { y = p.y + offset.height - label.height / 2 }
        return CGPoint(x: min(max(x, 2), max(width - label.width - 2, 2)),
                       y: min(max(y, 2), max(height - label.height - 2, 2)))
    }

    var body: some View {
        if let p = model.point, let text = Self.text(atX: p.x, axis: axis) {
            let size = CGSize(width: Self.labelWidth(text), height: Self.labelHeight)
            let o = Self.origin(for: p, label: size, width: axis.width, height: height)
            Text(text)
                .font(LyraDS.Font.frequency(size: 11))
                .foregroundStyle(LyraDS.Palette.textPrimary)
                .lineLimit(1).fixedSize()
                .frame(width: size.width, height: size.height)
                .background(Capsule().fill(LyraDS.Palette.void.opacity(0.8)))
                .offset(x: o.x, y: o.y)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
