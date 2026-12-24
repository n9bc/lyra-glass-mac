import Foundation

/// One setting's value as the engine stores it. Colours are "#rrggbb" strings.
enum SettingValue: Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case list([SettingValue])
    case map([String: SettingValue])

    var boolValue: Bool? {
        switch self {
        case .bool(let b): b
        case .int(let i): i != 0
        default: nil
        }
    }

    /// Numbers read either way: the engine reports whole numbers as NSNumber, which may come
    /// back as an int or a double.
    var doubleValue: Double? {
        switch self {
        case .int(let i): Double(i)
        case .double(let d): d
        case .bool(let b): b ? 1 : 0
        case .string, .list, .map: nil
        }
    }

    var intValue: Int? { doubleValue.map { Int($0.rounded()) } }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var listValue: [SettingValue] {
        if case .list(let l) = self { return l }
        return []
    }

    var mapValue: [String: SettingValue] {
        if case .map(let m) = self { return m }
        return [:]
    }

    /// A map entry, for rows of a page's list.
    subscript(_ key: String) -> SettingValue? { mapValue[key] }
}

/// Where the native Settings window reads and writes. The live engine (`LyraEngineFacade`, see
/// `Bridge/LyraEngineFacade+Settings.swift`) and the in-memory `MockSettingsBackend` conform.
///
/// Keys are the engine's Prefs property names, plus `rxWaterfallDbMin`, `rxWaterfallDbMax` and
/// the read-only `dualAdc`. The rest are settings that are not Prefs properties.
@MainActor
protocol SettingsBackend: AnyObject {
    func settingValue(_ key: String) -> SettingValue?
    /// False when the key is unknown, read-only, or the value is the wrong kind.
    @discardableResult func setSetting(_ value: SettingValue, for key: String) -> Bool
    /// `handler` runs on the main actor with the key of each setting that changes, from
    /// this window or any other.
    func observeSettings(_ handler: @escaping @MainActor (String) -> Void)

    var paletteNames: [String] { get }
    /// 768 bytes of RGB, or empty out of range.
    func paletteLUT(_ index: Int) -> [UInt8]

    /// Restart-to-apply graphics settings.
    var graphicsBackend: String { get set }
    var msaaSamples: Int { get set }
    var graphicsSafeMode: Bool { get }
    func leaveGraphicsSafeMode()

    var layoutSlotNames: [String] { get }

    /// The per-mode-family filter type (Low Latency = minimum phase).
    func dspMinPhase(family: DspFamily, tx: Bool) -> Bool
    func setDspMinPhase(_ minPhase: Bool, family: DspFamily, tx: Bool)

    /// Switches the IQ sample rate everywhere it lives: Prefs (`sampleRate`, which then reports
    /// the change), the radio's wire speed and the DSP. Writing `sampleRate` with `setSetting`
    /// would only persist it. False for a rate other than 96, 192 or 384 kHz.
    @discardableResult func applySampleRate(_ hz: Int) -> Bool

    /// Settings that are not Prefs properties: "qs:<path>" QSettings keys (`fallback` when
    /// unset) and "<page>.<name>" engine values (src/bridge/settings_pages.cpp).
    func pageValue(_ key: String, fallback: SettingValue?) -> SettingValue?
    @discardableResult func setPageValue(_ value: SettingValue, for key: String) -> Bool
    /// A page's button, or a list it shows. Nil when unknown.
    @discardableResult func performAction(_ name: String, argument: SettingValue?) -> SettingValue?
}

/// The engine's mode families for the DSP filter type, with the engine's raw values.
enum DspFamily: Int, CaseIterable, Identifiable, Sendable {
    case phone = 0, fm = 1, cw = 2, digital = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .phone: "Phone (SSB / AM / SAM / DSB)"
        case .fm: "FM"
        case .cw: "CW"
        case .digital: "Digital (DIGU / DIGL / DRM)"
        }
    }

    /// CW transmit is keyed, not filtered by TXA, so it has no transmit filter type.
    var hasTransmitFilter: Bool { self != .cw }
}

/// In-memory settings for previews and tests. Writes report back through the observer, as the
/// engine does.
@MainActor
final class MockSettingsBackend: SettingsBackend {
    var values: [String: SettingValue]
    private var handlers: [@MainActor (String) -> Void] = []
    private var minPhase: Set<String> = []

    var paletteNames = ["Classic", "Ocean", "Amber", "Rainbow"]
    var graphicsBackend = "auto"
    var msaaSamples = 4
    var graphicsSafeMode = false
    var layoutSlotNames = ["Layout 1", "Layout 2 — (empty)", "Layout 3 — (empty)", "Layout 4 — (empty)"]

    init(values: [String: SettingValue] = MockSettingsBackend.defaults) {
        self.values = values
    }

