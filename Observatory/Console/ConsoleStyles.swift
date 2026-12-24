import SwiftUI

// MARK: - Chip buttons

enum ConsoleChipStyle: CaseIterable {
    case plain, on, sub, armed, warn, hot, dim
}

/// Standard console chip: 26 pt high, radius 7, 12 pt medium label.
struct ConsoleChipButtonStyle: ButtonStyle {
    let kind: ConsoleChipStyle
    let height: CGFloat
    let fullWidth: Bool

    init(_ kind: ConsoleChipStyle, height: CGFloat = 26, fullWidth: Bool = false) {
        self.kind = kind
        self.height = height
        self.fullWidth = fullWidth
    }

    private var text: Color {
        switch kind {
        case .plain: LyraDS.Palette.chipText
        case .on: LyraDS.Palette.cyan
        case .sub: LyraDS.Palette.chipSubText
        case .armed: LyraDS.Palette.green
        case .warn: LyraDS.Palette.yellow
        case .hot: LyraDS.Palette.pink
        case .dim: LyraDS.Palette.chipDimText
        }
    }

    private var border: Color {
        switch kind {
        case .plain, .dim: LyraDS.Palette.chipBorder
        case .on: LyraDS.Palette.cyan
        case .sub: LyraDS.Palette.purple
        case .armed: LyraDS.Palette.green
        case .warn: LyraDS.Palette.yellow
        case .hot: LyraDS.Palette.pink
        }
    }

    private var fill: Color {
        switch kind {
        case .plain: LyraDS.Palette.chipFill
        case .on: LyraDS.Palette.cyan.opacity(0.10)
        case .sub: LyraDS.Palette.purple.opacity(0.12)
        case .armed: LyraDS.Palette.green.opacity(0.08)
        case .warn: LyraDS.Palette.yellow.opacity(0.08)
        case .hot: LyraDS.Palette.pink.opacity(0.10)
        case .dim: LyraDS.Palette.chipDimFill
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(style: self, configuration: configuration)
    }

    /// Reads `isEnabled`, which a `ButtonStyle` cannot see directly: a disabled chip dims its text,
    /// border and glow and drops to 45% opacity.
    private struct ChipBody: View {
        let style: ConsoleChipButtonStyle
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isEnabled ? style.text : LyraDS.Palette.chipDimText)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(maxWidth: style.fullWidth ? .infinity : nil)
                .frame(height: style.height)
                .background(shape.fill(isEnabled ? style.fill : LyraDS.Palette.chipDimFill))
                .overlay(shape.strokeBorder(isEnabled ? style.border : LyraDS.Palette.chipBorder, lineWidth: 1))
                .shadow(color: isEnabled && style.kind == .on ? LyraDS.Palette.cyan.opacity(0.22) : .clear, radius: 6)
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
                .contentShape(shape)
        }
    }
}

// MARK: - VFO chip buttons

enum VFOChipStyle: CaseIterable {
    /// `.txDesignated` marks the transmit VFO outline-only; `.tx` (filled, glowing) means on air.
    case plain, active, cyan, txDesignated, tx

    /// Style of a VFO's RX/TX tag. Spec §5.2: TX tags light only when the radio reports on air,
    /// so the transmit VFO is outline-only in every other state.
    nonisolated static func txTag(isTxVFO: Bool, state: TransmitState) -> VFOChipStyle {
        guard isTxVFO else { return .plain }
        return MOXPresentation(state: state).isLit ? .tx : .txDesignated
    }
}

/// Compact monospaced chip used inside the VFO panels: 22 pt high, radius 5.
struct VFOChipButtonStyle: ButtonStyle {
    let kind: VFOChipStyle
    let fullWidth: Bool

    init(_ kind: VFOChipStyle, fullWidth: Bool = false) {
        self.kind = kind
        self.fullWidth = fullWidth
    }

    var text: Color {
        switch kind {
        case .plain: LyraDS.Palette.chipText
        case .active: LyraDS.Palette.yellow
        case .cyan: LyraDS.Palette.cyan
        case .txDesignated: LyraDS.Palette.pink
        case .tx: LyraDS.Palette.txText
        }
    }

    var border: Color {
        switch kind {
        case .plain: LyraDS.Palette.vchipBorder
        case .active: LyraDS.Palette.yellow
        case .cyan: LyraDS.Palette.cyan
        case .txDesignated, .tx: LyraDS.Palette.pink
        }
    }

    var fill: Color {
        switch kind {
        case .plain: LyraDS.Palette.vchipFill
        case .active: LyraDS.Palette.yellow.opacity(0.08)
        case .cyan: LyraDS.Palette.cyan.opacity(0.10)
        case .txDesignated: LyraDS.Palette.vchipFill
        case .tx: LyraDS.Palette.txFill
        }
    }

