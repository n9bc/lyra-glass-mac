import SwiftUI

/// Award totals, and what is worked, confirmed and still needed for each.
struct AwardsPanelView: View {
    @Bindable var model: AwardsModel

    var body: some View {
        LoggerPanelFrame {
            FlowLayout(spacing: 6) {
                ForEach(Award.allCases) { a in
                    LoggerChip(a.name, isOn: model.award == a, color: a.color) { model.award = a }.help(a.title)
                }
            }
            if let p = model.problem { LoggerNote(p, kind: .problem) }
            if let result = model.result {
                summary(result)
                filters
                switch result.award {
                case .ffma, .counties: AwardTiles(award: result.award, all: result.table.rows, rows: model.rows, rule: model.rule)
                case .sat: satellites(result)
                default: table(result)
                }
            } else if model.problem == nil {
                LoggerNote("Counting…")
            }
        }
        .task { await model.follow() }
    }

    // MARK: Totals

    private func summary(_ result: AwardResult) -> some View {
        let award = result.award, table = result.table
        let worked = table.worked(), confirmed = table.confirmed(by: model.rule)
        return LoggerCard(award.title, icon: award.icon, detail: award.ruleNote, fill: award.color) {
            if award.hasConfirmationChoice {
                Picker("Confirmations that count", selection: $model.rule) {
                    Text("LoTW or card").tag(ConfirmationRule.awardRules)
                    Text("Any confirmation").tag(ConfirmationRule.any)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                // White text, as on the rest of the coloured card.
                .environment(\.colorScheme, .dark)
                .help("Any confirmation also counts eQSL and QRZ, which ARRL awards do not accept")
            }
        } content: {
            HStack(alignment: .top, spacing: 26) {
                if award == .pota {
                    stat("Hunted", table.worked(in: AwardLog.hunted), contacts(table.qsos(in: AwardLog.hunted)))
                    stat("Activated", table.worked(in: AwardLog.activated), contacts(table.qsos(in: AwardLog.activated)))
                } else {
                    stat("Worked", worked, award == .sat ? "grids" : nil)
                    stat("Confirmed", confirmed, award == .sat ? "grids" : nil)
                    if let target = table.target { stat("To confirm", max(0, target - confirmed), "of \(target)") }
                    if award == .dxcc { stat("Challenge", table.challengeScore(by: model.rule), "band slots") }
                    if let s = result.satellites {
                        stat("States", s.states)
                        stat("Entities", s.entities)
                    }
                }
                Spacer(minLength: 0)
                if [.dxcc, .was, .wpx, .waz].contains(award) { modes(table) }
            }
            if let target = table.target { AwardBar(worked: worked, confirmed: confirmed, target: target, onColour: true) }
            if !table.goals.isEmpty { goals(result) }
            if table.withoutCountry > 0 {
                Text("Not counted, because no country is logged: \(contacts(table.withoutCountry)).").font(LoggerStyle.text(12, .semibold))
            }
        }
    }

    private func stat(_ label: String, _ value: Int, _ note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value, format: .number.grouping(.automatic)).font(LoggerStyle.text(34, .heavy)).monospacedDigit()
            Text(label).font(LoggerStyle.text(12, .bold))
            if let note { Text(note).font(LoggerStyle.text(11, .semibold)).opacity(0.85) }
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func modes(_ table: AwardTable) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 2) {
            ForEach(AwardModeGroup.allCases, id: \.self) { m in
                GridRow {
                    Text(m.name).gridColumnAlignment(.leading)
                    Text("\(table.confirmed(in: m, by: model.rule)) / \(table.worked(in: m))").monospacedDigit()
                }
                .help("Confirmed and worked in \(m.name) modes")
            }
        }
        .font(LoggerStyle.text(12, .bold))
        .padding(.top, 6)
    }

    /// The five bands of 5-Band DXCC and WAS, or VUCC's bands.
    private func goals(_ result: AwardResult) -> some View {
        HStack(spacing: 14) {
            ForEach(result.table.goals, id: \.column) { g in
                let worked = result.table.worked(in: g.column), confirmed = result.table.confirmed(in: g.column, by: model.rule)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(g.column == AwardBands.satellite ? "SAT" : g.column)
                        Spacer(minLength: 0)
                        Text("\(confirmed) / \(g.target)").monospacedDigit().opacity(0.9)
                    }
                    .font(LoggerStyle.text(11, .bold))
                    .lineLimit(1)
                    AwardBar(worked: worked, confirmed: confirmed, target: g.target, onColour: true)
                }
                .help("\(g.column): \(worked) worked, \(confirmed) confirmed of \(g.target)")
            }
            if result.award != .vucc {
                let done = result.table.reachedEveryGoal(by: model.rule)
                Label("5-Band", systemImage: done ? "trophy.fill" : "trophy")
                    .font(LoggerStyle.text(11, .bold)).opacity(done ? 1 : 0.75).fixedSize()
                    .help(done ? "5-Band \(result.award.name) reached" : "Reach the number on all five bands for 5-Band \(result.award.name)")
            }
        }
    }

    // MARK: Filters

    private var filters: some View {
        FlowLayout(spacing: 8) {
            if model.award != .pota {
                Picker("Show", selection: $model.show) {
                    Text("Show all").tag(AwardsModel.Show.all)
                    Text("Needed").tag(AwardsModel.Show.needed)
                    Text("Worked").tag(AwardsModel.Show.worked)
                    Text("Unconfirmed").tag(AwardsModel.Show.unconfirmed)
                    Text("Confirmed").tag(AwardsModel.Show.confirmed)
                }
            }
            if model.award.filtersByBandAndMode {
                Picker("Band", selection: $model.filter.band) {
                    Text("All bands").tag(String?.none)
                    ForEach(model.bands, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Picker("Mode", selection: $model.filter.mode) {
                    Text("Mixed").tag(AwardFilter.Mode?.none)
                    ForEach(AwardModeGroup.allCases, id: \.self) { Text("All \($0.name)").tag(Optional(AwardFilter.Mode.group($0))) }
                    Divider()
                    ForEach(model.modes, id: \.self) { Text($0).tag(Optional(AwardFilter.Mode.exact($0))) }
                }
            }
            if model.award.filtersByContinent {
                Picker("Continent", selection: $model.filter.continent) {
                    Text("All continents").tag(String?.none)
                    ForEach(["AF", "AN", "AS", "EU", "NA", "OC", "SA"], id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            if model.award != .ffma && model.award != .counties {
                Picker("Sort", selection: $model.sort) {
                    Text("Award order").tag(AwardsModel.Sort.award)
                    if model.award == .dxcc {
                        Text("By prefix").tag(AwardsModel.Sort.prefix)
                        Text("By continent").tag(AwardsModel.Sort.continent)
                    }
                    Text("Most contacts").tag(AwardsModel.Sort.contacts)
                    Text("Latest first").tag(AwardsModel.Sort.latest)
                }
            }
            date("From", $model.filter.from)
            date("To", $model.filter.to)
            if model.filter != AwardFilter() || model.show != .all {
                Button("Reset") { (model.filter, model.show) = (AwardFilter(), .all) }.buttonStyle(.loggerPlain)
            }
        }
        .labelsHidden()
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func date(_ label: String, _ value: Binding<Date?>) -> some View {
        HStack(spacing: 4) {
            LoggerChip(label, isOn: value.wrappedValue != nil) {
                value.wrappedValue = value.wrappedValue == nil ? UtcTime.startOfDay(Date()) : nil
            }
            if let day = Binding(value) {
                DatePicker("\(label), UTC", selection: day, displayedComponents: .date).environment(\.timeZone, .gmt)
            }
        }
    }

    // MARK: Lists

    private func table(_ result: AwardResult) -> some View {
        let rows = model.rows
        return LoggerCard(result.award.listName, icon: "list.bullet", tint: result.award.color, detail: "\(rows.count) shown") {
            if result.award == .dxcc {
                LoggerField("Look up a call or prefix", text: $model.glanceCall, prompt: "3B8")
                    .frame(width: 190)
            }
        } content: {
            if result.award == .dxcc, let g = model.glance { DxccGlanceView(glance: g, rule: model.rule) }
            if rows.isEmpty {
                LoggerNote(result.table.rows.isEmpty ? result.award.emptyNote : "Nothing matches.")
            } else {
                AwardGrid(award: result.award, table: result.table, rows: rows, rule: model.rule)
            }
        }
    }

    private func satellites(_ result: AwardResult) -> some View {
        let birds = result.satellites?.birds ?? []
        return LoggerCard("Satellites", icon: "list.bullet", tint: result.award.color, detail: "\(birds.count) worked") {
            if birds.isEmpty && result.table.rows.isEmpty { LoggerNote(result.award.emptyNote) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 7) {
                        if !birds.isEmpty {
                            GridRow {
                                Text("Satellite").gridColumnAlignment(.leading)
                                ForEach(["Contacts", "Confirmed", "Grids", "First", "Last"], id: \.self) { Text($0) }
                            }
                            .font(LoggerStyle.text(11, .bold)).foregroundStyle(LoggerStyle.secondary)
                        }
                        ForEach(birds) { b in
                            GridRow {
                                Text(b.name).font(LoggerStyle.text(13, .bold)).frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(b.total.qsos)")
                                Text("\(b.total.confirmedQsos(by: model.rule))")
                                Text("\(b.grids)")
                                Text(b.total.first.map(UtcTime.isoDay) ?? "")
                                Text(b.total.last.map(UtcTime.isoDay) ?? "")
                            }
                            .monospacedDigit()
                        }
                    }
                    if !model.rows.isEmpty {
                        Text("Grids").font(LoggerStyle.text(13, .heavy))
                        AwardTileFlow(rows: model.rows, rule: model.rule, width: 58)
                    }
                }
            }
        }
    }
}

// MARK: - Table

/// Rows of an award against its columns.
private struct AwardGrid: View {
    let award: Award
    let table: AwardTable
    let rows: [AwardRow]
    let rule: ConfirmationRule

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(rows) { row in
                        line(row)
                        Divider().opacity(0.5)
                    }
                } header: {
                    // Inside the scroll view, so that a scroll bar cannot shift it off its columns.
                    header.background(LoggerStyle.card)
                }
            }
            // Room for a scroll bar that is always shown.
            .padding(.trailing, 16)
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                Spacer(minLength: 0)
                ForEach(table.columns, id: \.self) { c in
                    VStack(spacing: 0) {
                        Text(c == AwardBands.satellite ? "SAT" : c).font(LoggerStyle.text(11, .bold))
                        Text("\(table.worked(in: c))").font(LoggerStyle.text(10, .semibold)).foregroundStyle(LoggerStyle.secondary)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: columnWidth)
                    .help(award == .pota ? "" : "\(table.worked(in: c)) worked, \(table.confirmed(in: c, by: rule)) confirmed")
                }
                Text("QSOs").font(LoggerStyle.text(11, .bold)).frame(width: 46, alignment: .trailing)
            }
            Divider()
        }
    }

    /// Narrower with many bands, to leave room for the name.
    private var columnWidth: CGFloat { award == .pota ? 72 : table.columns.count > 9 ? 30 : 38 }

    private func line(_ row: AwardRow) -> some View {
        let needed = row.total.qsos == 0
        return HStack(spacing: 2) {
            HStack(spacing: 7) {
                if award != .pota { AwardMark(status: row.total.status(by: rule)) }
                Text(row.name).font(LoggerStyle.text(13, .bold)).lineLimit(1).layoutPriority(1)
                Text(row.detail).font(LoggerStyle.text(11, .semibold)).foregroundStyle(LoggerStyle.secondary).lineLimit(1)
                if row.standing == .unlisted { LoggerPill("Not on today's list", color: LoggerStyle.gray) }
                if row.standing == .extra { LoggerPill("Extra", color: LoggerStyle.gray) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(table.columns, id: \.self) { c in
                let tally = row.cells[c]
                Group {
                    if award == .pota {
                        Text(tally.map { "\($0.qsos)" } ?? "").monospacedDigit()
                    } else if let tally {
                        AwardMark(status: tally.status(by: rule))
                            .help("\(c): \(contacts(tally.qsos)), \(tally.confirmedQsos(by: rule)) confirmed")
                    } else {
                        Circle().fill(LoggerStyle.line).frame(width: 4, height: 4).accessibilityHidden(true)
                    }
                }
                .frame(width: columnWidth)
            }
            Text(needed ? "" : "\(row.total.qsos)").monospacedDigit().foregroundStyle(LoggerStyle.secondary)
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .help(row.awardSpan)
    }
}

/// Confirmed, worked or needed. The shape differs as well as the colour.
struct AwardMark: View {
    let status: AwardStatus

    var body: some View {
        Group {
            switch status {
            case .confirmed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, LoggerStyle.green)
            case .worked: Image(systemName: "circle.lefthalf.filled").foregroundStyle(LoggerStyle.orange)
            case .needed: Image(systemName: "circle").foregroundStyle(LoggerStyle.secondary.opacity(0.6))
            }
        }
        .font(.system(size: 14, weight: .bold))
        .accessibilityLabel(status.label)
    }
}

/// Worked over the target, with the confirmed part solid.
struct AwardBar: View {
    let worked: Int
    let confirmed: Int
    let target: Int
    var onColour = false

    var body: some View {
        GeometryReader { g in
            let base = onColour ? Color.white : LoggerStyle.green
            ZStack(alignment: .leading) {
                Capsule().fill(base.opacity(0.22))
                Capsule().fill(base.opacity(0.5)).frame(width: g.size.width * part(worked))
                Capsule().fill(base).frame(width: g.size.width * part(confirmed))
            }
        }
        .frame(height: 7)
        .accessibilityElement()
        .accessibilityLabel("\(worked) worked, \(confirmed) confirmed of \(target)")
    }

    private func part(_ n: Int) -> CGFloat { target > 0 ? min(1, CGFloat(n) / CGFloat(target)) : 0 }
}

// MARK: - Tiles

/// Grids by field, or counties by state, where the gaps matter more than the bands.
private struct AwardTiles: View {
    let award: Award
    /// Every row, for each group's totals; `rows` are the ones to show.
    let all: [AwardRow]
    let rows: [AwardRow]
    let rule: ConfirmationRule
    @State private var open: Set<String> = []

    var body: some View {
        let groups = Dictionary(grouping: rows, by: \.group).sorted { $0.key < $1.key }
        let totals = Dictionary(grouping: all, by: \.group)
        LoggerCard(award.listName, icon: "square.grid.3x3.fill", tint: award.color, detail: "\(rows.count) shown") {
            HStack(spacing: 10) {
                ForEach([AwardStatus.confirmed, .worked, .needed], id: \.self) { s in
                    HStack(spacing: 4) { AwardMark(status: s); Text(s.label) }
                }
            }
            .font(LoggerStyle.text(11, .bold))
        } content: {
            if rows.isEmpty { LoggerNote("Nothing matches.") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: award == .ffma ? 12 : 4) {
                    ForEach(groups, id: \.key) { group, rows in
                        if award == .ffma {
                            Text("\(group)  \(counts(totals[group] ?? []))").font(LoggerStyle.text(12, .heavy))
                            AwardTileFlow(rows: rows, rule: rule, width: 58)
                        } else {
                            state(group, rows, of: totals[group] ?? [])
                        }
                    }
                }
                .padding(.trailing, 14)
            }
        }
    }

    private func counts(_ rows: [AwardRow]) -> String {
        "\(rows.count { $0.total.status(by: rule) == .confirmed }) / \(rows.count)"
    }

    /// A state's line; its counties open below it.
    @ViewBuilder private func state(_ name: String, _ rows: [AwardRow], of all: [AwardRow]) -> some View {
        let worked = all.count { $0.total.qsos > 0 }, confirmed = all.count { $0.total.status(by: rule) == .confirmed }
        Button {
            if open.remove(name) == nil { open.insert(name) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: open.contains(name) ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold)).frame(width: 12)
                Text(name).font(LoggerStyle.text(14, .heavy)).frame(width: 30, alignment: .leading)
                AwardBar(worked: worked, confirmed: confirmed, target: all.count)
                Text("\(worked) worked").frame(width: 78, alignment: .trailing)
                Text("\(confirmed) confirmed").frame(width: 92, alignment: .trailing)
                Text("of \(all.count)").foregroundStyle(LoggerStyle.secondary).frame(width: 46, alignment: .trailing)
            }
            .font(LoggerStyle.text(12, .semibold))
            .monospacedDigit()
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open.contains(name) { AwardTileFlow(rows: rows, rule: rule, width: 128).padding(.vertical, 4) }
    }
}

