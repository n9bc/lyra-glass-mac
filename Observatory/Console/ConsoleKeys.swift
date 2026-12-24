import SwiftUI
import AppKit

/// The arrow keys the console tunes with.
enum ConsoleKey: Equatable {
    case left, right, up, down

    init?(keyCode: UInt16) {
        switch keyCode {
        case 123: self = .left
        case 124: self = .right
        case 125: self = .down
        case 126: self = .up
        default: return nil
        }
    }
}

/// What the console does with one Space key event.
struct SpaceKeyAction: Equatable {
    /// Swallow the event so a focused control never reacts to the space.
    var consume: Bool
    /// The PTT press to send (TxController keys only while console TX is live; up always unkeys).
    var press: TransmitPress?
    /// Whether the paired release and auto-repeats must be swallowed too.
    var latch: Bool
}

/// Maps a key press to a radio command (spec §5.6): arrows tune the focused receiver.
enum ConsoleKeyMap {
    /// Modifiers that make an arrow press someone else's shortcut. `.function`, `.numericPad`
    /// and `.capsLock` are ignored: macOS sets the first two on every arrow key.
    nonisolated static let blockingModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    nonisolated static func command(for key: ConsoleKey, modifiers: NSEvent.ModifierFlags,
                                    snapshot: RadioSnapshot, textInputActive: Bool) -> RadioCommand? {
        guard !textInputActive, !snapshot.session.vfoLocked,
              modifiers.intersection(blockingModifiers).isEmpty else { return nil }
        let delta: Int64
        switch key {
        case .left: delta = -1_000
        case .right: delta = 1_000
        case .down: delta = -10
        case .up: delta = 10
        }
        return .tune(snapshot.session.focused, deltaHz: delta)
    }

    /// F1…F12 by key code.
    nonisolated static let functionKeyCodes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    /// 1…12 for a function key that fires the keyer; nil with a modifier held or while typing.
    nonisolated static func functionKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                                        textInputActive: Bool) -> Int? {
        guard !textInputActive, modifiers.intersection(blockingModifiers).isEmpty else { return nil }
        return functionKeyCodes.firstIndex(of: keyCode).map { $0 + 1 }
    }

    /// Modifiers that leave a Space press to someone else (Spotlight, input sources, shortcuts).
    nonisolated static let spaceBlockingModifiers: NSEvent.ModifierFlags = [.command, .option, .control]

    /// Space-bar PTT, momentary: hold to transmit, let go to stop. The first press sends PTT down
    /// (which un-keys instead when already keyed); auto-repeats are swallowed; the release sends
    /// PTT up, which always unkeys. Keying on is not allowed while typing into a field, un-keying
    /// always is. `latched` is whether the press of this hold was acted on.
    nonisolated static func space(isDown: Bool, isRepeat: Bool, latched: Bool,
                                  modifiers: NSEvent.ModifierFlags, transmit: TransmitSnapshot,
                                  textInputActive: Bool) -> SpaceKeyAction {
        let pass = SpaceKeyAction(consume: false, press: nil, latch: false)
        if !isDown { return SpaceKeyAction(consume: latched, press: latched ? .pttUp : nil, latch: false) }
        if isRepeat { return SpaceKeyAction(consume: latched, press: nil, latch: latched) }
        guard transmit.spaceBarPtt, modifiers.intersection(spaceBlockingModifiers).isEmpty else { return pass }
        let keyed: Bool
        switch transmit.state {
        case .requested, .onAir: keyed = true
        case .idle, .releasing, .blocked: keyed = false
        }
        if !keyed && textInputActive { return pass }
        return SpaceKeyAction(consume: true, press: .pttDown, latch: true)
    }
}

/// The console's window in the hybrid app (made by ObservatoryWindow.mm). Key events reach
/// `keyHandler` before the focused control: local event monitors never fire under the Qt
/// event loop, but every event still goes through `sendEvent`.
@objc(LyraConsoleWindow) public final class ConsoleKeyWindow: NSWindow {
    /// Returns true when it consumed the event.
    var keyHandler: ((NSEvent) -> Bool)?

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown || event.type == .keyUp, let keyHandler, keyHandler(event) { return }
        super.sendEvent(event)
    }
}

/// Routes arrow keys, Space and F1…F12 (the keyer strip) through `ConsoleKeyMap` while its view is
/// in a window: through `ConsoleKeyWindow.keyHandler` in the hybrid app, else a local key monitor.
/// Consumes an event only when the map says so.
struct ConsoleKeyMonitor: NSViewRepresentable {
    let snapshot: () -> RadioSnapshot
    let send: (RadioCommand) -> Void
    let keyer: KeyerStripModel
    /// A plain letter pressed while nothing is being typed. Returns true when it was used.
    let letter: ((String) -> Bool)?

    init(snapshot: @escaping () -> RadioSnapshot, send: @escaping (RadioCommand) -> Void,
         keyer: KeyerStripModel, letter: ((String) -> Bool)? = nil) {
        self.snapshot = snapshot
        self.send = send
        self.keyer = keyer
        self.letter = letter
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.snapshot = snapshot
        view.send = send
        view.keyer = keyer
        view.letter = letter
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.snapshot = snapshot
        view.send = send
        view.keyer = keyer
        view.letter = letter
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        MainActor.assumeIsolated { view.removeMonitor() }
    }

    final class MonitorView: NSView {
        var snapshot: (() -> RadioSnapshot)?
        var send: ((RadioCommand) -> Void)?
        var keyer: KeyerStripModel?
        var letter: ((String) -> Bool)?
        private var token: Any?
        private weak var keyWindow: ConsoleKeyWindow?
        /// A Space press was acted on: swallow its repeats and release.
        private var spaceLatched = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard let window else { return }
            if let w = window as? ConsoleKeyWindow {
                keyWindow = w
                w.keyHandler = { [weak self] event in self?.handle(event) ?? false }
                return
            }
            token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                guard let self else { return event }
                let consumed = MainActor.assumeIsolated { self.handle(event) }
                return consumed ? nil : event
            }
        }

        func removeMonitor() {
            if let token { NSEvent.removeMonitor(token) }
            token = nil
            keyWindow?.keyHandler = nil
            keyWindow = nil
        }

        /// True when the event became a command and must not reach the responder chain.
        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, let snapshot, let send else { return false }
            // A list with the keyboard keeps its arrow keys, and Space in it never transmits.
            let textActive = window.firstResponder is NSText || window.firstResponder is NSTableView
            if event.keyCode == 49 {   // Space
                let action = ConsoleKeyMap.space(isDown: event.type == .keyDown, isRepeat: event.isARepeat,
                                                 latched: spaceLatched, modifiers: event.modifierFlags,
                                                 transmit: snapshot().transmit, textInputActive: textActive)
                spaceLatched = action.latch
                if let press = action.press { send(.transmitPress(press)) }
                return action.consume
            }
            if let keyer, keyer.handleKey(event, in: window) { return true }
            if let letter, event.type == .keyDown, !event.isARepeat, !textActive,
               event.modifierFlags.isDisjoint(with: ConsoleKeyMap.blockingModifiers),
               let typed = event.charactersIgnoringModifiers?.lowercased(), letter(typed) { return true }
            guard event.type == .keyDown, let key = ConsoleKey(keyCode: event.keyCode) else { return false }
            guard let command = ConsoleKeyMap.command(for: key, modifiers: event.modifierFlags,
                                                      snapshot: snapshot(), textInputActive: textActive)
            else { return false }
            send(command)
            return true
        }
    }
}
