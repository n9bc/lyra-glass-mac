import Foundation
import Observation

/// Log History: the whole log, filtered, sorted, edited and deleted from.
@Observable @MainActor
final class LogHistoryModel {
    // MARK: What the window shows

    /// Every contact that matches, in order.
    private(set) var rows: [Qso] = []
    private(set) var statistics = QsoStatistics()
    /// Every contact in the log.
    private(set) var total = 0
    private(set) var bands: [String] = []
    private(set) var modes: [String] = []
    private(set) var hasLoaded = false
    /// Goes up when `rows` has a new filter or order. The window then draws a new list, because
    /// working out how 25,000 rows moved holds it up for over a second.
    private(set) var arrangement = 0
    var problem: String?

    /// A new filter drops the selection, so nothing out of sight can be deleted.
    var filter = LogFilter() {
        didSet {
            guard filter != oldValue else { return }
            selection = []
            refresh()
        }
    }
    var sort: [LogSort] = [.newestFirst] { didSet { if sort != oldValue { refresh() } } }
    var selection: Set<Qso.ID> = []

    /// The call filter follows the call being entered in Log Entry.
    var followsEntry: Bool {
        didSet {
            guard followsEntry != oldValue else { return }
            do { try settings.update { [followsEntry] in $0.entry.filterHistory = followsEntry } } catch {
                problem = "Settings not saved: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Connections

    /// Puts a call in Log Entry.
    @ObservationIgnored var onPick: @MainActor (_ call: String) -> Void = { _ in }
    /// The operator's own call, to tell their contacts from a club's.
    @ObservationIgnored var myCall: @MainActor () -> String? = { nil }
    /// When the background retry will next send an upload.
    @ObservationIgnored var nextAttempt: @MainActor (QslServiceSync) -> Date? = { _ in nil }

    private let book: LogBook
    private let settings: LoggerSettingsStore
    @ObservationIgnored private var shownQuery: LogQuery?
    @ObservationIgnored private var isShown = false
    @ObservationIgnored private var needsLoad = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?

    init(book: LogBook, settings: LoggerSettingsStore) {
        self.book = book
        self.settings = settings
        followsEntry = settings.current.entry.filterHistory
        let changes = book.store.changes.stream()
        watcher = Task { [weak self] in
            for await _ in changes { self?.refresh() }
        }
    }

    deinit { watcher?.cancel() }

    // MARK: Loading

    /// Nothing is loaded while the window is closed.
    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if shown { refresh() }
    }

    /// Loads again. Changes that arrive during a load share one more, so a long upload that writes
    /// contact after contact cannot pile up work.
    func refresh() {
        needsLoad = true
        guard isShown, loading == nil else { return }
        loading = Task {
            while needsLoad {
                needsLoad = false
                await load()
            }
            loading = nil
        }
    }

    /// Returns once the list shows the latest changes.
    func settled() async { await loading?.value }

    private func load() async {
        let query = LogQuery(filter: filter, sort: sort, myCall: myCall()), store = book.store
        do {
            let statistics = try await store.statistics(myCall: query.myCall)
            let log = try await store.all()
            let (found, bands, modes) = await Task.detached(priority: .userInitiated) {
                (query.run(log), LogFieldOptions.bands(in: log), LogFieldOptions.modes(in: log))
            }.value
            if query != shownQuery { arrangement += 1 }
            shownQuery = query
            rows = found
            total = log.count
            self.statistics = statistics
            self.bands = bands
            self.modes = modes
            hasLoaded = true
            if !selection.isEmpty { selection.formIntersection(found.lazy.map(\.id)) }
        } catch {
            problem = "The log could not be read: \(error.localizedDescription)"
        }
    }

    // MARK: Filtering

    func clearFilter() { filter = LogFilter() }

    /// The call in Log Entry changed.
    func entryCallChanged(to call: String) {
        if followsEntry { filter.callsign = call }
    }

    /// The contacts an export writes: the selected ones, or with none selected every match.
    var exportIds: [Qso.ID] { rows.lazy.map(\.id).filter { selection.isEmpty || selection.contains($0) } }

    func pick(_ id: Qso.ID) {
        if let q = rows.first(where: { $0.id == id }) { onPick(q.callsign) }
    }

    func uploadBadges(_ q: Qso) -> [UploadBadge] { UploadBadge.badges(q.qslSync, nextAttempt: nextAttempt) }

    // MARK: Editing

    /// The contact in the edit card, as it was when the card opened.
    private(set) var editing: Qso?
    var form: ContactForm?
    private(set) var isSaving = false

    /// Opens the edit card on the contact as the log holds it now.
    func beginEdit(_ id: Qso.ID) async {
        do {
            guard let q = try await book.store.get(id) else { return problem = Self.goneText }
            editing = q
            form = ContactForm(q)
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    func cancelEdit() {
        editing = nil
        form = nil
    }

    /// Saves the card and closes it. On an error it stays open with what was typed.
    @discardableResult func saveEdit() async -> Bool {
        guard let editing, let form, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        guard await save(editing, form) else { return false }
        cancelEdit()
        return true
    }

    /// Saves one cell edited in the list.
    @discardableResult func commit(_ text: String, to column: LogColumn, of q: Qso) async -> Bool {
        guard let field = ContactForm.field(column) else { return false }
        var form = ContactForm(q)
        form[keyPath: field] = text
        return await save(q, form)
    }

    private func save(_ q: Qso, _ form: ContactForm) async -> Bool {
        do {
            let edit = try form.edit(from: ContactForm(q))
            if edit != QsoEdit() {
                guard try await book.edit(q.id, edit) != nil else {
                    problem = Self.goneText
                    return false
                }
                refresh()
                await settled()
            }
            problem = nil
            return true
        } catch {
            problem = "Not saved: \(error.localizedDescription)"
            return false
        }
    }

    private static let goneText = "This contact is no longer in the log"

    // MARK: Deleting

    /// The contacts waiting for the operator to confirm their deletion.
    var deleteRequest: [Qso.ID]?
    /// Deleted contacts, the last deletion at the end. Kept until Lyra quits.
    private(set) var deleted: [[Qso]] = []
    private(set) var isDeleting = false

    func askToDelete(_ ids: Set<Qso.ID>) {
        if !ids.isEmpty { deleteRequest = Array(ids) }
    }

    static func deleteQuestion(_ count: Int) -> String {
        count == 1 ? "Delete 1 contact?" : "Delete \(count.formatted()) contacts?"
    }

    /// Deletes after the operator agreed. Returns how many were still there to delete.
    @discardableResult func delete(_ ids: [Qso.ID]) async -> Int {
        deleteRequest = nil
        guard !ids.isEmpty, !isDeleting else { return 0 }
        isDeleting = true
        defer { isDeleting = false }
        do {
            let gone = try await book.delete(ids)
            if !gone.isEmpty { deleted.append(gone) }
            if let editing, ids.contains(editing.id) { cancelEdit() }
            selection.subtract(ids)
            problem = nil
            refresh()
            await settled()
            return gone.count
        } catch {
            problem = "Nothing was deleted: \(error.localizedDescription)"
            return 0
        }
    }

    /// Puts the last deletion back, ids and all.
    func undoDelete() async {
        guard let last = deleted.last, !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await book.restore(last)
            deleted.removeLast()
            problem = nil
            refresh()
            await settled()
        } catch { problem = "Not restored: \(error.localizedDescription)" }
    }
}