private struct AwardTileFlow: View {
    let rows: [AwardRow]
    let rule: ConfirmationRule
    let width: CGFloat

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 5)], spacing: 5) {
            ForEach(rows) { row in
                let status = row.total.status(by: rule)
                Text(row.name)
                    .font(LoggerStyle.text(12, .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .foregroundStyle(status == .needed ? LoggerStyle.secondary : LoggerStyle.ink)
                    .background(status.color.opacity(status == .needed ? 0 : status == .confirmed ? 0.45 : 0.22),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(status == .needed ? LoggerStyle.line : status.color, style: .init(lineWidth: 1, dash: status == .worked ? [4, 2] : []))
                    }
                    .help(row.awardSpan)
                    .accessibilityLabel("\(row.name), \(status.label)")
            }
        }
    }
}

// MARK: - DXCC glance

/// One entity by band and mode, for the Awards panel.
struct DxccGlanceView: View {
    let glance: DxccGlance
    var rule = ConfirmationRule.any

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(glance.entity.name).font(LoggerStyle.text(14, .heavy))
                Text(glance.entity.primaryPrefix).foregroundStyle(LoggerStyle.secondary)
                if glance.entityContacts == 0 { LoggerPill("New one", color: LoggerStyle.green) } else {
                    Text("any station").foregroundStyle(LoggerStyle.secondary)
                }
            }
            .lineLimit(1)
            BandModeGrid(glance: glance, rule: rule, tally: \.tally)
        }
        .glanceBox()
    }
}

