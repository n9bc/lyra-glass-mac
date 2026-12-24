// Lyra Glass: what the operator must see whatever cards are open. The receiver overload light in the title bar, and
// the warning, with Stop, while an AI agent has the radio transmitting. What they say is decided in
// Observatory/Console/SafetyDisplay.swift, where it is tested.
import AppKit
import SwiftUI

/// Beside Connect in the title bar while the receiver is overloaded; otherwise nothing.
struct OverloadLamp: View {
    let light: OverloadLight?
    /// The light alone, where the title bar has no room for words.
    var short = false

    static let red = Color(red: 0.84, green: 0.1, blue: 0.13)
    static let amber = Color(red: 1, green: 0.7, blue: 0.15)

    var body: some View {
        if let light {
            HStack(spacing: 4) {
                Circle().fill(light.tone == .sustained ? Self.red : Self.amber).frame(width: 8, height: 8)
                    .overlay { Circle().strokeBorder(.white.opacity(0.5), lineWidth: 0.5) }
                if !short { Text(light.text).font(glassFont(11)).foregroundStyle(.white).lineLimit(1) }
            }
            .fixedSize().contentShape(.rect)
            .help(light.help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(light.label).accessibilityHint(light.help)
        }
    }
}

/// Follows the receiver's overload readings into the title bar's light.
struct OverloadWatch: ViewModifier {
    @Environment(GlassDesk.self) private var desk
    @Binding var hold: OverloadHold

    func body(content: Content) -> some View {
        content
            .onChange(of: desk.backend.snapshot.frontEnd, initial: true) { look() }
            .task(id: hold.until) {
                while let until = hold.until, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(max(until - ProcessInfo.processInfo.systemUptime, 0.02)))
                    if !Task.isCancelled { look() }
                }
            }
    }

    private func look() {
        let radio = desk.backend.snapshot
        var next = hold
        next.update(radio.frontEnd, p2: radio.connection.protocolVersion == 2, at: ProcessInfo.processInfo.systemUptime)
        if next != hold { hold = next }
    }
}

/// Watches the engine's guard for an AI agent's key-down, and shows the warning for as long as there is one.
///
/// The warning is always a small window of its own, over the top of the Lyra window. Drawn inside that window it would
/// go away with it when it is minimised or hidden, and a popped-out card or another program could cover it. This one
/// stays above both, and moves to the top of the screen while the Lyra window can't be seen.
@MainActor
final class AgentTxAlarm {
    private let backend: any RadioBackend
    private weak var hub: NSWindow?
    private var warning = AgentTxWarning()
    private var panel: WarningPanel?
    private var host: FirstClickView?
    /// The warning's size as last laid out.
    private var size = CGSize.zero
    /// Runs only while the warning is up: its time runs out, and it follows the Lyra window.
    private var follow: Timer?

    init(backend: any RadioBackend, hub: NSWindow) {
        self.backend = backend
        self.hub = hub
        // Every change as it happens, so that no key-down is too short to be seen.
        (backend as? LiveRadioBackend)?.onMcpChanged = { [weak self] in self?.look($0) }
        // And a slow look besides, in case a change is ever missed.
        timer(every: 1, tolerance: 0.3)
        look()
    }

    /// In the common modes, not a task: tasks wait while a menu or a dialog opened from one is up.
    @discardableResult private func timer(every seconds: TimeInterval, tolerance: TimeInterval) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func look(_ reading: McpSnapshot? = nil) {
        let was = warning
        warning.update(reading ?? backend.snapshot.mcp, at: ProcessInfo.processInfo.systemUptime)
        if warning != was { show(after: was.phase) } else if warning.phase != .hidden { place() }
    }

