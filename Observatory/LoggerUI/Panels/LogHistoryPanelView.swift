import SwiftUI

/// The whole log as a table, with filters, edits, deletion and each contact's QSL state.
struct LogHistoryPanelView: View {
    @Bindable var model: LogHistoryModel
    let entry: LogEntryModel
    /// Writes these contacts to an ADIF file.
    var exportSelected: (([Qso.ID]) -> Void)?
    /// Asks for an ADIF file and imports it.
    var importFile: (() -> Void)?
    /// Sends one contact to a service again now.
    var retryUpload: ((QslService, Qso.ID) -> Void)?
    @State var showsMoreFilters = false

    /// The operator's widths, order and hidden columns.
    @AppStorage("loggerHistoryColumns") private var columns = TableColumnCustomization<Qso>()

    var body: some View {
        LoggerPanelFrame {
            LoggerCard("Log History", icon: "list.bullet.rectangle.fill") {
                summary
            } content: {
                filters
                if showsMoreFilters { moreFilters }
                if let problem = model.problem { LoggerNote(problem, kind: .problem) }
                HStack(alignment: .top, spacing: 12) {
                    list
                    if let form = Binding($model.form), let q = model.editing {
                        Divider()
                        ContactEditCard(model: model, qso: q, form: form).frame(width: 330)
                    }
                }
                footer
            }
        }
        .onAppear { model.setShown(true) }
        .onChange(of: entry.call) { _, call in model.entryCallChanged(to: call) }
        .confirmationDialog(
            LogHistoryModel.deleteQuestion(model.deleteRequest?.count ?? 0),
            isPresented: Binding(get: { model.deleteRequest != nil }, set: { if !$0 { model.deleteRequest = nil } }),
            presenting: model.deleteRequest
        ) { ids in
            Button("Delete", role: .destructive) { Task { await model.delete(ids) } }
        } message: { _ in
            Text("Undo Delete brings them back until you quit Lyra. Copies already on QRZ, LoTW and other services stay there.")
        }
    }

    // MARK: Summary

    private var summary: some View {
        HStack(spacing: 18) {
            fact(model.statistics.totalQsos, "contacts")
            fact(model.statistics.lotwConfirmed, "LoTW")
            fact(model.statistics.uniqueCountries, "countries")
            fact(model.statistics.uniqueGrids, "grids")
            fact(model.statistics.qsosToday, "today")
        }
        .help("Your own contacts. Ones made under another station's call are not counted.")
    }

    private func fact(_ value: Int, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value.formatted()).font(LoggerStyle.text(16, .heavy)).monospacedDigit()
            Text(label).font(LoggerStyle.text(11, .semibold)).foregroundStyle(LoggerStyle.secondary)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    // MARK: Filters

    private var filters: some View {
        HStack(spacing: 8) {
            LoggerField("Call", text: Binding(get: { model.filter.callsign }, set: { model.filter.callsign = $0.uppercased() }))
                .frame(minWidth: 90)
            LoggerField("Name", text: $model.filter.name).frame(minWidth: 90)
            menu("Band", $model.filter.band, [("", "All")] + model.bands.map { ($0, $0) })
            menu("Mode", $model.filter.mode, [("", "All")] + model.modes.map { ($0, $0) })
            menu("Confirmed", $model.filter.confirmation, Self.confirmations)
            LoggerChip("More filters", isOn: showsMoreFilters) { showsMoreFilters.toggle() }
            Button("Clear") { model.clearFilter() }
                .buttonStyle(.loggerPlain)
                .disabled(model.filter.isEmpty)
        }
    }

    private static let confirmations: [(LogFilter.Confirmation?, String)] = [
        (nil, "All"), (.confirmed, "Yes"), (.unconfirmed, "No"),
        (.by(.lotw), "By LoTW"), (.by(.eqsl), "By eQSL"), (.by(.qrz), "By QRZ"), (.by(.card), "By card"),
    ]
    private static let uploads: [(LogFilter.Upload?, String)] = [
        (nil, "All"), (.state(.synced), "Sent"), (.state(.pending), "No result yet"), (.state(.retryable), "Will retry"),
        (.state(.blocked), "Needs attention"), (.untracked, "Not tracked"),
    ]
    private static let services: [(QslService?, String)] = [(nil, "Any")] + QslService.allCases.map { ($0, $0.title) }

