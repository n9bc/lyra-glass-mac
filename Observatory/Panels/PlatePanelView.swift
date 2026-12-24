import SwiftUI

/// TX Plating: the plate reverb that adds ESSB "air". Bound to the engine's PlateModel ("plate");
/// it shapes mic audio only and never keys the radio. Ranges match the Qt panel.
struct PlatePanelView: View {
    let plate: PanelObjectStore
    let engine: PanelObjectStore

    /// The locked presets the engine offers (PlateModel::loadPreset).
    nonisolated static let presetCount = 2

    private var on: Binding<Bool> {
        Binding(get: { !plate.bool("bypass") }, set: { plate.set("bypass", .bool(!$0)) })
    }

    var body: some View {
        let dimmed = plate.bool("bypass")
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader("Plating", subtitle: "ESSB air", warning: txRackBypassNote(mode: engine.string("mode"))) {
                PanelOnChip(isOn: on, what: "Plating")
            }
            HStack(spacing: 8) {
                Text("Preset")
                    .font(.system(size: 12))
                    .foregroundStyle(LyraDS.Palette.textMuted)
                ForEach(0..<Self.presetCount, id: \.self) { i in
                    Button(plate.read("presetName", .int(i))?.stringValue ?? "Preset \(i + 1)") {
                        plate.call("loadPreset", .int(i))
                    }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                    .help("Load this preset's reverb settings (Mix stays as it is)")
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                PanelSliderRow("Pre-Delay", value: plate.doubleBinding("preDelayMs"), in: 0...100, unit: "ms")
                PanelSliderRow("Decay", value: plate.doubleBinding("decayS"),
                               in: 0.1...5, step: 0.05, decimals: 2, unit: "s")
                PanelSliderRow("Damp", value: plate.doubleBinding("damp"), in: 1...100)
                PanelSliderRow("Size", value: plate.doubleBinding("size"), in: 1...100)
                PanelSliderRow("Density", value: plate.doubleBinding("density"), in: 1...100)
                PanelSliderRow("Diffusion", value: plate.doubleBinding("diff"), in: 1...100)
                PanelSliderRow("Bass", value: plate.doubleBinding("bassDb"), in: -18...18, unit: "dB")
                PanelSliderRow("Treble", value: plate.doubleBinding("trebDb"), in: -18...18, unit: "dB")
            }
            .consolePanel(padding: 12)
            .opacity(dimmed ? 0.5 : 1)
            PanelSliderRow("Mix", value: Binding(
                get: { plate.double("mix") * 100 }, set: { plate.set("mix", .double($0 / 100)) }),
                in: 0...15, unit: "%", help: "The wet level; presets leave it alone")
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .consolePanel(padding: 0)
                .opacity(dimmed ? 0.5 : 1)
            Spacer(minLength: 0)
        }
        .padding(14)
    }
}
