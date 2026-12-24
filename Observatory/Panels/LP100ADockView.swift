import SwiftUI

// The LP-100A meter, docked at the bottom of the console's right column: a header with the link
// state, the display style and scale, Connect and the setup, above one of four display styles
// (LP100AStyleViews.swift). It only reads an external meter; nothing here keys the radio.

enum LP100AFormat {
    /// "1457 W", "48.2 W", "3.25 W".
    static func watts(_ w: Double) -> String {
        if w >= 100 { return String(format: "%.0f W", w) }
        if w >= 10 { return String(format: "%.1f W", w) }
        return String(format: "%.2f W", w)
    }

    /// "R 48.7  X +7.9 Ω" (sign kept, so capacitive shows −).
    static func rx(_ r: LP100AReading) -> String {
        String(format: "%.1f %@ j%.1f Ω", r.resistanceOhm, r.reactanceOhm < 0 ? "−" : "+", abs(r.reactanceOhm))
    }

    static func z(_ r: LP100AReading) -> String {
        String(format: "%.1f Ω ∠ %@%.1f°", r.impedanceOhm, r.phaseDeg < 0 ? "−" : "", abs(r.phaseDeg))
    }

    static func swr(_ swr: Double?) -> String {
        guard let swr, swr >= 1 else { return "—" }
        return String(format: swr >= 10 ? "%.0f" : "%.2f", swr)
    }

    /// 0…1 along a bar of full scale `full`.
    static func fraction(_ w: Double, full: Double) -> Double {
        full > 0 ? min(max(w / full, 0), 1) : 0
    }

    static func stateText(_ s: LP100AModel.LinkState) -> String {
        switch s {
        case .off: "Off"
        case .connecting: "Connecting…"
        case .live: "Live"
        case .silent: "No reply"
        case .retrying(_, let secs): "Retrying in \(secs) s"
        }
    }
}