    private var moreFilters: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                day("From", $model.filter.fromDate)
                day("To", $model.filter.toDate)
                menu("Upload", $model.filter.upload, Self.uploads)
                menu("Service", $model.filter.uploadService, Self.services)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                column("Country", .country)
                column("Grid", .grid)
                column("MHz", .frequency)
                column("Sent", .sent)
                column("Rcvd", .received)
                column("Contest", .contest)
                column("Op call", .op)
                column("Remarks", .remarks)
            }
        }
    }

    private func column(_ label: String, _ c: LogColumn) -> some View {
        LoggerField(label, text: Binding(get: { model.filter.columns[c] ?? "" }, set: { model.filter.columns[c] = $0.isEmpty ? nil : $0 }))
    }

    private func menu<T: Hashable>(_ label: String, _ value: Binding<T>, _ options: [(T, String)]) -> some View {
        LoggerFieldBox(label: label) { LoggerMenu(label: label, value: value, options: options) }.fixedSize()
    }

    private func day(_ label: String, _ date: Binding<Date?>) -> some View {
        LoggerFieldBox(label: label + " (UTC)") {
            if let set = Binding(date) {
                HStack(spacing: 4) {
                    DatePicker(label, selection: set, displayedComponents: .date)
                        .labelsHidden()
                        .environment(\.timeZone, .gmt)
                    Button("Any day", systemImage: "xmark.circle.fill") { date.wrappedValue = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(LoggerStyle.secondary)
                }
            } else {
                Button("Any day") { date.wrappedValue = UtcTime.startOfDay(Date()) }
                    .buttonStyle(.plain).font(LoggerStyle.text(14, .bold))
            }
        }
        .fixedSize()
    }

    // MARK: The list

    private var list: some View {
        Table(model.rows, selection: $model.selection, sortOrder: $model.sort, columnCustomization: $columns) {
            Group {
                column("Date (UTC)", .date, width: 118) { plain(UtcTime.isoMinute($0.qsoDate)) }
                column("Call", .call, width: 88) { cell($0, .call, weight: .heavy) }
                column("Op", .op, width: 64) { q in
                    plain(LogColumn.op.text(q, myCall: model.myCall())).foregroundStyle(LoggerStyle.orange)
                }
                column("Band", .band, width: 48) { plain($0.band) }
                TableColumn("MHz", sortUsing: LogSort(column: .frequency)) { cell($0, .frequency) }
                    .width(min: 40, ideal: 80)
                    .customizationID(LogColumn.frequency.rawValue)
                    .defaultVisibility(.hidden)
                column("Mode", .mode, width: 58) { plain($0.mode) }
                column("Sent", .sent, width: 42) { cell($0, .sent) }
                column("Rcvd", .received, width: 42) { cell($0, .received) }
            }
            Group {
                column("QSL", .qsl, width: 74) { q in ConfirmationBadgeRow(badges: ConfirmationBadge.badges(q)) }
                column("Uploads", .uploads, width: 74) { q in
                    UploadBadgeRow(badges: model.uploadBadges(q), retry: retryUpload.map { retry in { retry($0, q.id) } })
                }
                column("Grid", .grid, width: 58) { cell($0, .grid) }
                column("Name", .name, width: 90) { cell($0, .name) }
                column("Country", .country, width: 110) { cell($0, .country) }
                column("Contest", .contest, width: 90) { plain(LogColumn.contest.text($0, myCall: nil)) }
                column("Remarks", .remarks, width: 150) { cell($0, .remarks) }
            }
        }
        .id(model.arrangement)
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
        .clipShape(RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
        .overlay {
            if model.rows.isEmpty, model.hasLoaded {
                LoggerNote(model.total == 0 ? "No contacts yet. Log one in Log Entry." : "No contact matches these filters.")
            }
        }
        .contextMenu(forSelectionType: Qso.ID.self) { ids in
            if let id = ids.first, ids.count == 1 {
                Button("Edit…") { Task { await model.beginEdit(id) } }
                Button("Put Call in Log Entry") { model.pick(id) }
                Divider()
            }
            if !ids.isEmpty {
                Button("Delete…", role: .destructive) { model.askToDelete(ids) }
            }
        } primaryAction: { ids in
            if let id = ids.first, ids.count == 1 { Task { await model.beginEdit(id) } }
        }
        .onDeleteCommand { model.askToDelete(model.selection) }
    }

    private func column<Content: View>(
        _ title: LocalizedStringKey, _ c: LogColumn, width: CGFloat, @ViewBuilder content: @escaping (Qso) -> Content
    ) -> some TableColumnContent<Qso, LogSort> {
        TableColumn(title, sortUsing: LogSort(column: c), content: content)
            .width(min: 36, ideal: width)
            .customizationID(c.rawValue)
    }

    private func plain(_ text: String) -> some View {
        Text(text).font(LoggerStyle.text(12, .semibold)).monospacedDigit().lineLimit(1).help(text)
    }

    /// Text that can be edited in place once its row is the one selected.
    @ViewBuilder private func cell(_ q: Qso, _ c: LogColumn, weight: Font.Weight = .semibold) -> some View {
        let text = c.text(q, myCall: nil)
        if model.selection == [q.id] {
            InlineCell(text: text, weight: weight) { await model.commit($0, to: c, of: q) }
        } else {
            Text(text).font(LoggerStyle.text(12, weight)).monospacedDigit().lineLimit(1).help(text)
        }
    }

    // MARK: Actions

    private var footer: some View {
        HStack(spacing: 8) {
            Text(countText).font(LoggerStyle.text(12, .bold)).monospacedDigit().foregroundStyle(LoggerStyle.secondary)
                .lineLimit(1).layoutPriority(1)
            Spacer(minLength: 8)
            LoggerChip("Follow Log Entry", isOn: model.followsEntry, color: LoggerStyle.green) { model.followsEntry.toggle() }
                .help("Show earlier contacts with the call being entered")
            if let importFile { Button("Import…", action: importFile).buttonStyle(.loggerPlain) }
            if let exportSelected {
                Button("Export \(model.exportIds.count.formatted())…") { exportSelected(model.exportIds) }
                    .buttonStyle(.loggerPlain)
                    .disabled(model.rows.isEmpty)
                    .help(model.selection.isEmpty ? "Export every contact shown" : "Export the selected contacts")
            }
            if let last = model.deleted.last {
                Button("Undo Delete (\(last.count.formatted()))") { Task { await model.undoDelete() } }
                    .buttonStyle(.loggerBold(LoggerStyle.orange))
                    .disabled(model.isDeleting)
            }
            Button("Edit") {
                if let id = model.selection.first { Task { await model.beginEdit(id) } }
            }
            .buttonStyle(.loggerPlain)
            .disabled(model.selection.count != 1)
            Button("Delete…") { model.askToDelete(model.selection) }
                .buttonStyle(.loggerBold(LoggerStyle.red))
                .disabled(model.selection.isEmpty || model.isDeleting)
        }
    }

    private var countText: String {
        let shown = model.rows.count == model.total
            ? "\(model.total.formatted()) shown" : "\(model.rows.count.formatted()) of \(model.total.formatted()) shown"
        return model.selection.isEmpty ? shown : shown + ", \(model.selection.count.formatted()) selected"
    }
}

// MARK: - Pieces

/// A menu that looks like the text in a `LoggerField`.
private struct LoggerMenu<T: Hashable>: View {
    let label: String
    @Binding var value: T
    let options: [(T, String)]

    var body: some View {
        Menu {
            Picker(label, selection: $value) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(options.first { $0.0 == value }?.1 ?? "").font(LoggerStyle.text(14, .bold)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(LoggerStyle.secondary)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.0 == value }?.1 ?? "")
    }
}

/// A list cell being edited: Return or leaving it saves, Esc puts the old text back.
private struct InlineCell: View {
    let text: String
    let weight: Font.Weight
    let save: (String) async -> Bool
    @State private var typed = ""
    /// What `typed` began as. The stored text can change while the field is open, and that alone
    /// must not write the old text back over it.
    @State private var began = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $typed)
            .textFieldStyle(.plain)
            .textBoxFont(12, weight)
            .monospacedDigit()
            .focused($focused)
            .onAppear(perform: reset)
            .onChange(of: text) { if typed == began { reset() } }
            .onSubmit { focused = false }
            .onExitCommand {
                reset()
                focused = false
            }
            .onChange(of: focused) { _, now in if !now { commit() } }
            // Choosing another row removes this field without a change of focus.
            .onDisappear(perform: commit)
    }

    private func reset() { (typed, began) = (text, text) }

    private func commit() {
        guard typed != began else { return }
        let new = typed
        began = new
        Task { if await !save(new) { reset() } }
    }
}