/// The station being logged, by band and mode. Every mark is a contact with that very call; its
/// country gets a line of its own, so the two cannot be mistaken for each other.
struct StationGlanceView: View {
    let glance: DxccGlance
    var rule = ConfirmationRule.any

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(glance.call).font(LoggerStyle.text(14, .heavy))
                Text(glance.stationText).foregroundStyle(LoggerStyle.secondary)
            }
            .lineLimit(1)
            if !glance.isMine {
                if glance.contacts > 0 { BandModeGrid(glance: glance, rule: rule, tally: \.station) }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(glance.entityText).foregroundStyle(LoggerStyle.secondary).fixedSize(horizontal: false, vertical: true)
                    if glance.entityContacts == 0 { LoggerPill("New one", color: LoggerStyle.green) }
                }
                .font(LoggerStyle.text(11.5))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glanceBox()
    }
}

extension DxccGlance {
    /// "not worked yet", "3 contacts, 1 more as W1AW/", or that it is the operator's own call.
    var stationText: String {
        if isMine { return "is your own call" }
        let more = elsewhere == 0 ? "" : ", \(elsewhere) more from elsewhere (\(call)/…)"
        return (contacts == 0 ? "not worked yet" : contacts == 1 ? "1 contact" : "\(contacts) contacts") + more
    }

