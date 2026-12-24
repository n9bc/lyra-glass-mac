#if LYRA_BRIDGE
// Compiled only in the CMake build, where the bridging header exposes the facade's Settings
// category (src/bridge/LyraEngineFacadeSettings.mm). This file only translates between it and
// the Swift types.
import Foundation

extension LyraEngineFacade: SettingsBackend {
    /// An Obj-C value from the facade as a SettingValue.
    static func settingValue(from any: Any?) -> SettingValue? {
        switch any {
        case let s as String: return .string(s)
        case let n as NSNumber:
            // NSNumber keeps the C type it was made from: 'c' is BOOL, 'd'/'f' are doubles.
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            switch String(cString: n.objCType) {
            case "c", "B": return .bool(n.boolValue)
            case "d", "f": return .double(n.doubleValue)
            default: return .int(n.intValue)
            }
        case let a as [Any]: return .list(a.compactMap { settingValue(from: $0) })
        case let d as [String: Any]: return .map(d.compactMapValues { settingValue(from: $0) })
        default: return nil
        }
    }

    /// A SettingValue boxed for the facade.
    static func boxed(_ value: SettingValue) -> Any {
        switch value {
        case .bool(let b): NSNumber(value: b)
        case .int(let i): NSNumber(value: i)
        case .double(let d): NSNumber(value: d)
        case .string(let s): s
        case .list(let l): l.map(boxed)
        case .map(let m): m.mapValues(boxed)
        }
    }

    func settingValue(_ key: String) -> SettingValue? {
        Self.settingValue(from: settingValue(forKey: key))
    }

    @discardableResult func setSetting(_ value: SettingValue, for key: String) -> Bool {
        setSettingValue(Self.boxed(value), forKey: key)
    }

    func pageValue(_ key: String, fallback: SettingValue?) -> SettingValue? {
        Self.settingValue(from: pageSetting(forKey: key, fallback: fallback.map(Self.boxed)))
    }

    @discardableResult func setPageValue(_ value: SettingValue, for key: String) -> Bool {
        setPageSetting(Self.boxed(value), forKey: key)
    }

    @discardableResult func performAction(_ name: String, argument: SettingValue?) -> SettingValue? {
        Self.settingValue(from: performSettingsAction(name, argument: argument.map(Self.boxed)))
    }

    func observeSettings(_ handler: @escaping @MainActor (String) -> Void) {
        setSettingsChangeCallback { key in
            MainActor.assumeIsolated { handler(key) }
        }
    }

    var paletteNames: [String] { settingsPaletteNames }

    func paletteLUT(_ index: Int) -> [UInt8] { [UInt8](settingsPaletteLut(at: index)) }

    var graphicsBackend: String {
        get { settingsGraphicsBackend }
        set { settingsGraphicsBackend = newValue }
    }

    var msaaSamples: Int {
        get { settingsMsaaSamples }
        set { settingsMsaaSamples = newValue }
    }

    var graphicsSafeMode: Bool { settingsGraphicsSafeMode }

    var layoutSlotNames: [String] { settingsLayoutSlotNames }

    func dspMinPhase(family: DspFamily, tx: Bool) -> Bool {
        settingsDspMinPhase(forFamily: family.rawValue, tx: tx)
    }

    func setDspMinPhase(_ minPhase: Bool, family: DspFamily, tx: Bool) {
        setSettingsDspMinPhase(minPhase, family: family.rawValue, tx: tx)
    }

    @discardableResult func applySampleRate(_ hz: Int) -> Bool {
        applySettingsSampleRate(hz)
    }
}
#endif