private struct BadgeLetter: View {
    let letter: String
    let color: Color
    let title: String

    var body: some View {
        Text(letter)
            .font(LoggerStyle.text(10, .heavy))
            .foregroundStyle(LoggerStyle.ink)
            .frame(width: 16, height: 16)
            .background(color.opacity(0.32), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(color.opacity(0.8), lineWidth: 0.75))
            .help(title)
            .accessibilityLabel(title)
    }
}

/// The channels that have confirmed a contact.
struct ConfirmationBadgeRow: View {
    let badges: [ConfirmationBadge]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(badges) { BadgeLetter(letter: $0.letter, color: LoggerStyle.green, title: $0.title) }
        }
    }
}

/// How each service's upload of a contact stands. Empty when nothing is known.
struct UploadBadgeRow: View {
    let badges: [UploadBadge]
    var retry: ((QslService) -> Void)?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(badges) { b in
                if b.canRetry, let retry {
                    Button { retry(b.service) } label: {
                        BadgeLetter(letter: b.letter, color: b.state.color, title: b.title + " (click to retry now)")
                    }
                    .buttonStyle(.plain)
                } else {
                    BadgeLetter(letter: b.letter, color: b.state.color, title: b.title)
                }
            }
        }
    }
}

private extension UploadBadge.State {
    var color: Color {
        switch self {
        case .synced: LoggerStyle.green
        case .pending: LoggerStyle.blue
        case .retryable: LoggerStyle.gold
        case .blocked: LoggerStyle.red
        }
    }
}

