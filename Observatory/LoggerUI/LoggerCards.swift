import AppKit
import SwiftUI

// The logger's look: a Liquid Glass window holding bold iOS-style cards. Every colour, radius and
// control the logger's panels use is here, so the look changes in one place. Panels follow the
// system's light or dark appearance.

/// An app's own one-accent colours for the logger, in place of the set below. Lyra Glass sets them from its
/// colour scheme; Lyra Mac Edition leaves them nil. Set on the main thread only, where views read them.
@Observable
final class LoggerLook: @unchecked Sendable {
    struct Scheme: Equatable, Sendable {
        var accent, glassTop, glassBottom: Color
        /// Behind every box you type in. Cobalt's, unless the scheme gives its own.
        var textBox = Color(hex: "#1E222A")
    }
    static let shared = LoggerLook()
    var scheme: Scheme?
}

enum LoggerStyle {
    static var scheme: LoggerLook.Scheme? { LoggerLook.shared.scheme }

    // With a scheme, blue and green (chosen, connected, confirmed) are its accent, red still means trouble,
    // and the rest are greys.
    static var blue: Color { scheme?.accent ?? own.blue }
    static var green: Color { scheme?.accent ?? own.green }
    static var gold: Color { scheme == nil ? own.gold : pale }
    static var orange: Color { scheme == nil ? own.orange : pale }
    static var purple: Color { scheme == nil ? own.purple : own.gray }
    static let red = Color(hex: "#E9382D")
    static let gray = own.gray

    private static let own = (blue: Color(hex: "#1769F2"), green: Color(hex: "#25B455"), gold: Color(hex: "#F0AE1B"),
                              orange: Color(hex: "#FF9100"), purple: Color(hex: "#8E4BE0"), gray: Color(hex: "#5B6275"))
    // Deep enough for white text on a coloured card.
    static var deepGreen: Color { scheme == nil ? Color(hex: "#178A40") : own.gray }
    static var deepOrange: Color { scheme == nil ? Color(hex: "#C45A00") : own.gray }

    private static let pale = Color(white: 0.78)

    static var ink: Color { scheme == nil ? ownInk : .white }
    static var secondary: Color { scheme == nil ? ownSecondary : Color(white: 0.7) }
    static var card: Color { scheme == nil ? ownCard : .white.opacity(0.07) }
    static var field: Color { scheme == nil ? ownField : .white.opacity(0.09) }
    static var line: Color { scheme == nil ? ownLine : .white.opacity(0.14) }
    /// Behind every box you type in. `TextBoxOutline` goes round it.
    static var textBox: Color { scheme?.textBox ?? ownField }
    /// What an empty box suggests typing.
    static var placeholder: Color { scheme == nil ? ownSecondary.opacity(0.7) : Color(white: 0.6) }
    /// The prompt of a field outside the logbook: the system's own, or in a scheme `placeholder`'s grey, so that an
    /// empty box never looks filled in.
    static func prompt(_ text: String) -> Text { scheme == nil ? Text(text) : Text(text).foregroundStyle(placeholder) }

    private static let ownInk = adaptive(light: 0x1C1F2A, dark: 0xF2F4FA)
    private static let ownSecondary = adaptive(light: 0x5D6476, dark: 0xA6AEC4)
    private static let ownCard = adaptive(light: 0xFFFFFF, dark: 0x1D2130)
    private static let ownField = adaptive(light: 0xEEF0F6, dark: 0x2A2F42)
    private static let ownLine = adaptive(light: 0xDFE2EA, dark: 0x363C52)

    /// What a raised control is filled with: whatever is switched on wears the accent, unless it is trouble.
    static func bold(_ color: Color) -> Color { scheme == nil || color == red ? color : blue }
    /// Text on that fill. A scheme's accents are light, so theirs is black.
    static func onBold(_ color: Color) -> Color { scheme == nil || color == red ? .white : .black }
    /// A coloured card, which a scheme keeps plain unless it is trouble.
    static func cardFill(_ fill: Color?) -> Color? { scheme == nil || fill == red ? fill : nil }

    static let cardRadius: CGFloat = 22
    static var fieldRadius: CGFloat { scheme == nil ? 12 : 9 }
    static let gap: CGFloat = 12

