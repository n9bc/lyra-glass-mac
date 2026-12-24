import SwiftUI

/// The log in numbers, and how far along each award is.
struct StatisticsPanelView: View {
    let model: StatisticsModel
    let openAwards: () -> Void

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            LoggerCard("Statistics", icon: "chart.bar.fill", detail: model.totals.map { "\($0.contacts.formatted()) contacts" }) {
                if let p = model.problem { LoggerNote(p, kind: .problem) }
                if let t = model.totals {
                    numbers(t)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 18, alignment: .top)], alignment: .leading, spacing: 18) {
                        section("Awards") { ForEach(model.progress) { award($0) } }
                        section("Bands") { bars(t.bands) }
                        section("Modes") { bars(Array(t.modes.prefix(12))) }
                        section("Years") { bars(t.years.reversed()) }
                        section("Countries") { bars(t.topCountries) }
                        section("Continents") { bars(t.continents) }
                    }
                } else if model.problem == nil {
                    LoggerNote("Counting the log…")
                }
            }
        }
        .task(id: model.rule) { await model.follow() }
    }

    private func numbers(_ t: LogTotals) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), alignment: .leading)], alignment: .leading, spacing: 10) {
            LoggerStat("Today", t.today.formatted())
            LoggerStat("This year", t.thisYear.formatted())
            LoggerStat("Calls", t.calls.formatted())
            LoggerStat("Countries", t.countries.formatted())
            LoggerStat("Grids", t.grids.formatted())
            LoggerStat("Confirmed", percent(model.rule == .any ? t.confirmed : t.confirmedForAwards, of: t.contacts))
        }
    }

    private func percent(_ n: Int, of all: Int) -> String {
        all == 0 ? "–" : (Double(n) / Double(all)).formatted(.percent.precision(.fractionLength(0)))
    }

    private func section(_ title: String, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(LoggerStyle.text(13, .heavy)).accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    private func bars(_ counts: [LogTotals.Count]) -> some View {
        let most = max(1, counts.map(\.contacts).max() ?? 1)
        return ForEach(counts) { c in
            HStack(spacing: 8) {
                Text(verbatim: c.name).lineLimit(1).frame(width: 84, alignment: .leading)
                Bar(share: Double(c.contacts) / Double(most))
                Text(c.contacts.formatted()).monospacedDigit().frame(width: 52, alignment: .trailing)
            }
            .font(LoggerStyle.text(12, .semibold))
            .accessibilityElement(children: .combine)
        }
    }

    /// Worked is the faint bar and confirmed the bright one. An endless award shows confirmed out of worked.
    private func award(_ p: AwardProgress) -> some View {
        let whole = Double(max(1, p.target ?? p.worked))
        return Button {
            model.pick(p.award)
            openAwards()
        } label: {
            HStack(spacing: 8) {
                Text(p.award.name).lineLimit(1).frame(width: 60, alignment: .leading)
                Bar(share: Double(p.award == .pota ? p.worked : p.confirmed) / whole, faint: Double(p.worked) / whole)
                Text(p.award == .pota ? p.worked.formatted() : "\(p.confirmed.formatted()) / \(p.worked.formatted())" + (p.target.map { " of \($0.formatted())" } ?? ""))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).frame(width: 108, alignment: .trailing)
            }
            .font(LoggerStyle.text(12, .semibold))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(p.award.title): \(p.confirmed) confirmed, \(p.worked) worked. Click for the full list.")
    }

    private struct Bar: View {
        let share: Double
        var faint = 0.0

        var body: some View {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(LoggerStyle.field)
                    Capsule().fill(LoggerStyle.blue.opacity(0.35)).frame(width: g.size.width * min(1, faint))
                    Capsule().fill(LoggerStyle.blue).frame(width: g.size.width * min(1, share))
                }
            }
            .frame(height: 7)
        }
    }
}
