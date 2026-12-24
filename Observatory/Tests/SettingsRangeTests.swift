import Testing
@testable import Observatory

/// Each numeric Settings control's range (and fallback default) against the engine's own limits.
///
/// The ranges live inline in the panes' views, so `SwiftRangeSource` reads them from the source.
/// The expected values come from the C++ clamps, cited per row (paths are from the repo root,
/// as of the swift-only base). A Swift range that differs from the engine's is a real finding:
/// the engine rejects or clamps what the control offers, or the control hides part of what the
/// engine accepts.
struct SettingsRangeTests {
    /// `engineDefault` is the engine's own default where one was found; `nil` when the row's
    /// default was not checked. A Swift fallback is only shown while the engine has no value.
    struct Row {
        var pane: String
        var anchor: String
        var lo: Double
        var hi: Double
        var engineDefault: Double?
        var source: String
    }

    private static func row(_ pane: String, _ anchor: String, _ lo: Double, _ hi: Double,
                            default d: Double? = nil, _ source: String) -> Row {
        Row(pane: pane, anchor: anchor, lo: lo, hi: hi, engineDefault: d, source: source)
    }

    private static let tx = "src/bridge/settings_page_tx.cpp"
    private static let net = "src/bridge/settings_page_network.cpp"
    private static let mcp = "src/bridge/settings_page_mcp.cpp"
    private static let hw = "src/bridge/settings_page_hardware.cpp"
    private static let hl2 = "src/hl2_stream.h"
    private static let prefs = "src/prefs.cpp"

