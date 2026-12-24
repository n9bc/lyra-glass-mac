import Foundation
import Observation

/// What the contest has to know of its entry form.
@MainActor
protocol ContestForm: AnyObject {
    /// A call is in the box.
    var isTyping: Bool { get }
    /// A message is going out.
    var isSending: Bool { get }
    /// Ends the message going out, if there is one.
    func endMessage()
}

/// The contest being run: its session, contacts and score. Every contact goes through the log
/// first, so what is counted is always on disk.
@Observable @MainActor
final class ContestService {
    /// The operator's own station, for contests they enter under their own call.
    struct Station: Equatable, Sendable {
        var callsign: String
        var grid: String
    }

    private(set) var session: ContestSession?
    private(set) var definition: ContestDefinition?
    /// In the order they were made.
    private(set) var contacts: [Qso] = []
    private(set) var totals = ContestTotals()
    /// Every session, newest first.
    private(set) var sessions: [ContestSession] = []
    private(set) var catalog: ContestCatalog
    private(set) var callHistory: CallHistory
    /// What went wrong last with the session's file or with a broadcast. Logging errors are thrown.
    private(set) var problem: String?

    /// Nil until the session's contacts are read.
    private var tally: ContestTally?
    @ObservationIgnored private var isSaving = false
    /// Changes of session under way.
    private var changes = 0
    /// Counts changes to `contacts`, so a slow read of the log cannot undo a newer one.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var watcher: Task<Void, Never>?
    /// When the operator last started or opened the session, or said to go on with it.
    private var resumedAt: Date?
    /// A contact was to be logged in an idle session, so the question no longer waits for the call box.
    private var askedFor = false
    /// Whether the session was idle when last looked at. Time passing is not observable; this is.
    private var seenIdle = false
    @ObservationIgnored private var idleWatch: Task<Void, Never>?
    /// The entry form, which sets this.
    @ObservationIgnored weak var form: (any ContestForm)?

    let settings: LoggerSettingsStore
    let reference: ReferenceData
    let station: @MainActor () -> Station
    private let book: LogBook
    private let http: any HttpTransport
    private let callHistoryFile: URL?
    /// How often a weekly contest is looked at for having gone idle.
    private let idleCheck: Duration
    private static let kind = "contestSession"

    /// `folder` keeps the operator's contest definitions and call history file; nil keeps them in
    /// memory. `station` defaults to the logger's own settings.
    init(book: LogBook, settings: LoggerSettingsStore, reference: ReferenceData, http: any HttpTransport, folder: URL?,
         station: (@MainActor () -> Station)? = nil, staleCheck: Duration = .seconds(30)) {
        idleCheck = staleCheck
        self.book = book
        self.settings = settings
        self.reference = reference
        self.http = http
        self.station = station ?? { Station(callsign: settings.current.station.callsign, grid: settings.current.station.grid) }
        catalog = ContestCatalog(folder: folder)
        callHistoryFile = folder?.appending(path: "callhistory.txt")
        callHistory = callHistoryFile.flatMap { try? Data(contentsOf: $0) }
            .map { CallHistory(text: String(decoding: $0, as: UTF8.self)) } ?? CallHistory()
        followLog()
    }

    var now: Date { book.now() }
    /// The contests to choose from, without the ones the operator hid.
    var contests: [ContestDefinition] {
        let hidden = settings.current.contest.hiddenContestIds
        return catalog.all.filter { !hidden.contains($0.id) }
    }

    // MARK: Sessions

    /// What the operator sent in their last contest under their own call, to start the next one with.
    func lastExchange() -> ContestMyExchange {
        let own = station()
        guard var e = sessions.first(where: { $0.callsign.equalsIgnoringCase(own.callsign.trimmed) })?.myExchange else {
            return ContestMyExchange(grid: own.grid.nonBlank)
        }
        // Bonus points belong to the one contest, and the location follows from the call.
        (e.bonusPoints, e.country, e.dxcc, e.continent, e.ituZone) = (nil, nil, nil, nil, nil)
        return e
    }

