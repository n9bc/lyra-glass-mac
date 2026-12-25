// Lyra Glass: starts the cards on the live engine. Called from GlassWindow.mm, as ObservatoryHost is from
// ObservatoryWindow.mm in Lyra Mac Edition.
import AppKit
import SwiftUI

@MainActor
@objc public class GlassHost: NSObject {
    private static var shell: ConsoleShell?
    private static var facade: LyraEngineFacade?
    private static var settingsWindow: SettingsWindowController?
    private static var aboutWindow: AboutWindowController?
    private static var alertNotifier: AlertNotifier?
    private static var agentAlarm: AgentTxAlarm?
    private static var observers: [NSObjectProtocol] = []

    /// Builds the hub's view and the desk behind it. `LYRA_CONSOLE_SAMPLE=1` runs on sample data.
    @objc public static func start(facade: LyraEngineFacade, hub: NSWindow) {
        self.facade = facade
        let sample = ProcessInfo.processInfo.environment["LYRA_CONSOLE_SAMPLE"] == "1"
        // Until the operator picks a speed. Lyra Mac Edition starts at Slow.
        UserDefaults.standard.register(defaults: [CwSkimWaterfallSpeed.defaultsKey: CwSkimWaterfallSpeed.spectrum.rawValue])
        let backend: any RadioBackend
        if sample {
            backend = MockRadioBackend()
        } else {
            let live = LiveRadioBackend(facade: facade, bandDbDefaults: .standard)
            backend = live
            // For the Second Spectrum card; Lyra Mac Edition's console has no pane for it on an HL2.
            facade.showRx2SpectrumOnOneAdc()
            ObservatoryHost.installNativePanels(facade: facade, radio: live, logMainOnly: true, contestKeys: true)
            let notifier = AlertNotifier(poster: UserNotificationPoster())
            Self.alertNotifier = notifier
            facade.setConsoleAlertCallback { kind, title, body, sound in
                MainActor.assumeIsolated { notifier.handle(ConsoleAlert(kind: kind, title: title, body: body, sound: sound)) }
            }
            // Next turn, once main.cpp has attached the engine host. The engine starts with its TX switch on;
            // Lyra Glass starts with it off, and before anything can connect.
            DispatchQueue.main.async {
                // Only now are the transverters known, and a repeater kept from last time may be in one.
                live.tracksRepeater = true
                live.send(.setConsoleTxLive(false))
                facade.enableReplay()
                facade.enableBandReplay { message in
                    MainActor.assumeIsolated {
                        GlassDesk.shared.band?.update()
                        if let message { GlassDesk.shared.say(message) }
                    }
                }
                facade.setSplitFromSpots(true)
                facade.setElevenRxOnly(true)
                // Once, so that the switch in Settings still turns it off.
                if !UserDefaults.standard.bool(forKey: "addedElevenMeters") {
                    facade.showElevenMeters()
                    UserDefaults.standard.set(true, forKey: "addedElevenMeters")
                }
                live.connectOnLaunchIfEnabled()
            }
        }
        // The sample keyer only ever goes with the sample radio.
        let keyerStrip: KeyerStripModel
        if sample {
            keyerStrip = .sample()
        } else if let live = NativePanels.shared.keyerStrip {
            keyerStrip = live
            live.reasons = .init(gate: { facade.cwKeyerRefusal() }, problem: { backend.snapshot.transmit.problem })
        } else {
            preconditionFailure("installNativePanels makes the keyer strip")
        }
        let display = DisplayStore()
        let desk = GlassDesk(backend: backend, spectrumSource: sample ? SyntheticSpectrumSource() : facade,
                             keyer: keyerStrip, terrainSource: sample ? nil : facade, displayStore: display)
        GlassDesk.shared = desk
        desk.hub = hub
        if !sample { desk.logbook = ObservatoryHost.logger?.services; desk.startLogbook(); GlassSpots.addToOlderLayouts() }
        if !sample { desk.stream = PanelObjectStore(object: "stream", backend: facade, watch: false) }
        if !sample { desk.replay = ReplayModel(press: { facade.pressReplay() }, stop: { facade.stopReplay() }, read: { facade.replayBackSec() }) }
        if !sample { desk.band = BandModel(engine: .init(facade)) }
        if !sample { desk.radioWasInUse = { facade.radioWasInUse } }

        let settings: any SettingsBackend = sample ? MockSettingsBackend() : facade
        SettingsCatalog.isOne = true
        let window = SettingsWindowController(backend: settings)
        let pages = OneSettingsPages(store: window.store, log: try? desk.logbook?.get())
        window.otherPages = { pages($0) }
        Self.settingsWindow = window
        desk.settings = window.store
        NativePanels.shared.settings = window.store
        NativePanels.shared.cwDecodesWhileOpen = true
        NativePanels.shared.hasCwMacroSets = true
        let openSettings: @MainActor () -> Void = { window.show() }
        desk.openSettings = { window.show(pageID: $0) }
        let showAbout: @MainActor () -> Void = {
            let window = Self.aboutWindow ?? AboutWindowController(
                model: AboutModel(info: Bundle.main.infoDictionary, codename: facade.consoleAppCodename()))
            Self.aboutWindow = window
            window.show()
        }
        var logRevealer: LogRevealer?
        var checkClock: (@MainActor () -> Void)?
        if !sample {
            logRevealer = LogRevealer(path: { facade.consoleLogFilePath() })
            checkClock = { facade.checkClockDrift() }
        }
        let shell = ConsoleShell(backend: backend, display: display, openSettings: openSettings,
                                 showAbout: showAbout, logRevealer: logRevealer, checkClock: checkClock)
        self.shell = shell

        hub.contentView = NSHostingView(rootView: HubView().environment(desk)
            .background(ConsoleKeyMonitor(snapshot: { backend.snapshot }, send: backend.send, keyer: desk.keyer, letter: { key in
                guard key == "r", let replay = desk.replay, desk.canReplay else { return false }
                replay.goBack()
                return true
            })))
        agentAlarm = AgentTxAlarm(backend: backend, hub: hub)
        let center = NotificationCenter.default
        // Qt rebuilds the menu bar when its own windows take focus, so ours go back in each time.
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: hub, queue: .main) { _ in
            MainActor.assumeIsolated { installMenus() }
        })
        // A click on the menu bar also brings the window forward. The menus are not swapped while one is open.
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let isBar = (note.object as? NSMenu) === NSApp.mainMenu
                MainActor.assumeIsolated {
                    guard isBar else { return }
                    menuIsOpen = open
                    if !open, menusAreDue { installMenus() }
                }
            })
        }
        desk.onCardsChanged = { tickCards() }
        desk.openViewMenu = { [weak hub] button in
            guard let content = hub?.contentView else { return }
            // Made afresh, so its ticks and layouts are as they are now. It is shown after the click is over.
            let y = content.isFlipped ? button.maxY + 4 : content.bounds.height - button.maxY - 4
            DispatchQueue.main.async { viewMenu().popUp(positioning: nil, at: NSPoint(x: button.minX, y: y), in: content) }
        }
        // Closing the Lyra window quits, popped-out cards included. Minimise it to keep only the cards.
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: hub, queue: .main) { _ in
            MainActor.assumeIsolated { self.facade?.quitApplication() }
        })
        DispatchQueue.main.async {
            installMenus(); desk.restore(); desk.startTools()
            // A settings card open at launch was drawn before the engine was there to read.
            window.store.refreshAll()
            // Not in the Log card's call box, where the tuning keys would do nothing.
            hub.makeFirstResponder(nil)
        }
    }

    /// Saves the hub's place under `name` and puts it back where it was. AppKit saves it, but can bring back a
    /// window saved on one screen squeezed onto another, so it is placed here instead.
    @objc public static func restoreFrame(of hub: NSWindow, name: String) {
        // Read first: AppKit restores its own way, and may save that, as soon as it has the name.
        let saved = UserDefaults.standard.string(forKey: "NSWindow Frame \(name)")
        hub.setFrameAutosaveName(name)
        let least = hub.frameRect(forContentRect: CGRect(origin: .zero, size: hub.contentMinSize)).size
        guard let frame = WindowFrameRules.restoredFrame(saved, among: NSScreen.screens.map(\.visibleFrame), minSize: least) else { return }
        hub.setFrame(frame, display: false)
        hub.saveFrame(usingName: name)
    }

    /// Lyra's menus, with a View menu of cards in place of the console's, whose layouts Lyra Glass doesn't have.
    private static func installMenus() {
        menusAreDue = menuIsOpen
        guard !menuIsOpen else { tickCards(); return }
        shell?.installMenus()
        guard let main = NSApp.mainMenu else { return }
        for item in main.items where ["lyra.console.view", "lyra.glass.view", "lyra.glass.edit", "lyra.glass.help"].contains(item.identifier?.rawValue) { main.removeItem(item) }
        main.items.first?.submenu?.items.first { $0.identifier?.rawValue == "lyra.console.about" }?.title = "About Lyra Glass"
        if let app = main.items.first?.submenu, !app.items.contains(where: { $0.action == #selector(openGitHubPage) }) {
            let about = app.items.firstIndex { $0.identifier?.rawValue == "lyra.console.about" }
            app.insertItem(entry("Lyra Glass on GitHub", #selector(openGitHubPage)), at: about.map { $0 + 1 } ?? 0)
        }
        func put(_ menu: NSMenu, _ id: String, at index: Int) {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(id)
            item.submenu = menu
            main.insertItem(item, at: min(index, main.numberOfItems))
        }
        put(editMenu(), "lyra.glass.edit", at: 1)
        put(viewMenu(), "lyra.glass.view", at: 2)
        if let radio = main.items.first(where: { $0.identifier?.rawValue == "lyra.console.radio" })?.submenu { fitRadioMenu(radio) }
        let help = helpMenu()
        put(help, "lyra.glass.help", at: main.numberOfItems)
        NSApp.helpMenu = help
        tickCards()
    }

    private static var menuIsOpen = false
    private static var menusAreDue = false

    /// Ticks the View menu's cards as they are now, so no tick waits for its menu to be opened.
    private static func tickCards() {
        let view = NSApp.mainMenu?.items.first { $0.identifier?.rawValue == "lyra.glass.view" }?.submenu
        for item in view?.items.flatMap({ $0.submenu?.items ?? [] }) ?? [] where item.action == #selector(toggleCard) { _ = validateMenuItem(item) }
    }

    /// The usual editing keys, which work in a text box only when a menu has them.
    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        func add(_ title: String, _ action: String, _ key: String) { menu.addItem(NSMenuItem(title: title, action: Selector((action)), keyEquivalent: key)) }
        add("Undo", "undo:", "z")
        add("Redo", "redo:", "Z")
        menu.addItem(.separator())
        add("Cut", "cut:", "x")
        add("Copy", "copy:", "c")
        add("Paste", "paste:", "v")
        add("Select All", "selectAll:", "a")
        return menu
    }

    /// The shared Radio menu, with the audio replay and names that can't be mistaken for the logbook's.
    private static func fitRadioMenu(_ menu: NSMenu) {
        menu.items.first { $0.title == "Check PC Clock" }?.title = "Check This Mac\u{2019}s Clock"
        menu.items.first { $0.title == "Reveal Log in Finder" }?.title = "Show Diagnostic File in Finder"
        // R alone does the same, but the cursor is usually in the Log card, where it types an R.
        let replay = entry("Hear the Last 15 Seconds Again", #selector(replayAudio))
        replay.keyEquivalent = "r"
        menu.insertItem(replay, at: min(1, menu.numberOfItems))
        let band = entry("Rewind the Band 15 Seconds", #selector(rewindBand))
        band.keyEquivalent = "r"
        band.keyEquivalentModifierMask = [.command, .shift]
        menu.insertItem(band, at: min(2, menu.numberOfItems))
        let macros = entry("Next CW Macro Set", #selector(nextMacroSet))
        macros.keyEquivalent = "m"
        macros.keyEquivalentModifierMask = [.command, .shift]
        menu.insertItem(macros, at: min(3, menu.numberOfItems))
    }

    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        let help = entry("Lyra Glass Help", #selector(showHelp))
        help.keyEquivalent = "?"
        menu.addItem(help)
        menu.addItem(entry("Keyboard and Mouse", #selector(showHelp), "Keyboard and mouse"))
        menu.addItem(entry(WhatsWrongWindow.title, #selector(showWhatsWrong)))
        return menu
    }

    /// The one place that lists the cards, each once, ticked while it is open.
    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        func add(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""), sub = NSMenu(title: title)
            items.forEach(sub.addItem)
            item.submenu = sub
            menu.addItem(item)
        }
        menu.addItem(.sectionHeader(title: "Cards"))
        add("Main Cards", CardID.radioCards.map { entry($0.title, #selector(toggleCard), $0.rawValue) })
        for group in ToolCard.Group.allCases { add("\(group.rawValue) Cards", CardID.tools(in: group).map { entry($0.title, #selector(toggleCard), $0.rawValue) }) }
        if GlassDesk.shared.logbook != nil {
            for group in LogGroup.allCases { add("\(group.rawValue) Cards", CardID.logCards(in: group).map { entry($0.title, #selector(toggleCard), $0.rawValue) }) }
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Arrange"))
        let layouts = GlassLayouts.all
        // The ones under no heading come first, then a submenu for each heading.
        var number = 0
        func list(_ group: String?) -> [NSMenuItem] {
            layouts.filter { $0.group == group }.map { l in
                let item = entry(l.name, #selector(recallLayout), l.name)
                number += 1
                if number <= 9 { item.keyEquivalent = "\(number)"; item.keyEquivalentModifierMask = [.command, .option] }
                return item
            }
        }
        var items = list(nil)
        for group in GlassLayouts.groups {
            let item = NSMenuItem(title: group, action: nil, keyEquivalent: ""), sub = NSMenu(title: group)
            list(group).forEach(sub.addItem)
            item.submenu = sub
            items.append(item)
        }
        if !items.isEmpty { items.append(.separator()) }
        items.append(entry("Save These Cards as a Layout\u{2026}", #selector(saveLayout)))
        items.append(entry("Undo the Last Layout Change", #selector(goBackLayout)))
        if !layouts.isEmpty {
            let item = NSMenuItem(title: "Delete a Layout", action: nil, keyEquivalent: ""), sub = NSMenu(title: "Delete a Layout")
            layouts.forEach { sub.addItem(entry("\($0.name)\u{2026}", #selector(deleteLayout), $0.name)) }
            item.submenu = sub
            items.append(item)
        }
        add("Layouts", items)
        add("Resize All Cards", CardSize.allCases.map { entry($0.rawValue.capitalized, #selector(resizeCards), $0.rawValue) })
        menu.addItem(entry("Tidy Up Cards", #selector(tidyCards)))
        menu.addItem(entry("Pop Out All Cards", #selector(popOutCards)))
        menu.addItem(entry("Put All Cards Back in Lyra", #selector(putCardsBack)))
        menu.addItem(.separator())
        add("Color Scheme", LyraScheme.allCases.map { entry($0.rawValue, #selector(pickScheme), $0.rawValue) })
        return menu
    }

    private static func entry(_ title: String, _ action: Selector, _ value: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        return item
    }

    private static func card(_ item: NSMenuItem) -> CardID? { (item.representedObject as? String).flatMap(CardID.init(rawValue:)) }

    /// AppKit asks this for each entry as its menu opens; `tickCards` asks it whenever a card opens or closes.
    @objc static func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let desk = GlassDesk.shared!
        if item.action == #selector(pickScheme) { item.state = item.representedObject as? String == desk.scheme.rawValue ? .on : .off }
        if item.action == #selector(recallLayout) { item.state = item.representedObject as? String == GlassLayouts.current ? .on : .off }
        if item.action == #selector(replayAudio) { return desk.canReplay }
        if item.action == #selector(rewindBand) { return desk.canRewind }
        if item.action == #selector(nextMacroSet) { return desk.keyer.cw.sets.count > 1 }
        if item.action == #selector(goBackLayout) { return GlassLayouts.before != nil }
        guard item.action == #selector(toggleCard), let id = card(item) else { return true }
        let open = !desk.isHidden(id)
        item.state = open ? .on : .off
        return !(open && desk.holdsTransmit(id))
    }

    @objc private static func toggleCard(_ item: NSMenuItem) {
        guard let id = card(item) else { return }
        if GlassDesk.shared.isHidden(id) { GlassDesk.shared.show(id) } else { GlassDesk.shared.setHidden(id, true) }
    }
    @objc private static func recallLayout(_ item: NSMenuItem) { if let name = item.representedObject as? String { GlassLayouts.recall(name) } }
    @objc private static func goBackLayout(_ item: NSMenuItem) { GlassLayouts.goBack() }
    @objc private static func saveLayout(_ item: NSMenuItem) { GlassLayouts.askToSave(); installMenus() }
    @objc private static func deleteLayout(_ item: NSMenuItem) { if let name = item.representedObject as? String { GlassLayouts.askToDelete(name); installMenus() } }
    @objc private static func pickScheme(_ item: NSMenuItem) {
        if let scheme = (item.representedObject as? String).flatMap(LyraScheme.init(rawValue:)) { GlassDesk.shared.scheme = scheme }
    }
    @objc private static func resizeCards(_ item: NSMenuItem) {
        if let size = (item.representedObject as? String).flatMap(CardSize.init(rawValue:)) { GlassDesk.shared.resizeAll(size) }
    }
    @objc private static func popOutCards(_ item: NSMenuItem) { GlassDesk.shared.floatAll() }
    @objc private static func putCardsBack(_ item: NSMenuItem) { GlassDesk.shared.dockAll() }
    @objc private static func replayAudio() {
        let desk = GlassDesk.shared!
        if desk.canReplay { desk.replay?.goBack() }
    }
    @objc private static func rewindBand() {
        let desk = GlassDesk.shared!
        if desk.canRewind { desk.band?.goBack() }
    }
    /// Named in the title bar, as the CW Console may be closed.
    @objc private static func nextMacroSet() {
        let desk = GlassDesk.shared!, cw = desk.keyer.cw
        desk.say(cw.useNextSet() ?? "CW macros: \(cw.setName)")
    }
    @objc private static func openGitHubPage() { NSWorkspace.shared.open(URL(string: "https://github.com/n9bc/lyra-glass-mac")!) }
    @objc private static func showHelp(_ item: NSMenuItem) { HelpWindow.show(topic: item.representedObject as? String) }
    @objc private static func showWhatsWrong() { WhatsWrongWindow.show() }
    @objc private static func tidyCards(_ item: NSMenuItem) { GlassDesk.shared.tidy() }
}

extension BandModel.Engine {
    @MainActor init(_ facade: LyraEngineFacade) {
        self.init(
            read: {
                let r = facade.bandReplay()
                // An antenna sweep tunes the radio step by step and puts it back, so it is left alone.
                let sweeping = NativePanels.shared.lp100aSweep.isRunning
                return BandReading(available: r.available && !sweeping, active: r.active, fromFile: r.fromFile, saving: r.saving, length: r.length, position: r.position,
                                   back: r.back, history: r.historySec, start: r.start, at: r.at, end: r.end, path: r.path)
            },
            files: { facade.bandFiles().map { BandFile(path: $0.path, hz: Int64($0.hz), mode: $0.mode, start: $0.start, seconds: $0.seconds) } },
            refresh: { facade.refreshBandFiles() },
            rewind: { facade.rewindBand($0) }, skip: { facade.skipBand($0) }, seek: { facade.seekBand($0) },
            open: { facade.openBandFile($0) }, live: { facade.stopBandReplay() }, save: { facade.saveBand($0) }, saveFromHere: { facade.saveBandFromHere() })
    }
}
