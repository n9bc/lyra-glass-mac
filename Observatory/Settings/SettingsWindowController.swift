import AppKit
import SwiftUI

/// Owns the one native Settings window: created on first open, then raised again. Remembers its
/// frame and page between opens.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let store: SettingsStore
    private let navigation: SettingsNavigation
    private var window: NSWindow?
    private var keyObserver: NSObjectProtocol?

    static let frameAutosaveName = "LyraNativeSettingsWindow"
    // No wider than the page and its sidebar need.
    static var defaultSize: NSSize { NSSize(width: SettingsCatalog.isOne ? 1000 : 1180, height: 780) }
    static var minSize: NSSize { NSSize(width: SettingsCatalog.isOne ? 960 : 1060, height: 520) }
    static var maxWidth: CGFloat { SettingsCatalog.isOne ? 1000 : 1280 }
    /// Pages made elsewhere, by id. Set before the window is first shown.
    var otherPages: (@MainActor (String) -> AnyView?)?

    /// `frame`, no wider than a page needs and wholly inside `screen`.
    nonisolated static func fitted(_ frame: NSRect, in screen: NSRect, maxWidth: CGFloat) -> NSRect {
        var f = frame
        let width = min(f.width, maxWidth, screen.width), height = min(f.height, screen.height)
        f.origin.y += f.height - height   // the title bar stays where it was
        f.size = NSSize(width: width, height: height)
        f.origin.x = min(max(f.minX, screen.minX), screen.maxX - width)
        f.origin.y = min(max(f.minY, screen.minY), screen.maxY - height)
        return f
    }

    init(backend: any SettingsBackend) {
        store = SettingsStore(backend: backend)
        navigation = SettingsNavigation()
    }

    /// Shows the window, on the page `pageID` names when given.
    func show(pageID: String? = nil) {
        if let pageID, let page = SettingsCatalog.category(id: pageID) {
            navigation.selectedID = page.id
        }
        let window = self.window ?? makeWindow()
        self.window = window
        if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
            window.setFrame(Self.fitted(window.frame, in: screen, maxWidth: Self.maxWidth), display: false)
        }
        store.refreshAll()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Settings"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(LyraDS.Palette.void)
        window.isReleasedWhenClosed = false
        window.contentMinSize = Self.minSize
        window.contentMaxSize = NSSize(width: Self.maxWidth, height: .greatestFiniteMagnitude)
        window.delegate = self
        let root = SettingsWindowView(store: store, navigation: navigation, otherPages: otherPages)
            .padding(.top, 28)   // under the transparent title bar
            .background(LyraDS.Palette.void)
            .ignoresSafeArea()
        window.contentView = NSHostingView(rootView: root)
        if !window.setFrameUsingName(Self.frameAutosaveName) { window.center() }
        window.setFrameAutosaveName(Self.frameAutosaveName)
        // Coming back to the window re-reads every value, in case the classic dialog or a
        // restart-to-apply key changed something no Prefs signal reports.
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.refreshAll() }
        }
        return window
    }
}
