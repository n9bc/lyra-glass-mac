import SwiftUI

/// The QSO Tracker: where the current CW QSO stands, and the contact row the tracker fills from
/// the decoded copy. Bound to the engine's QsoTracker ("qso"), which the engine feeds once this
/// panel has opened. Receive only: the grabs only fill the CW console's contact row.
struct QsoTrackerPanelView: View {
    let qso: PanelObjectStore
    /// The CW console's contact row.
    let macros: PanelObjectStore

    /// The stage pills, in QsoTracker::Stage order. Complete (6) lights them all as done.
    nonisolated static let stages = ["Idle", "CQ detected", "Replied", "Exchanging", "Conversation", "Closing"]

    enum PillState: Equatable { case done, active, ahead }

    nonisolated static func pill(_ index: Int, stage: Int) -> PillState {
        index == stage ? .active : (index < stage ? .done : .ahead)
    }

    var body: some View {
        let call = qso.string("theirCall")
        let name = qso.string("theirName")
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader("QSO Tracker", subtitle: qso.int("stage") >= 6 ? "complete" : "from the decoded copy") {
                if !call.isEmpty {
                    Text(call)
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(LyraDS.Palette.cyan)
                }
            }
            pills
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    field("His call", call, color: LyraDS.Palette.cyan, mono: true)
                    Spacer()
                    field("RST", qso.string("theirRst"), color: LyraDS.Palette.yellow, mono: true)
                }
                HStack {
                    field("Name", name)
                    Spacer()
                    field("QTH", qso.string("theirQth"))
                }
                field("DXCC", qso.string("theirDxcc"), color: LyraDS.Palette.green, mono: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .consolePanel(padding: 12)
            HStack(spacing: 6) {
                Button("→ His Call") { macros.set("hisCall", .string(call)) }
                    .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                    .disabled(call.isEmpty)
                    .help("Put this call in the CW console's His Call")
                Button("→ Name") { macros.set("opName", .string(name)) }
                    .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                    .disabled(name.isEmpty)
                    .help("Put this name in the CW console's Name")
                Spacer()
                Button("New QSO") { qso.call("reset") }
                    .buttonStyle(ConsoleChipButtonStyle(.on, height: 22))
                    .help("Clear the contact and start over")
            }
            Text("Fills from the decoded copy, and the stage advances as the QSO goes. Double-click a call in the CW Decoder to seed the contact.")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    private var pills: some View {
        let stage = qso.int("stage")
        return HStack(spacing: 6) {
            ForEach(Array(Self.stages.enumerated()), id: \.offset) { i, label in
                let state = Self.pill(i, stage: stage)
                let color: Color = switch state {
                case .active: LyraDS.Palette.cyan
                case .done: LyraDS.Palette.green
                case .ahead: LyraDS.Palette.textDim
                }
                Text(label)
                    .font(.system(size: 11, weight: state == .active ? .semibold : .regular))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(color.opacity(state == .ahead ? 0.04 : 0.1)))
                    .overlay(Capsule().strokeBorder(color.opacity(state == .ahead ? 0.25 : 0.5), lineWidth: 1))
            }
        }
    }

    private func field(_ label: String, _ value: String, color: Color = LyraDS.Palette.textPrimary,
                       mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(LyraDS.Palette.textMuted)
                .frame(width: 60, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 14, weight: .semibold, design: mono ? .monospaced : .default))
                .foregroundStyle(value.isEmpty ? LyraDS.Palette.textDim : color)
                .textSelection(.enabled)
        }
    }
}
