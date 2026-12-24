import SwiftUI

/// Right console column: propagation (its band chips also change band), band, mode, filter, and
/// the LP-100A wattmeter while its tool is on. Engine-owned selections render from the snapshot;
/// only the band-list tab (Ham, BC, Gen, Time) is local view state. Band, GEN, TIME, mode, filter
/// and BW lock send commands.
struct BandModeColumnView: View {
    let snapshot: RadioSnapshot
    let capabilities: BackendCapabilities
    let send: (RadioCommand) -> Void
    let lp100a: LP100AModel?

    init(snapshot: RadioSnapshot, capabilities: BackendCapabilities, send: @escaping (RadioCommand) -> Void,
         lp100a: LP100AModel? = nil) {
        self.snapshot = snapshot
        self.capabilities = capabilities
        self.send = send
        self.lp100a = lp100a
    }

    /// Propagation header detail: "Sample" while only this feed is sample data (when the whole
    /// console is sample data the status bar badge already says so); on the live feed, day or
    /// night and the feed's update time, "Fetching" before the first reading, or the error.
    nonisolated static func propagationDetail(_ capabilities: BackendCapabilities,
                                              _ p: PropagationSnapshot? = nil) -> String {
        if capabilities.status(.propagation) == .mocked {
            return capabilities.status(.connection) != .mocked ? "Sample" : "Follow off"
        }
        guard let p else { return "" }
        if p.sfi < 0 && p.updated.isEmpty { return p.error.isEmpty ? "Fetching\u{2026}" : "Feed unavailable" }
        let when = p.daylight.map { $0 ? "Day" : "Night" }
        return [when, p.updated.isEmpty ? nil : p.updated].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    /// The console band a propagation chip tunes to: the feed calls 11 m "11", the band list "CB".
    nonisolated static func bandToSelect(_ propagationBand: String) -> String {
        propagationBand == "11" ? "CB" : propagationBand
    }

    /// An index the feed reported, or a dash.
    nonisolated static func indexText(_ v: Int) -> String { v >= 0 ? "\(v)" : "\u{2014}" }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            BandModeColumnContent(snapshot: snapshot, capabilities: capabilities, send: send, lp100a: lp100a)
        }
        // Both columns overflow at 1280x800: show the scroller and flash it once so the cut-off reads as scrollable.
        .scrollIndicatorsFlash(onAppear: true)
        .background(ConsoleScrollerInstaller())
        .frame(width: ConsoleLayout.sideColumnWidth)
    }
}

struct BandModeColumnContent: View {
    let snapshot: RadioSnapshot
    let capabilities: BackendCapabilities
    let send: (RadioCommand) -> Void
    let lp100a: LP100AModel?

    /// Which band list is shown (Ham, BC, Gen…) is presentation only, so it stays local.
    @State private var tab: String

    init(snapshot: RadioSnapshot, capabilities: BackendCapabilities, send: @escaping (RadioCommand) -> Void,
         lp100a: LP100AModel? = nil) {
        self.snapshot = snapshot
        self.capabilities = capabilities
        self.send = send
        self.lp100a = lp100a
        _tab = State(initialValue: snapshot.band.selectedTab)
    }

    private static func color(_ q: PropagationQuality) -> Color {
        switch q {
        case .good: LyraDS.Palette.green
        case .fair: LyraDS.Palette.yellow
        case .poor: LyraDS.Palette.pink
        case .unknown: LyraDS.Palette.textDim
        }
    }

    /// The RX low-cut field's text while it is being edited; nil shows the engine's value.
    @State private var rxLowDraft: String?
    /// The TX low-cut field's text while it is being edited; nil shows the engine's value.
    @State private var txLowDraft: String?

    /// The TX bandwidth menu's widths (the Qt panel's SSB list), in Hz.
    nonisolated static let txBandwidthPresetsHz = [2100, 2400, 2700, 3000]

    /// The menu's labels, led by the current width when it is not a preset.
    nonisolated static func txBandwidthOptions(current: String) -> [String] {
        let base = txBandwidthPresetsHz.map(FilterPresets.label)
        return base.contains(current) ? base : [current] + base
    }

    /// The width a menu label stands for; nil for the custom (current) entry.
    nonisolated static func txBandwidthHz(forLabel label: String) -> Int? {
        txBandwidthPresetsHz.first { FilterPresets.label($0) == label }
    }