    static func text(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

// MARK: - Window

/// What a logger window shows behind its cards: the desktop through glass, with a wash of colour.
struct LoggerBackdrop: View {
    var body: some View {
        ZStack {
            WindowGlass()
            if let s = LoggerStyle.scheme {
                LinearGradient(colors: [s.glassTop.opacity(0.78), s.glassBottom.opacity(0.88)], startPoint: .top, endPoint: .bottom)
            } else {
                LinearGradient(colors: [LoggerStyle.orange.opacity(0.18), LoggerStyle.purple.opacity(0.24),
                                        LoggerStyle.blue.opacity(0.28)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }

    private struct WindowGlass: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .underWindowBackground
            view.blendingMode = .behindWindow
            view.state = .active
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

extension EnvironmentValues {
    /// The title of the app's own card a logger panel is drawn in. Its cards are then plain sections of that
    /// card, and one with the same title leaves its title out. Nil in a window of its own.
    @Entry var loggerHostTitle: String?
}

/// A panel's cards, stacked with the standard gaps. Put a scroll view or table inside a card, not
/// around the frame, unless the whole panel scrolls (`scrolls`).
struct LoggerPanelFrame<Content: View>: View {
    @Environment(\.loggerHostTitle) private var host
    var scrolls = false
    @ViewBuilder let content: Content

    var body: some View {
        if scrolls {
            ScrollView { stack }
        } else {
            stack.frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: LoggerStyle.gap) { content }
            .padding(host == nil ? LoggerStyle.gap : 0)
            .font(LoggerStyle.text(13))
            .foregroundStyle(LoggerStyle.ink)
            .tint(LoggerStyle.blue)
    }
}

// MARK: - Cards

/// A rounded card with an app-style icon, a bold title, quieter detail text and trailing controls.
/// `fill` makes a coloured card with white text; without it the card is plain.
struct LoggerCard<Trailing: View, Content: View>: View {
    let title: String
    let icon: String
    let tint: Color
    let detail: String?
    let fill: Color?
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let content: Content
    @Environment(\.loggerHostTitle) private var host

    init(_ title: String, icon: String, tint: Color = LoggerStyle.blue, detail: String? = nil,
         fill: Color? = nil, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.detail = detail
        self.fill = LoggerStyle.cardFill(fill)
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        if host != nil && fill == nil {
            VStack(alignment: .leading, spacing: 8) {
                // No empty row over a card that has nothing to say there.
                if detail != nil || Trailing.self != EmptyView.self || title.caseInsensitiveCompare(host ?? "") != .orderedSame {
                    HStack(spacing: 8) {
                        if title.caseInsensitiveCompare(host ?? "") != .orderedSame {
                            Text(title).font(LoggerStyle.text(13, .heavy)).lineLimit(1).accessibilityAddTraits(.isHeader)
                        }
                        if let detail {
                            Text(detail).font(LoggerStyle.text(12, .semibold)).lineLimit(1).foregroundStyle(LoggerStyle.secondary)
                        }
                        Spacer(minLength: 8)
                        trailing
                    }
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(LoggerStyle.ink)
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(fill == nil && (LoggerStyle.scheme == nil || tint == LoggerStyle.red)
                                    ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(.white.opacity(0.22)),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).font(LoggerStyle.text(15, .heavy)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail).font(LoggerStyle.text(12, .semibold)).lineLimit(1)
                        .foregroundStyle(fill == nil ? AnyShapeStyle(LoggerStyle.secondary) : AnyShapeStyle(.white.opacity(0.85)))
                }
                Spacer(minLength: 8)
                trailing
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(fill == nil ? LoggerStyle.ink : .white)
        .background {
            let shape = RoundedRectangle(cornerRadius: LoggerStyle.cardRadius, style: .continuous)
            shape.fill(fill.map { AnyShapeStyle($0.gradient) } ?? AnyShapeStyle(LoggerStyle.card.opacity(0.94)))
                .overlay(shape.strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.16), radius: 9, y: 5)
        }
    }
}

extension LoggerCard where Trailing == EmptyView {
    init(_ title: String, icon: String, tint: Color = LoggerStyle.blue, detail: String? = nil,
         fill: Color? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, icon: icon, tint: tint, detail: detail, fill: fill, trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Controls

/// The rounded box a control sits in, with its small label inside at the top.
struct LoggerFieldBox<Content: View>: View {
    let label: String
    var focused = false
    @ViewBuilder let content: Content
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased())
                .font(LoggerStyle.text(9.5, .bold))
                .tracking(0.4)
                .foregroundStyle(LoggerStyle.secondary)
                .accessibilityHidden(true)
            content
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(LoggerStyle.ink)
        .background(LoggerStyle.textBox, in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
        .overlay(TextBoxOutline(focused: focused, radius: LoggerStyle.fieldRadius, own: (focused ? LoggerStyle.blue : .clear, 2)))
        .opacity(isEnabled || LoggerStyle.scheme == nil ? 1 : TextBoxOutline.disabledOpacity)
    }
}

extension View {
    /// The font of a text field, which then always has the height of its own text.
    func textBoxFont(_ size: CGFloat, _ weight: Font.Weight) -> some View { modifier(TextBoxFont(size: size, weight: weight)) }
}

/// SwiftUI remembers the line height of a font by where the font is in memory. Now and then a new font is where another
/// one was, and a text field gets the height of that one's text: too low, and the letters are cut off at the bottom.
/// Such a field asks again with a font smaller by a hair, which is another font to SwiftUI and looks the same. The room
/// for it is always right, so nothing around it moves.
private struct TextBoxFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    /// How many hairs smaller the font is. Ten fonts are enough to go round.
    @State private var hairs = 0
    /// The wrong heights in a row. After nine it gives up, until one is right.
    @State private var misses = 0
    private static var heights: [CGFloat: CGFloat] = [:]

    func body(content: Content) -> some View {
        let height = Self.height(size), asked = size - CGFloat(hairs) * 0.001
        content.font(LoggerStyle.text(asked, weight))
            // The font's size is in it, as the next font could be given the same wrong height.
            .onGeometryChange(for: CGSize.self) { CGSize(width: asked, height: $0.size.height) } action: {
                if abs($0.height - height) <= 0.5 { misses = 0 } else if misses < 9 { (misses, hairs) = (misses + 1, (hairs + 1) % 10) }
            }
            .frame(height: height, alignment: .top)
    }

    private static func height(_ size: CGFloat) -> CGFloat {
        if let known = heights[size] { return known }
        let height = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: size))
        heights[size] = height
        return height
    }
}

/// The outline of a box you type in. In a scheme it is one thin line on every box, and the accent round the
/// box being typed in. `own` is what the box has without a scheme.
struct TextBoxOutline: View {
    var focused = false
    var radius: CGFloat = 7
    var own: (color: Color, width: CGFloat) = (LyraDS.Palette.chipBorder, 1)

    static let disabledOpacity = 0.6

    var body: some View {
        let line: (color: Color, width: CGFloat) = LoggerStyle.scheme == nil ? own : focused ? (LoggerStyle.blue, 2) : (LoggerStyle.line, 1)
        RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(line.color, lineWidth: line.width)
    }
}

/// The system's rounded box, or in a scheme the same box as every other one you type in.
/// SwiftUI asks for it on the main thread but does not declare that, hence `@preconcurrency`.
struct LyraBoxTextFieldStyle: @preconcurrency TextFieldStyle {
    @MainActor func _body(configuration: TextField<Self._Label>) -> some View { Box(field: configuration) }

    private struct Box<Field: View>: View {
        let field: Field
        @FocusState private var focused: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            if LoggerStyle.scheme == nil {
                field.textFieldStyle(.roundedBorder)
            } else {
                field.textFieldStyle(.plain)
                    .focused($focused)
                    .foregroundStyle(LoggerStyle.ink)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    // A click beside the text starts typing too, as in the system's box.
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(LoggerStyle.textBox).onTapGesture { focused = true })
                    .overlay(TextBoxOutline(focused: focused).allowsHitTesting(false))
                    .opacity(isEnabled ? 1 : TextBoxOutline.disabledOpacity)
            }
        }
    }
}

extension TextFieldStyle where Self == LyraBoxTextFieldStyle {
    static var lyraBox: LyraBoxTextFieldStyle { .init() }
}

/// A text field in a labelled box. `size` is the text size: 14 for details, larger for the call.
struct LoggerField: View {
    let label: String
    @Binding var text: String
    var prompt = ""
    var size: CGFloat = 14
    @FocusState private var focused: Bool

    init(_ label: String, text: Binding<String>, prompt: String = "", size: CGFloat = 14) {
        self.label = label
        _text = text
        self.prompt = prompt
        self.size = size
    }

    var body: some View {
        LoggerFieldBox(label: label, focused: focused) {
            TextField(label, text: $text, prompt: Text(prompt).font(LoggerStyle.text(size * 0.86)).foregroundStyle(LoggerStyle.placeholder))
                .textFieldStyle(.plain)
                .labelsHidden()
                .textBoxFont(size, .bold)
                .focused($focused)
        }
    }
}

/// A raised button that sinks when pressed. `.bold(colour)` for the card's main action.
struct LoggerButtonStyle: ButtonStyle {
    enum Kind { case bold(Color), plain }
    var kind: Kind = .plain
    var fullWidth = false
    @Environment(\.isEnabled) private var enabled

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        let pressed = configuration.isPressed
        if LoggerStyle.scheme != nil {
            flat(configuration)
        } else {
            configuration.label
                .font(LoggerStyle.text(13, .bold))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 28)
                .foregroundStyle(ink)
                .background {
                    switch kind {
                    case .bold(let asked):
                        let color = LoggerStyle.bold(asked)
                        ZStack {
                            shape.fill(color).overlay(shape.fill(.black.opacity(0.32))).offset(y: pressed ? 0 : 2.5)
                            shape.fill(color.gradient)
                            shape.strokeBorder(.white.opacity(0.35), lineWidth: 0.75)
                        }
                    case .plain:
                        shape.fill(LoggerStyle.field).overlay(shape.strokeBorder(LoggerStyle.line, lineWidth: 0.75))
                    }
                }
                .offset(y: pressed ? 2 : 0)
                .opacity(enabled ? 1 : 0.45)
                .contentShape(shape)
        }
    }

    /// Lyra Glass's own pill: flat, and lit only when it is on.
    private func flat(_ configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let fill: Color = if case .bold(let color) = kind { LoggerStyle.bold(color) } else { LoggerStyle.field }
        return configuration.label
            .font(LoggerStyle.text(12.5, .heavy)).lineLimit(1)
            .padding(.horizontal, 11)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 26)
            .foregroundStyle(ink)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(LoggerStyle.line, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(shape)
    }

    private var ink: Color { if case .bold(let color) = kind { LoggerStyle.onBold(color) } else { LoggerStyle.ink } }
}

extension ButtonStyle where Self == LoggerButtonStyle {
    static var loggerPlain: LoggerButtonStyle { LoggerButtonStyle() }
    static func loggerBold(_ color: Color = LoggerStyle.blue, fullWidth: Bool = false) -> LoggerButtonStyle {
        LoggerButtonStyle(kind: .bold(color), fullWidth: fullWidth)
    }
}

/// An on/off chip.
struct LoggerChip: View {
    let title: String
    let isOn: Bool
    var color = LoggerStyle.blue
    let action: () -> Void

    init(_ title: String, isOn: Bool, color: Color = LoggerStyle.blue, action: @escaping () -> Void) {
        self.title = title
        self.isOn = isOn
        self.color = color
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(LoggerButtonStyle(kind: isOn ? .bold(color) : .plain))
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A small coloured status label, such as "New DXCC".
struct LoggerPill: View {
    let text: String
    let color: Color

    init(_ text: String, color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(LoggerStyle.text(11, .bold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(LoggerStyle.ink)
            .background(color.opacity(0.28), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.7), lineWidth: 0.75))
    }
}

/// A label over a big number.
struct LoggerStat: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(LoggerStyle.text(22, .heavy)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(LoggerStyle.text(11, .semibold)).opacity(0.75).lineLimit(1).minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What a card says when it has nothing to show or something went wrong.
struct LoggerNote: View {
    enum Kind { case quiet, warning, problem, good }
    let text: String
    var kind: Kind = .quiet

    init(_ text: String, kind: Kind = .quiet) {
        self.text = text
        self.kind = kind
    }

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            switch kind {
            case .quiet: EmptyView()
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(LoggerStyle.orange)
            case .problem: Image(systemName: "xmark.octagon.fill").foregroundStyle(LoggerStyle.red)
            case .good: Image(systemName: "checkmark.circle.fill").foregroundStyle(LoggerStyle.green)
            }
        }
        .labelStyle(.titleAndIcon)
        .font(LoggerStyle.text(12, .semibold))
        .foregroundStyle(kind == .quiet ? LoggerStyle.secondary : LoggerStyle.ink)
    }
}
