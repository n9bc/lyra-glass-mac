import Foundation

/// What a station wrote about itself on QRZ, or why there is nothing to read.
enum StationBiography: Equatable, Sendable {
    case text(String)
    /// QRZ lists none for the station, or does not know it.
    case none
    case off, noLogin, refused, unread

    init(failure: any Error) {
        self = switch failure as? LookupFailure {
        case .notSetUp: .noLogin
        case .refused: .refused
        case .unreachable, nil: .unread
        }
    }

    var text: String? { if case .text(let t) = self { t } else { nil } }

    /// Why there is none, in one short line.
    func note(for call: String) -> String? {
        switch self {
        case .text: nil
        case .none: "QRZ lists no biography for \(call)."
        case .off: "No biography: QRZ lookup is switched off."
        case .noLogin: "No biography: there is no QRZ login."
        case .refused: "No biography: QRZ refused the request. Check the login in Settings and press Test."
        case .unread: "The QRZ biography of \(call) couldn't be read."
        }
    }
}

/// What Log Entry asks: QRZ first, HamQTH for what QRZ did not know, then the country file, which
/// always knows the entity and roughly where it is.
actor Callbook: CallsignLookup {
    private let settings: LoggerSettingsStore
    private let secrets: any SecretStore
    private let reference: ReferenceData
    private let now: @Sendable () -> Date
    /// A slow callbook must not hold up the form.
    private let patience: Duration
    let qrz: QrzClient
    let hamqth: HamQthClient

    /// Kept for ten minutes, including calls the callbooks do not know: spots and decoders ask
    /// for the same few again and again.
    private static let memory: TimeInterval = 600
    private var remembered: [String: (info: CallsignInfo?, until: Date)] = [:]
    private var biographies: [String: (text: String, until: Date)] = [:]
    /// Biographies on their way, so two cards asking at once make one request.
    private var readingBiographies: [String: Task<String?, any Error>] = [:]
    /// Why QRZ last gave no record of a call, for the calls it failed on.
    private var qrzFailures: [String: StationBiography] = [:]
    /// The public page, for operators without a QRZ login.
    private let page: QrzBiography
    /// Where the callbooks put each call asked about since launch.
    private nonisolated let places = Locked<[String: Maidenhead.Point]>([:])
    /// The last thing that went wrong with a callbook, for the settings page.
    private(set) var problem: String?

    init(settings: LoggerSettingsStore, secrets: any SecretStore, http: any HttpTransport, reference: ReferenceData,
         patience: Duration = .seconds(6), now: @escaping @Sendable () -> Date = { Date() }) {
        self.settings = settings
        self.secrets = secrets
        self.reference = reference
        self.patience = patience
        self.now = now
        qrz = QrzClient(http: http, now: now)
        hamqth = HamQthClient(http: http, now: now)
        page = QrzBiography(http: http, now: now)
    }

    /// Drops what is remembered, for when a login was changed.
    func forget() async {
        await qrz.forget()
        remembered = [:]
        biographies = [:]
        qrzFailures = [:]
        problem = nil
    }

    func lookup(_ callsign: String) async -> CallsignInfo? {
        let call = callsign.trimmed.uppercased()
        guard !call.isEmpty else { return nil }
        // Callbooks list only the home call.
        let home = CallsignHelper.baseCall(call)
        let found: CallsignInfo?
        if let r = remembered[home], r.until > now() {
            found = r.info
        } else {
            let (info, settled) = await ask(home)
            found = info
            if let info { remember(info, home: home) }
            // A callbook that failed is asked again next time.
            if settled {
                if remembered.count > 500 { remembered = remembered.filter { $0.value.until > now() } }
                remembered[home] = (info, now().addingTimeInterval(Self.memory))
            }
        }
        return Self.place(found, call: call, home: home, cty: reference.cty)
    }

    /// Where an answer already fetched puts a station at home. It never asks a callbook.
    nonisolated func known(_ callsign: String) -> SpotPlace? {
        let call = callsign.trimmed.uppercased()
        guard CallsignHelper.operatingPrefix(call) == nil else { return nil }
        return places.withLock { $0[CallsignHelper.baseCall(call)] }.map { SpotPlace(point: $0, source: .callbook) }
    }

    nonisolated func remember(_ info: CallsignInfo, home: String) {
        guard !info.isApproximate, let p = info.position ?? info.grid.flatMap(Maidenhead.center(of:)) else { return }
        places.withLock { if $0.count > 5000 { $0 = [:] }; $0[home] = p }
    }

    /// What QRZ's page for the station says, from the operator's own QRZ login. Kept as long as a lookup.
    func biography(_ callsign: String) async -> String? {
        let home = CallsignHelper.baseCall(callsign.trimmed.uppercased()), s = settings.current.lookup
        guard s.qrzEnabled, !home.isEmpty else { return nil }
        return try? await fetchBiography(home, username: s.qrzUsername)
    }

    /// The biography of a station already looked up, or why there is none. QRZ is not asked when its
    /// record of the station lists none.
    func biography(of info: CallsignInfo) async -> StationBiography {
        let home = CallsignHelper.baseCall(info.callsign.trimmed.uppercased()), s = settings.current.lookup
        guard s.qrzEnabled else { return .off }
        guard s.qrzUsername.nonBlank != nil else { return await page.text(for: home).map { .text($0) } ?? .noLogin }
        guard info.hasBiography else { return info.source == "QRZ" ? .none : qrzFailures[home] ?? .none }
        do { return try await fetchBiography(home, username: s.qrzUsername).map { .text($0) } ?? .unread } catch { return StationBiography(failure: error) }
    }

    private func fetchBiography(_ home: String, username: String) async throws -> String? {
        if let b = biographies[home], b.until > now() { return b.text }
        let reading = readingBiographies[home] ?? Task { [qrz, secrets] in
            try await qrz.biography(home, username: username, password: secrets.read(.qrzPassword) ?? "")
        }
        readingBiographies[home] = reading
        defer { readingBiographies[home] = nil }
        guard let text = try await reading.value else { return nil }
        if biographies.count > 100 { biographies = [:] }
        biographies[home] = (text, now().addingTimeInterval(Self.memory))
        return text
    }

    private func ask(_ call: String) async -> (CallsignInfo?, settled: Bool) {
        let s = settings.current.lookup
        var best: CallsignInfo?
        var settled = true
        problem = nil
        if s.qrzEnabled {
            do {
                let password = try secrets.fetch(.qrzPassword) ?? ""
                best = try await limited { [qrz] in try await qrz.lookup(call, username: s.qrzUsername, password: password) }
                qrzFailures[call] = nil
            } catch {
                settled = false
                if qrzFailures.count > 500 { qrzFailures = [:] }
                qrzFailures[call] = StationBiography(failure: error)
                problem = "QRZ: \(error.localizedDescription)"
            }
        }
        // QRZ stays the authority: HamQTH only fills what is missing.
        if s.hamqthEnabled, best?.latitude == nil {
            do {
                let password = try secrets.fetch(.hamqthPassword) ?? ""
                if let more = try await limited({ [hamqth] in try await hamqth.lookup(call, username: s.hamqthUsername, password: password) }) {
                    best = best?.filling(from: more) ?? more
                }
            } catch {
                settled = false
                problem = "HamQTH: \(error.localizedDescription)"
            }
        }
        return (best, settled)
    }

    private func limited(_ work: @escaping @Sendable () async throws -> CallsignInfo?) async throws -> CallsignInfo? {
        try await withThrowingTaskGroup(of: CallsignInfo?.self) { [patience] group in
            group.addTask(operation: work)
            group.addTask {
                try await Task.sleep(for: patience)
                throw LookupFailure.unreachable("No answer in time")
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    /// Settles where the station is operating from. For "F/HB9GUX" the callbook describes a home
    /// in Switzerland, so only the person is kept and the rest comes from the country file.
    static func place(_ found: CallsignInfo?, call: String, home: String, cty: CtyDatabase) -> CallsignInfo? {
        let entity = cty.lookup(call)
        guard var i = found ?? entity.map({ _ in
            var i = CallsignInfo(callsign: call)
            i.source = "cty.dat"
            return i
        }) else { return nil }
        i.callsign = call
        i.compoundNote = CallsignHelper.describeCompound(call) { cty.lookup($0)?.name }
        if CallsignHelper.operatingPrefix(call) != nil, let entity {
            (i.city, i.state, i.county, i.grid, i.latitude, i.longitude) = (nil, nil, nil, nil, nil, nil)
            (i.street, i.postalCode) = (nil, nil)
            (i.country, i.dxcc, i.cqZone, i.ituZone) = (entity.name, entity.dxcc, entity.cqZone, entity.ituZone)
        }
        if i.latitude == nil, let p = i.grid.flatMap(Maidenhead.center(of:)) { (i.latitude, i.longitude) = (p.latitude, p.longitude) }
        guard let entity else { return i }
        i.country = i.country ?? entity.name
        i.dxcc = i.dxcc ?? entity.dxcc
        i.continent = i.continent ?? (i.dxcc == entity.dxcc ? entity.continent : i.dxcc.flatMap(cty.entity(dxcc:))?.continent)
        i.cqZone = i.cqZone ?? entity.cqZone
        i.ituZone = i.ituZone ?? entity.ituZone
        if i.latitude == nil {
            (i.latitude, i.longitude) = (entity.latitude, entity.longitude)
            i.isApproximate = true
        }
        return i
    }
}

extension QsoDraft {
    /// Whether a callbook could add anything a list shows.
    var hasCallbookGap: Bool { [name, grid, country, qth].contains { $0.isBlank } }

    /// Fills what is empty and never replaces what the logging program reported: the grid a
    /// station sent over the air beats the one in its callbook entry.
    func fillingGaps(from i: CallsignInfo) -> QsoDraft {
        var d = self
        func fill(_ field: WritableKeyPath<QsoDraft, String?>, _ value: String?) {
            if d[keyPath: field].isBlank { d[keyPath: field] = value?.nonBlank?.trimmed }
        }
        // Away from home, the callbook's town, state and position are the wrong ones.
        let away = grid.flatMap { Maidenhead.square($0) }.map { sent in
            i.grid.flatMap { Maidenhead.square($0) }.map { $0 != sent } ?? false
        } ?? false
        fill(\.name, i.name)
        fill(\.grid, i.grid)
        fill(\.country, i.country)
        fill(\.continent, i.continent)
        if !away {
            fill(\.qth, i.qth)
            fill(\.state, i.state)
            fill(\.county, i.county)
            if d.latitude == nil, !i.isApproximate { (d.latitude, d.longitude) = (i.latitude, i.longitude) }
        }
        d.dxcc = d.dxcc ?? i.dxcc
        d.cqZone = d.cqZone ?? i.cqZone
        d.ituZone = d.ituZone ?? i.ituZone
        return d
    }
}
