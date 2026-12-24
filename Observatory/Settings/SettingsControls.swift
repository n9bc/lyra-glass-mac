import AppKit
import SwiftUI

// The native Settings window's building blocks, in the console's neon theme: cards, labelled
// rows and the controls the classic dialog used (check boxes, spin boxes, combo boxes, colour
// swatches), restyled.

/// Width of the label column in a settings row.
private let settingsLabelWidth: CGFloat = 150

// MARK: - Layout

/// A titled card, styled like a console panel.
struct SettingsCard<Content: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if SettingsCatalog.isOne {
                    Text(title).font(LoggerStyle.text(15, .heavy)).foregroundStyle(LoggerStyle.ink).accessibilityAddTraits(.isHeader)
                } else {
                    Text(title.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.99)
                        .foregroundStyle(LyraDS.Palette.cyan)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .italic()
                        .foregroundStyle(LyraDS.Palette.textMuted)
                }
            }
            .padding(.bottom, 2)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsCardBox())
    }
}

/// A console panel, or the logbook's card where its pages share the window, so all of them match. On one of
/// the app's own cards it is only an outline, as a console panel is there, so that the card's shade shows.
private struct SettingsCardBox: ViewModifier {
    @Environment(\.loggerHostTitle) private var host

    func body(content: Content) -> some View {
        if SettingsCatalog.isOne && host == nil {
            let shape = RoundedRectangle(cornerRadius: LoggerStyle.cardRadius, style: .continuous)
            content.padding(14)
                .background(shape.fill(LoggerStyle.card.opacity(0.94)).overlay(shape.strokeBorder(.white.opacity(0.28), lineWidth: 0.75)))
        } else {
            content.consolePanel(padding: 14)
        }
    }
}

extension EnvironmentValues {
    /// How much room a settings page has across.
    @Entry var settingsPageWidth: CGFloat = 900
}

/// Two columns of cards side by side, or one under the other when the page is too narrow for both.
struct SettingsColumns<Content: View>: View {
    static var twoColumnWidth: CGFloat { 780 }
    @Environment(\.settingsPageWidth) private var width
    @ViewBuilder let content: Content

    var body: some View {
        let layout = width >= Self.twoColumnWidth
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
        layout { content }
    }
}

/// A sub-heading inside a card.
struct SettingsSubheading: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(LyraDS.Palette.chipSubText)
            .padding(.top, 6)
    }
}

/// A label on the left, its control on the right. `help` becomes the tooltip.
struct SettingsRow<Control: View>: View {
    let label: String
    let help: String?
    @ViewBuilder let control: Control

    init(_ label: String, help: String? = nil, @ViewBuilder control: () -> Control) {
        self.label = label
        self.help = help
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(LyraDS.Palette.chipText)
                .frame(width: settingsLabelWidth, alignment: .leading)
            control
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help(help ?? "")
    }
}

