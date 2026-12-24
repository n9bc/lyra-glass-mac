import SwiftUI

/// The TX Combinator: a 5-band multiband compressor with a spectral balance control (SBC).
/// Bound to the engine's CombinatorModel ("combinator"); it shapes mic audio only and never keys
/// the radio. Ranges match the Qt panel.
struct CombinatorPanelView: View {
    let combinator: PanelObjectStore
    let engine: PanelObjectStore

    /// One colour per band, low to high, as the Qt panel drew them.
    nonisolated static let bandColors: [Color] =
        ["#FF5A6E", "#FFA642", "#E070D0", "#8A7CFF", "#22D3EE"].map { Color(hex: $0) }
    /// The gain-reduction meters' full scale.
    nonisolated static let meterSpanDb = 18.0

    nonisolated static func color(_ band: Int) -> Color {
        LyraDS.Palette.schemed(bandColors[min(max(band, 0), bandColors.count - 1)])
    }

    /// How much of a meter a reduction fills, 0…1.
    nonisolated static func meterFill(reductionDb: Double) -> Double {
        min(max(reductionDb / meterSpanDb, 0), 1)
    }

    private var on: Binding<Bool> {
        Binding(get: { !combinator.bool("bypass") }, set: { combinator.set("bypass", .bool(!$0)) })
    }

    var body: some View {
        let dimmed = combinator.bool("bypass")
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader("Combinator", subtitle: "5-band multiband comp",
                        warning: txRackBypassNote(mode: engine.string("mode"))) {
                PanelOnChip(isOn: on, what: "the Combinator")
            }
            VStack(alignment: .leading, spacing: 8) {
                PanelSliderRow("Mix", value: Binding(
                    get: { combinator.double("mix") * 100 },
                    set: { combinator.set("mix", .double($0 / 100)) }),
                    in: 0...100, unit: "%", help: "How much compressed signal is blended in")
                PanelSliderRow("Attack", value: combinator.doubleBinding("attackMs"),
                               in: 0...120, unit: "ms")
                PanelSliderRow("Release", value: combinator.doubleBinding("releaseMs"),
                               in: 20...2000, unit: "ms")
                PanelSliderRow("Ratio", value: combinator.doubleBinding("ratio"),
                               in: 1...10, step: 0.1, decimals: 1, unit: ":1")
                PanelSliderRow("Threshold", value: combinator.doubleBinding("threshDb"),
                               in: -40...0, step: 0.5, decimals: 1, unit: "dB")
                PanelSliderRow("Makeup", value: combinator.doubleBinding("makeupDb"),
                               in: -10...10, step: 0.5, decimals: 1, unit: "dB")
                PanelSliderRow("X-Over", value: combinator.doubleBinding("xover"),
                               in: -30...30, help: "Shifts the band split points")
            }
            .consolePanel(padding: 12)
            .opacity(dimmed ? 0.5 : 1)
            PanelStageCard("SBC", subtitle: "Spectral balance", isOn: combinator.boolBinding("sbcEnabled")) {
                PanelSliderRow("Speed", value: combinator.doubleBinding("sbcSpeed"), in: 0...10)
            }
            .opacity(dimmed ? 0.5 : 1)
            bands
                .opacity(dimmed ? 0.5 : 1)
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    private var bands: some View {
        let count = max(combinator.int("numBands"), 0)
        let selected = combinator.int("selectedBand")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(0..<count, id: \.self) { i in
                    bandColumn(i, selected: i == selected)
                }
            }
            if count > 0 { bandEditor(selected) }
        }
        .consolePanel(padding: 12)
    }

    /// A band's gain-reduction meter (it fills down from the top) over its name; click selects.
    private func bandColumn(_ i: Int, selected: Bool) -> some View {
        let color = Self.color(i)
        let reduction = combinator.read("bandReductionDb", .int(i))?.doubleValue ?? 0
        let name = combinator.read("bandName", .int(i))?.stringValue ?? "\(i + 1)"
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Button {
            combinator.set("selectedBand", .int(i))
        } label: {
            VStack(spacing: 4) {
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(color)
                            .frame(height: (geo.size.height - 4) * Self.meterFill(reductionDb: reduction))
                        Spacer(minLength: 0)
                    }
                    .padding(2)
                }
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 3).fill(LyraDS.Palette.schemed(Color(hex: "#0B141B"), .white.opacity(0.08))))
                Text(name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? color : LyraDS.Palette.chipText)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(shape.fill(selected ? color.opacity(0.10) : Color.clear))
            .overlay(shape.strokeBorder(selected ? color : LyraDS.Palette.chipBorder, lineWidth: selected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(String(format: "%@: %.1f dB of gain reduction. Click to edit this band.", name, reduction))
    }

    private func bandEditor(_ i: Int) -> some View {
        let name = combinator.read("bandName", .int(i))?.stringValue ?? "\(i + 1)"
        let enabled = Binding(
            get: { combinator.read("bandEnabled", .int(i))?.boolValue ?? false },
            set: { combinator.call("setBandEnabled", .int(i), .bool($0)) })
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle().fill(Self.color(i)).frame(width: 9, height: 9)
                Text("BAND \(name.uppercased())")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(LyraDS.Palette.chipSubText)
                LyraToggle(enabled.wrappedValue ? "On" : "Off", isOn: enabled, accent: LyraDS.Palette.cyan)
                Spacer(minLength: 0)
            }
            PanelSliderRow("Threshold", value: Binding(
                get: { combinator.read("bandThreshDb", .int(i))?.doubleValue ?? 0 },
                set: { combinator.call("setBandThreshDb", .int(i), .double($0)) }),
                in: -10...10, step: 0.5, decimals: 1, unit: "dB", help: "This band's offset from the threshold")
            PanelSliderRow("Gain", value: Binding(
                get: { combinator.read("bandGainDb", .int(i))?.doubleValue ?? 0 },
                set: { combinator.call("setBandGainDb", .int(i), .double($0)) }),
                in: -10...10, step: 0.5, decimals: 1, unit: "dB")
        }
    }
}
