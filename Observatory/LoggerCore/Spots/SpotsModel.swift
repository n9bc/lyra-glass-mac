import Foundation
import Observation

/// The spots window: the radio's own spots and POTA's activators, each judged against the log.
/// It marks every radio spot New DXCC, New band or Worked so the panadapter can show it, says hot
/// spots, and a click fills Log Entry.
@Observable @MainActor
final class SpotsModel {
    enum Source: String, CaseIterable, Sendable { case radio, pota }
    enum ModeFamily: String, CaseIterable, Sendable { case cw = "CW", phone = "Phone", data = "Data" }

    struct Row: Identifiable, Equatable, Sendable {
        var id: String { "\(call)@\(frequencyHz)" }
        var call: String
        var frequencyHz: Int64
        var mode: String
        var comment: String
        var band: String
        var entity: String?
        var spottedAt: Date?
        var verdict: WorkedVerdict
        /// This station is in the log on this band, or a dupe in the running contest.
        var workedHere: Bool
        var hot: Bool
        /// The POTA park.
        var park: String?
        var parkName: String?
        /// Where the map puts it.
        var place: SpotPlace?

        /// What the row says about the log, as the settings let it.
        func mark(_ s: LoggerSettings.Spots) -> SpotMark {
            guard s.statusEnabled else { return .none }
            if workedHere { return s.showWorked ? .worked : .none }
            switch verdict.entity {
            case .newDxcc: return s.showNewDxcc ? .newDxcc : .none
            case .newBand: return s.showNewBand ? .newBand : .none
            default: return .none
            }
        }
    }

    var source: Source = .radio { didSet { if source != oldValue { recompute(); if source == .pota { refreshPota() } } } }
    /// Nil for every band.
    var band: String? { didSet { recompute() } }
    var modeFamily: ModeFamily? { didSet { recompute() } }
    var neededOnly = false { didSet { recompute() } }
    var search = "" { didSet { recompute() } }

    /// The rows that pass the filters, newest first.
    private(set) var rows: [Row] = []
    /// The radio's whole list, whatever the filters, for the contest band map.
    private(set) var heardLately: [ContestSpot] = []
    /// RBN's spots while they are shown in place of the radio's, newest first.
    private(set) var rbnRows: [Row] = []
    /// What the 2D map draws: RBN's while those are shown, else the rows that pass the filters.
    var mapRows: [Row] { rbn?.isShown == true ? rbnRows : rows }
    /// The bands spots are on, low to high, for the band filter.
    private(set) var bands: [String] = []
    private(set) var potaProblem: String?
    /// Worked rows are drawn faded.
    var dimWorked: Bool { settings.current.spots.dimWorked }
    private(set) var potaFetchedAt: Date?

    /// Fills Log Entry; the logger wires it.
    @ObservationIgnored var onPick: (LogEntryModel.Pick) -> Void = { _ in }
    /// Where a callbook answer already fetched puts a call; it must not ask for one.
    @ObservationIgnored var callbookPlace: (String) -> SpotPlace? = { _ in nil }
    /// Handed the radio's whole list each time it is read again (it changed, or the log did).
    @ObservationIgnored var onBoardRead: (([BoardSpot]) -> Void)?
    /// The running contest's dupe check, judged in the spot's mode; nil while no contest runs.
    @ObservationIgnored var contestDupe: ((_ call: String, _ band: String, _ mode: String) -> Bool?)?
    /// What the dupe check's answers hang on besides the log: the session judged against, nil for none, and the
    /// operator's mode, which stands in for one a spot doesn't name.
    struct ContestState: Equatable, Sendable {
        var session: String?
        /// A weekly one was left idle: until the operator goes on with it or ends it no station is worked.
        var isIdle = false
        var mode: String
    }
    /// Observable; followed from `start` on, so set it before.
    @ObservationIgnored var contestState: (() -> ContestState?)?

    @ObservationIgnored private var rbn: RbnSpots?
    @ObservationIgnored private let board: (any SpotBoard)?
    @ObservationIgnored private let radio: (any RadioLink)?
    @ObservationIgnored private let worked: WorkedLog
    @ObservationIgnored private let hotList: HotListModel
    @ObservationIgnored private let settings: LoggerSettingsStore
    @ObservationIgnored private let cty: @Sendable () -> CtyDatabase
    @ObservationIgnored private let pota: TimedFeed<[PotaSpot]>?
    @ObservationIgnored private var all: [Row] = []
    @ObservationIgnored private var potaSpots: [PotaSpot] = []
    /// What each call on the board was last marked, by "CALL|band", so only changes are sent.
    @ObservationIgnored private var sent: [String: Sent] = [:]
    private struct Sent: Equatable { var mark: SpotMark, call: String, hz: Int64 }
    /// What the board's own spots and RBN's should be marked.
    @ObservationIgnored private var boardMarks: [String: Sent] = [:]
    @ObservationIgnored private var rbnMarks: [String: Sent] = [:]
    /// The board as last read.
    @ObservationIgnored private var read: [BoardSpot]?
    /// When each call on the board was last spotted, so a hot spot is said once per spot.
    @ObservationIgnored private var heard: [String: Date] = [:]
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    @ObservationIgnored private var potaLoop: Task<Void, Never>?
    /// The contest the marks were last judged by; nil when none is running.
    @ObservationIgnored private var contest: ContestState?