    private func show(after was: AgentTxWarning.Phase) {
        guard warning.phase != .hidden else { return hide() }
        let panel = self.panel ?? makePanel()
        if let host {
            host.rootView = AgentTxWarningView(warning: warning, press: { [weak self] in self?.press($0) }, close: { [weak self] in
                self?.warning.close()
                self?.hide()
            })
            size = host.fittingSize
        }
        place()
        if follow == nil { follow = timer(every: 0.1, tolerance: 0) }
        guard warning.phase != was else { return }
        panel.orderFrontRegardless()
        // Not for each word an agent sends, only as the warning appears and as agents are stopped.
        if warning.phase == .stopped || (warning.phase == .keyed && was != .ended) {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: "\(warning.title). \(warning.detail)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    private func hide() {
        follow?.invalidate()
        follow = nil
        panel?.orderOut(nil)
    }

    /// Goes through the engine's guard, whatever the rest of the radio is doing. Its Stop only ever unkeys.
    private func press(_ action: McpBadgeModel.Action) {
        guard action == .stop || (warning.action == action && warning.canPress) else { return }
        backend.send(action.command)
        look()
    }

    /// How far the View button reaches in from the window's right edge.
    private static let viewButton: CGFloat = 110

    /// Over the top of the Lyra window, or of the screen in use while that window can't be seen.
    private func place() {
        guard let panel else { return }
        let seen = hub.flatMap { $0.isVisible && !$0.isMiniaturized && $0.isOnActiveSpace && !NSApp.isHidden ? $0 : nil }
        guard let screen = (seen?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let over = seen?.frame ?? screen
        let top = seen == nil ? over.maxY - 8 : over.maxY - 36
        var frame = CGRect(x: over.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
        // The View menu opens down and to the right from its button, at the window's right end.
        if seen != nil { frame.origin.x = min(frame.minX, over.maxX - Self.viewButton - size.width) }
        frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - size.width)).rounded()
        frame.origin.y = max(screen.minY, min(frame.minY, screen.maxY - size.height)).rounded()
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel() -> WarningPanel {
        let panel = WarningPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "AI agent transmit warning"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        // Above popped-out cards, pinned ones too, above an open menu, and above dialogs, during which its button must still work.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.worksWhenModal = true
        // A panel is put away with its program unless told otherwise, and a hidden program's windows with it.
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // So that a click here leaves the keyboard with the Lyra window.
        panel.becomesKeyOnlyIfNeeded = true
        // VoiceOver passes over a borderless window that doesn't say what it is.
        panel.setAccessibilitySubrole(.systemDialog)
        let host = FirstClickView(rootView: AgentTxWarningView(warning: warning, press: { _ in }, close: {}))
        panel.contentView = host
        self.panel = panel
        self.host = host
        return panel
    }
}

private final class WarningPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Stop works on the first click, whichever program is in front.
private final class FirstClickView: NSHostingView<AgentTxWarningView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct AgentTxWarningView: View {
    let warning: AgentTxWarning
    let press: (McpBadgeModel.Action) -> Void
    let close: () -> Void

    var body: some View {
        let stopped = warning.phase == .stopped
        let shell = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: stopped ? "hand.raised.fill" : "antenna.radiowaves.left.and.right")
                .font(.system(size: 17, weight: .bold)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(warning.title).font(glassFont(14)).lineLimit(1)
                Text(warning.detail).font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .opacity(0.9).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let action = warning.action {
                Button { press(action) } label: {
                    Text(action.title).font(glassFont(13)).fixedSize()
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .foregroundStyle(stopped ? .white : OverloadLamp.red)
                        .background(stopped ? AnyShapeStyle(.white.opacity(0.16)) : AnyShapeStyle(.white), in: .rect(cornerRadius: 9))
                        .contentShape(.rect(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .disabled(!warning.canPress).opacity(warning.canPress ? 1 : 0.45)
                .help(warning.help)
                .accessibilityLabel(action == .stop ? "Stop the AI agent transmitting" : "Let AI agents transmit again")
                // A press that began on Stop never ends as one on Re-arm.
                .id(action)
            }
            if stopped {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18)
                        .background(.white.opacity(0.14), in: .circle).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help("Close. Agents stay stopped; Settings, Control by AI Agents, re-arms them too")
                .accessibilityLabel("Close. Agents stay stopped")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(width: 360)
        .background(stopped ? Color(white: 0.13) : OverloadLamp.red, in: shell)
        .overlay { shell.strokeBorder(.white.opacity(0.35), lineWidth: 1) }
        .environment(\.colorScheme, .dark)
    }
}
