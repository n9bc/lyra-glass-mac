import Foundation
import Observation

/// The calls and DXCC entities the operator is waiting for. A spot of one is marked hot, and with
/// speech on it is announced, once per call in each cooldown.
@Observable @MainActor
final class HotListModel {
    /// What the settings hold; kept in step with them.
    private(set) var list: LoggerSettings.HotList

    @ObservationIgnored private let settings: LoggerSettingsStore
    @ObservationIgnored private let cty: @Sendable () -> CtyDatabase
    @ObservationIgnored private let announcer: (any LoggerAnnouncer)?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var calls = Set<String>()
    @ObservationIgnored private var entities = Set<String>()
    /// When each call was last announced. Never more than `memoryLimit` calls.
    @ObservationIgnored private var announced: [String: Date] = [:]
    @ObservationIgnored private var watcher: Task<Void, Never>?

    static let memoryLimit = 1_000

    init(settings: LoggerSettingsStore, cty: @escaping @Sendable () -> CtyDatabase, announcer: (any LoggerAnnouncer)?,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.settings = settings
        self.cty = cty
        self.announcer = announcer
        self.now = now
        list = settings.current.hotList
        reload()
        let changes = settings.changes.stream()
        watcher = Task { [weak self] in
            for await s in changes {
                guard let self else { return }
                if s.hotList != self.list { self.reload() }
            }
        }
    }

    deinit { watcher?.cancel() }

    /// Reads the list from the settings again.
    func reload() {
        list = settings.current.hotList
        calls = Set(list.callsigns.compactMap(Self.call))
        entities = Set(list.entities.compactMap(entityKey))
    }

    // MARK: Matching

    /// On the list and the list is on.
    func isHot(_ callsign: String?) -> Bool {
        guard list.enabled, let call = Self.call(callsign) else { return false }
        return calls.contains(call)
    }

    /// The call is listed, or it operates from a listed entity.
    func isHot(callsign: String, entity: String?) -> Bool {
        isHot(callsign) || (list.enabled && entity.flatMap(entityKey).map(entities.contains) == true)
    }

    /// Says a hot spot, unless this call was announced within the cooldown or speech is off.
    func heard(callsign: String, frequencyHz: Int64, mode: String?) {
        guard list.enabled, list.speak, let call = Self.call(callsign), shouldAnnounce(call) else { return }
        let mhz = String(format: "%.3f", Double(frequencyHz) / 1_000_000)
        announcer?.say((["Hot spot. \(spelledCallsign(call)).", mhz] + [mode?.nonBlank].compactMap { $0 }).joined(separator: " "))
    }

    /// True the first time, then not again for `cooldownMinutes`, call by call.
    func shouldAnnounce(_ call: String) -> Bool {
        let key = call.uppercased(), t = now(), cooldown = TimeInterval(max(0, list.cooldownMinutes) * 60)
        if let last = announced[key], t.timeIntervalSince(last) < cooldown { return false }
        announced[key] = t
        if announced.count > Self.memoryLimit {
            announced = announced.filter { t.timeIntervalSince($0.value) < cooldown }
            while announced.count > Self.memoryLimit, let oldest = announced.min(by: { $0.value < $1.value }) {
                announced.removeValue(forKey: oldest.key)
            }
        }
        return true
    }

    // MARK: Changing the list

    /// Upper case, each call once, blanks dropped.
    func add(_ callsigns: [String]) throws {
        try change { h in
            for call in callsigns.compactMap(Self.call) where !h.callsigns.contains(call) { h.callsigns.append(call) }
        }
    }

    func remove(_ callsign: String) throws {
        let call = callsign.trimmed.uppercased()
        try change { $0.callsigns.removeAll { $0 == call } }
    }

    /// Takes a call off the list when it is on it, else puts it on.
    func toggle(_ callsign: String) throws {
        if calls.contains(callsign.trimmed.uppercased()) { try remove(callsign) } else { try add([callsign]) }
    }

    func clear() throws { try change { $0.callsigns.removeAll() } }

    /// By cty.dat's name when it knows the entity, so a list entry and a spot meet.
    func addEntity(_ name: String) throws {
        guard let name = name.nonBlank else { return }
        let canonical = cty().entity(named: name)?.name ?? name
        try change { h in if !h.entities.contains(where: { entityKey($0) == entityKey(canonical) }) { h.entities.append(canonical) } }
    }

    func removeEntity(_ name: String) throws {
        let key = entityKey(name)
        try change { h in h.entities.removeAll { entityKey($0) == key } }
    }

    /// Changes only the flags given.
    func setFlags(enabled: Bool? = nil, speak: Bool? = nil) throws {
        try change { h in
            if let enabled { h.enabled = enabled }
            if let speak { h.speak = speak }
        }
    }

    private func change(_ edit: (inout LoggerSettings.HotList) -> Void) throws {
        try settings.update { edit(&$0.hotList) }
        reload()
    }

    private static func call(_ text: String?) -> String? { text?.nonBlank?.uppercased() }

    private func entityKey(_ name: String) -> String? {
        guard let name = name.nonBlank else { return nil }
        return (cty().entity(named: name)?.name ?? CtyDatabase.normalizeCountryName(name)).uppercased()
    }
}