/// One contact's details, for editing.
private struct ContactEditCard: View {
    let model: LogHistoryModel
    let qso: Qso
    @Binding var form: ContactForm

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Edit \(qso.callsign)").font(LoggerStyle.text(15, .heavy)).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    LoggerField("Call", text: upper(\.callsign), size: 20)
                    LoggerFieldBox(label: "Date and time (UTC)") {
                        DatePicker("Date and time, UTC", selection: $form.date)
                            .labelsHidden()
                            .environment(\.timeZone, .gmt)
                    }
                    HStack(spacing: 8) {
                        menu("Band", $form.band, LogFieldOptions.bands, stored: qso.band)
                        menu("Mode", $form.mode, LogFieldOptions.modes, stored: qso.mode)
                        LoggerField("MHz", text: $form.mhz)
                    }
                    HStack(spacing: 8) {
                        LoggerField("Sent", text: $form.rstSent)
                        LoggerField("Rcvd", text: $form.rstRcvd)
                        LoggerField("Grid", text: upper(\.grid))
                    }
                    HStack(spacing: 8) {
                        LoggerField("Name", text: $form.name)
                        LoggerField("QTH", text: $form.qth)
                    }
                    HStack(spacing: 8) {
                        LoggerField("State", text: upper(\.state)).frame(width: 70)
                        LoggerField("County", text: $form.county)
                        LoggerField("Country", text: $form.country)
                    }
                    LoggerField("Remarks", text: $form.comment)
                    confirmations
                    details
                }
            }
            HStack(spacing: 8) {
                Button(model.isSaving ? "Saving…" : "Save changes") { Task { await model.saveEdit() } }
                    .buttonStyle(.loggerBold(fullWidth: true))
                    .disabled(model.isSaving)
                Button("Cancel") { model.cancelEdit() }
                    .buttonStyle(.loggerPlain)
                    .keyboardShortcut(.cancelAction)
            }
        }
        // A fresh card for each contact, so no field keeps the last one's text.
        .id(qso.id)
    }

    private func upper(_ field: WritableKeyPath<ContactForm, String>) -> Binding<String> {
        Binding(get: { form[keyPath: field] }, set: { form[keyPath: field] = $0.uppercased() })
    }

    private func menu(_ label: String, _ value: Binding<String>, _ known: [String], stored: String) -> some View {
        LoggerFieldBox(label: label) {
            LoggerMenu(label: label, value: value,
                       options: LogFieldOptions.choices(known, stored: stored).options.map { ($0, $0) })
        }
    }

    private var confirmations: some View {
        FlowLayout(spacing: 6) {
            flag("LoTW", $form.lotwRcvd, "LoTW has confirmed this contact. Counts for awards.")
            flag("eQSL", $form.eqslRcvd, "eQSL has confirmed this contact.")
            flag("QRZ", $form.qrzRcvd, "QRZ Logbook has confirmed this contact.")
            flag("Card received", $form.cardRcvd, "A paper card came for this contact. Counts for awards.")
            flag("Card sent", $form.cardSent, "You mailed a paper card. This is not a confirmation.")
        }
    }

    private func flag(_ title: String, _ on: Binding<Bool>, _ help: String) -> some View {
        LoggerChip(title, isOn: on.wrappedValue, color: LoggerStyle.green) { on.wrappedValue.toggle() }.help(help)
    }

    /// What the form does not edit.
    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(model.uploadBadges(qso)) { LoggerNote($0.title) }
            if let c = qso.contest?.contestId?.nonBlank { LoggerNote("Contest: \(c)") }
            if let source = qso.radioSource?.nonBlank { LoggerNote("Logged by \(source)") }
            if let notes = qso.notes?.nonBlank { LoggerNote("Notes: \(notes)") }
            ForEach(Array(qso.adifExtra), id: \.name) { LoggerNote("\($0.name): \($0.value)") }
        }
    }
}
