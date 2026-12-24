import Foundation
import Observation

/// The link to WSJT-X, JTDX and MSHV: logs the contacts they report, lists what they decode, and
/// sends commands back.
@Observable @MainActor
final class WsjtxModel {
    /// A program heard on one of the sources.
    struct Program: Equatable, Sendable, Identifiable {
        var id: String
        var version: String?
        var lastHeard: Date
        /// Decodes carry only the audio offset; this makes them a frequency.
        var dialHz: Int64?
        var mode: String?
        var dxCall: String?
        /// Where commands go: the first address heard with this name, until it falls silent.
        var peer: WsjtxPeer
        var peerHeardAt: Date
        /// Other addresses that sent this name lately. A halt goes to all of them.
        var heard: [WsjtxPeer: Date] = [:]
        /// When an address could not be kept in `heard`, so a halt may miss it.
        var missedAt: Date?

        func recentPeers(at now: Date) -> Set<WsjtxPeer> {
            Set([peer] + heard.filter { now.timeIntervalSince($0.value) < WsjtxModel.haltReach }.map(\.key))
        }

        func mayMissSome(at now: Date) -> Bool { missedAt.map { now.timeIntervalSince($0) < WsjtxModel.haltReach } ?? false }

        /// Notes an address for a halt. Each machine gets a few ports, so one sender cannot crowd
        /// another out, and the whole is capped.
        mutating func hear(_ from: WsjtxPeer, at now: Date) {
            guard from != peer else { return }
            heard = heard.filter { now.timeIntervalSince($0.value) < WsjtxModel.haltReach }
            if heard[from] == nil,
               heard.count >= WsjtxModel.haltAddresses || heard.keys.filter({ $0.address == from.address }).count >= WsjtxModel.haltPortsPerMachine {
                missedAt = now
                return
            }
            heard[from] = now
        }
    }

    struct Link: Identifiable, Sendable {
        /// 1 or 2.
        let id: Int
        fileprivate(set) var settings = LoggerSettings.Wsjtx.Source()
        fileprivate(set) var isListening = false
        /// Why it is not listening.
        fileprivate(set) var problem: String?
        fileprivate(set) var programs: [Program] = []
        fileprivate(set) var lastLogged: Qso?
    }

    enum Health: Sendable { case off, listening, connected, quiet, failed }

    private(set) var links = [Link(id: 1), Link(id: 2)]
    /// Newest first.
    private(set) var decodes: [WsjtxHeard] = []
    /// Alerts to show, newest first.
    private(set) var alerts: [DecodeAlert] = []
    private(set) var alertSettings: LoggerSettings.DecodeAlerts
    /// What became of the last command or contact.
    private(set) var notice: (text: String, good: Bool)?
    /// A contact that did not reach the log. Stays until dismissed, so that the next contact's
    /// good news does not hide it.
    private(set) var contactProblem: String?
    /// Contacts being looked up and saved.
    private(set) var pendingContacts = 0

    // The list's filters, here so that a map can follow them.
    var neededOnly = false
    var cqOnly = false
    /// Text in the CQ's modifier, such as "POTA". Blank shows everything.
    var cqText = ""
    var matchesAlertsOnly = false

    /// A station was picked in the program: for the Log Entry form. It never moves the radio, which
    /// the program is steering.
    @ObservationIgnored var onPick: ((LogEntryModel.Pick) -> Void)?
    /// Shows an alert outside the decode list, which may be closed.
    @ObservationIgnored var onAlert: ((DecodeAlert) -> Void)?

    static let decodeLimit = 300
    /// More than any program makes, few enough that a program gone wrong cannot fill the log.
    static let contactsPerMinute = 30
    /// Three heartbeats missed.
    nonisolated static let quietAfter: TimeInterval = 45
    /// A name heard from a new address moves there only after the old one has missed three
    /// heartbeats, so another computer cannot take a program over by sending its name between two.
    /// A program that closes says so first, and its name is free at once.
    nonisolated static let peerSilence: TimeInterval = quietAfter
    /// How far back an address counts for a halt, and how many are kept.
    nonisolated static let haltReach: TimeInterval = 30
    nonisolated static let haltAddresses = 64
    nonisolated static let haltPortsPerMachine = 4
    /// Names another computer may hold while they talk: one program, and room for a restart.
    static let namesPerMachine = 2
    static let programLimit = 8
    /// Places other computers cannot take, so programs on this Mac always find room.
    static let keptForThisMac = 4

