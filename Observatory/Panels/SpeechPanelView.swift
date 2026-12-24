import SwiftUI

/// The TX Speech panel: the three pre-EQ stages of the mic rack (noise gate, auto-AGC leveller,
/// de-esser), each with its own switch. Bound to the engine's SpeechModel ("speech"); every
/// change shapes mic audio only and never keys the radio. Ranges match the Qt panel.
struct SpeechPanelView: View {
    let speech: PanelObjectStore
    /// The DSP engine, for the receiver's mode (the rack-bypass note).
    let engine: PanelObjectStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader("TX Speech", subtitle: "pre-EQ rack", warning: txRackBypassNote(mode: engine.string("mode")))
            PanelStageCard("Noise Gate", subtitle: "Mutes shack noise between words",
                           isOn: speech.boolBinding("gateEnabled")) {
                PanelSliderRow("Threshold", value: speech.doubleBinding("gateThreshDb"),
                               in: -80...0, unit: "dB", help: "The gate opens above this level")
                PanelSliderRow("Depth", value: speech.doubleBinding("gateRangeDb"),
                               in: 0...80, unit: "dB", help: "How far the closed gate turns the mic down")
                PanelSliderRow("Hold", value: speech.doubleBinding("gateHoldMs"),
                               in: 0...500, step: 10, unit: "ms", help: "How long the gate stays open after speech")
            }
            PanelStageCard("Auto-AGC", subtitle: "Levels the mic before the rack",
                           isOn: speech.boolBinding("agcEnabled")) {
                PanelSliderRow("Target", value: speech.doubleBinding("agcTargetDb"),
                               in: -40...0, unit: "dB", help: "The level the leveller aims for")
                PanelSliderRow("Max gain", value: speech.doubleBinding("agcMaxGainDb"),
                               in: 0...40, unit: "dB", help: "The most it will raise a quiet voice")
            }
            PanelStageCard("De-esser", subtitle: "Tames harsh sibilance",
                           isOn: speech.boolBinding("deessEnabled")) {
                PanelSliderRow("Frequency", value: speech.doubleBinding("deessFreqHz"),
                               in: 2000...12000, step: 100, unit: "Hz", help: "Where the sibilance sits")
                PanelSliderRow("Threshold", value: speech.doubleBinding("deessThreshDb"),
                               in: -60...0, unit: "dB", help: "It cuts above this level")
                PanelSliderRow("Range", value: speech.doubleBinding("deessRangeDb"),
                               in: 0...24, unit: "dB", help: "The deepest cut")
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }
}
