import SwiftUI

/// The Hot List, with the DXpeditions to fill it from, the contests on now and coming up, and the
/// DX news.
struct HotListPanelView: View {
    let hotList: HotListModel
    let info: DxInfoModel
    @State private var newCall = ""
    @State private var newEntity = ""
    @State private var problem: String?

    var body: some View {
        LoggerPanelFrame {
            ScrollView {
                VStack(spacing: LoggerStyle.gap) {
                    hotListCard
                    dxpeditionCard
                    contestCard
                    newsCard
                }
                // Long feed lines are cut short; they never widen the window's contents.
                .frame(minWidth: 0, idealWidth: 600, maxWidth: .infinity)
            }
            .scrollIndicators(.never)
        }
    }

    // MARK: Hot List

    private var hotListCard: some View {
        LoggerCard("Hot List", icon: "flame.fill", tint: LoggerStyle.orange, detail: "\(hotList.list.callsigns.count + hotList.list.entities.count) watched") {
            HStack(spacing: 6) {
                LoggerChip("On", isOn: hotList.list.enabled, color: LoggerStyle.orange) { act { try hotList.setFlags(enabled: !hotList.list.enabled) } }
                LoggerChip("Speak", isOn: hotList.list.speak, color: LoggerStyle.orange) { act { try hotList.setFlags(speak: !hotList.list.speak) } }
                    .disabled(!hotList.list.enabled)
            }
        } content: {
            HStack(spacing: 8) {
                LoggerField("Callsign", text: $newCall, prompt: "3Y0K").onSubmit(addCall)
                Button("Add", action: addCall).buttonStyle(.loggerBold(LoggerStyle.orange)).disabled(newCall.nonBlank == nil)
                LoggerField("DXCC entity", text: $newEntity, prompt: "Bouvet").onSubmit(addEntity)
                Button("Add", action: addEntity).buttonStyle(.loggerPlain).disabled(newEntity.nonBlank == nil)
            }
            if let problem { LoggerNote(problem, kind: .problem) }
            if hotList.list.callsigns.isEmpty && hotList.list.entities.isEmpty {
                LoggerNote("Nothing watched yet. Add a call or an entity, or click a DXpedition below.")
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(hotList.list.callsigns, id: \.self) { c in removable(c, icon: "person.fill") { try hotList.remove(c) } }
                    ForEach(hotList.list.entities, id: \.self) { e in removable(e, icon: "globe") { try hotList.removeEntity(e) } }
                }
                Button("Clear calls") { act { try hotList.clear() } }.buttonStyle(.loggerPlain).disabled(hotList.list.callsigns.isEmpty)
            }
            LoggerNote(hotList.list.enabled
                       ? (hotList.list.speak ? "Spots of these are marked and said, each call once in \(hotList.list.cooldownMinutes) minutes."
                                             : "Spots of these are marked in the Spots window.")
                       : "The Hot List is off.")
        }
    }

    private func removable(_ text: String, icon: String, remove: @escaping () throws -> Void) -> some View {
        Button { act(remove) } label: {
            Label(text, systemImage: icon)
        }
        .buttonStyle(.loggerPlain)
        .help("Take \(text) off the Hot List")
    }

    private func addCall() {
        guard newCall.nonBlank != nil else { return }
        act { try hotList.add(newCall.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)) }
        newCall = ""
    }

    private func addEntity() {
        guard newEntity.nonBlank != nil else { return }
        act { try hotList.addEntity(newEntity) }
        newEntity = ""
    }

    private func act(_ change: () throws -> Void) {
        do { try change(); problem = nil } catch { problem = "The Hot List could not be saved: \(error.localizedDescription)" }
    }

    // MARK: Feeds

    private var dxpeditionCard: some View {
        LoggerCard("DXpeditions", icon: "map.fill", tint: LoggerStyle.purple, detail: "NG3K") {
            if let p = info.problems["DXpeditions"] { LoggerNote(p, kind: .warning) }
            if info.dxpeditions.isEmpty {
                LoggerNote("No DXpeditions read yet.")
            } else {
                ForEach(info.dxpeditions.prefix(20)) { d in
                    HStack(spacing: 8) {
                        let on = hotList.list.callsigns.contains(d.callsign)
                        Button { act { try hotList.toggle(d.callsign) } } label: {
                            Label(d.callsign, systemImage: on ? "flame.fill" : "plus.circle")
                        }
                        .buttonStyle(LoggerButtonStyle(kind: on ? .bold(LoggerStyle.orange) : .plain))
                        .help(on ? "On your Hot List: click to take it off" : "Put \(d.callsign) on the Hot List")
                        .frame(width: 120, alignment: .leading)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(d.entity).font(LoggerStyle.text(12.5, .bold))
                            Text([d.dates, d.qsl.isEmpty ? nil : "QSL \(d.qsl)"].compactMap { $0 }.joined(separator: "  ·  "))
                                .font(LoggerStyle.text(10.5, .semibold)).foregroundStyle(LoggerStyle.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 4)
                        if d.isActive { LoggerPill("On the air", color: LoggerStyle.green) }
                    }
                }
            }
        }
    }

    private var contestCard: some View {
        LoggerCard("Contests", icon: "trophy.fill", tint: LoggerStyle.gold, detail: "WA7BNM") {
            if let p = info.problems["Contests"] { LoggerNote(p, kind: .warning) }
            if info.contests.isEmpty {
                LoggerNote("No contests this week, or none read yet.")
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    let now = info.now()
                    VStack(spacing: 6) {
                        ForEach(info.contests.prefix(12)) { c in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(c.name).font(LoggerStyle.text(12.5, .bold))
                                    Text("\(when(c.start)) to \(when(c.end)) UTC  ·  \(c.mode)")
                                        .font(LoggerStyle.text(10.5, .semibold)).foregroundStyle(LoggerStyle.secondary)
                                }
                                .lineLimit(1)
                                Spacer(minLength: 4)
                                if c.isLive(at: now) {
                                    LoggerPill("Live, \(c.timeLeft(at: now)) left", color: LoggerStyle.red)
                                } else if c.startsSoon(at: now) {
                                    LoggerPill("Soon", color: LoggerStyle.gold)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var newsCard: some View {
        LoggerCard("DX news", icon: "newspaper.fill", tint: LoggerStyle.blue, detail: "DX-World") {
            if let p = info.problems["DX news"] { LoggerNote(p, kind: .warning) }
            if info.news.isEmpty {
                LoggerNote("No news read yet.")
            } else {
                ForEach(info.news) { n in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            if let url = URL(string: n.link), url.scheme == "https" {
                                Link(n.title, destination: url).font(LoggerStyle.text(12.5, .bold))
                            } else {
                                Text(n.title).font(LoggerStyle.text(12.5, .bold))
                            }
                            Spacer(minLength: 4)
                            if let d = n.published { Text(UtcTime.isoDay(d)).font(LoggerStyle.text(10.5, .semibold)).foregroundStyle(LoggerStyle.secondary) }
                        }
                        if !n.summary.isEmpty {
                            Text(n.summary).font(LoggerStyle.text(11, .medium)).foregroundStyle(LoggerStyle.secondary).lineLimit(2)
                        }
                    }
                    .lineLimit(1)
                }
            }
        }
    }

    /// "Dec 26 1500".
    private func when(_ d: Date) -> String {
        let c = UtcTime.components(d)
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[c.month - 1]) \(c.day) \(UtcTime.hhmm(d))"
    }
}
