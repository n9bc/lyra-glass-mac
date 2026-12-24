// ObservatoryHost — @objc entry point called from ObservatoryWindow.mm to
// create the SwiftUI NSHostingView for the native console.

import SwiftUI
import AppKit

@MainActor
@objc public class ObservatoryHost: NSObject {
    /// The console's menus and window rules; lives for the app's lifetime.
    private static var shell: ConsoleShell?
    /// Quits the app when the console window closes.
    private static var facade: LyraEngineFacade?
    private static var closeObserver: NSObjectProtocol?
    /// The native Settings window; made on first open.
    private static var settingsWindow: SettingsWindowController?
    /// The About window; made on first open.
    private static var aboutWindow: AboutWindowController?
    /// Posts the engine's alerts as macOS notifications (live engine only).
    private static var alertNotifier: AlertNotifier?

    /// The logbook; lives for the app's lifetime (live engine only).
    private(set) static var logger: LoggerApp?

    /// Creates the SwiftUI hosting view for the Observatory window.
    ///
    /// Called from Obj-C++ (`ObservatoryWindow.mm`). The console runs on the live engine through
    /// the facade, which is also the spectrum and waterfall source; `LYRA_CONSOLE_SAMPLE=1` runs
    /// it on sample data instead.
    @objc public static func createHostingView(facade: LyraEngineFacade) -> NSView {
        Self.facade = facade
        let backend: any RadioBackend
        let spectrumSource: any SpectrumSource
        let terrainSource: (any TerrainAudioSource)?
        if ProcessInfo.processInfo.environment["LYRA_CONSOLE_SAMPLE"] == "1" {
            backend = MockRadioBackend()
            spectrumSource = SyntheticSpectrumSource()
            terrainSource = nil
        } else {
            spectrumSource = facade
            terrainSource = facade
            let live = LiveRadioBackend(facade: facade, bandDbDefaults: .standard)
            backend = live
            Self.installNativePanels(facade: facade, radio: live)
            // Next runloop turn: main.cpp attaches the host window right after this returns,
            // and the connect goes through it.
            DispatchQueue.main.async { live.connectOnLaunchIfEnabled() }
        }
        // The gear and the app menu's Settings item open the native window, which runs on
        // the live engine (or, on sample data, an in-memory stand-in).
        let settingsBackend: any SettingsBackend =
            backend is LiveRadioBackend ? facade : MockSettingsBackend()
        let openSettings: @MainActor () -> Void = {
            let controller = Self.settingsWindow ?? SettingsWindowController(backend: settingsBackend)
            Self.settingsWindow = controller
            controller.show()
        }
        let live = backend is LiveRadioBackend
        let showAbout: @MainActor () -> Void = {
            let controller = Self.aboutWindow ?? AboutWindowController(
                model: AboutModel(info: Bundle.main.infoDictionary, codename: facade.consoleAppCodename()))
            Self.aboutWindow = controller
            controller.show()
        }
        if live {
            // The engine's alerts (own call spotted, weather, clock drift) become notifications
            // instead of the Qt tray toasts and message boxes (mapping D8).
            let notifier = AlertNotifier(poster: UserNotificationPoster())
            Self.alertNotifier = notifier
            facade.setConsoleAlertCallback { kind, title, body, sound in
                MainActor.assumeIsolated {
                    notifier.handle(ConsoleAlert(kind: kind, title: title, body: body, sound: sound))
                }
            }
        }
        var logRevealer: LogRevealer?
        var checkClock: (@MainActor () -> Void)?
        if live {
            logRevealer = LogRevealer(path: { facade.consoleLogFilePath() })
            checkClock = { facade.checkClockDrift() }
        }
        let shell = ConsoleShell(backend: backend, display: DisplayStore(), openSettings: openSettings,
                                 showAbout: showAbout, logRevealer: logRevealer, checkClock: checkClock)
        Self.shell = shell
        return NSHostingView(rootView: ConsoleView(backend: shell.backend, displayStore: shell.display,
                                                   spectrumSource: spectrumSource,
                                                   terrainSource: terrainSource,
                                                   openSettings: openSettings,
                                                   lp100a: live ? NativePanels.shared.lp100a : nil,
                                                   keyer: live ? NativePanels.shared.keyerStrip : nil)
            .background(ConsoleWindowAttachment { window in
                shell.attach(window)
                Self.quitWhenClosed(window)
            }))
    }

