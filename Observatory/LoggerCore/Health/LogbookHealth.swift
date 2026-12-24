import Foundation

/// Scans of the log that change nothing, and the repairs the operator picks from them.
///
/// A scan is the repair's preview. Each repair works out again from the log as it is at that moment
/// what it may change, so a stale choice cannot touch a contact that changed meanwhile. It takes a
/// copy of the log before its first write, and writes nothing when that copy fails. Repairs go through
/// `mutate` without a sync bump: correcting a lost time or a spelling is not an edit to upload again.
struct LogbookHealth: Sendable {
    let store: QsoStore
    /// Takes and checks a copy of the log. Throwing refuses the repair.
    let backup: @Sendable () async throws -> Void
    /// The country file's name for a call's entity.
    var countryName: @Sendable (String) -> String? = { _ in nil }

    static let sampleLimit = 200
    static let groupLimit = 500

    struct RepairResult: Equatable, Sendable {
        var requested = 0, changed = 0, skipped = 0
    }

    // MARK: Lost times

    /// Whether a contact's stored instant agrees with its TimeOn text, to the minute.
    enum TimeCheck: Equatable, Sendable {
        case consistent
        /// The instant was flattened to midnight while TimeOn kept the time: this is the instant.
        case fixable(Date)
        /// They disagree in a way nothing in the record can settle.
        case ambiguous
    }

    struct TimeIssue: Equatable, Sendable, Identifiable {
        var id: String
        var callsign: String
        var qsoDate: Date
        var timeOn: String
        var proposed: Date?
    }

    struct TimeAudit: Equatable, Sendable {
        var total = 0, consistent = 0, fixable = 0, ambiguous = 0
        var fixableSamples: [TimeIssue] = []
        var ambiguousSamples: [TimeIssue] = []
    }

    static func checkTime(_ q: Qso) -> TimeCheck {
        let c = UtcTime.components(q.qsoDate)
        let stored = c.hour * 60 + c.minute
        guard let text = timeOnMinutes(q.timeOn) else { return stored == 0 ? .ambiguous : .consistent }
        if stored == text { return .consistent }
        // A wrong date cannot be told from the record, so only the midnight case is repaired.
        if stored == 0 { return .fixable(UtcTime.startOfDay(q.qsoDate).addingTimeInterval(Double(text) * 60)) }
        return .ambiguous
    }

    /// ADIF TIME_ON ("HHmm" or "HHmmss", colons allowed) as minutes after UTC midnight.
    static func timeOnMinutes(_ text: String?) -> Int? {
        let digits = (text ?? "").filter(\.isASCII).filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        let padded = digits.count < 4 ? String(repeating: "0", count: 4 - digits.count) + digits : digits
        guard let hh = Int(padded.prefix(2)), let mm = Int(padded.dropFirst(2).prefix(2)), hh < 24, mm < 60 else { return nil }
        return hh * 60 + mm
    }

    func auditTimes() async throws -> TimeAudit {
        var a = TimeAudit()
        for q in try await store.all() {
            a.total += 1
            let check = Self.checkTime(q)
            func issue(_ proposed: Date?) -> TimeIssue {
                TimeIssue(id: q.id, callsign: q.callsign, qsoDate: q.qsoDate, timeOn: q.timeOn, proposed: proposed)
            }
            switch check {
            case .consistent: a.consistent += 1
            case .fixable(let d):
                a.fixable += 1
                if a.fixableSamples.count < Self.sampleLimit { a.fixableSamples.append(issue(d)) }
            case .ambiguous:
                a.ambiguous += 1
                if a.ambiguousSamples.count < Self.sampleLimit { a.ambiguousSamples.append(issue(nil)) }
            }
        }
        return a
    }

