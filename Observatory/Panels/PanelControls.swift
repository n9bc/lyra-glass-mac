import AppKit
import SwiftUI

// Building blocks the native tool panels share, in the console's neon theme: the panel header,
// a stage card with its on/off chip, and a slider row whose value can also be typed.

/// The panel's title row: a cyan title, a muted subtitle and, when set, a yellow warning (the
/// TX rack's "bypassed in DIGU").
extension EnvironmentValues {
    /// Whether a panel writes its own name. Lyra Glass's cards go without.
    @Entry var showsPanelTitles = true
    /// Why the radio won't transmit, in the engine's words, for the panels that key it. Only Lyra Glass gives it.
    @Entry var whyNotSending: (@MainActor () -> String?)? = nil
}

struct PanelHeader<Trailing: View>: View {
    @Environment(\.showsPanelTitles) private var showsTitle
    let title: String
    let subtitle: String?
    let warning: String?
    @ViewBuilder let trailing: Trailing

    init(_ title: String, subtitle: String? = nil, warning: String? = nil,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.warning = warning
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if showsTitle {
                Text(title.uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.99)
                    .foregroundStyle(LyraDS.Palette.cyan)
            }
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(LyraDS.Palette.textMuted)
            }
            if let warning {
                Text(warning)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LyraDS.Palette.yellow)
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

/// Why nothing goes out, when it doesn't: whole, on as many lines as it takes. Put it where nothing that is
/// clicked moves as it comes and goes.
struct WhyNotSending: View {
    @Environment(\.whyNotSending) private var why
    var body: some View {
        if let why = why?() {
            Text(why)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LyraDS.Palette.yellow)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A panel's master switch, for its header.
struct PanelOnChip: View {
    @Binding var isOn: Bool
    /// What it switches, for the tooltip ("the Combinator").
    let what: String

    var body: some View {
        Button(isOn ? "ON" : "OFF") { isOn.toggle() }
            .buttonStyle(ConsoleChipButtonStyle(isOn ? .on : .plain))
            .help(isOn ? "Bypass \(what)" : "Switch \(what) on")
    }
}

/// The TX rack's mode note: the engine bypasses the whole rack in the digital data modes, and
/// CW has no mic audio. Nil when the rack is shaping audio.
func txRackBypassNote(mode: String) -> String? {
    EqSide.tx.bypassedInMode(mode) ? "Bypassed in \(mode.uppercased())" : nil
}

/// A stage of a panel: a titled card whose ON chip switches the stage; its controls dim while
/// it is off.
struct PanelStageCard<Content: View>: View {
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool
    @ViewBuilder let content: Content

    init(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Button(isOn ? "ON" : "OFF") { isOn.toggle() }
                    .buttonStyle(ConsoleChipButtonStyle(isOn ? .on : .plain, height: 22))
                    .help(isOn ? "Switch \(title) off" : "Switch \(title) on")
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LyraDS.Palette.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(LyraDS.Palette.textMuted)
                    }
                }
                Spacer(minLength: 0)
            }
            content
                .opacity(isOn ? 1 : 0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel(padding: 12)
    }
}

/// A labelled slider across the row, with its value in a field that takes typing, the arrow keys
/// and the scroll wheel.
struct PanelSliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let decimals: Int
    let unit: String
    let help: String?

    init(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double = 1,
         decimals: Int = 0, unit: String = "", help: String? = nil) {
        self.label = label
        self._value = value
        self.range = range
        self.step = step
        self.decimals = decimals
        self.unit = unit
        self.help = help
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(LyraDS.Palette.chipText)
                .frame(width: 84, alignment: .leading)
            PanelTrack(value: $value, range: range, step: step)
                .frame(height: 22)
                .accessibilityLabel(label)
            SettingsNumberField(label, value: $value, range: range, step: step, decimals: decimals,
                                suffix: unit)
        }
        .help(help ?? "")
    }
}

/// A full-width neon track: drag sets the value from the pointer, Option-drag is ten times finer.
struct PanelTrack: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var accent: Color = LyraDS.Palette.cyan

    @State private var dragStart: Double?
    private static let thumb: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let usable = max(geo.size.width - Self.thumb, 1)
            let pos = Self.thumb / 2 + usable * ControlMath.fraction(value, in: range)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LyraDS.Palette.surfaceElevated)
                    .overlay(Capsule().strokeBorder(LyraDS.Palette.border, lineWidth: 1))
                    .frame(height: 4)
                Capsule()
                    .fill(LinearGradient(colors: [accent.opacity(0.35), accent],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: pos, height: 4)
                Circle()
                    .fill(accent)
                    .frame(width: Self.thumb, height: Self.thumb)
                    .neonGlow(accent, radius: 6)
                    .offset(x: pos - Self.thumb / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let start = dragStart ?? value
                    dragStart = start
                    if NSEvent.modifierFlags.contains(.option) {
                        value = ControlMath.dragAdjusted(start, deltaPoints: Double(g.translation.width),
                                                         in: range, step: step, fine: true)
                    } else {
                        let f = Double((g.location.x - Self.thumb / 2) / usable)
                        value = ControlMath.value(atFraction: f, in: range, step: step)
                    }
                }
                .onEnded { _ in dragStart = nil })
        }
    }
}

/// Lays its children out in rows, wrapping to a new row when the next one would not fit
/// (the Qt panels' `Flow`). Rows are left-aligned.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    /// Each child's origin for a given width, and the total size used.
    static func arrange(_ sizes: [CGSize], width: CGFloat, spacing: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, used: CGFloat = 0
        for s in sizes {
            if x > 0 && x + s.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            used = max(used, x - spacing)
            rowHeight = max(rowHeight, s.height)
        }
        return (origins, CGSize(width: used, height: sizes.isEmpty ? 0 : y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return Self.arrange(sizes, width: proposal.width ?? .infinity, spacing: spacing).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let origins = Self.arrange(sizes, width: bounds.width, spacing: spacing).origins
        for (view, (o, s)) in zip(subviews, zip(origins, sizes)) {
            view.place(at: CGPoint(x: bounds.minX + o.x, y: bounds.minY + o.y), proposal: ProposedViewSize(s))
        }
    }
}