    static let rows: [Row] = [
        // CW keyer
        row("CwSettingsPane", "\"cw.speedWpm\"", 1, 60, default: 25, "\(tx):55-56; default \(hl2):2935"),
        row("CwSettingsPane", "\"cw.pitchHz\"", 200, 1500, "\(tx):57-58"),
        row("CwSettingsPane", "\"cw.weight\"", 33, 66, default: 50, "\(tx):59-60; default \(hl2):2936"),
        row("CwSettingsPane", "\"cw.hangMs\"", 0, 1000, default: 300, "\(tx):68-69; default \(hl2):2948"),
        row("CwSettingsPane", "\"cw.sidetoneLevel\"", 0, 127, default: 64, "\(tx):71-72; default \(hl2):2950"),
        // Hardware
        row("HardwareSettingsPane", "\"hw.txTimeoutMin\"", 1, 20, default: 10,
            "\(hw):371 with \(hl2):864-866 (60...1200 s)"),
        row("HardwareSettingsPane", "\"hw.rxResumeDelayMs\"", 0, 500, "\(hw):383-384"),
        row("HardwareSettingsPane", "\"hw.autoLnaHoldSec\"", 1, 60, default: 4, "\(hw):386-387; default \(hl2):2353"),
        // TX
        row("TxSettingsPane", "\"tx.swrLimit\"", 1.5, 10, default: 5, "\(tx):135-136 with \(hl2):870-872"),
        row("TxSettingsPane", "\"tx.foldFloorPct\"", 1, 90, default: 10, "\(tx):141-142; default \(hl2):878"),
        row("TxSettingsPane", "\"tx.attOnTxDb\"", 0, 31, default: 31, "\(tx):131; default \(hl2):3033"),
        // The five TR delays share one row builder: moxDelayMs, rfDelayMs, spaceMoxDelayMs,
        // pttOutDelayMs, txStopDelayMs.
        row("TxSettingsPane", "pageInt(key, fallback)", 1, 500, "\(tx):83-90"),
        row("TxSettingsPane", "\"tuneDrivePct\"", 0, 100, "\(prefs):649"),
        row("TxSettingsPane", "\"fixedTuneDrivePct\"", 0, 100, "\(prefs):658"),
        row("TxSettingsPane", "\"digitalDrivePct\"", 10, 100, "\(prefs):1934"),
        row("TxSettingsPane", "\"tx.micGainDb\"", -90, 40, default: 0, "\(tx):105-106; default \(hl2):2822"),
        row("TxSettingsPane", "\"tx.alcMaxGain\"", 0, 120, default: 3, "\(tx):107-108; default \(hl2):2823"),
        row("TxSettingsPane", "\"tx.alcDecayMs\"", 1, 50, default: 10, "\(tx):109; default \(hl2):2843"),
        row("TxSettingsPane", "\"tx.levelerMaxGain\"", 0, 20, default: 15, "\(tx):111-112; default \(hl2):2854"),
        row("TxSettingsPane", "\"tx.levelerDecayMs\"", 1, 5000, default: 100, "\(tx):113-114; default \(hl2):2857"),
        row("TxSettingsPane", "\"tx.amCarrierPct\"", 0, 100, default: 100, "\(tx):118-119; default \(hl2):3004"),
        // The engine takes 0...0.065 (Prefs::setWfIdLevel); the control shows a percent of that.
        row("TxSettingsPane", "\"Waterfall ID level\"", 0, 100, "\(prefs):816-820 / 0.065"),
        row("TxSettingsPane", "\"tx.wfIdIntervalMin\"", 0, 20, default: 0, "\(prefs):835-837; default src/prefs.h:954"),
        // The engine takes Hz (1000...6000); the control shows kHz.
        row("TxSettingsPane", "\"FM deviation\"", 1, 6, "\(tx):120-121 (Hz) / 1000"),
        // VOX
        row("VoxSettingsPane", "\"vox.thresholdDbfs\"", -80, 0, default: -35, "\(tx):32-33; default \(hl2):2579"),
        row("VoxSettingsPane", "\"vox.openMs\"", 0, 500, default: 10, "\(tx):34; default \(hl2):2581"),
        row("VoxSettingsPane", "\"vox.hangMs\"", 0, 3000, default: 300, "\(tx):35; default \(hl2):2582"),
        row("VoxSettingsPane", "\"vox.antiVoxDbfs\"", -90, 0, default: -45, "\(tx):37-38; default \(hl2):2580"),
        // Network
        row("NetworkSettingsPane", "\"tci.port\"", 1, 65535, "\(net):72"),
        row("NetworkSettingsPane", "\"tci.rateLimitMs\"", 0, 1000, "\(net):73-74"),
        row("NetworkSettingsPane", "\"tciRxGainDb\"", -40, 10, "\(prefs):667"),
        row("NetworkSettingsPane", "\"spots.max\"", 1, 5000, "\(net):95"),
        row("VisualsSettingsPane", "\"spots.displayMax\"", 0, 1000, default: 30, "\(net):91-92; default src/spotstore.cpp:119"),
        row("NetworkSettingsPane", "\"spots.bucketMax\"", 0, 100, default: 3, "\(net):98-99; default src/spotstore.cpp:117"),
        row("NetworkSettingsPane", "\"spots.bucketHz\"", 50, 20000, default: 500, "\(net):100-101; default src/spotstore.cpp:118"),
        row("NetworkSettingsPane", "\"spots.lifetimeMin\"", 0, 1440, default: 0, "\(net):108; default src/spotstore.cpp:100"),
        row("NetworkSettingsPane", "\"spots.flashSec\"", 1, 60, default: 8, "\(net):121; default src/spotstore.cpp:109"),
        row("NetworkSettingsPane", "\"spots.notifyCooldownMin\"", 0, 240, default: 10,
            "\(net):123-124; default src/spotstore.cpp:105"),
        row("NetworkSettingsPane", "\"spothole.intervalSec\"", 10, 600, default: 30,
            "\(net):135-136; default src/spothole_feeder.cpp:40"),
        row("NetworkSettingsPane", "\"spothole.maxAgeMin\"", 1, 120, default: 10,
            "\(net):144; default src/spothole_feeder.cpp:41 (600 s)"),
        row("NetworkSettingsPane", "\"cluster.port\"", 1, 65535, default: 7300,
            "\(net):157-158; default src/dxcluster_feeder.cpp:49"),
        // MCP server
        row("McpSettingsPane", "\"mcp.port\"", 1024, 65535, default: 47810,
            "\(mcp):106; default src/mcp/McpServer.h:62"),
        row("McpSettingsPane", "\"mcp.txMaxSeconds\"", 1, 120, default: 30,
            "\(mcp):115-116 with src/mcp/McpTxGuard.h:116; default src/mcp/McpServer.h:187"),
        row("McpSettingsPane", "\"mcp.txMaxDrivePct\"", 0, 100, default: 25,
            "\(mcp):117-118; default src/mcp/McpServer.h:188"),
        // Backup
        row("BackupSettingsPane", "\"backup.autoEvery\"", 0, 100, default: 10,
            "src/bridge/settings_page_backup.cpp:95; default src/backup.h:95"),
        row("BackupSettingsPane", "\"backup.keepCount\"", 1, 50, default: 8,
            "src/bridge/settings_page_backup.cpp:96; default src/backup.h:96"),
        // Calibration
        row("CalibrationSettingsPane", "\"cal.correction\"", 0.999, 1.001,
            "src/bridge/settings_page_utility.cpp:231"),
        row("CalibrationSettingsPane", "\"cal.stationMHz\"", 0.1, 30, "src/bridge/settings_page_utility.cpp:240"),
        // Audio, Visuals (Prefs setters clamp)
        row("AudioSettingsPane", "\"filterLow\"", 0, 500, "\(prefs):1482"),
        row("AudioSettingsPane", "\"txFilterLow\"", 0, 500, "\(prefs):1505"),
        row("AudioSettingsPane", "\"voicekeyer:recordMaxSec\"", 5, 300, default: 300,
            "src/tx/VoiceKeyer.cpp:329; default src/tx/VoiceKeyer.h:171"),
        row("VisualsSettingsPane", "\"waterfallSpeed\"", 1, 120, "\(prefs):1176"),
        row("VisualsSettingsPane", "\"smoothing\"", 0, 10, "\(prefs):1024"),
        row("VisualsSettingsPane", "\"gridLevel\"", 0, 100, "\(prefs):540"),
        row("VisualsSettingsPane", "\"Peak decay\"", 1, 120, "\(prefs):1067"),
        // The spectrum and waterfall dB floors and ceilings: Prefs does not clamp them
        // (prefs.cpp:557-629, 1221-1272), so the limit is the classic dialog's spin box range.
        row("VisualsSettingsPane", "\"rxWaterfallDbMin\"", -200, 0, "src/settingsdialog.cpp:10447 (no Prefs clamp)"),
        row("VisualsSettingsPane", "\"rxWaterfallDbMax\"", -200, 20, "src/settingsdialog.cpp:10461 (no Prefs clamp)"),
        row("VisualsSettingsPane", "\"txWaterfallDbMin\"", -200, 30, "src/settingsdialog.cpp:10475 (no Prefs clamp)"),
        row("VisualsSettingsPane", "\"txWaterfallDbMax\"", -200, 60, "src/settingsdialog.cpp:10489 (no Prefs clamp)"),
        row("VisualsSettingsPane", "\"dbMin\"", -200, 0, "src/settingsdialog.cpp:10512 (no Prefs clamp)"),
        row("VisualsSettingsPane", "\"dbMax\"", -200, 30, "src/settingsdialog.cpp:10523 (no Prefs clamp)"),
        row("VisualsSettingsPane", "\"rx2DbMin\"", -200, 0, "src/settingsdialog.cpp:10534 (no Prefs clamp)"),
        row("VisualsSettingsPane", "\"rx2DbMax\"", -200, 30, "src/settingsdialog.cpp:10549 (no Prefs clamp)"),
        // Profiles: the quick-edit fields, clamped when written back.
        row("ProfilesSettingsPane", "\"RX bandwidth\"", 0, 20000, "src/bridge/settings_page_profiles.cpp:50"),
        row("ProfilesSettingsPane", "\"TX bandwidth\"", 0, 20000, "src/bridge/settings_page_profiles.cpp:51"),
        row("ProfilesSettingsPane", "\"RX filter low\"", 0, 5000, "src/bridge/settings_page_profiles.cpp:52"),
        row("ProfilesSettingsPane", "\"TX filter low\"", 0, 5000, "src/bridge/settings_page_profiles.cpp:53"),
        row("ProfilesSettingsPane", "\"Mic gain\"", -90, 40, "src/bridge/settings_page_profiles.cpp:58"),
        // PA gain (per-band rows share one builder each)
        row("PaGainSettingsPane", "PA gain\"", 0, 200, "src/bridge/settings_page_pagain.cpp:104"),
        row("PaGainSettingsPane", "full output\"", 0, 200, "src/bridge/settings_page_pagain.cpp:111"),
        // Tuner memory
        row("TunerSettingsPane", "\"tuner:matchToleranceHz\"", 50, 20000, default: 1000,
            "src/tunermemory.cpp:378; default src/tunermemory.cpp:378"),
    ]