    /// Rebuilds the chosen contacts' lost times from their TimeOn text.
    func repairTimes(ids: [String]) async throws -> RepairResult {
        let distinct = Array(NSOrderedSet(array: ids)) as? [String] ?? ids
        let fixable = try await store.get(ids: distinct).filter {
            if case .fixable = Self.checkTime($0) { true } else { false }
        }.map(\.id)
        var r = RepairResult(requested: ids.count, skipped: distinct.count)
        guard !fixable.isEmpty else { return r }
        try await backup()
        r.changed = try await store.mutate(ids: fixable) { q in
            guard case .fixable(let d) = Self.checkTime(q) else { return false }
            q.qsoDate = d
            return true
        }.count
        r.skipped = distinct.count - r.changed
        return r
    }

    /// Rebuilds every lost time in the log, `batchSize` contacts to a write, so a big log neither
    /// holds the store for long nor stops at the scan's sample. One safety copy covers all batches.
    /// `progress` hears (repaired so far, to repair) before the first batch and after each one.
    func repairAllTimes(batchSize: Int = 200, progress: @Sendable (Int, Int) async -> Void) async throws -> RepairResult {
        let fixable = try await store.all().filter {
            if case .fixable = Self.checkTime($0) { true } else { false }
        }.map(\.id)
        var r = RepairResult(requested: fixable.count)
        guard !fixable.isEmpty else { return r }
        try await backup()
        await progress(0, fixable.count)
        var done = 0
        for start in stride(from: 0, to: fixable.count, by: max(1, batchSize)) {
            let batch = Array(fixable[start..<min(start + max(1, batchSize), fixable.count)])
            r.changed += try await store.mutate(ids: batch) { q in
                guard case .fixable(let d) = Self.checkTime(q) else { return false }
                q.qsoDate = d
                return true
            }.count
            done += batch.count
            await progress(done, fixable.count)
        }
        r.skipped = r.requested - r.changed
        return r
    }

    // MARK: Duplicates

    struct DuplicateMember: Equatable, Sendable, Identifiable {
        var id: String
        var callsign: String
        var qsoDate: Date
        var band: String
        var mode: String
        var synced: Bool
        /// The proposal: kept, or folded into the kept copy and removed.
        var keep: Bool
        var keepReason: String?
    }

    struct DuplicateGroup: Equatable, Sendable, Identifiable {
        /// The group's `QsoIdentity`.
        var id: String
        /// Kept copy first.
        var members: [DuplicateMember]
        /// The copies have different modes, so one is probably wrong rather than doubled. Nothing in
        /// such a group is proposed for removal.
        var modeMismatch: Bool
    }

    struct DuplicateScan: Equatable, Sendable {
        var total = 0
        var groupCount = 0
        /// Copies proposed for removal.
        var redundant = 0
        var groups: [DuplicateGroup] = []
    }

    /// Groups the log by `QsoIdentity`, the rule every logging path refuses a second copy by.
    func findDuplicates() async throws -> DuplicateScan {
        let all = try await store.all()
        let groups = AdifDuplicates.groups(all).filter { $0.count > 1 }
        var scan = DuplicateScan(total: all.count, groupCount: groups.count)
        for g in groups {
            let ordered = g.sorted(by: Self.keptBefore)
            let mismatch = Set(ordered.map { Self.modeFamily($0.mode) }).count > 1
            if !mismatch { scan.redundant += ordered.count - 1 }
            guard scan.groups.count < Self.groupLimit else { continue }
            scan.groups.append(DuplicateGroup(id: QsoIdentity.key(ordered[0]), members: ordered.enumerated().map { i, q in
                DuplicateMember(id: q.id, callsign: q.callsign, qsoDate: q.qsoDate, band: q.band, mode: q.mode,
                                synced: Self.isSynced(q), keep: mismatch || i == 0,
                                keepReason: !mismatch && i == 0 ? Self.keptReason(q, ordered) : nil)
            }, modeMismatch: mismatch))
        }
        return scan
    }

