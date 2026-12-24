import SwiftUI

// The CW Skim panel (CONTEXT.md: CW Skim panel): the switch and status in its header, and two
// tabs, Live (the signals being decoded now, `CwSkimLiveView`) and Spots (the Skim spots).

enum CwSkimTab: String, CaseIterable, Identifiable {
    case live = "Live", spots = "Spots"
    var id: String { rawValue }
}

/// The CW Skim on/off switch, shared by the panel header and the CW Console.
struct CwSkimSwitch: View {
    let model: CwSkimModel

    var body: some View {
        Toggle("CW Skim", isOn: Binding(get: { model.state.enabled }, set: { model.setEnabled($0) }))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(LyraDS.Palette.chipText)
            .disabled(!model.available)
            .help("CW Skim decodes every CW signal in the CW segment the receiver covers and spots the calls it hears. Receive only.")
    }
}

struct CwSkimPanelView: View {
    let model: CwSkimModel
    @State private var tab: CwSkimTab = .live

    /// The Skim colour setting (Settings > Network).
    private var skimColour: Color { Color(hex: model.state.skimColor) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader("CW Skim", subtitle: model.available ? model.statusText : "CW Skim is not available in this build.") {
                CwSkimSwitch(model: model)
            }
            HStack {
                Picker("", selection: $tab) {
                    ForEach(CwSkimTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                Spacer(minLength: 0)
                if tab == .live { speedPicker }
            }
            switch tab {
            case .live: liveTab
            case .spots: spotsTab
            }
        }
        .padding(14)
    }

    // MARK: Live

    private var liveTab: some View { CwSkimLiveView(model: model) }

    private var speedPicker: some View {
        Picker("Waterfall speed", selection: Binding(get: { model.waterfallSpeed }, set: { model.setWaterfallSpeed($0) })) {
            ForEach(CwSkimWaterfallSpeed.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Waterfall speed. Same as Spectrum moves as fast as the Spectrum's waterfall, and follows its setting.")
    }

    // MARK: Spots

    private static let columns: [(CwSkimSpotColumn, String, CGFloat, Alignment)] = [
        (.call, "Call", 96, .leading), (.frequency, "kHz", 84, .trailing), (.wpm, "WPM", 46, .trailing),
        (.snr, "SNR", 56, .trailing), (.lastHeard, "Heard", 64, .trailing),
    ]

    private var spotsTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ForEach(Self.columns, id: \.1) { col, title, width, align in
                    Button { model.sortSpots(by: col) } label: {
                        HStack(spacing: 3) {
                            Text(title)
                            if model.spotSort.column == col {
                                Image(systemName: model.spotSort.ascending ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8, weight: .bold))
                            }
                        }
                        .frame(width: width, alignment: align)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(model.spotSort.column == col ? LyraDS.Palette.cyan : LyraDS.Palette.textMuted)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            Divider().overlay(LyraDS.Palette.border)
            if model.state.spots.isEmpty {
                Text(model.state.enabled ? "No Skim spots yet." : "Turn CW Skim on to spot the calls it hears.")
                    .font(.system(size: 13))
                    .foregroundStyle(LyraDS.Palette.textMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let now = Int64(ctx.date.timeIntervalSince1970 * 1000)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.sortedSpots) { spot in spotRow(spot, now: now) }
                        }
                    }
                }
            }
        }
    }

    private func spotRow(_ s: CwSkimSpot, now: Int64) -> some View {
        Button { model.tune(s) } label: {
            HStack(spacing: 10) {
                Text(s.call).foregroundStyle(skimColour).frame(width: 96, alignment: .leading)
                Text(CwSkimMath.freqText(s.freqHz)).frame(width: 84, alignment: .trailing)
                Text(CwSkimMath.wpmText(s.wpm)).frame(width: 46, alignment: .trailing)
                Text(CwSkimMath.snrText(s.snrDb)).frame(width: 56, alignment: .trailing)
                Text(CwSkimMath.ageText(nowMs: now, lastHeardMs: s.lastHeardMs)).frame(width: 64, alignment: .trailing)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(LyraDS.Palette.chipText)
            .padding(.vertical, 3)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click to tune to \(s.call) at \(CwSkimMath.freqText(s.freqHz)) kHz (CWU unless already in CW)")
    }
}