    private let settings: LoggerSettingsStore
    private let book: LogBook
    private let reference: ReferenceData
    private let lookup: (any CallsignLookup)?
    private let worked: (any WorkedStatus)?
    private let announcer: (any LoggerAnnouncer)?

    @ObservationIgnored private var sockets: [Int: WsjtxSocket] = [:]
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var decodeAlerts = DecodeAlerts()
    @ObservationIgnored private var nextId = 1
    /// Per source, the contacts it reported in the last minute.
    @ObservationIgnored private var reported: [Int: [String: Date]] = [:]
    /// Per source and program, the colours given to its calls.
    @ObservationIgnored private var coloured: [ColourKey: [String: UInt32]] = [:]
    /// Per source, programs turned away for want of room, and when they were last heard: a halt
    /// still goes to them.
    @ObservationIgnored private var refused: [Int: [HaltTarget: Date]] = [:]
    @ObservationIgnored private var refusedMissedAt: [Int: Date] = [:]
    struct HaltTarget: Hashable, Sendable { var id: String, peer: WsjtxPeer }
    private struct ColourKey: Hashable { var link: Int, program: String }

    /// `lookup` fills what the program does not send. Without `worked`, decodes have no status.
    init(settings: LoggerSettingsStore, book: LogBook, reference: ReferenceData, lookup: (any CallsignLookup)? = nil,
         worked: (any WorkedStatus)? = nil, announcer: (any LoggerAnnouncer)? = nil) {
        self.settings = settings
        self.book = book
        self.reference = reference
        self.lookup = lookup
        self.worked = worked
        self.announcer = announcer
        alertSettings = settings.current.decodeAlerts
    }

    deinit { tasks.forEach { $0.cancel() } }

    // MARK: Listening