    /// "United States: worked on 13 bands, any station".
    var entityText: String {
        let n = entityBands.count
        return n == 0 ? "\(entity.name): not worked yet" : "\(entity.name): worked on \(n == 1 ? "1 band" : "\(n) bands"), any station"
    }
}

private struct BandModeGrid: View {
    let glance: DxccGlance
    let rule: ConfirmationRule
    let tally: KeyPath<DxccGlance.Cell, AwardTally>

    var body: some View {
        Grid(horizontalSpacing: 2, verticalSpacing: 5) {
            GridRow {
                Text("")
                ForEach(glance.bands, id: \.self) { Text($0).font(LoggerStyle.text(10.5, .bold)).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: 42) }
            }
            ForEach(glance.rows, id: \.mode) { row in
                GridRow {
                    Text(row.mode.name).font(LoggerStyle.text(12, .bold)).fixedSize().gridColumnAlignment(.leading).padding(.trailing, 8)
                    ForEach(Array(zip(glance.bands, row.cells)), id: \.0) { band, cell in
                        let t = cell[keyPath: tally]
                        AwardMark(status: t.status(by: rule))
                            .help(t.qsos == 0 ? "Not worked" : "\(contacts(t.qsos)) on \(band)")
                    }
                }
            }
        }
    }
}