    /// Removes the chosen copies after folding what they know into the copy that stays. Only a copy in
    /// a group can go, and every group keeps one: if all of one are chosen, the proposed keeper stays.
    func mergeDuplicates(removing ids: [String]) async throws -> RepairResult {
        let groups = AdifDuplicates.groups(try await store.all()).filter { $0.count > 1 }
        let chosen = Set(ids)
        var plan: [(survivor: String, removed: [String])] = []
        for g in groups {
            let ordered = g.sorted(by: Self.keptBefore)
            var removed = ordered.filter { chosen.contains($0.id) }
            if removed.count == ordered.count { removed.removeFirst() }
            guard !removed.isEmpty, let survivor = ordered.first(where: { !chosen.contains($0.id) }) ?? ordered.first
            else { continue }
            plan.append((survivor.id, removed.map(\.id)))
        }
        let removing = plan.flatMap(\.removed)
        var r = RepairResult(requested: ids.count, skipped: Set(ids).count)
        guard !removing.isEmpty else { return r }
        try await backup()
        var gone = 0
        for step in plan {
            let copies = try await store.get(ids: step.removed)
            try await store.mutate(step.survivor) { q in
                let before = q
                for c in copies { AdifDuplicates.merge(c, into: &q) }
                return q != before
            }
            gone += try await store.delete(ids: copies.map(\.id))
        }
        r.changed = gone
        r.skipped = Set(ids).count - gone
        return r
    }

    /// Kept first: the copy QRZ or LoTW already has, then the fullest record, then the oldest.
    static func keptBefore(_ a: Qso, _ b: Qso) -> Bool {
        if isSynced(a) != isSynced(b) { return isSynced(a) }
        if completeness(a) != completeness(b) { return completeness(a) > completeness(b) }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id < b.id
    }

    static func isSynced(_ q: Qso) -> Bool { q.qrzSyncStatus == .synced || "Y".equalsIgnoringCase(q.qsl?.lotw?.sent) }

    static func completeness(_ q: Qso) -> Int {
        [q.displayName, q.displayGrid, q.displayCountry, q.rstSent, q.rstRcvd, q.comment, q.notes].count { $0?.nonBlank != nil }
            + ((q.frequency ?? 0) > 0 ? 1 : 0) + (q.adifExtra.isEmpty ? 0 : 1)
    }

    private static func keptReason(_ keeper: Qso, _ group: [Qso]) -> String {
        if isSynced(keeper), group.count(where: isSynced) == 1 { return "already on QRZ or LoTW" }
        let most = group.map(completeness).max() ?? 0
        if completeness(keeper) == most, group.count(where: { completeness($0) == most }) == 1 { return "most complete record" }
        return "logged first"
    }

    /// Spellings of one mode count as one, so only a really different mode is a mismatch.
    static func modeFamily(_ mode: String) -> String {
        switch mode.trimmed.uppercased() {
        case "USB", "LSB", "SSB", "PH", "PHONE", "VOICE": "SSB"
        case "FSK", "RTTY": "RTTY"
        case "PSK31", "PSK63", "PSK125", "PSK": "PSK"
        case let m: m
        }
    }

    // MARK: Missing frequency

    struct MissingFrequency: Equatable, Sendable {
        var total = 0, missing = 0
        /// Newest first, at most `groupLimit`.
        var qsos: [Qso] = []
    }

    /// Contacts with no frequency. Nothing is filled in: the band does not say where in it they were.
    func auditMissingFrequency() async throws -> MissingFrequency {
        let all = try await store.all()
        let missing = all.filter { !(($0.frequency ?? 0) > 0) }
        return MissingFrequency(total: all.count, missing: missing.count, qsos: Array(missing.prefix(Self.groupLimit)))
    }

    // MARK: Country names

    struct CountryVariant: Equatable, Sendable {
        var name: String
        var count: Int
    }

    struct CountryGroup: Equatable, Sendable, Identifiable {
        var dxcc: Int
        var canonical: String
        /// Most used first.
        var variants: [CountryVariant]
        var changeCount: Int
        var id: Int { dxcc }
    }

