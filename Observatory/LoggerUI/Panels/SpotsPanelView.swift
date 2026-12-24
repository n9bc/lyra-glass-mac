import SwiftUI

/// Lyra's spots and POTA's activators, each with what working it would add to the log. A click
/// tunes there and fills Log Entry.
struct SpotsPanelView: View {
    @Bindable var model: SpotsModel
    @State private var selected: String?

    var body: some View {
        LoggerPanelFrame {
            LoggerCard("Spots", icon: "antenna.radiowaves.left.and.right", detail: counts) {
                Picker("Source", selection: $model.source) {
                    Text("Lyra").tag(SpotsModel.Source.radio)
                    Text("POTA").tag(SpotsModel.Source.pota)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            } content: {
                filters
                if model.source == .pota, let p = model.potaProblem { LoggerNote("POTA could not be read: \(p)", kind: .warning) }
                list
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var counts: String {
        let needed = model.rows.count { $0.verdict.isNeeded && !$0.workedHere }
        return "\(model.rows.count) shown" + (needed > 0 ? ", \(needed) needed" : "")
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LoggerChip("Needed", isOn: model.neededOnly, color: LoggerStyle.green) { model.neededOnly.toggle() }
                ForEach(SpotsModel.ModeFamily.allCases, id: \.self) { f in
                    LoggerChip(f.rawValue, isOn: model.modeFamily == f) { model.modeFamily = model.modeFamily == f ? nil : f }
                }
                LoggerField("Find", text: $model.search, prompt: "Call, country, park").frame(width: 170)
                Spacer(minLength: 0)
            }
            if !model.bands.isEmpty {
                FlowLayout(spacing: 6) {
                    LoggerChip("All bands", isOn: model.band == nil) { model.band = nil }
                    ForEach(model.bands, id: \.self) { b in
                        LoggerChip(b, isOn: model.band == b) { model.band = model.band == b ? nil : b }
                    }
                }
            }
        }
    }

    @ViewBuilder private var list: some View {
        if model.rows.isEmpty {
            LoggerNote(model.source == .radio ? "No spots pass the filters. Lyra's cluster and Spothole spots appear here."
                                              : "No activators pass the filters.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 4) {
                SpotColumns.header(pota: model.source == .pota)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.rows) { row in
                            SpotRowView(row: row, isSelected: row.id == selected, dimWorked: model.dimWorked)
                                .onTapGesture { selected = row.id; model.pick(row) }
                                .help("Tune to \(row.call) and put it in Log Entry")
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }
}

private enum SpotColumns {
    static let time: CGFloat = 46, call: CGFloat = 104, freq: CGFloat = 74, mode: CGFloat = 44, status: CGFloat = 88

    static func header(pota: Bool) -> some View {
        HStack(spacing: 8) {
            Text("UTC").frame(width: time, alignment: .leading)
            Text("Call").frame(width: call, alignment: .leading)
            Text("MHz").frame(width: freq, alignment: .trailing)
            Text("Mode").frame(width: mode, alignment: .leading)
            Text(pota ? "Park" : "Country, comment").frame(maxWidth: .infinity, alignment: .leading)
            Text("Status").frame(width: status, alignment: .leading)
        }
        .font(LoggerStyle.text(10.5, .bold))
        .foregroundStyle(LoggerStyle.secondary)
        .lineLimit(1)
        .padding(.horizontal, 8)
    }
}

private struct SpotRowView: View {
    let row: SpotsModel.Row
    let isSelected: Bool
    let dimWorked: Bool

    var body: some View {
        let badge = row.workedHere ? WorkedBadge.worked : row.verdict.badge
        HStack(spacing: 8) {
            Text(time).foregroundStyle(LoggerStyle.secondary).frame(width: SpotColumns.time, alignment: .leading)
            HStack(spacing: 4) {
                if row.hot {
                    Image(systemName: "flame.fill").foregroundStyle(LoggerStyle.orange).accessibilityLabel("Hot List")
                }
                Text(row.call).font(LoggerStyle.text(13.5, .heavy)).minimumScaleFactor(0.7)
            }
            .frame(width: SpotColumns.call, alignment: .leading)
            Text(LogFrequency.text(khz: LogFrequency.khz(hz: row.frequencyHz))).frame(width: SpotColumns.freq, alignment: .trailing)
            Text(row.mode).frame(width: SpotColumns.mode, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.park.map { "\($0) \(row.parkName ?? "")" } ?? row.entity ?? "")
                if !row.comment.isEmpty {
                    Text(row.comment).font(LoggerStyle.text(9.5, .bold)).foregroundStyle(LoggerStyle.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) { if let badge { LoggerPill(badge.label, color: badge.color) } }
                .frame(width: SpotColumns.status, alignment: .leading)
        }
        .lineLimit(1)
        .font(LoggerStyle.text(12, .semibold).monospacedDigit())
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(minHeight: 34)
        .background {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            shape.fill(fill(badge))
                .overlay(shape.strokeBorder(isSelected ? LoggerStyle.blue : .clear, lineWidth: 1.5))
        }
        .opacity(row.workedHere && dimWorked ? 0.6 : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func fill(_ badge: WorkedBadge?) -> AnyShapeStyle {
        if row.hot { return AnyShapeStyle(LoggerStyle.orange.opacity(0.18)) }
        if let badge, badge.isNeeded, !row.workedHere { return AnyShapeStyle(badge.color.opacity(0.14)) }
        return AnyShapeStyle(LoggerStyle.field.opacity(0.6))
    }

    private var time: String {
        guard let at = row.spottedAt else { return "" }
        let t = UtcTime.hhmm(at)
        return "\(t.prefix(2)):\(t.suffix(2))"
    }
}