    var body: some View {
        VStack(spacing: ConsoleLayout.gap) {
            propagationSection
            bandSection
            modeSection
            filterSection
            if let lp100a, lp100a.settings.docked {
                LP100ADockView(model: lp100a) { send(.toggleTool("LP-100A")) }
            }
        }
        .frame(width: ConsoleLayout.sideColumnWidth)
    }

    /// The Band header's detail for the tab on show: the Ham band ("40 m"), the broadcast band
    /// ("49m BC"), the GEN slot that owns RX1, or the time station RX1 sits on; "" for none.
    nonisolated static func bandDetail(tab: String, _ b: BandSnapshot) -> String {
        switch tab {
        case "BC": return b.selectedBroadcastBand.isEmpty ? "" : "\(b.selectedBroadcastBand) BC"
        case "Gen": return b.genSlots.first { $0.slot == b.activeGenSlot }.map(\.title) ?? ""
        case "Time": return b.tunedTimeStation
        default: return Int(b.selectedBand) != nil ? "\(b.selectedBand) m" : b.selectedBand
        }
    }

    /// A frequency as the TIME status line writes it: "10.000 MHz".
    nonisolated static func megahertz(_ hz: Int64) -> String {
        String(format: "%.3f MHz", Double(hz) / 1_000_000)
    }

    /// Under a GEN chip: what it recalls ("10.000 AM").
    nonisolated static func genCaption(_ g: GenSlotChip) -> String {
        [String(format: "%.3f", Double(g.hz) / 1_000_000), g.mode].filter { !$0.isEmpty }.joined(separator: " ")
    }

    nonisolated static func genHelp(_ g: GenSlotChip) -> String {
        let name = g.label.isEmpty ? g.title : "\(g.title) (\(g.label))"
        return "\(name): \(megahertz(g.hz)) \(g.mode). Click to recall it on RX1; while it is lit, "
            + "tuning updates it. Right-click to reset it."
    }