    struct CountryAudit: Equatable, Sendable {
        var total = 0, withoutDxcc = 0, changeCount = 0
        /// Most changes first.
        var groups: [CountryGroup] = []
    }

    /// Entities whose contacts carry more than one spelling. Grouping is by DXCC number, so unifying
    /// a group can never merge two countries; contacts without a number are left alone.
    func auditCountries() async throws -> CountryAudit {
        let all = try await store.all()
        var a = CountryAudit(total: all.count, withoutDxcc: all.count { $0.displayDxcc == nil })
        for (dxcc, qsos) in Self.byDxcc(all) {
            guard let canonical = canonical(qsos) else { continue }
            let change = qsos.count { Self.differs($0, canonical) }
            guard change > 0 else { continue }
            a.changeCount += change
            a.groups.append(CountryGroup(dxcc: dxcc, canonical: canonical, variants: Self.variants(qsos), changeCount: change))
        }
        a.groups.sort { ($0.changeCount, $1.dxcc) > ($1.changeCount, $0.dxcc) }
        a.groups = Array(a.groups.prefix(Self.groupLimit))
        return a
    }

    /// Gives every contact of the chosen entities (none chosen: every proposed one) its entity's name.
    func normalizeCountries(dxccs: Set<Int> = []) async throws -> RepairResult {
        var targets: [String: String] = [:]
        for (dxcc, qsos) in Self.byDxcc(try await store.all()) where dxccs.isEmpty || dxccs.contains(dxcc) {
            guard let canonical = canonical(qsos) else { continue }
            for q in qsos where Self.differs(q, canonical) { targets[q.id] = canonical }
        }
        var r = RepairResult(requested: targets.count)
        guard !targets.isEmpty else { return r }
        try await backup()
        r.changed = try await store.mutate(ids: Array(targets.keys)) { q in
            guard let name = targets[q.id], Self.differs(q, name) else { return false }
            q.country = name
            if q.station?.country != nil { q.station?.country = name }
            return true
        }.count
        r.skipped = r.requested - r.changed
        return r
    }

    private static func byDxcc(_ all: [Qso]) -> [Int: [Qso]] {
        all.reduce(into: [:]) { groups, q in if let d = q.displayDxcc { groups[d, default: []].append(q) } }
    }

    private static func differs(_ q: Qso, _ canonical: String) -> Bool {
        (q.displayCountry ?? "").trimmed != canonical || (q.station?.country.map { $0.trimmed != canonical } ?? false)
    }

    private static func variants(_ qsos: [Qso]) -> [CountryVariant] {
        var order: [String] = [], counts: [String: CountryVariant] = [:]
        for q in qsos {
            guard let name = q.displayCountry?.nonBlank?.trimmed else { continue }
            let key = name.uppercased()
            if counts[key] == nil { order.append(key); counts[key] = CountryVariant(name: name, count: 0) }
            counts[key]?.count += 1
        }
        return order.compactMap { counts[$0] }.enumerated().sorted { ($0.element.count, $1.offset) > ($1.element.count, $0.offset) }.map(\.element)
    }

    /// The country file's name for the entity, as most of the group's calls resolve; else the most
    /// used spelling. Nil when the group has one spelling, so there is nothing to unify.
    private func canonical(_ qsos: [Qso]) -> String? {
        let variants = Self.variants(qsos)
        guard variants.count > 1 else { return nil }
        var votes: [String: (name: String, count: Int, first: Int)] = [:]
        for (i, q) in qsos.enumerated() {
            guard let name = countryName(q.callsign)?.nonBlank else { continue }
            votes[name.uppercased(), default: (name, 0, i)].count += 1
        }
        let best = votes.values.max { ($0.count, $1.first) < ($1.count, $0.first) }
        return best?.name ?? variants[0].name
    }
}
