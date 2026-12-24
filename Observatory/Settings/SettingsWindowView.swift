import SwiftUI

/// The native Settings window: a grouped, searchable sidebar of every Settings page, and the
/// selected page on the right.
struct SettingsWindowView: View {
    @Bindable var store: SettingsStore
    @Bindable var navigation: SettingsNavigation
    /// Pages made elsewhere, by id; nil for one leaves it to `page`.
    var otherPages: (@MainActor (String) -> AnyView?)?
    @State private var query = ""
    @FocusState private var searching: Bool

    /// The widest a page gets; lines longer than this are hard to follow.
    static var pageWidth: CGFloat { SettingsCatalog.isOne ? 700 : 1000 }
    static var sidebarWidth: CGFloat { SettingsCatalog.isOne ? 250 : 220 }

    private var categories: [SettingsCategory] { SettingsCatalog.current }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: Self.sidebarWidth)
            Rectangle().fill(LyraDS.Palette.panelBorder).frame(width: 1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LyraDS.Palette.void)
        .preferredColorScheme(.dark)
        .tint(LyraDS.Palette.cyan)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(SettingsGroup.allCases) { group in
                        let rows = categories.filter { $0.group == group && $0.matches(query) }
                        if !rows.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.rawValue.uppercased())
                                    .font(.system(size: 10, weight: .semibold))
                                    .tracking(0.9)
                                    .foregroundStyle(LyraDS.Palette.textDim)
                                    .padding(.leading, 8)
                                    .padding(.bottom, 2)
                                ForEach(rows) { sidebarRow($0) }
                            }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(.top, 14)
        .padding(.horizontal, 10)
        .background(LyraDS.Palette.surface)
    }

    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
            TextField("Search settings", text: $query, prompt: LoggerStyle.prompt("Search settings"))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(LyraDS.Palette.textPrimary)
                .focused($searching)
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(shape.fill(LyraDS.Palette.textBox))
        .overlay(TextBoxOutline(focused: searching))
    }

    private func sidebarRow(_ c: SettingsCategory) -> some View {
        let selected = navigation.selectedID == c.id
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button { navigation.selectedID = c.id } label: {
            HStack(spacing: 8) {
                Image(systemName: c.symbol)
                    .font(.system(size: 12))
                    .frame(width: 18)
                    .foregroundStyle(selected ? LyraDS.Palette.cyan : LyraDS.Palette.textMuted)
                Text(c.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? LyraDS.Palette.textPrimary : LyraDS.Palette.chipText)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(shape.fill(selected ? LyraDS.Palette.cyan.opacity(0.10) : .clear))
            .overlay(shape.strokeBorder(selected ? LyraDS.Palette.cyan.opacity(0.5) : .clear, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(c.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: - Detail

    private var selected: SettingsCategory {
        categories.first { $0.id == navigation.selectedID }
            ?? categories[0]
    }

    private var detail: some View {
        let c = selected
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: c.symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(LyraDS.Palette.cyan)
                    .neonGlow(LyraDS.Palette.cyan, radius: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(LyraDS.Palette.textPrimary)
                    Text(c.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(LyraDS.Palette.textMuted)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            Rectangle().fill(LyraDS.Palette.panelBorder).frame(height: 1)
            GeometryReader { room in
                let width = min(room.size.width - 40, Self.pageWidth)
                ScrollView(.vertical) {
                    (otherPages?(c.id) ?? AnyView(page(c)))
                        .environment(\.settingsPageWidth, width)
                        .frame(width: max(width, 0), alignment: .leading)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.visible)
            }
        }
        .id(c.id)
    }

    @ViewBuilder
    private func page(_ c: SettingsCategory) -> some View {
        switch c.id {
        case "visuals": VisualsSettingsPane(store: store)
        case "dsp": DspSettingsPane(store: store)
        case "weather": WeatherSettingsPane(store: store)
        case "apps": AppsSettingsPane(store: store)
        case "meter": MeterSettingsPane(store: store)
        case "noise": NoiseSettingsPane(store: store)
        case "calibration": CalibrationSettingsPane(store: store)
        case "audio": AudioSettingsPane(store: store)
        case "recording": RecordingSettingsPane(store: store)
        case "profiles": ProfilesSettingsPane(store: store)
        case "backup": BackupSettingsPane(store: store)
        case "network": NetworkSettingsPane(store: store)
        case "mcp": McpSettingsPane(store: store)
        case "tuner": TunerSettingsPane(store: store)
        case "vox": VoxSettingsPane(store: store)
        case "tx": TxSettingsPane(store: store)
        case "cw": CwSettingsPane(store: store)
        case "pagain": PaGainSettingsPane(store: store)
        case "filters": FiltersSettingsPane(store: store)
        case "hardware": HardwareSettingsPane(store: store)
        default: EmptyView()
        }
    }
}

/// Which page the window shows; shared with the window controller so the console can open a
/// given page.
@MainActor
@Observable
final class SettingsNavigation {
    var selectedID: String

    init(selectedID: String = "visuals") {
        self.selectedID = selectedID
    }
}

#Preview("Settings window") {
    SettingsWindowView(store: SettingsStore(backend: MockSettingsBackend()),
                       navigation: SettingsNavigation())
        .frame(width: 1180, height: 760)
}