    private var bandSection: some View {
        ConsoleCollapsibleSection("Band", detail: Self.bandDetail(tab: tab, snapshot.band)) {
            HStack(spacing: 4) {
                ForEach(snapshot.band.tabs, id: \.self) { name in
                    ConsoleChip(title: name, help: "\(name) bands", kind: tab == name ? .on : .plain,
                                height: 22, fullWidth: true,
                                status: name == "Ham" ? .available : capabilities.control(.bandTabs)) { tab = name }
                }
            }
            .padding(.bottom, 7)
            switch tab {
            case "BC": broadcastGrid
            case "Gen": genGrid
            case "Time": timeGrid
            default: hamGrid
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel()
    }

    private var hamGrid: some View {
        LazyVGrid(columns: consoleColumns(4), spacing: 5) {
            ForEach(snapshot.band.bands, id: \.self) { name in
                ConsoleChip(title: name, help: "Band \(name)", kind: snapshot.band.selectedBand == name ? .on : .plain,
                            fullWidth: true, status: capabilities.control(.band)) { send(.selectBand(name)) }
            }
        }
    }

    /// The shortwave broadcast meter bands; each keeps its own band memory, as a Ham band does.
    private var broadcastGrid: some View {
        LazyVGrid(columns: consoleColumns(4), spacing: 5) {
            ForEach(snapshot.band.broadcastBands, id: \.self) { name in
                ConsoleChip(title: name, help: "\(name) broadcast band",
                            kind: snapshot.band.selectedBroadcastBand == name ? .on : .plain,
                            fullWidth: true, status: capabilities.control(.band)) { send(.selectBand(name)) }
            }
        }
    }

    /// GEN1-3 general-coverage slots (Qt Gen row): click recalls, right-click resets.
    private var genGrid: some View {
        LazyVGrid(columns: consoleColumns(3), spacing: 5) {
            ForEach(snapshot.band.genSlots, id: \.slot) { g in
                VStack(spacing: 3) {
                    ConsoleChip(title: g.title, help: Self.genHelp(g),
                                kind: snapshot.band.activeGenSlot == g.slot ? .on : .plain,
                                fullWidth: true, status: capabilities.control(.band)) { send(.recallGenSlot(g.slot)) }
                        .contextMenu {
                            Button("Reset to default") { send(.resetGenSlot(g.slot)) }
                        }
                    Text(Self.genCaption(g))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.textMuted)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
    }

    /// The Qt TIME button (click cycles the stations, right-click restarts the cycle), then one
    /// chip per station whose menu holds its frequencies (the Qt right-click list).
    private var timeGrid: some View {
        VStack(spacing: 5) {
            ConsoleChip(title: "TIME \u{00B7} next station",
                        help: "HF time stations. Click to tune the next one; right-click to start the cycle over.",
                        fullWidth: true, status: capabilities.control(.band)) { send(.cycleTimeStation) }
                .contextMenu {
                    Button("Reset cycle to first entry") { send(.resetTimeCycle) }
                }
            LazyVGrid(columns: consoleColumns(3), spacing: 5) {
                ForEach(Array(snapshot.band.timeStations.enumerated()), id: \.element.id) { i, st in
                    timeStationMenu(i, st)
                }
            }
        }
    }

    private func timeStationMenu(_ index: Int, _ st: TimeStationChip) -> some View {
        let status = capabilities.control(.band)
        let help = "\(st.name): pick a frequency (\(st.mode))."
        return Menu {
            Section(st.name) {
                ForEach(Array(st.frequenciesHz.enumerated()), id: \.offset) { j, hz in
                    Button("\(Self.megahertz(hz)) \(st.mode)") { send(.tuneTimeStation(station: index, frequency: j)) }
                }
            }
        } label: {
            Text(st.id).lineLimit(1).minimumScaleFactor(0.7)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ConsoleChipButtonStyle(snapshot.band.tunedTimeStation == st.id ? .on : .plain, fullWidth: true))
        .accessibilityLabel(help)
        .disabled(ConsoleAvailability.isDisabled(status))
        .help(ConsoleAvailability.help(status, normal: help))
    }

    private var modeSection: some View {
        ConsoleCollapsibleSection("Mode", detail: ConsoleFormat.focusDetail(snapshot.focusedReceiver.mode.rawValue,
                                                                        focused: snapshot.session.focused)) {
            LazyVGrid(columns: consoleColumns(5), spacing: 5) {
                ForEach(RadioMode.allCases, id: \.self) { m in
                    ConsoleChip(title: m.rawValue, help: "Mode \(m.rawValue)", kind: snapshot.focusedReceiver.mode == m ? .on : .plain,
                                fullWidth: true, status: capabilities.control(.mode)) {
                        send(.setMode(snapshot.session.focused, m))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel()
    }

    /// Whole hertz from a field's text ("150", "150 Hz"); nil when there is no number.
    nonisolated static func parseHz(_ text: String?) -> Int? {
        guard let text else { return nil }
        let digits = text.lowercased().replacingOccurrences(of: "hz", with: "")
            .trimmingCharacters(in: .whitespaces)
        return Double(digits).flatMap { $0.isFinite ? Int($0.rounded()) : nil }
    }

    private func field(_ text: Binding<String>, _ help: String, status: CapabilityStatus,
                       onSubmit: @escaping () -> Void = {}) -> some View {
        TextField("", text: text)
            .onSubmit(onSubmit)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(LyraDS.Palette.textPrimary)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(LyraDS.Palette.barFill))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(LyraDS.Palette.chipBorder, lineWidth: 1))
            .disabled(ConsoleAvailability.isDisabled(status))
            .accessibilityLabel(help)
            .help(ConsoleAvailability.help(status, normal: help))
    }

    private func fieldLabel(_ s: String) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted).lineLimit(1)
    }

    private var filterSection: some View {
        let focused = snapshot.focusedReceiver
        return ConsoleCollapsibleSection("Filter", detail: ConsoleFormat.focusDetail(
                String(format: "RX %.1f kHz", Double(snapshot.focusedReceiver.filterHz) / 1000),
                focused: snapshot.session.focused)) {
            LazyVGrid(columns: consoleColumns(4), spacing: 5) {
                ForEach(FilterPresets.entries(mode: focused.mode, currentHz: focused.filterHz), id: \.hz) { entry in
                    ConsoleChip(title: entry.chipTitle, help: entry.chipHelp,
                                kind: focused.filterHz == entry.hz ? .on : .plain, fullWidth: true,
                                status: capabilities.control(.filterPreset)) {
                        send(.setFilter(snapshot.session.focused, hz: entry.hz))
                    }
                }
            }
            Grid(horizontalSpacing: 6, verticalSpacing: 0) {
                GridRow {
                    fieldLabel("RX lo").frame(width: 44, alignment: .leading)
                    field(Binding(get: { rxLowDraft ?? "\(snapshot.filter.rxLowHz) Hz" },
                                  set: { rxLowDraft = $0 }),
                          "RX low cut, 0 to 500 Hz (Return to apply)",
                          status: capabilities.control(.filterEdges)) {
                        if let hz = Self.parseHz(rxLowDraft) { send(.setFilterLow(hz)) }
                        rxLowDraft = nil
                    }
                    fieldLabel("TX lo").frame(width: 44, alignment: .leading)
                    field(Binding(get: { txLowDraft ?? "\(snapshot.filter.txLowHz) Hz" },
                                  set: { txLowDraft = $0 }),
                          "TX low cut, 0 to 500 Hz (Return to apply)",
                          status: capabilities.control(.txBandwidth)) {
                        if let hz = Self.parseHz(txLowDraft) { send(.setTxFilterLow(hz)) }
                        txLowDraft = nil
                    }
                }
            }
            .padding(.top, 8)
            HStack(spacing: 5) {
                let lockStatus = capabilities.control(.bwLock)
                Button { send(.setBandwidthLock(!snapshot.filter.bwLocked)) } label: {
                    HStack(spacing: 5) { Image(systemName: "link").font(.system(size: 11)); Text("BW lock") }
                }
                .buttonStyle(ConsoleChipButtonStyle(snapshot.filter.bwLocked ? .on : .plain))
                .disabled(ConsoleAvailability.isDisabled(lockStatus))
                .accessibilityLabel("Lock TX bandwidth to RX")
                .help(ConsoleAvailability.help(lockStatus, normal: "Lock TX bandwidth to RX"))
                Spacer(minLength: 0)
                fieldLabel("TX BW")
                ConsoleMenuChip(label: snapshot.filter.txBandwidthLabel, help: "TX bandwidth",
                                options: Self.txBandwidthOptions(current: snapshot.filter.txBandwidthLabel),
                                selection: Binding(get: { snapshot.filter.txBandwidthLabel }, set: { label in
                                    if let hz = Self.txBandwidthHz(forLabel: label) { send(.setTxBandwidth(hz)) }
                                }),
                                status: capabilities.control(.txBandwidth))
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel()
    }

    private var propagationSection: some View {
        let p = snapshot.propagation
        let status = capabilities.control(.propagation)
        return ConsoleCollapsibleSection("Propagation", detail: BandModeColumnView.propagationDetail(capabilities, p)) {
            Button { send(.refreshPropagation) } label: {
                HStack(spacing: 14) {
                    ForEach([("SFI", p.sfi), ("A", p.aIndex), ("K", p.kIndex)], id: \.0) { item in
                        HStack(spacing: 4) {
                            Text(item.0).foregroundStyle(LyraDS.Palette.textMuted)
                            Text(BandModeColumnView.indexText(item.1)).foregroundStyle(LyraDS.Palette.textPrimary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.clockwise").font(.system(size: 11))
                        .foregroundStyle(LyraDS.Palette.textMuted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.system(size: 13, design: .monospaced))
            .padding(.bottom, 8)
            .disabled(ConsoleAvailability.isDisabled(status))
            .help(ConsoleAvailability.help(status, normal: p.error.isEmpty
                ? "Solar indices from HamQSL. Click to refresh." : "Last fetch failed: \(p.error). Click to retry."))
            LazyVGrid(columns: consoleColumns(5), spacing: 5) {
                ForEach(p.bands, id: \.band) { c in
                    let color = Self.color(c.quality)
                    let target = BandModeColumnView.bandToSelect(c.band)
                    let bandStatus = snapshot.band.bands.contains(target) ? capabilities.control(.band)
                        : .unavailable("\(c.band) m is not in this radio's band list")
                    Button { send(.selectBand(target)) } label: {
                        VStack(spacing: 0) {
                            Text(c.band).font(.system(size: 11))
                            Text(c.quality.rawValue).font(.system(size: 11)).foregroundStyle(color)
                        }
                        .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .buttonStyle(ConsoleChipButtonStyle(.plain, height: 30, fullWidth: true))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(color, lineWidth: 1))
                    .accessibilityLabel("\(c.band) metre propagation \(c.quality.rawValue)")
                    .disabled(ConsoleAvailability.isDisabled(bandStatus))
                    .help(ConsoleAvailability.help(bandStatus, normal: "\(c.band) m: \(c.quality.rawValue). Click to go to \(c.band) m."))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .consolePanel()
    }
}

#Preview("Band and mode column, full height") {
    BandModeColumnView(snapshot: .sample, capabilities: .allMocked, send: { _ in })
        .frame(height: 760)
        .background(LyraDS.Palette.void)
}

#Preview("Band and mode column, 330 pt") {
    BandModeColumnView(snapshot: .sample, capabilities: .allMocked, send: { _ in })
        .frame(height: 330)
        .background(LyraDS.Palette.void)
}