    /// Opens the sources that are on, and follows the settings from then on.
    func start() {
        guard tasks.isEmpty else { return }
        let changes = settings.changes.stream()
        reconcile()
        tasks = [
            Task { [weak self] in for await _ in changes { self?.reconcile() } },
            // Tries a busy port again, and rejoins a group after the network changed.
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    self?.reconcile()
                }
            },
        ]
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        for i in links.indices { close(i) }
    }

    /// Brings the sockets in line with the settings.
    func reconcile() {
        let s = settings.current
        if alertSettings != s.decodeAlerts { alertSettings = s.decodeAlerts }
        for (i, wanted) in [s.wsjtx.source1, s.wsjtx.source2].enumerated() {
            let old = links[i].settings
            if old.highlight, !wanted.highlight { removeColours(i) }
            if old != wanted { links[i].settings = wanted }
            guard wanted.enabled else {
                close(i)
                continue
            }
            if let socket = sockets[i] {
                let same = (old.port, old.multicastGroup) == (wanted.port, wanted.multicastGroup) && old.allowOtherComputers == wanted.allowOtherComputers
                if same {
                    socket.joinGroup()
                    continue
                }
                close(i)
            }
            open(i)
        }
    }

    private func open(_ i: Int) {
        let s = links[i].settings
        do {
            guard s.port > 0 else { throw SocketError(message: "\(s.port) is not a port") }
            let socket = try WsjtxSocket(port: s.port, group: s.multicastGroup, allowOthers: s.allowOtherComputers)
            sockets[i] = socket
            links[i].isListening = true
            links[i].problem = nil
            Task { [weak self] in
                for await p in socket.packets {
                    // Datagrams still queued from before a close belong to nobody.
                    guard let self, sockets[i] === socket else { return }
                    handle(p.message, from: p.from, link: i)
                }
                guard let self, sockets[i] === socket else { return }
                close(i)
                links[i].problem = "The connection was lost"
            }
        } catch {
            let text = error.localizedDescription
            if links[i].problem != text { links[i].problem = text }
        }
    }

    private func close(_ i: Int) {
        // Left alone when there is nothing to change, so a source that is off does not redraw.
        if links[i].problem != nil { links[i].problem = nil }
        guard let socket = sockets[i] else { return }
        removeColours(i)
        sockets[i] = nil
        socket.stop()
        links[i].isListening = false
        links[i].programs = []
        (refused[i], refusedMissedAt[i]) = (nil, nil)
    }

    // MARK: What arrives

    func handle(_ message: WsjtxMessage, from peer: WsjtxPeer, link i: Int) {
        let now = book.now()
        let known = links[i].programs.firstIndex { $0.id == message.id }
        var program = known.map { links[i].programs[$0] } ?? Program(id: message.id, lastHeard: now, peer: peer, peerHeardAt: now)
        program.hear(peer, at: now)
        if program.peer != peer {
            guard now.timeIntervalSince(program.peerHeardAt) >= Self.peerSilence else {
                // Another address sending a name that is still talking from its own: not believed.
                if let known { links[i].programs[known] = program }
                return
            }
            // Started again without saying goodbye: its colours are gone.
            coloured[ColourKey(link: i, program: program.id)] = nil
            program.peer = peer
        }
        if case .close(let id) = message {
            links[i].programs.removeAll { $0.id == id }
            coloured[ColourKey(link: i, program: id)] = nil
            return
        }
        program.lastHeard = now
        program.peerHeardAt = now
        var picked: String?
        switch message {
        case .heartbeat(_, let version): program.version = version ?? program.version
        case .status(_, let dialHz, let mode, let dxCall):
            program.dialHz = dialHz ?? program.dialHz
            program.mode = mode?.nonBlank ?? program.mode
            // Status comes several times a second: only a change of call is a pick.
            if let call = dxCall?.nonBlank?.uppercased(), call != program.dxCall {
                program.dxCall = call
                picked = call
            }
        default: break
        }
        if let known = links[i].programs.firstIndex(where: { $0.id == program.id }) {
            links[i].programs[known] = program
        } else {
            if let why = refusal(of: peer, link: i, now: now) {
                refuse(HaltTarget(id: program.id, peer: peer), why, link: i, now: now)
                return
            }
            if links[i].programs.count >= Self.programLimit,
               let oldest = links[i].programs.min(by: { $0.lastHeard < $1.lastHeard }) {
                links[i].programs.removeAll { $0.id == oldest.id }
                coloured[ColourKey(link: i, program: oldest.id)] = nil
            }
            links[i].programs.append(program)
        }
        switch message {
        case .status: if let picked { onPick?(.init(callsign: picked, frequencyHz: program.dialHz, mode: program.mode)) }
        case .decode(let d): hear(d, program, link: i)
        // The ADIF copy of the contact is not read: it follows this one.
        case .qsoLogged(let q): log(q, link: i)
        default: break
        }
    }

    /// Why a new name cannot be listed. The names could be made up: another computer gets few
    /// places, however many ports it sends from, and a program still talking is never pushed out
    /// to make room, since its name would then be free for anyone.
    private func refusal(of peer: WsjtxPeer, link i: Int, now: Date) -> String? {
        let talking = links[i].programs.filter { now.timeIntervalSince($0.lastHeard) < Self.peerSilence }
        if peer.address != WsjtxPeer.loopback {
            if talking.filter({ $0.peer.address == peer.address }).count >= Self.namesPerMachine {
                return "that computer already has \(Self.namesPerMachine) programs here"
            }
            if talking.filter({ $0.peer.address != WsjtxPeer.loopback }).count >= Self.programLimit - Self.keptForThisMac {
                return "the places for other computers are full"
            }
        }
        return talking.count >= Self.programLimit ? "\(Self.programLimit) programs are already talking" : nil
    }

    private func refuse(_ target: HaltTarget, _ why: String, link i: Int, now: Date) {
        var list = (refused[i] ?? [:]).filter { now.timeIntervalSince($0.value) < Self.haltReach }
        if list[target] == nil, list.count >= Self.haltAddresses
            || list.keys.filter({ $0.peer.address == target.peer.address }).count >= Self.haltPortsPerMachine {
            refusedMissedAt[i] = now
        } else {
            list[target] = now
        }
        refused[i] = list
        let text = "\(target.id) was not added: \(why)"
        if notice?.text != text { notice = (text, false) }
    }

    /// Where a halt goes on a source: every address each program was heard from lately, and the
    /// programs turned away.
    func haltTargets(link i: Int) -> [HaltTarget] {
        let now = book.now()
        let listed = links[i].programs.flatMap { p in p.recentPeers(at: now).map { HaltTarget(id: p.id, peer: $0) } }
        let turnedAway = (refused[i] ?? [:]).filter { now.timeIntervalSince($0.value) < Self.haltReach }.map(\.key)
        return listed + turnedAway.filter { !listed.contains($0) }
    }

    // MARK: Decodes

    private func hear(_ d: WsjtxDecode, _ program: Program, link i: Int) {
        guard d.isNew, !d.offAir, let text = WsjtxDecodeText(d.message) else { return }
        // A program that sends on two interfaces is heard twice.
        guard !decodes.prefix(100).contains(where: { $0.source == links[i].id && $0.decode == d }) else { return }
        let hz = program.dialHz.map { $0 + Int64(d.deltaHz) }
        let entity = reference.cty.lookup(text.callsign)
        var h = WsjtxHeard(id: nextId, source: links[i].id, callsign: text.callsign, dxCall: text.dxCall, grid: text.grid, cq: text.badge,
                           mode: program.mode ?? Self.modeName(d.mode), frequencyHz: hz, country: entity?.name, continent: entity?.continent,
                           cqZone: entity?.cqZone, heardAt: book.now(), decode: d)
        nextId += 1
        h.band = hz.map(BandHelper.band(hz:)).flatMap { $0 == BandHelper.unknown ? nil : $0 }
        if let worked {
            h.verdict = worked.verdict(callsign: h.callsign, country: h.country, frequencyHz: hz, mode: h.mode, grid: h.grid)
        }
        decodes.insert(h, at: 0)
        if decodes.count > Self.decodeLimit { decodes.removeLast(decodes.count - Self.decodeLimit) }
        if links[i].settings.highlight { colour(h, program, link: i) }
        if let (alert, rule) = decodeAlerts.alert(for: h, settings: alertSettings, now: book.now()) {
            if rule.popup {
                alerts = [alert] + alerts.prefix(4)
                onAlert?(alert)
            }
            if rule.sound { announcer?.chime() }
            if rule.voice { announcer?.say(alert.speech) }
        }
    }

    /// Status names the mode; a decode has only a code for it. Nil for a code not known, since a
    /// wrong mode would give a wrong worked status.
    private static func modeName(_ code: String?) -> String? {
        guard let code = code?.nonBlank else { return nil }
        if code.count > 1 { return code }
        return ["~": "FT8", "+": "FT4", "#": "JT65", "@": "JT9", "&": "MSK144"][code]
    }

    /// The decodes that pass the filters.
    var visibleDecodes: [WsjtxHeard] {
        let text = cqText.nonBlank, rules = matchesAlertsOnly ? activeRules : []
        return decodes.filter { h in
            (!cqOnly || h.isCq) && (!neededOnly || h.verdict.isNeeded)
                && (text == nil || h.cq?.localizedCaseInsensitiveContains(text!) == true)
                && (rules.isEmpty || rules.contains { $0.need(for: h) != nil })
        }
    }

    /// The rules that can fire now.
    var activeRules: [LoggerSettings.DecodeAlerts.Rule] { alertSettings.enabled ? alertSettings.rules.filter(\.enabled) : [] }

    func clearDecodes() { decodes = [] }
    func dismiss(_ alert: DecodeAlert) { alerts.removeAll { $0.id == alert.id } }

    // MARK: Contacts

    private func log(_ q: WsjtxLoggedQso, link i: Int) {
        guard links[i].settings.autoLog, let draft = q.contact(cty: reference.cty, now: book.now()) else { return }
        let key = QsoIdentity.key(callsign: draft.callsign, qsoDate: draft.date, band: draft.band), now = book.now()
        var recent = (reported[i] ?? [:]).filter { now.timeIntervalSince($0.value) < 60 }
        guard recent[key] == nil else { return }
        guard recent.count < Self.contactsPerMinute else {
            contactProblem = "\(q.id) sent more than \(Self.contactsPerMinute) contacts in a minute. \(draft.callsign) was not logged."
            return
        }
        recent[key] = now
        reported[i] = recent
        pendingContacts += 1
        Task { [book, lookup] in
            defer { pendingContacts -= 1 }
            // The program knows no town and often no name.
            let info = draft.hasCallbookGap ? await lookup?.lookup(draft.callsign) : nil
            var qso = (info.map(draft.fillingGaps(from:)) ?? draft).qso()
            q.addDetails(to: &qso)
            do {
                guard let stored = try await book.logIfNew(qso) else { return }
                links[i].lastLogged = stored
                notice = ("Logged \(stored.callsign) \([stored.band, stored.mode].filter { !$0.isEmpty }.joined(separator: " ")) from \(q.id)", true)
            } catch {
                // Sent again, it may be saved after all.
                reported[i]?[key] = nil
                contactProblem = "QSO with \(draft.callsign) NOT saved: \(error.localizedDescription)"
            }
        }
    }

    func dismissContactProblem() { contactProblem = nil }

    // MARK: Commands

    /// Has the program answer this CQ, as a double-click there does. The program then transmits.
    func call(_ h: WsjtxHeard) {
        send(.reply(to: h.decode), to: h.decode.id, link: h.source - 1, done: "\(h.decode.id) is calling \(h.callsign)")
    }

    /// Stops every program's transmitter: at once, or after the present transmission.
    /// The notice is set once, after every address was tried, and a failure or a warning wins over
    /// success. It says sent, not stopped: whether a program obeyed is not known here.
    func haltTx(afterThisOne: Bool = false) {
        let now = book.now()
        var halted: [String] = [], failure: String?, mayMiss = false
        for i in links.indices {
            guard let socket = sockets[i] else { continue }
            for t in haltTargets(link: i) {
                do {
                    try socket.send(WsjtxCommand.haltTx(auto: afterThisOne).datagram(id: t.id), to: t.peer)
                    if !halted.contains(t.id) { halted.append(t.id) }
                } catch { failure = failure ?? "Could not reach \(t.id) to halt it: \(error.localizedDescription)" }
            }
            mayMiss = mayMiss || links[i].programs.contains { $0.mayMissSome(at: now) }
                || refusedMissedAt[i].map { now.timeIntervalSince($0) < Self.haltReach } == true
        }
        if let failure {
            notice = (failure, false)
        } else if mayMiss {
            notice = ("Halt sent to \(halted.joined(separator: ", ")), but more addresses sent names than Lyra keeps: some may not have it", false)
        } else if !halted.isEmpty {
            notice = ("Halt sent to \(halted.joined(separator: ", "))", true)
        }
    }

    /// Sets the program's free-text message, and with `transmit` makes it the next one sent.
    func freeText(_ text: String, transmit: Bool, to program: Program, link: Link) {
        send(.freeText(text, send: transmit), to: program.id, link: link.id - 1, done: "Free text set in \(program.id)")
    }

    private func send(_ command: WsjtxCommand, to id: String, link i: Int, done: String) {
        do {
            guard let socket = sockets[i], let program = links[i].programs.first(where: { $0.id == id }) else {
                throw SocketError(message: "it is no longer connected")
            }
            try socket.send(command.datagram(id: id), to: program.peer)
            notice = (done, true)
        } catch { notice = ("Could not reach \(id): \(error.localizedDescription)", false) }
    }

    private func colour(_ h: WsjtxHeard, _ program: Program, link i: Int) {
        let key = ColourKey(link: i, program: program.id), rgb = h.verdict.badge?.rgb
        guard coloured[key]?[h.callsign] != rgb, let socket = sockets[i] else { return }
        if coloured[key, default: [:]].count >= 1000 { removeColours(i) }
        // A colour that does not arrive is not worth a warning: the next change sends it again.
        try? socket.send(WsjtxCommand.highlight(callsign: h.callsign, background: rgb).datagram(id: program.id), to: program.peer)
        coloured[key, default: [:]][h.callsign] = rgb
    }

    /// Gives a source's programs their own colours back.
    private func removeColours(_ i: Int) {
        for p in links[i].programs {
            for call in (coloured.removeValue(forKey: ColourKey(link: i, program: p.id)) ?? [:]).keys {
                try? sockets[i]?.send(WsjtxCommand.highlight(callsign: call, background: nil).datagram(id: p.id), to: p.peer)
            }
        }
    }

    // MARK: Health

    func health(of link: Link, at now: Date) -> (state: Health, text: String) {
        if let problem = link.problem { return (.failed, problem) }
        guard link.isListening else { return (.off, "Off") }
        let place = link.settings.multicastGroup.nonBlank.map { "\($0) port \(link.settings.port)" } ?? "port \(link.settings.port)"
        guard let newest = link.programs.map(\.lastHeard).max() else { return (.listening, "Listening on \(place). No program yet") }
        let age = now.timeIntervalSince(newest)
        if age > Self.quietAfter { return (.quiet, "Nothing heard for \(Int(age)) s on \(place)") }
        return (.connected, link.programs.map { [$0.id, $0.version].compactMap(\.self).joined(separator: " ") }.joined(separator: ", ") + " on \(place)")
    }
}