    /// Reads the sessions and goes on with the active one. Called once at launch.
    func load() async {
        do {
            sessions = try await book.store.documents(ContestSession.self, kind: Self.kind).sorted { $0.startedAt > $1.startedAt }
            try await open(sessions.first(where: \.active))
        } catch {
            problem = "The contest sessions could not be read: \(error.localizedDescription)"
        }
    }

    /// Starts a contest and makes it the active one. A blank call is the operator's own.
    func start(_ id: String, callsign: String = "", label: String = "", exchange: ContestMyExchange = .init()) async throws {
        guard let d = catalog[id] else { throw ContestError("There is no contest “\(id)”.") }
        guard let call = callsign.nonBlank?.uppercased() ?? station().callsign.nonBlank?.uppercased() else {
            throw ContestError("Enter the callsign you are using.")
        }
        var s = ContestSession(definitionId: id, callsign: call, myExchange: exchange, startedAt: now, active: true)
        let when = d.sessionHours == nil ? "\(UtcTime.components(now).year)" : "\(UtcTime.isoDay(now)) \(UtcTime.hhmm(now))Z"
        s.label = label.nonBlank ?? "\(d.name) \(when)"
        s.myExchange.locate(reference.cty.lookup(call))
        s.role = ContestTally.role(in: d, of: s.myExchange)
        try await activate(s)
    }

    /// Goes back to an earlier session.
    func activate(_ s: ContestSession) async throws {
        guard catalog[s.definitionId] != nil else { throw ContestError("The contest of “\(s.label)” is no longer defined.") }
        beginChange()
        defer { changes -= 1 }
        for var other in sessions where other.active && other.id != s.id {
            (other.active, other.endedAt) = (false, now)
            try await save(other)
        }
        var s = s
        (s.active, s.endedAt) = (true, nil)
        try await save(s)
        try await open(s, resumedAt: now)
    }

    func stop() async throws {
        guard var s = session else { return }
        beginChange()
        defer { changes -= 1 }
        (s.active, s.endedAt) = (false, now)
        try await save(s)
        try await open(nil)
    }

    /// Forgets a session. Its contacts stay in the log.
    func delete(_ s: ContestSession) async throws {
        let isCurrent = session?.id == s.id
        if isCurrent { beginChange() }
        defer { if isCurrent { changes -= 1 } }
        try await book.store.deleteDocument(kind: Self.kind, id: s.id)
        sessions.removeAll { $0.id == s.id }
        if session?.id == s.id { try await open(nil) }
    }

    /// Changes what the operator sends. Points can depend on it, so the log is scored again.
    func setExchange(_ exchange: ContestMyExchange) async throws {
        guard var s = session, let definition else { return }
        s.myExchange = exchange
        if let entity = reference.cty.lookup(s.callsign) {
            // Located afresh, so a zone the operator cleared gets its default back.
            (s.myExchange.country, s.myExchange.dxcc) = (nil, nil)
            s.myExchange.locate(entity)
        }
        s.role = ContestTally.role(in: definition, of: s.myExchange)
        session = s
        try await save(s)
        try await reload()
    }

    /// Whether to ask before going on: nothing was logged for longer than any contest, or one session of
    /// a weekly one, lasts. The others are asked about only after a restart. A weekly one is also asked
    /// about while the app stays open, as its next session may be the same day. The question takes the
    /// place of the entry form, so it waits for the message going out, and for the call being typed
    /// unless that was to be logged.
    var isStale: Bool {
        guard let session else { return false }
        if definition?.sessionHours == nil {
            guard resumedAt == nil, ContestSession.isStale(startedAt: session.startedAt, contacts: contacts.map(\.qsoDate), now: now) else { return false }
        } else if !isIdle {
            return false
        }
        guard let form else { return true }
        return !form.isSending && (askedFor || !form.isTyping)
    }

    /// Whether nothing was logged in a weekly contest for longer than one session lasts, so that its contacts
    /// may belong to an earlier one. Typing and sending do not count: they may be for the next one. False in
    /// every other contest.
    var isIdle: Bool {
        _ = seenIdle
        guard let session, let hours = definition?.sessionHours else { return false }
        let done = contacts.map(\.qsoDate) + [session.startedAt, resumedAt].compactMap(\.self)
        return ContestSession.isStale(startedAt: session.startedAt, contacts: done, now: now, after: TimeInterval(hours) * 3600)
    }