    /// POTA is asked at most once a minute.
    static let potaInterval: TimeInterval = 60

    init(board: (any SpotBoard)?, radio: (any RadioLink)?, worked: WorkedLog, hotList: HotListModel, settings: LoggerSettingsStore,
         cty: @escaping @Sendable () -> CtyDatabase, feeds: DxFeeds?) {
        self.board = board
        self.radio = radio
        self.worked = worked
        self.hotList = hotList
        self.settings = settings
        self.cty = cty
        pota = feeds.map { f in TimedFeed(every: Self.potaInterval, now: f.now) { try await f.potaSpots() } }
    }

    deinit {
        watchers.forEach { $0.cancel() }
        potaLoop?.cancel()
    }

    /// Passes RBN's spots on to the radio's display while they are shown, and judges them too.
    func follow(_ rbn: RbnSpots) {
        self.rbn = rbn
        rbn.onChange = { [weak self, weak rbn] in
            guard let self, let rbn else { return }
            board?.showRbn(rbn.isShown ? rbn.spots : nil)
            judgeRbn()
            sendMarks()
        }
    }

    /// RBN's rows alone: they change every two seconds, the board's own and the log far less.
    private func judgeRbn() {
        let s = settings.current.spots
        rbnRows = rbn?.isShown == true ? rbn!.spots.map { row(call: $0.call, hz: $0.frequencyHz, mode: $0.mode, comment: $0.comment, at: $0.spottedAt) } : []
        rbnMarks = [:]
        for r in rbnRows { rbnMarks["\(r.call)|\(r.band)"] = Sent(mark: r.mark(s), call: r.call, hz: r.frequencyHz) }
    }

    /// The board says it changed when RBN's spots or a mark did, too, which is no news of its own spots.
    private func boardChanged() {
        if rbn?.isShown == true, let read, board?.spots == read { return }
        refresh()
    }

    /// Follows the board, the log, the settings and the contest.
    func start() {
        board?.onChange = { [weak self] in self?.boardChanged() }
        let logChanges = worked.updated.stream(), settingChanges = settings.changes.stream()
        watchers.append(Task { [weak self] in for await _ in logChanges { self?.refresh() } })
        watchers.append(Task { [weak self] in for await _ in settingChanges { self?.refresh() } })
        refresh()
        followContest()
    }

    /// Refreshes when the contest starts, ends, goes stale, is gone on with or changes mode. The state hangs on
    /// the radio, so this runs as the dial turns too; it then finds nothing new and leaves the spots alone.
    private func followContest() {
        guard let contestState else { return }
        let state = withObservationTracking(contestState) {
            Task { @MainActor [weak self] in self?.followContest() }
        }
        let running = state.flatMap { $0.session == nil && !$0.isIdle ? nil : $0 }
        guard running != contest else { return }
        contest = running
        refresh()
    }

    /// Reads the board again, marks its spots and says the hot ones.
    func refresh() {
        let s = settings.current.spots
        let spots = board?.spots ?? []
        read = spots
        var marks: [String: Sent] = [:], spotted: [String: Date] = [:]
        all = spots.compactMap { spot in
            let row = row(call: spot.call, hz: spot.frequencyHz, mode: spot.mode, comment: spot.comment, at: spot.spottedAt)
            if row.band != BandHelper.unknown { marks["\(row.call)|\(row.band)"] = Sent(mark: row.mark(s), call: row.call, hz: row.frequencyHz) }
            spotted[row.call] = spot.spottedAt
            if row.hot, heard[row.call].map({ $0 < spot.spottedAt }) ?? true {
                hotList.heard(callsign: row.call, frequencyHz: row.frequencyHz, mode: row.mode)
            }
            return row
        }
        heard = spotted
        boardMarks = marks
        judgeRbn()
        heardLately = spots.map { ContestSpot(callsign: $0.call, frequencyHz: $0.frequencyHz, mode: $0.mode.nonBlank, time: $0.spottedAt) }
        sendMarks()
        recompute()
        onBoardRead?(spots)
    }

    /// What spotters wrote about a call on the radio's list, newest first.
    func comments(for call: String) -> [String] {
        let call = call.trimmed.uppercased()
        return all.filter { $0.call == call && !$0.comment.trimmed.isEmpty }
            .sorted { ($0.spottedAt ?? .distantPast) > ($1.spottedAt ?? .distantPast) }.map(\.comment)
    }

    /// Asks POTA now, unless it was asked within the minute.
    func refreshPota() {
        guard let pota else { return }
        Task {
            let r = await pota.read()
            potaSpots = r.value ?? []
            potaProblem = r.problem
            potaFetchedAt = r.fetchedAt
            recompute()
        }
    }