    func settingValue(_ key: String) -> SettingValue? { values[key] }

    @discardableResult func setSetting(_ value: SettingValue, for key: String) -> Bool {
        guard values[key] != nil, key != "dualAdc" else { return false }
        values[key] = value
        emit(key)
        return true
    }

    func observeSettings(_ handler: @escaping @MainActor (String) -> Void) {
        handlers.append(handler)
    }

    var pageValues: [String: SettingValue] = [:]
    private(set) var actions: [(name: String, argument: SettingValue?)] = []
    /// What each action returns (lists for pages that show one).
    var actionResults: [String: SettingValue] = [:]

    func pageValue(_ key: String, fallback: SettingValue?) -> SettingValue? {
        pageValues[key] ?? fallback
    }

    @discardableResult func setPageValue(_ value: SettingValue, for key: String) -> Bool {
        pageValues[key] = value
        return true
    }

    @discardableResult func performAction(_ name: String, argument: SettingValue?) -> SettingValue? {
        actions.append((name, argument))
        return actionResults[name] ?? .bool(true)
    }

    /// Simulates a change made somewhere else (the classic dialog, a console control).
    func externalChange(_ key: String, to value: SettingValue) {
        values[key] = value
        emit(key)
    }

    private func emit(_ key: String) {
        for h in handlers { h(key) }
    }

    func paletteLUT(_ index: Int) -> [UInt8] {
        guard paletteNames.indices.contains(index) else { return [] }
        return (0..<256).flatMap { i -> [UInt8] in
            let v = UInt8(i)
            switch index {
            case 1: return [0, v / 2, v]
            case 2: return [v, UInt8(Double(i) * 0.62), 0]
            case 3: return [v, 255 - v, UInt8(i / 3)]
            default: return [v, v, v]
            }
        }
    }

    func leaveGraphicsSafeMode() { graphicsSafeMode = false }

    @discardableResult func applySampleRate(_ hz: Int) -> Bool {
        guard HardwareSettingsPane.sampleRates.contains(where: { $0.value == hz }) else { return false }
        values["sampleRate"] = .int(hz)
        emit("sampleRate")
        return true
    }

    func dspMinPhase(family: DspFamily, tx: Bool) -> Bool {
        minPhase.contains("\(family.rawValue)-\(tx)")
    }

    func setDspMinPhase(_ on: Bool, family: DspFamily, tx: Bool) {
        guard !tx || family.hasTransmitFilter else { return }
        let k = "\(family.rawValue)-\(tx)"
        if on { minPhase.insert(k) } else { minPhase.remove(k) }
    }

    /// The Prefs defaults for the keys the native panes use.
    static let defaults: [String: SettingValue] = [
        "traceMode": .int(0), "traceColor": .string("#00e5ff"), "palette": .int(0),
        "strengthColor": .string("#30b0ff"), "waterfallPalette": .int(0),
        "waterfallColor": .string("#30b0ff"), "waterfallSpeed": .int(20),
        "waterfallDbAuto": .bool(false), "rxWaterfallDbMin": .double(-120),
        "rxWaterfallDbMax": .double(-20), "txWaterfallDbMin": .double(-80),
        "txWaterfallDbMax": .double(20), "dbAuto": .bool(false), "dbMin": .double(-130),
        "dbMax": .double(-20), "rx2DbMin": .double(-130), "rx2DbMax": .double(-20),
        "fillEnabled": .bool(true), "fillColor": .string("#00e5ff"),
        "peakEnabled": .bool(false), "peakStyle": .int(0), "peakShowDb": .bool(false),
        "peakShowAudioHz": .bool(false), "peakColor": .string("#ffd23f"),
        "peakDecayDbps": .double(10), "noiseFloorEnabled": .bool(false),
        "noiseFloorColor": .string("#8a93b2"), "smoothing": .int(0), "glow": .int(0),
        "glassSheen": .int(0), "watermark": .bool(true), "meteors": .bool(false),
        "meteorGap": .int(30), "meteorGold": .int(20), "gridLevel": .int(40),
        "targetFps": .int(60), "cursorReadout": .bool(true), "panafallCrosshair": .bool(false),
        "crosshairStyle": .int(0), "crosshairColor": .string("#00e5ff"),
        "zeroBeatMarkers": .bool(true), "popupsInPanel": .bool(false),
        "tooltipsEnabled": .bool(true), "dspPanelsGrouped": .bool(false),
        "optionsPanelsGrouped": .bool(false), "subLayoutEnabled": .bool(false),
        "subLayoutSlot": .int(1), "panelBgColor": .string("#101820"), "dualAdc": .bool(false),
        "sampleRate": .int(192_000),
    ]
}