    var glow: (color: Color, radius: CGFloat)? {
        switch kind {
        case .cyan: (LyraDS.Palette.cyan.opacity(0.2), 5)
        case .tx: (LyraDS.Palette.pink.opacity(0.45), 6)
        default: nil
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(style: self, configuration: configuration)
    }

    /// Reads `isEnabled`, which a `ButtonStyle` cannot see directly: a disabled chip dims its text,
    /// border and glow and drops to 45% opacity.
    private struct ChipBody: View {
        let style: VFOChipButtonStyle
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
            let glow = isEnabled ? style.glow : nil
            configuration.label
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(0.55)
                .foregroundStyle(isEnabled ? style.text : LyraDS.Palette.chipDimText)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(maxWidth: style.fullWidth ? .infinity : nil)
                .frame(height: 22)
                .background(shape.fill(isEnabled ? style.fill : LyraDS.Palette.vchipFill))
                .overlay(shape.strokeBorder(isEnabled ? style.border : LyraDS.Palette.vchipBorder, lineWidth: 1))
                .shadow(color: glow?.color ?? .clear, radius: glow?.radius ?? 0)
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
                .contentShape(shape)
        }
    }
}

/// A VFO chip that is not a control: the RX/TX tag, drawn like a chip but never dimmed or pressed.
struct VFOChipLabel: View {
    let text: String
    let kind: VFOChipStyle

    var body: some View {
        let style = VFOChipButtonStyle(kind)
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .tracking(0.55)
            .foregroundStyle(style.text)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(shape.fill(style.fill))
            .overlay(shape.strokeBorder(style.border, lineWidth: 1))
            .shadow(color: style.glow?.color ?? .clear, radius: style.glow?.radius ?? 0)
    }
}

// MARK: - Panels

extension View {
    /// Standard console panel: `panelFill` (none in Lyra Glass), hairline border, radius 12.
    func consolePanel(padding: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return self
            .padding(padding)
            .background(shape.fill(LyraDS.Palette.panelFill))
            .overlay(shape.strokeBorder(LyraDS.Palette.panelBorder, lineWidth: 1))
    }

    /// VFO panel: vertical gradient, blue-tinted border (cyan when `highlighted`), top inner highlight.
    func vfoPanel(highlighted: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return self
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                shape.fill(LinearGradient(
                    colors: [LyraDS.Palette.vfoTop, LyraDS.Palette.vfoBottom],
                    startPoint: .top, endPoint: .bottom)))
            .overlay(
                shape.strokeBorder(
                    highlighted ? LyraDS.Palette.vfoBorderHighlight : LyraDS.Palette.vfoBorder,
                    lineWidth: 1))
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(LyraDS.Palette.vfoInnerHighlight)
                    .frame(height: 1)
                    .padding(.horizontal, 6)
            }
            .clipShape(shape)
            .shadow(color: highlighted ? LyraDS.Palette.vfoGlowHighlight : .clear, radius: 14)
    }
}

// MARK: - Section header

/// Uppercase tracked section title with an optional cyan detail on the right.
struct ConsoleSectionHeader: View {
    let title: String
    let detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.99)
                .foregroundStyle(LyraDS.Palette.textMuted)
            Spacer(minLength: 4)
            if let detail {
                Text(detail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LyraDS.Palette.cyan)
            }
        }
        .padding(.bottom, 8)
    }
}

/// A side-column section whose header folds it away. Click the header to hide or show what is
/// under it; each section remembers its state across launches (`console.collapsed.<title>`).
struct ConsoleCollapsibleSection<Content: View>: View {
    let title: String
    let detail: String?
    let content: Content
    @AppStorage private var collapsed: Bool

    init(_ title: String, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
        _collapsed = AppStorage(wrappedValue: false, Self.storageKey(title))
    }

    nonisolated static func storageKey(_ title: String) -> String { "console.collapsed.\(title)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { collapsed.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    ConsoleDisclosureChevron(collapsed: collapsed)
                    ConsoleSectionHeader(title, detail: detail)
                        .padding(.bottom, collapsed ? -8 : 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "Show \(title)" : "Hide \(title)")
            .accessibilityLabel(title)
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
            if !collapsed { content }
        }
    }
}

/// The small chevron in a collapsible header: right when folded, down when open.
struct ConsoleDisclosureChevron: View {
    let collapsed: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(LyraDS.Palette.textMuted)
            .rotationEffect(.degrees(collapsed ? 0 : 90))
            .frame(width: 10)
    }
}

#Preview("Console chips") {
    VStack(alignment: .leading, spacing: 12) {
        ConsoleSectionHeader("Chips", detail: "all kinds")
        HStack {
            ForEach(ConsoleChipStyle.allCases, id: \.self) { kind in
                Button("\(String(describing: kind))") {}
                    .buttonStyle(ConsoleChipButtonStyle(kind))
            }
        }
        HStack {
            ForEach(VFOChipStyle.allCases, id: \.self) { kind in
                Button("\(String(describing: kind))".uppercased()) {}
                    .buttonStyle(VFOChipButtonStyle(kind))
            }
        }
        Text("Panel").consolePanel()
        Text("VFO").foregroundStyle(LyraDS.Palette.textPrimary).vfoPanel(highlighted: false)
        Text("VFO hi").foregroundStyle(LyraDS.Palette.textPrimary).vfoPanel(highlighted: true)
    }
    .padding(20)
    .frame(width: 560)
    .background(LyraDS.Palette.void)
}