    /// While the window is open POTA is asked every minute.
    func setShown(_ shown: Bool) {
        potaLoop?.cancel()
        potaLoop = nil
        guard shown else { return }
        potaLoop = Task { [weak self] in
            while !Task.isCancelled {
                if self?.source == .pota { self?.refreshPota() }
                try? await Task.sleep(for: .seconds(Self.potaInterval))
            }
        }
    }

    /// Tunes to the spot and fills Log Entry with it.
    func pick(_ row: Row) {
        // The radio goes to RBN's spot of a call while those are shown, which can be on another frequency than this row.
        let isElsewhere = rbnRows.contains { $0.call == row.call && $0.frequencyHz != row.frequencyHz }
        if row.park == nil, !isElsewhere, let board {
            board.activate(call: row.call)
        } else {
            radio?.tune(hz: row.frequencyHz, mode: RadioModeMap.rigMode(log: row.mode, hz: row.frequencyHz))
        }
        onPick(LogEntryModel.Pick(callsign: row.call, frequencyHz: row.frequencyHz, mode: row.mode.nonBlank, park: row.park))
    }

    /// As a click on the station's row, also when the list's filters hide it.
    func pick(_ chance: DxCoach.Spot) {
        let hz = Int64((chance.frequencyKhz * 1000).rounded())
        if let row = all.first(where: { $0.call == chance.dxCall && $0.frequencyHz == hz }) { pick(row) }
    }

    // MARK: Rows

    private func row(call: String, hz: Int64, mode: String, comment: String, at: Date?, park: String? = nil, parkName: String? = nil) -> Row {
        let call = call.trimmed.uppercased(), band = BandHelper.band(hz: hz)
        let entity = cty().lookup(call)?.name
        let verdict = worked.verdict(callsign: call, country: entity, frequencyHz: hz, mode: mode, grid: nil)
        // While a contest runs only its dupes count as worked.
        let workedHere = contestDupe?(call, band, mode) ?? worked.isWorked(callsign: call, frequencyHz: hz)
        return Row(call: call, frequencyHz: hz, mode: mode, comment: comment, band: band, entity: entity, spottedAt: at,
                   verdict: verdict, workedHere: workedHere, hot: hotList.isHot(callsign: call, entity: entity), park: park, parkName: parkName,
                   place: park == nil ? SpotPlace.of(call, comment: comment, cty: cty(), known: callbookPlace(call) ?? worked.place(call)) : nil)
    }

    private func recompute() {
        var source: [Row]
        switch self.source {
        case .radio:
            source = all
        case .pota:
            let s = settings.current.spots, reading = radio?.reading
            source = potaSpots.compactMap { p in
                guard let hz = p.frequencyHz, hz > 0 else { return nil }
                return row(call: p.activator, hz: hz, mode: p.mode, comment: p.comments, at: p.spottedAt, park: p.reference, parkName: p.parkName)
            }
            // POTA can follow the radio's band and mode.
            if s.potaFollowBand, let hz = reading?.frequencyHz, reading?.connected == true {
                source = source.filter { $0.band == BandHelper.band(hz: hz) }
            }
            if s.potaFollowMode, let m = reading?.mode, reading?.connected == true, let family = Self.family(m) {
                source = source.filter { Self.family($0.mode) == family }
            }
        }
        bands = Set(source.map(\.band)).filter { $0 != BandHelper.unknown }
            .sorted { (BandHelper.range($0)?.lowerBound ?? 0) < (BandHelper.range($1)?.lowerBound ?? 0) }
        let text = search.trimmed.uppercased()
        rows = source.filter { r in
            (band == nil || r.band == band)
                && (modeFamily == nil || Self.family(r.mode) == modeFamily)
                && (!neededOnly || (r.verdict.isNeeded && !r.workedHere))
                && (text.isEmpty || r.call.contains(text) || (r.entity?.uppercased().contains(text) ?? false)
                    || r.comment.uppercased().contains(text) || (r.park?.contains(text) ?? false))
        }
        .sorted { ($0.spottedAt ?? .distantPast) > ($1.spottedAt ?? .distantPast) }
    }

    /// Sends the marks that changed, and clears those of spots that are gone, so the radio holds
    /// no more marks than it has spots.
    private func sendMarks() {
        guard let board else { return }
        // Where both have a station on a band, the display draws RBN's.
        let marks = boardMarks.merging(rbnMarks) { $1 }
        for (key, new) in marks where sent[key]?.mark != new.mark && !(sent[key] == nil && new.mark == .none) {
            board.mark(call: new.call, frequencyHz: new.hz, new.mark)
        }
        for (key, old) in sent where marks[key] == nil && old.mark != .none {
            board.mark(call: old.call, frequencyHz: old.hz, .none)
        }
        sent = marks
    }

    static func family(_ mode: String) -> ModeFamily? {
        let m = mode.trimmed.uppercased()
        if m.isEmpty { return nil }
        if m.hasPrefix("CW") { return .cw }
        if ["SSB", "USB", "LSB", "AM", "SAM", "FM", "NFM", "DSB", "PH", "PHONE"].contains(m) { return .phone }
        return .data
    }
}