private extension View {
    func glanceBox() -> some View {
        padding(10).background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
    }
}

// MARK: - Words and colours

private func contacts(_ n: Int) -> String { n == 1 ? "1 contact" : "\(n) contacts" }

private extension Award {
    var icon: String {
        switch self {
        case .dxcc: "globe"
        case .was: "flag.fill"
        case .waz: "clock.fill"
        case .wpx: "textformat.abc"
        case .wac: "globe.europe.africa.fill"
        case .vucc: "square.grid.2x2.fill"
        case .ffma: "square.grid.3x3.fill"
        case .counties: "building.columns.fill"
        case .iota: "water.waves"
        case .pota: "tree.fill"
        case .sat: "antenna.radiowaves.left.and.right"
        }
    }
    /// Deep enough for white text.
    var color: Color {
        switch self {
        case .dxcc, .waz, .iota: LoggerStyle.blue
        case .was, .wpx, .counties: LoggerStyle.purple
        case .wac, .pota: LoggerStyle.deepGreen
        case .vucc, .ffma, .sat: LoggerStyle.deepOrange
        }
    }
    var ruleNote: String? {
        switch self {
        case .ffma: "6 m, confirmed by LoTW or card"
        case .counties: "Confirmed by card or eQSL"
        default: nil
        }
    }
    var listName: String {
        switch self {
        case .dxcc: "Entities"
        case .was: "States"
        case .waz: "Zones"
        case .wpx: "Prefixes"
        case .wac: "Continents"
        case .vucc, .ffma: "Grids"
        case .counties: "Counties by state"
        case .iota: "Island groups"
        case .pota: "Parks"
        case .sat: "Satellites"
        }
    }
    var emptyNote: String {
        switch self {
        case .vucc: "No grids yet. Contacts on 6 m, 2 m, 70 cm, 23 cm or by satellite with a grid count here."
        case .iota: "No islands yet. A contact counts when it carries an IOTA reference."
        case .pota: "No parks yet. Contacts logged with a park count here."
        case .sat: "No satellite contacts yet."
        default: "No contacts yet."
        }
    }
}

private extension AwardStatus {
    var label: String {
        switch self {
        case .needed: "Needed"
        case .worked: "Worked"
        case .confirmed: "Confirmed"
        }
    }
    var color: Color {
        switch self {
        case .needed: LoggerStyle.secondary
        case .worked: LoggerStyle.orange
        case .confirmed: LoggerStyle.green
        }
    }
}

private extension AwardRow {
    /// "3 contacts, 2024-06-01 to 2026-01-01"
    var awardSpan: String {
        guard let first = total.first, let last = total.last else { return "\(name): needed" }
        return "\(name): \(contacts(total.qsos)), \(UtcTime.isoDay(first)) to \(UtcTime.isoDay(last))"
    }
}