    private static func found(_ r: Row) -> SwiftRangeSource.Found? {
        SwiftRangeSource.find(anchor: r.anchor, in: "Settings/\(r.pane).swift")
    }

    @Test(arguments: rows)
    func rangeMatchesTheEngine(_ r: Row) throws {
        let f = try #require(Self.found(r), "\(r.pane): no range found next to \(r.anchor)")
        #expect(f.lo == r.lo, "\(r.pane) \(r.anchor) min \(f.lo), engine \(r.lo) (\(r.source))")
        #expect(f.hi == r.hi, "\(r.pane) \(r.anchor) max \(f.hi), engine \(r.hi) (\(r.source))")
    }

    @Test(arguments: rows.filter { $0.engineDefault != nil })
    func fallbackDefaultMatchesTheEngine(_ r: Row) throws {
        let f = try #require(Self.found(r), "\(r.pane): no range found next to \(r.anchor)")
        let engine = try #require(r.engineDefault)
        let fallback = try #require(f.fallback, "\(r.pane) \(r.anchor) has no fallback literal")
        // The fallback shows only while the engine has no value for the key, so it must be the
        // engine's own first-run default.
        #expect(fallback == engine, "\(r.pane) \(r.anchor) fallback \(fallback), engine \(engine) (\(r.source))")
    }

    @Test(arguments: rows)
    func stepAndFallbackStayInsideTheRange(_ r: Row) throws {
        let f = try #require(Self.found(r))
        #expect(f.step > 0)
        #expect(f.step <= f.hi - f.lo, "\(r.pane) \(r.anchor) step \(f.step) is wider than the range")
        if let fb = f.fallback { #expect(fb >= f.lo && fb <= f.hi, "\(r.pane) \(r.anchor) fallback \(fb) is out of range") }
    }

    @Test func everyPaneInTheTableExists() {
        for pane in Set(Self.rows.map(\.pane)) {
            #expect(SwiftRangeSource.source("Settings/\(pane).swift") != nil, "\(pane)")
        }
    }
}

extension SettingsRangeTests.Row: CustomTestStringConvertible {
    var testDescription: String { "\(pane) \(anchor)" }
}