    /// The native tool panels run on the live engine. The engine's panel changes reach them, and
    /// their windows opening or closing makes the console re-read which tools are open.
    private static func cwDecodeEvent(_ e: LyraCwDecodeEvent, source: Int, text: String,
                                      value: Int) -> CwDecodeEvent? {
        switch e {
        case .char: .char(text)
        case .deepCw: .deepCw(text)
        case .rxWpm: .rxWpm(value)
        case .engineChanged: .engineChanged
        @unknown default: nil
        }
    }

    /// Also used by Lyra Glass (`GlassHost`), whose contest message keys send CW (`contestKeys`).
    static func installNativePanels(facade: LyraEngineFacade, radio: LiveRadioBackend, logMainOnly: Bool = false,
                                    contestKeys: Bool = false) {
        let panels = NativePanels.shared
        panels.install(eq: facade, objects: facade, qrv: facade, cwSkim: facade, settings: facade,
                       press: { [weak facade] in facade?.txPress($0) },
                       txLive: { [weak radio] in radio?.snapshot.transmit.txLive ?? false }) { [weak radio] in radio?.snapshot.transmit.swr }
        let lyraStation: @MainActor () -> StationIdentity = { [weak facade] in
            StationIdentity(callsign: facade?.settingValue("callsign")?.stringValue ?? "",
                            grid: facade?.settingValue("gridSquare")?.stringValue ?? "")
        }
        let logger = LoggerApp(radio: LyraRadioLink(backend: radio, mainOnly: logMainOnly), paths: .standard,
                               secrets: KeychainSecretStore(), http: UrlSessionTransport(),
                               spotBoard: LyraSpotBoard(backend: radio),
                               lyraStation: lyraStation())
        Self.logger = logger
        if contestKeys, let console = panels.keyerStrip?.cw {
            (try? logger.services.get())?.contestEntry.keyer = CwContestKeyer(
                console: console, radio: { [weak radio] in radio?.snapshot },
                engine: .init(refusal: { [weak facade] in facade?.cwKeyerRefusal() ?? "the engine is not running" },
                              keyerBusy: { [weak facade] in facade?.cwKeyerBusy() ?? false },
                              moxKeyed: { [weak facade] in facade?.moxKeyed() ?? false }))
        }
        panels.installLogger(logger, lyraStation: lyraStation)
        panels.onVisibilityChange = { [weak facade] in facade?.notifyConsoleChange(.session) }
        // The LP-100A dashboard shows RX1's dial as the frequency the meter is reading.
        panels.lp100a.radioFrequencyHz = { [weak radio] in radio.map { Double($0.snapshot.main.frequencyHz) } }
        // The LP-100A connects at launch only when the operator set it to.
        panels.lp100a.launch()
        panels.sweepRadio = { [weak radio] in radio }
        // Next runloop turn, like the connect: main.cpp attaches the host window (and with it
        // the equalisers) right after the hosting view is made.
        DispatchQueue.main.async {
            facade.setPanelChangeCallback { key in
                MainActor.assumeIsolated { NativePanels.shared.panelChanged(key) }
            }
            NativePanels.shared.engineAttached()
            facade.setCwTypeAheadCallback { committed, pending in
                MainActor.assumeIsolated {
                    NativePanels.shared.cwTypeAheadChanged(committed: committed, pending: pending)
                }
            }
            facade.setCwDecodeCallback { event, source, text, value in
                MainActor.assumeIsolated {
                    guard let e = Self.cwDecodeEvent(event, source: source, text: text, value: value) else { return }
                    NativePanels.shared.cwDecodeEvent(e)
                }
            }
        }
    }

    /// The console is the app's only visible window, so closing it quits.
    private static func quitWhenClosed(_ window: NSWindow) {
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Self.facade?.quitApplication() }
        }
    }
}