/// The LP-100A at the bottom of the console's right column: a header row with the link state,
/// the display style and scale, Connect, the setup and close, above one of the four styles.
struct LP100ADockView: View {
    @Bindable var model: LP100AModel
    /// Hides the meter (the console's tool toggle, so the top bar's chip follows).
    let close: () -> Void
    /// Opens the antenna sweep window.
    var openSweep: @MainActor () -> Void = { NativePanels.shared.toggle("LP-100A Sweep") }
    /// In a card, which has its own title, close button and glass.
    var inCard = false
    @State private var showSetup = false
    /// Folded to its header, like the column's other sections.
    @AppStorage(ConsoleCollapsibleSection<EmptyView>.storageKey("LP-100A")) private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if inCard || !collapsed { meter }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(DockPanel(on: !inCard))
        .onAppear { model.refreshPorts() }
    }

    @ViewBuilder private var meter: some View {
        if model.state == .off && model.reading == nil && model.settings.serialPath.isEmpty
            && model.settings.transport == .serial {
            Text("Choose the meter's serial port with the gear, then Connect.")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
        }
        Group {
            switch model.settings.style {
            case .crossNeedle: LP100ACrossNeedleView(model: model)
            case .barMeter: LP100ABarMeterView(model: model)
            case .dashboard: LP100ADashboardView(model: model)
            case .meterFields: LP100AMeterFieldsView(model: model)
            }
        }
        .opacity(model.state == .live || model.reading == nil ? 1 : 0.6)
        if let err = model.lastError {
            Label(err, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.yellow)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stateColor: Color {
        switch model.state {
        case .live: LyraDS.Palette.green
        case .silent, .connecting, .retrying: LyraDS.Palette.yellow
        case .off: LyraDS.Palette.textDim
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            if !inCard { Button {
                withAnimation(.easeInOut(duration: 0.15)) { collapsed.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    ConsoleDisclosureChevron(collapsed: collapsed)
                    Text("LP-100A")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.99)
                        .foregroundStyle(LyraDS.Palette.textMuted)
                        .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "Show the meter" : "Fold the meter to this line") }
            Circle().fill(stateColor).frame(width: 7, height: 7)
            Text(LP100AFormat.stateText(model.state))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(stateColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .help(subtitle)
            Spacer(minLength: 2)
            Menu {
                Picker("Style", selection: $model.settings.style) {
                    ForEach(LP100ADisplayStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Scale", selection: $model.settings.scaleW) {
                    ForEach(LP100AMeterMath.scaleChoices, id: \.self) { Text(LP100AMeterMath.scaleTitle($0)).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Display style (\(model.settings.style.title)) and power scale")
            Button { model.wanted ? model.disconnect() : model.connect() } label: { Image(systemName: "power") }
                .buttonStyle(ConsoleChipButtonStyle(model.wanted ? .on : .plain, height: 22))
                .disabled(!model.wanted && !model.canConnect)
                .help(model.wanted ? "Disconnect: stop reading the meter" : "Connect: start reading the meter")
            Button { openSweep() } label: { Image(systemName: "chart.xyaxis.line") }
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                .help("Antenna sweep: SWR and impedance across a band")
            Button { showSetup.toggle() } label: { Image(systemName: "gearshape") }
                .buttonStyle(ConsoleChipButtonStyle(showSetup ? .on : .plain, height: 22))
                .help("Where the meter is connected")
                .popover(isPresented: $showSetup, arrowEdge: .leading) { setup.frame(width: 380) }
            if !inCard { Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                .help("Hide the LP-100A (the meter keeps reading for the Tuner)") }
        }
    }

    private var subtitle: String {
        guard let r = model.reading else { return "LP-100A vector wattmeter" }
        let call = r.callsign.isEmpty ? "" : "\(r.callsign) · "
        return "\(call)\(r.rangeText) range · \(r.modeText)"
    }

    // MARK: Setup

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Connection", selection: $model.settings.transport) {
                ForEach(LP100ATransportKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)
            switch model.settings.transport {
            case .serial:
                HStack {
                    Picker("Port", selection: $model.settings.serialPath) {
                        if model.settings.serialPath.isEmpty { Text("Choose…").tag("") }
                        if !model.settings.serialPath.isEmpty && !model.ports.contains(model.settings.serialPath) {
                            Text("\(model.settings.serialPath) (not plugged in)").tag(model.settings.serialPath)
                        }
                        ForEach(model.ports, id: \.self) { Text($0).tag($0) }
                    }
                    Button { model.refreshPorts() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                        .help("Look for serial ports again")
                }
                Picker("Baud", selection: $model.settings.baud) {
                    Text("115200 (firmware 1.2 and later)").tag(115_200)
                    Text("38400 (before 1.2)").tag(38_400)
                    Text("19200 (before 1.0.3)").tag(19_200)
                }
                .frame(maxWidth: 360)
            case .tcp:
                HStack {
                    TextField("Device server address", text: $model.settings.host, prompt: LoggerStyle.prompt("Device server address"))
                        .textFieldStyle(.lyraBox)
                    TextField("Port", value: $model.settings.port, format: .number.grouping(.never), prompt: LoggerStyle.prompt("Port"))
                        .textFieldStyle(.lyraBox)
                        .frame(width: 80)
                }
            }
            Stepper(value: $model.settings.pollMs, in: LP100AProtocol.pollRangeMs, step: 10) {
                Text("Poll every \(model.settings.pollMs) ms")
            }
            Toggle("Connect when Lyra starts", isOn: $model.settings.connectAtLaunch)
            Text("Changes to the port, baud or address apply the next time you connect.")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
        }
        .font(.system(size: 12))
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(LyraDS.Palette.surfaceElevated.opacity(0.6)))
    }
}

/// The console panel's surface, when the meter needs its own.
private struct DockPanel: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { if on { content.consolePanel() } else { content } }
}
