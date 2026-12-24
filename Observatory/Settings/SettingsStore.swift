import Observation
import SwiftUI

/// The native Settings window's view of the engine's settings. Values are read from the backend
/// on demand and cached once the backend reports them changing, so a change made anywhere (this
/// window, the classic dialog, a console control) re-renders the controls bound to that key.
/// Writes go straight to the backend, whose setters clamp and persist; the cache then takes the
/// value the backend reports back, never the one the control asked for.
@MainActor
@Observable
final class SettingsStore {
    @ObservationIgnored let backend: any SettingsBackend
    /// Keys the backend has reported changing since the window opened.
    private var cache: [String: SettingValue] = [:]
    /// Bumped by `refreshAll()` so values read straight from the backend (the non-Prefs
    /// settings below) re-render too.
    private(set) var revision = 0

    init(backend: any SettingsBackend) {
        self.backend = backend
        backend.observeSettings { [weak self] key in
            self?.reload(key)
        }
    }

    // MARK: - Values

    func value(_ key: String) -> SettingValue? {
        _ = revision
        return cache[key] ?? backend.settingValue(key)
    }

    func bool(_ key: String) -> Bool { value(key)?.boolValue ?? false }
    func double(_ key: String) -> Double { value(key)?.doubleValue ?? 0 }
    func int(_ key: String) -> Int { value(key)?.intValue ?? 0 }
    func string(_ key: String) -> String { value(key)?.stringValue ?? "" }

    /// Writes `value`, keeping the kind the backend stores the key as (an int key written from a
    /// slider's Double stays an int).
    func set(_ key: String, _ value: SettingValue) {
        let stored = Self.coerce(value, like: backend.settingValue(key))
        backend.setSetting(stored, for: key)
        reload(key)
    }

    /// `value` converted to the kind of `existing`, when both are numbers.
    nonisolated static func coerce(_ value: SettingValue, like existing: SettingValue?) -> SettingValue {
        switch (existing, value) {
        case (.int?, .double(let d)): .int(Int(d.rounded()))
        case (.double?, .int(let i)): .double(Double(i))
        case (.bool?, .int(let i)): .bool(i != 0)
        default: value
        }
    }

    private func reload(_ key: String) {
        // Page keys ("meter:calDb", "noise.list") are not cached; pages re-read them on a new
        // revision. Prefs keys are plain property names.
        if Self.isPageKey(key) {
            revision &+= 1
            return
        }
        if let v = backend.settingValue(key) { cache[key] = v } else { cache[key] = nil }
    }

    nonisolated static func isPageKey(_ key: String) -> Bool {
        key.contains(":") || key.contains(".")
    }

    /// Re-reads everything, for when the window comes back to the front.
    func refreshAll() {
        cache.removeAll()
        revision &+= 1
    }

    // MARK: - Bindings

    func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { self.bool(key) }, set: { self.set(key, .bool($0)) })
    }

    func doubleBinding(_ key: String) -> Binding<Double> {
        Binding(get: { self.double(key) }, set: { self.set(key, .double($0)) })
    }

    func intBinding(_ key: String) -> Binding<Int> {
        Binding(get: { self.int(key) }, set: { self.set(key, .int($0)) })
    }

    func stringBinding(_ key: String) -> Binding<String> {
        Binding(get: { self.string(key) }, set: { self.set(key, .string($0)) })
    }

    // MARK: - Page values (QSettings keys and engine values)

    /// A page value; re-read after any write or `refreshAll()`.
    func page(_ key: String, _ fallback: SettingValue) -> SettingValue {
        _ = revision
        return backend.pageValue(key, fallback: fallback) ?? fallback
    }

    func setPage(_ key: String, _ value: SettingValue) {
        backend.setPageValue(value, for: key)
        revision &+= 1
    }

    func pageBool(_ key: String, _ fallback: Bool) -> Binding<Bool> {
        Binding(get: { self.page(key, .bool(fallback)).boolValue ?? fallback },
                set: { self.setPage(key, .bool($0)) })
    }

    func pageInt(_ key: String, _ fallback: Int) -> Binding<Int> {
        Binding(get: { self.page(key, .int(fallback)).intValue ?? fallback },
                set: { self.setPage(key, .int($0)) })
    }

    func pageDouble(_ key: String, _ fallback: Double) -> Binding<Double> {
        Binding(get: { self.page(key, .double(fallback)).doubleValue ?? fallback },
                set: { self.setPage(key, .double($0)) })
    }

    func pageString(_ key: String, _ fallback: String) -> Binding<String> {
        Binding(get: { self.page(key, .string(fallback)).stringValue ?? fallback },
                set: { self.setPage(key, .string($0)) })
    }

    /// Runs a page action; the page re-reads its values afterwards.
    @discardableResult func perform(_ name: String, _ argument: SettingValue? = nil) -> SettingValue? {
        let result = backend.performAction(name, argument: argument)
        revision &+= 1
        return result
    }

    /// A list a page shows (an action with no side effects), re-read with the page.
    func list(_ name: String, _ argument: SettingValue? = nil) -> [SettingValue] {
        _ = revision
        return backend.performAction(name, argument: argument)?.listValue ?? []
    }

    /// A value a page shows (an action with no side effects), re-read with the page.
    /// Safe in a view body, unlike `perform`, which bumps the revision.
    func read(_ name: String, _ argument: SettingValue? = nil) -> SettingValue? {
        _ = revision
        return backend.performAction(name, argument: argument)
    }

    // MARK: - Settings that are not Prefs properties

    var paletteNames: [String] { backend.paletteNames }
    func paletteLUT(_ index: Int) -> [UInt8] { backend.paletteLUT(index) }

    var graphicsBackend: String {
        get { _ = revision; return backend.graphicsBackend }
        set { backend.graphicsBackend = newValue; revision &+= 1 }
    }

    var msaaSamples: Int {
        get { _ = revision; return backend.msaaSamples }
        set { backend.msaaSamples = newValue; revision &+= 1 }
    }

    var graphicsSafeMode: Bool { _ = revision; return backend.graphicsSafeMode }

    func leaveGraphicsSafeMode() {
        backend.leaveGraphicsSafeMode()
        revision &+= 1
    }

    var layoutSlotNames: [String] { _ = revision; return backend.layoutSlotNames }

    func dspMinPhase(_ family: DspFamily, tx: Bool) -> Bool {
        _ = revision
        return backend.dspMinPhase(family: family, tx: tx)
    }

    func setDspMinPhase(_ on: Bool, _ family: DspFamily, tx: Bool) {
        backend.setDspMinPhase(on, family: family, tx: tx)
        revision &+= 1
    }

    /// The IQ sample rate, as Prefs holds it.
    var sampleRate: Int { int("sampleRate") }

    /// Switches the IQ sample rate on the radio and in the DSP, not just in Prefs.
    func applySampleRate(_ hz: Int) {
        backend.applySampleRate(hz)
        revision &+= 1
    }
}
