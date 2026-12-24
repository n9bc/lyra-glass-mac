import SwiftUI

/// "Who hears me": the Reverse Beacon Network skimmers, and PSK Reporter's receivers when switched
/// on, that heard the station's call lately, with how far away each is and how strong.
struct HeardMePanelView: View {
    @Bindable var model: HeardMeModel
    var useMiles = true
    /// For the PSK Reporter switch; left out, the switch is not shown.
    var settings: LoggerSettingsModel?

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            LoggerCard("Who hears me", icon: "ear.fill", tint: LoggerStyle.green, detail: detail) {
                RbnStatusLine(status: model.status)
                if let settings {
                    Toggle("Also ask PSK Reporter (digital modes, every 5 minutes)",
                           isOn: Binding(get: { settings.value.rbn.pskReporter }, set: { v in settings.change { $0.rbn.pskReporter = v } }))
                }
                if let why = model.pskProblem { LoggerNote(why, kind: .problem) }
                FlowLayout(spacing: 6) {
                    ForEach([5, 10, 15], id: \.self) { m in
                        LoggerChip("\(m) min", isOn: model.minutes == m, color: LoggerStyle.green) { model.minutes = m }
                    }
                    LoggerChip("All bands", isOn: model.band == nil) { model.band = nil }
                    ForEach(model.bands, id: \.self) { b in LoggerChip(b, isOn: model.band == b) { model.band = b } }
                }
                if model.reports.isEmpty {
                    LoggerNote(pskOn ? "Nobody has reported hearing you in the last \(model.minutes) minutes."
                        : "No skimmer has heard you in the last \(model.minutes) minutes. Call CQ in CW or RTTY to be heard.")
                } else {
                    summary
                    VStack(spacing: 6) { ForEach(model.reports) { row($0) } }
                }
            }
        }
    }

    private var pskOn: Bool { settings?.value.rbn.pskReporter ?? false }

    private var detail: String? {
        model.reports.isEmpty ? nil : "\(Set(model.reports.map(\.skimmer)).count) \(pskOn ? "receivers" : "skimmers")"
    }

    private var summary: some View {
        HStack(spacing: 22) {
            LoggerStat("Spots", "\(model.reports.count)")
            LoggerStat("Best", model.reports.map(\.snr).max().map { "\($0) dB" } ?? "–")
            if let far = model.reports.compactMap(\.path).max(by: { $0.km < $1.km }) {
                LoggerStat("Farthest", far.distanceText(miles: useMiles))
            }
        }
    }

    private func row(_ r: HeardMeModel.Report) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: r.skimmer).font(LoggerStyle.text(14, .heavy))
                Text(verbatim: "\(r.band) · \(LogFrequency.text(khz: r.frequencyKhz)) · \(r.mode)" + (r.source == .rbn ? "" : " · \(r.source.title)"))
                    .font(LoggerStyle.text(11.5, .semibold)).foregroundStyle(LoggerStyle.secondary).monospacedDigit()
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(distance(r)).font(LoggerStyle.text(13, .bold)).monospacedDigit()
                Text(age(r.ageSeconds)).font(LoggerStyle.text(11, .semibold)).foregroundStyle(LoggerStyle.secondary)
            }
            LoggerPill("\(r.snr) dB", color: r.snr >= 20 ? LoggerStyle.green : r.snr >= 10 ? LoggerStyle.blue : LoggerStyle.gray)
                .frame(minWidth: 54)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
    }

    private func distance(_ r: HeardMeModel.Report) -> String {
        guard let p = r.path else { return "Place unknown" }
        let text = p.distanceText(miles: useMiles) + " \(Int(p.bearing.rounded()))°"
        return r.place?.precise == false ? "≈ " + text : text
    }

    private func age(_ seconds: Int) -> String { seconds < 60 ? "just now" : "\(seconds / 60) min ago" }
}

/// How the RBN connection is doing, in one line.
struct RbnStatusLine: View {
    let status: RbnFeed.Status

    var body: some View {
        switch status {
        case .off(let why): LoggerNote(why == "Off" ? "The RBN feed is off. Switch it on in Band openings." : why, kind: .warning)
        case .connecting: LoggerNote("Connecting to the Reverse Beacon Network…")
        case .connected: LoggerNote("Connected to the Reverse Beacon Network", kind: .good)
        case .retrying(let at, let why): LoggerNote("\(why). Trying again at \(at.formatted(date: .omitted, time: .shortened)).", kind: .problem)
        }
    }
}