    func resume() {
        (resumedAt, askedFor) = (now, false)
        lookForIdle()
    }

    /// Time alone can end this, and only the operator or the log can undo it, so it is looked for until then.
    var isWatchingForIdle: Bool { idleWatch != nil }

    /// Tells the views and the spot marks when the session has gone idle, or no longer is.
    private func lookForIdle() {
        let idle = isIdle
        if idle != seenIdle { seenIdle = idle }
        guard definition?.sessionHours != nil, !idle else {
            idleWatch?.cancel()
            idleWatch = nil
            return
        }
        guard idleWatch == nil else { return }
        idleWatch = Task { [weak self, idleCheck] in
            while true {
                try? await Task.sleep(for: idleCheck)
                guard !Task.isCancelled, let self else { return }
                lookForIdle()
            }
        }
    }

    /// The session is being ended, started, opened or removed. Until it is, no message may be sent.
    var isChanging: Bool { changes > 0 }

    /// The Stop button goes with the contest, so what it would stop ends first.
    private func beginChange() {
        changes += 1
        form?.endMessage()
    }

    private func save(_ s: ContestSession) async throws {
        try await book.store.putDocument(s, kind: Self.kind, id: s.id)
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s } else { sessions.insert(s, at: 0) }
    }

    private func open(_ s: ContestSession?, resumedAt: Date? = nil) async throws {
        session = s
        definition = s.flatMap { catalog[$0.definitionId] }
        (self.resumedAt, askedFor) = (resumedAt, false)
        (contacts, totals, tally) = ([], ContestTotals(), nil)
        revision += 1
        try await reload()
    }

    // MARK: Logging

    /// What the operator typed for one contact.
    struct Entry: Equatable, Sendable {
        var callsign: String
        /// "20m"
        var band: String
        var mode: String
        var submode: String?
        var frequencyKhz: Double?
        var rstSent: String?
        /// The received exchange, by field key.
        var received: [String: String] = [:]
    }

    /// Logs a contact and counts it. A duplicate is logged too: it was made on the air, number and all.
    @discardableResult func log(_ entry: Entry) async throws -> Qso {
        guard entry.callsign.nonBlank != nil else { throw ContestError("Enter a callsign.") }
        guard var s = session, let definition else { throw ContestError("No contest is running.") }
        // The next contact is judged against this one, so they are saved one at a time.
        guard !isSaving else { throw ContestError("The last contact is still being saved.") }
        if isIdle {
            askedFor = true
            lookForIdle()
            throw ContestError("“\(s.label)” has been idle too long. Go on with it or end it, then log the contact again.")
        }
        isSaving = true
        defer { isSaving = false }

        var q = contact(entry, s, definition)
        if definition.serial != .none {
            q.contest!.serialSent = ContestSession.serialText(s.takeSerial(definition.serial, band: entry.band))
            session = s
            // Saved before the contact: a number must never be given twice, while a gap is harmless.
            try await save(s)
        }
        let e = tally?.evaluate(q) ?? ContestEvaluation()
        (q.contest!.qsoPoints, q.contest!.isDupe, q.contest!.mults) = (e.points, e.isDupe, e.mults.isEmpty ? nil : e.mults)

        let stored = try await book.log(q)
        if session?.id == s.id, !contacts.contains(where: { $0.id == stored.id }) {
            contacts.append(stored)
            tally?.add(stored)
            totals = tally?.totals ?? totals
            revision += 1
        }
        broadcast(stored, definition, s, totals)
        return stored
    }

    /// Corrects a contact of this session, then scores the session again: what a contact is worth
    /// depends on the ones before it.
    func correct(_ id: String, callsign: String, received: [String: String]) async throws {
        guard let call = callsign.nonBlank?.uppercased() else { throw ContestError("Enter a callsign.") }
        guard let session, let definition else { throw ContestError("No contest is running.") }
        let entity = reference.cty.lookup(call)
        let changed = try await book.store.edit(id) { @Sendable q in
            guard q.contest?.sessionId == session.id else { return false }
            if q.callsign != call {
                // The name and grid belonged to the other station.
                (q.callsign, q.name, q.grid, q.station) = (call, nil, nil, nil)
            }
            ContestExchange.apply(received, to: &q, definition: definition, entity: entity)
            return true
        }
        guard changed != nil else { throw ContestError("That contact is no longer in the log.") }
        try await reload()
    }

    func remove(_ id: String) async throws {
        guard contacts.contains(where: { $0.id == id }) else { throw ContestError("That contact is not in this session.") }
        try await book.store.delete(id)
        try await reload()
    }

    private func contact(_ entry: Entry, _ s: ContestSession, _ d: ContestDefinition) -> Qso {
        let call = entry.callsign.trimmed.uppercased(), date = UtcTime.stored(now)
        var q = Qso(callsign: call, qsoDate: date, timeOn: UtcTime.hhmmss(date), band: entry.band, mode: entry.mode)
        q.frequency = entry.frequencyKhz
        q.rstSent = entry.rstSent
        q.radioSource = entry.frequencyKhz == nil ? nil : "Lyra"
        if let submode = entry.submode { q.adifExtra["SUBMODE"] = submode }
        q.contest = ContestInfo(contestId: d.id, sessionId: s.id)
        // Set only for another call: that is what keeps a club's contacts out of the operator's
        // own uploads and awards.
        let own = station().callsign.trimmed
        if !s.callsign.equalsIgnoringCase(own) {
            q.contest!.stationCallsign = s.callsign
            q.contest!.operator = own.nonBlank?.uppercased()
        }
        ContestExchange.apply(entry.received, to: &q, definition: d, entity: reference.cty.lookup(call))
        if d.assumesReport == true { q.rstRcvd = q.rstRcvd ?? SignalReport.standard(mode: q.mode) }
        return q
    }

    /// Reads the session's contacts, scores them from the first, and saves the scores that changed.
    private func reload() async throws {
        defer { lookForIdle() }
        guard let session, let definition else { return }
        var read: Int, log: [Qso]
        repeat {
            read = revision
            log = try await book.store.contacts(inSession: session.id)
            guard self.session?.id == session.id else { return }
        } while read != revision
        let (tally, changed) = ContestTally.rescore(&log, definition, me: self.session!.myExchange)
        (contacts, self.tally, totals) = (log, tally, tally.totals)
        revision += 1
        if !changed.isEmpty { try await book.store.updateContestScores(changed) }
    }

    /// Follows edits and deletions made elsewhere, such as in Log History.
    private func followLog() {
        let changes = book.store.changes.stream()
        watcher = Task { [weak self] in
            for await change in changes {
                guard let self, concerns(change) else { continue }
                do { try await reload() } catch { problem = "The contest log could not be read: \(error.localizedDescription)" }
            }
        }
    }

    private func concerns(_ change: LogChange) -> Bool {
        guard let session else { return false }
        switch change {
        // New contacts arrive through `log`.
        case .added: return false
        case .updated(let rows):
            // Our own scores come back here too, and are then no news.
            let known = Dictionary(contacts.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            return rows.contains { ($0.contest?.sessionId == session.id || known[$0.id] != nil) && known[$0.id] != $0 }
        case .deleted(let ids): return contacts.contains { ids.contains($0.id) }
        case .reset: return true
        }
    }

    // MARK: Checking

    struct Check: Equatable, Sendable {
        var evaluation = ContestEvaluation()
        /// The bands this call was worked on, in the order worked.
        var workedBands: [String] = []
        /// The worked station's side, which decides its exchange.
        var role = ContestRole.all
        var country: String?
        var isNewMult: Bool { !evaluation.isDupe && !evaluation.mults.isEmpty }
    }

    /// The session `check` judges against. Nil until its contacts are read, and while a weekly one is
    /// idle: its contacts may belong to an earlier session.
    var checkingSession: String? {
        guard let session, tally != nil, !isIdle else { return nil }
        return session.id
    }

    /// What a contact would be worth now; nil when no contest is running, or a weekly one is idle.
    func check(_ entry: Entry) -> Check? {
        guard checkingSession != nil, let session, let definition, let tally else { return nil }
        let q = contact(entry, session, definition)
        var bands: [String] = []
        for c in contacts where c.callsign == q.callsign && !bands.contains(c.band) { bands.append(c.band) }
        return Check(evaluation: tally.evaluate(q), workedBands: bands, role: ContestTally.role(in: definition, worked: q), country: q.country)
    }

    /// What this station is likely to send, by field key: from the call history file, then from the
    /// last contact with it.
    func expected(from call: String) async -> [String: String] {
        guard let definition else { return [:] }
        let wanted = Set(definition.rcvdExchange.filter { $0.type != .rst && $0.type != .serial }.map(\.key))
        guard !wanted.isEmpty else { return [:] }
        var found = (callHistory[call] ?? [:]).filter { wanted.contains($0.key) }
        // A station sends the same every week, which beats what a later ordinary contact says.
        if definition.sessionHours != nil,
           let last = try? await book.store.contacts(with: call).first(where: { $0.contest?.contestId == definition.id }) {
            for key in wanted where found[key] == nil { found[key] = last.contest?.rcvdFields?[key]?.nonBlank }
        }
        if found.count < wanted.count, let q = try? await book.store.mostRecent(callsign: call) {
            let c = q.contest
            let known: [String: String?] = [
                "name": c?.rcvdName ?? q.displayName, "state": c?.rcvdState ?? q.station?.state, "section": c?.rcvdSection,
                "grid": c?.rcvdGrid ?? q.displayGrid, "zone": c?.rcvdZone ?? q.station?.cqZone.map(String.init), "power": c?.rcvdPower,
            ]
            for (key, value) in known where wanted.contains(key) && found[key] == nil { found[key] = value?.nonBlank }
        }
        return found
    }

    /// The distinct calls in the log, for suggestions.
    func workedCalls() async -> [String] { (try? await book.store.distinctCallsigns()) ?? [] }

    // MARK: Files

    /// The Cabrillo log of a session, and a name for its file.
    func cabrillo(_ s: ContestSession) async throws -> (name: String, text: String) {
        guard let d = catalog[s.definitionId] else { throw ContestError("The contest of “\(s.label)” is no longer defined.") }
        let log = try await book.store.contacts(inSession: s.id), own = station()
        let text = ContestCabrillo.log(d, session: s, contacts: log, callsign: s.callsign, operators: own.callsign, grid: own.grid)
        // A portable call has a slash, which a file name cannot.
        return ("\(s.callsign.replacing("/", with: "-"))_\(d.id).cbr", text)
    }

    /// Takes in a call history file and keeps a copy. Returns how many stations it has.
    @discardableResult func importCallHistory(_ data: Data) throws -> Int {
        let new = CallHistory(text: String(decoding: data, as: UTF8.self))
        guard new.count > 0 else { throw ContestError("That file has no stations. Its first line must name the columns, one of them Call.") }
        if let file = callHistoryFile {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        }
        callHistory = new
        return new.count
    }

    // MARK: Broadcasts

    /// Tells other programs and the score site, when the operator turned that on.
    private func broadcast(_ q: Qso, _ d: ContestDefinition, _ s: ContestSession, _ totals: ContestTotals) {
        let c = settings.current.contest
        guard c.n1mmUdpEnabled || c.onlineScoreEnabled else { return }
        let own = station().callsign, prefix = reference.cty.lookup(q.callsign)?.primaryPrefix
        let contact = ContestN1mm.contactInfo(d, q, myCall: s.callsign, operatorCall: own, prefix: prefix)
        let score = ContestN1mm.dynamicResults(d, totals, myCall: s.callsign, operatorCall: own, now: now)
        Task { [http] in
            let out = ContestBroadcast(http: http)
            var problems: [String] = []
            if c.n1mmUdpEnabled, let p = await out.udp([contact, score], host: c.n1mmUdpHost, port: c.n1mmUdpPort) { problems.append(p) }
            if c.onlineScoreEnabled, let p = await out.post(score, to: c.onlineScoreUrl) { problems.append(p) }
            problem = problems.isEmpty ? nil : problems.joined(separator: " ")
        }
    }
}