/// Small muted explanatory text.
struct SettingsNote: View {
    let text: String
    let tone: Color
    init(_ text: String, tone: Color = LyraDS.Palette.textMuted) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(tone)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Check box

/// The console's toggle with a cyan accent, for the classic dialog's check boxes.
struct SettingsCheck: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }

    var body: some View {
        LyraToggle(title, isOn: $isOn, accent: LyraDS.Palette.cyan)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

// MARK: - Number field

/// A themed spin box: − / value / +, the value editable by typing, the scroll wheel and arrow
/// keys stepping it. Clamps to `range`; `zeroText` replaces a value of 0 (the classic dialog's
/// "Off").
struct SettingsNumberField: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let decimals: Int
    let suffix: String
    let zeroText: String?

    @Environment(\.isEnabled) private var isEnabled
    @State private var text = ""
    @State private var editing = false
    @State private var scrollRemainder = 0.0
    @FocusState private var focused: Bool

    init(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1,
         decimals: Int = 0, suffix: String = "", zeroText: String? = nil) {
        self.label = label
        self._value = value
        self.range = range
        self.step = step
        self.decimals = decimals
        self.suffix = suffix
        self.zeroText = zeroText
    }

    /// Int-backed convenience.
    init(_ label: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int = 1,
         suffix: String = "", zeroText: String? = nil) {
        self.init(label,
                  value: Binding(get: { Double(value.wrappedValue) },
                                 set: { value.wrappedValue = Int($0.rounded()) }),
                  range: Double(range.lowerBound)...Double(range.upperBound),
                  step: Double(step), decimals: 0, suffix: suffix, zeroText: zeroText)
    }

    nonisolated static func format(_ v: Double, decimals: Int, suffix: String, zeroText: String?) -> String {
        if let zeroText, v == 0 { return zeroText }
        let number = decimals == 0 ? String(Int(v.rounded())) : String(format: "%.\(decimals)f", v)
        return suffix.isEmpty ? number : "\(number) \(suffix)"
    }

    /// The number in `text`, ignoring a suffix and surrounding spaces; nil when there is none.
    nonisolated static func parse(_ text: String) -> Double? {
        let allowed = Set("0123456789.-+")
        let digits = text.trimmingCharacters(in: .whitespaces).prefix { allowed.contains($0) }
        return Double(digits)
    }

    private var display: String {
        Self.format(value, decimals: decimals, suffix: suffix, zeroText: zeroText)
    }

    private func commit(_ v: Double) {
        let stepped = (v / step).rounded() * step
        value = ControlMath.clamp(stepped, to: range)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: 0) {
            stepButton("minus") { commit(value - step) }
            TextField(label, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(LyraDS.Palette.textPrimary)
                .multilineTextAlignment(.center)
                .frame(minWidth: 70)
                .focused($focused)
                .onSubmit { if let v = Self.parse(text) { commit(v) }; text = display }
                .onChange(of: focused) { _, isFocused in
                    if isFocused { text = Self.format(value, decimals: decimals, suffix: "", zeroText: nil) }
                    else { if let v = Self.parse(text) { commit(v) }; text = display }
                }
            stepButton("plus") { commit(value + step) }
        }
        .frame(height: 26)
        .background(shape.fill(LyraDS.Palette.textBox))
        .overlay(TextBoxOutline(focused: focused, own: (focused ? LyraDS.Palette.cyan : LyraDS.Palette.chipBorder, 1)))
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.45)
        .overlay(ScrollWheelCapture { dy in
            guard isEnabled else { return }
            scrollRemainder += dy
            let ticks = (scrollRemainder / 12).rounded(.towardZero)
            guard ticks != 0 else { return }
            scrollRemainder -= ticks * 12
            commit(value + ticks * step)
        })
        .onAppear { text = display }
        .onChange(of: value) { _, _ in if !focused { text = display } }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            commit(value + (press.key == .upArrow ? step : -step))
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(display)
        .accessibilityAdjustableAction { dir in
            commit(value + (dir == .increment ? step : -step))
        }
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(LyraDS.Palette.chipText)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Menu picker

/// A themed drop-down for the classic dialog's combo boxes. `options` pairs each stored value
/// with its title.
struct SettingsMenuPicker<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    @Environment(\.isEnabled) private var isEnabled

    init(_ label: String, selection: Binding<Value>, options: [(value: Value, title: String)]) {
        self.label = label
        self._selection = selection
        self.options = options
    }

    private var currentTitle: String {
        options.first { $0.value == selection }?.title ?? "—"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Menu {
            ForEach(options.indices, id: \.self) { i in
                Button {
                    selection = options[i].value
                } label: {
                    if options[i].value == selection {
                        Label(options[i].title, systemImage: "checkmark")
                    } else {
                        Text(options[i].title)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LyraDS.Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LyraDS.Palette.cyan)
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 150)
            .frame(height: 26)
            .background(shape.fill(LyraDS.Palette.chipFill))
            .overlay(shape.strokeBorder(LyraDS.Palette.chipBorder, lineWidth: 1))
            .contentShape(shape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
        .accessibilityValue(currentTitle)
    }
}

// MARK: - Colour

enum SettingsColor {
    /// "#rrggbb" to a colour; nil when malformed.
    nonisolated static func color(hex: String) -> Color? {
        guard let rgb = rgb(hex: hex) else { return nil }
        return Color(.sRGB, red: Double(rgb.r) / 255, green: Double(rgb.g) / 255,
                     blue: Double(rgb.b) / 255, opacity: 1)
    }

    nonisolated static func rgb(hex: String) -> (r: UInt8, g: UInt8, b: UInt8)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF))
    }

    /// The colour as lower-case "#rrggbb" (the form Qt's QColor::name() writes).
    @MainActor static func hex(_ color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
        let r = Int((ns.redComponent * 255).rounded())
        let g = Int((ns.greenComponent * 255).rounded())
        let b = Int((ns.blueComponent * 255).rounded())
        return String(format: "#%02x%02x%02x", max(0, min(255, r)), max(0, min(255, g)),
                      max(0, min(255, b)))
    }
}

/// A colour swatch that opens the system colour picker; the setting stores "#rrggbb".
struct SettingsColorWell: View {
    let label: String
    @Binding var hex: String

    init(_ label: String, hex: Binding<String>) {
        self.label = label
        self._hex = hex
    }

