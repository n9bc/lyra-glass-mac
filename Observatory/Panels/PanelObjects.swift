import Observation
import SwiftUI

// Engine objects the native panels address by name ("speech", "combinator", ...), with their
// Q_PROPERTYs and Q_INVOKABLEs. The live engine (`LyraEngineFacade`, see
// `Bridge/LyraEngineFacade+Panels.swift`) and `MockPanelObjectBackend` conform. The engine keeps
// a per-object policy of what a panel may write or call (src/bridge/panel_objects.cpp), so a
// panel cannot reach a property that keys the radio.

@MainActor
protocol PanelObjectBackend: AnyObject {
    func panelValue(_ object: String, _ property: String) -> SettingValue?
    /// False when the property is unknown, read-only or not allowed.
    @discardableResult func setPanelValue(_ value: SettingValue, _ object: String, _ property: String) -> Bool
    /// Calls an invokable; its result, or nil for a void method or one that did not run.
    @discardableResult func invokePanel(_ object: String, _ method: String, _ args: [SettingValue]) -> SettingValue?
    /// From now on the object's changes report under its name.
    func watchPanelObject(_ object: String)
    /// A panel opened for the first time: the engine starts what its Qt panel started on load
    /// ("qso" feeds the decoded CW copy to the QSO tracker).
    func preparePanel(_ panel: String)
}

/// One engine object's values for a panel. Values are read from the backend whenever the object
/// reports a change (any of its signals), so a change made anywhere (the console's rack chip, a
/// profile load, the Qt dock) re-renders the panel. Writes go to the backend, whose setters clamp;
/// the panel then shows what the engine holds, never what the control asked for.
@Observable @MainActor
final class PanelObjectStore {
    let object: String
    @ObservationIgnored let backend: any PanelObjectBackend
    @ObservationIgnored private let watch: Bool
    private(set) var revision = 0

    /// `watch` false for an object whose own signals are too busy to follow (the DSP engine);
    /// its store is told of the changes a panel needs some other way.
    init(object: String, backend: any PanelObjectBackend, watch: Bool = true) {
        self.object = object
        self.backend = backend
        self.watch = watch
        if watch { backend.watchPanelObject(object) }
    }

    /// The engine exists now. A watch asked for before that did nothing, so ask again (the
    /// engine ignores a repeat) and re-read.
    func engineAttached() {
        if watch { backend.watchPanelObject(object) }
        changed()
    }

    /// The object reported a change.
    func changed() { revision &+= 1 }

    func value(_ property: String) -> SettingValue? {
        _ = revision
        return backend.panelValue(object, property)
    }

    func bool(_ p: String) -> Bool { value(p)?.boolValue ?? false }
    func double(_ p: String) -> Double { value(p)?.doubleValue ?? 0 }
    func int(_ p: String) -> Int { value(p)?.intValue ?? 0 }
    func string(_ p: String) -> String { value(p)?.stringValue ?? "" }

    func set(_ property: String, _ value: SettingValue) {
        backend.setPanelValue(value, object, property)
        revision &+= 1
    }

    /// Calls a method that changes something; the panel re-reads afterwards.
    @discardableResult func call(_ method: String, _ args: SettingValue...) -> SettingValue? {
        let r = backend.invokePanel(object, method, args)
        revision &+= 1
        return r
    }

    /// Calls a method that only reads (`bandGainDb(i)`); safe in a view body.
    func read(_ method: String, _ args: SettingValue...) -> SettingValue? {
        _ = revision
        return backend.invokePanel(object, method, args)
    }

    func boolBinding(_ p: String) -> Binding<Bool> {
        Binding(get: { self.bool(p) }, set: { self.set(p, .bool($0)) })
    }

    func doubleBinding(_ p: String) -> Binding<Double> {
        Binding(get: { self.double(p) }, set: { self.set(p, .double($0)) })
    }

    func intBinding(_ p: String) -> Binding<Int> {
        Binding(get: { self.int(p) }, set: { self.set(p, .int($0)) })
    }
}

// MARK: - Mock

/// In-memory panel objects for previews and tests. Writes report through `onChange` under the
/// object's name, as the engine does; `methods` answers invokables.
@MainActor
final class MockPanelObjectBackend: PanelObjectBackend {
    var values: [String: [String: SettingValue]] = [:]
    var methods: [String: ([SettingValue]) -> SettingValue?] = [:]
    var onChange: (@MainActor (String) -> Void)?
    private(set) var calls: [(object: String, method: String, args: [SettingValue])] = []
    private(set) var watched: Set<String> = []
    /// False: no engine yet, so a watch does nothing, as in the app until its window is attached.
    var attached = true
    private(set) var prepared: [String] = []

    init(values: [String: [String: SettingValue]] = [:]) {
        self.values = values
    }

    func panelValue(_ object: String, _ property: String) -> SettingValue? { values[object]?[property] }

    @discardableResult func setPanelValue(_ value: SettingValue, _ object: String, _ property: String) -> Bool {
        guard values[object]?[property] != nil else { return false }
        values[object]?[property] = value
        onChange?(object)
        return true
    }

    @discardableResult func invokePanel(_ object: String, _ method: String, _ args: [SettingValue]) -> SettingValue? {
        // No change report: a read-only call in a view body must not re-render it.
        calls.append((object, method, args))
        return methods["\(object).\(method)"]?(args)
    }

    func watchPanelObject(_ object: String) { if attached { watched.insert(object) } }

    func preparePanel(_ panel: String) { prepared.append(panel) }
}
