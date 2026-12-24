import AppKit
import SwiftUI

/// What a native tool panel's window needs: its title, sizes, the remembered-frame name and the
/// view. `visibility` hears each open and close.
struct PanelSpec {
    let title: String
    /// The window's remembered frame is saved under "LyraPanel.<id>".
    let id: String
    let defaultSize: NSSize
    let minSize: NSSize
    let makeView: @MainActor () -> AnyView
    var visibility: (@MainActor (Bool) -> Void)?
    /// A see-through window that follows the system's light or dark look, for the logger's cards.
    /// Off: the console's own dark window.
    var glass = false
}

/// Owns one native tool panel's window: made on first open, then shown or hidden. Styled like the
/// Settings window (dark, transparent title bar) and remembers its frame between opens and
/// launches.
@MainActor
final class PanelWindowController: NSObject, NSWindowDelegate {
    let spec: PanelSpec
    private(set) var window: NSWindow?
    /// Sees the window's key events before the focused control; true when it used one.
    var keyHandler: (@MainActor (NSEvent, NSWindow) -> Bool)?
    /// Runs after the panel opens or closes, however it closed.
    var onVisibilityChange: (@MainActor () -> Void)?

    init(spec: PanelSpec) {
        self.spec = spec
    }

    /// Kept here rather than read from the window: during the close button's `windowWillClose`
    /// the window still reports itself visible.
    private(set) var isOpen = false

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if !isOpen { changed(open: true) }
    }

    func close() {
        guard let window, isOpen else { return }
        window.orderOut(nil)
        changed(open: false)
    }

    /// Opens a closed panel, closes an open one; returns whether it is open now.
    @discardableResult func toggle() -> Bool {
        if isOpen { close() } else { show() }
        return isOpen
    }

    func windowWillClose(_ notification: Notification) {
        if isOpen { changed(open: false) }
    }

    private func changed(open: Bool) {
        isOpen = open
        spec.visibility?(open)
        onVisibilityChange?()
    }

    nonisolated static func autosaveName(_ id: String) -> String { "LyraPanel.\(id)" }

    /// A saved frame that no longer fits the screen goes back to the panel's own size, centred.
    nonisolated static func fitted(_ frame: NSRect, defaultSize: NSSize, screen: NSRect) -> NSRect {
        guard frame.width > screen.width || frame.height > screen.height || !screen.contains(frame) else { return frame }
        let size = NSSize(width: min(defaultSize.width, screen.width), height: min(defaultSize.height, screen.height))
        return NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func makeWindow() -> NSWindow {
        let window = ConsoleKeyWindow(
            contentRect: NSRect(origin: .zero, size: spec.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = spec.title
        window.titlebarAppearsTransparent = true
        if spec.glass {
            window.isOpaque = false
            window.backgroundColor = .clear
            if LoggerStyle.scheme != nil { window.appearance = NSAppearance(named: .darkAqua) }
        } else {
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(LyraDS.Palette.void)
        }
        window.isReleasedWhenClosed = false
        window.contentMinSize = spec.minSize
        window.tabbingMode = .disallowed
        window.delegate = self
        window.keyHandler = { [weak self, weak window] event in
            guard let self, let window else { return false }
            return self.keyHandler?(event, window) ?? false
        }
        let root = spec.makeView()
            .padding(.top, 22)   // under the transparent title bar
            .background {
                if spec.glass { LoggerBackdrop() } else { LyraDS.Palette.void }
            }
            .ignoresSafeArea()
        let hosting = NSHostingView(rootView: root)
        // The logger's glass panels scroll their own content: letting SwiftUI size the window to that content
        // opened windows taller or wider than the screen. Their size comes from the spec and the person alone.
        if spec.glass { hosting.sizingOptions = [] }
        window.contentView = hosting
        let name = Self.autosaveName(spec.id)
        if window.setFrameUsingName(name) {
            if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
                window.setFrame(Self.fitted(window.frame, defaultSize: spec.defaultSize, screen: screen), display: false)
            }
        } else {
            window.center()
        }
        window.setFrameAutosaveName(name)
        return window
    }
}