    var body: some View {
        HStack(spacing: 8) {
            ColorPicker(label, selection: Binding(
                get: { SettingsColor.color(hex: hex) ?? .black },
                set: { hex = SettingsColor.hex($0) }), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 44, height: 22)
            Text(hex.uppercased())
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(LyraDS.Palette.textMuted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }
}

/// The classic dialog's 18 solid-colour preset chips (warm, cool, accents).
struct SettingsColorPresets: View {
    @Binding var hex: String

    static let presets = [
        "#e53935", "#fb8c00", "#ffb300", "#fdd835", "#c0ca33", "#7cb342",
        "#26a69a", "#00acc1", "#039be5", "#1e88e5", "#3949ab", "#8e24aa",
        "#d81b60", "#ff7043", "#6d4c41", "#78909c", "#eceff1", "#ffffff",
    ]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 4), count: 6),
                  alignment: .leading, spacing: 4) {
            ForEach(Self.presets, id: \.self) { p in
                let selected = p.caseInsensitiveCompare(hex) == .orderedSame
                Button { hex = p } label: {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(SettingsColor.color(hex: p) ?? .black)
                        .frame(width: 26, height: 18)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(
                            selected ? LyraDS.Palette.cyan : LyraDS.Palette.chipBorder,
                            lineWidth: selected ? 2 : 1))
                }
                .buttonStyle(.plain)
                .help(p)
                .accessibilityLabel("Preset \(p)")
            }
        }
        .fixedSize()
    }
}

// MARK: - Palette preview

/// A weak (left) to strong (right) strip of a palette, drawn from the same LUT the spectrum
/// uses, or from the custom dark → base → bright ramp.
struct SettingsPalettePreview: View {
    let lut: [UInt8]
    let customBase: String?

    /// The custom ramp the classic dialog previews: black to the base hue by 65%, then 70% of
    /// the way to white.
    nonisolated static func customRamp(base: (r: UInt8, g: UInt8, b: UInt8)) -> [UInt8] {
        (0..<256).flatMap { i -> [UInt8] in
            let t = Double(i) / 255
            func ch(_ c: UInt8) -> UInt8 {
                let c = Double(c)
                let v = t <= 0.65 ? c * (t / 0.65) : c + (255 - c) * ((t - 0.65) / 0.35) * 0.7
                return UInt8(max(0, min(255, Int(v))))
            }
            return [ch(base.r), ch(base.g), ch(base.b)]
        }
    }

    private var colors: [Color] {
        let bytes: [UInt8]
        if let customBase, let rgb = SettingsColor.rgb(hex: customBase) {
            bytes = Self.customRamp(base: rgb)
        } else {
            bytes = lut
        }
        guard bytes.count >= 768 else { return [LyraDS.Palette.surfaceElevated] }
        return stride(from: 0, to: 256, by: 8).map { i in
            Color(.sRGB, red: Double(bytes[i * 3]) / 255, green: Double(bytes[i * 3 + 1]) / 255,
                  blue: Double(bytes[i * 3 + 2]) / 255, opacity: 1)
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .frame(width: 220, height: 14)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(LyraDS.Palette.chipBorder, lineWidth: 1))
            .help("Weak signal (left) → strong (right)")
            .accessibilityHidden(true)
    }
}

// MARK: - Text field

/// A themed one-line text field that commits on Return or when it loses focus, as the classic
/// dialog's line edits do (editingFinished). `secure` hides the text (API keys); `transform`
/// normalises what is stored (trim, upper-case).
struct SettingsTextField: View {
    let label: String
    @Binding var text: String
    let placeholder: String
    let secure: Bool
    let width: CGFloat
    let transform: (String) -> String

    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(_ label: String, text: Binding<String>, placeholder: String = "", secure: Bool = false,
         width: CGFloat = 220,
         transform: @escaping (String) -> String = { $0.trimmingCharacters(in: .whitespaces) }) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.secure = secure
        self.width = width
        self.transform = transform
    }

    /// Re-reads the binding after the write, so the field shows what was stored: a refused
    /// value reverts, a normalised one (upper-cased, clamped) shows as saved.
    private func commit() {
        let v = transform(draft)
        if v != text { text = v }
        draft = text
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Group {
            if secure {
                SecureField(placeholder, text: $draft, prompt: LoggerStyle.prompt(placeholder))
            } else {
                TextField(placeholder, text: $draft, prompt: LoggerStyle.prompt(placeholder))
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(LyraDS.Palette.textPrimary)
        .focused($focused)
        .onSubmit(commit)
        .onChange(of: focused) { _, f in if !f { commit() } }
        .onAppear { draft = text }
        .onChange(of: text) { _, t in if !focused { draft = t } }
        .padding(.horizontal, 8)
        .frame(width: width, height: 26)
        .background(shape.fill(LyraDS.Palette.textBox))
        .overlay(TextBoxOutline(focused: focused, own: (focused ? LyraDS.Palette.cyan : LyraDS.Palette.chipBorder, 1)))
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
    }
}
