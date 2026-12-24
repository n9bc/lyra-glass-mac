import AppKit
import SwiftUI

/// Transmit deck (122 pt): MOX, Tune/2-Tone/WF ID, dials, protection, meters and the mode strip.
///
/// MOX fill, glow, caption, header detail and meter liveness come only from `MOXPresentation`,
/// so nothing indicates transmission until the radio reports `.onAir`. Every control reads the
/// snapshot directly. The Drive, Tune power and Mic dials are settings (`.txLevels`) and the
/// Monitor dial and MON TX are audio, so those write to the engine. MOX, Tune and 2-Tone
/// (`.txKeying`) go through the engine's TxController, which keys only while the deck's TX switch
/// is on (on at every launch; turning it on again asks first); a release always goes through.
/// The protection toggles (`.transmit`) write their engine settings.
struct TransmitDeckView: View {
    let transmit: TransmitSnapshot
    /// The keyer strip's clips and macros.
    let keyer: KeyerStripModel
    /// MON TX state from the audio snapshot, the same value the receiver column shows.
    let monitorTx: Bool

    /// The open tool panels (`session.openTools`), for the keyer strip's panel chips.
    let openTools: [String]

    let capabilities: BackendCapabilities
    let send: (RadioCommand) -> Void

    init(transmit: TransmitSnapshot, keyer: KeyerStripModel, monitorTx: Bool, openTools: [String] = [],
         capabilities: BackendCapabilities, send: @escaping (RadioCommand) -> Void = { _ in }) {
        self.transmit = transmit
        self.keyer = keyer
        self.monitorTx = monitorTx
        self.openTools = openTools
        self.capabilities = capabilities
        self.send = send
    }

    /// The WF ID chip's tooltip. Armed, it sends the callsign as a waterfall picture now and then
    /// every Settings › TX interval (USB or LSB, ham bands only).
    nonisolated static func wfIdHelp(armed: Bool, inert: Bool) -> String {
        if inert { return inertHelp }
        return armed ? "Waterfall ID armed: click to stop"
                     : "Waterfall ID: send your callsign as a picture on the waterfall (USB/LSB, ham bands)"
    }

    /// The tooltip every keying control carries while console TX is off.
    nonisolated static let inertHelp = "Console TX is off: a press is logged, nothing keys. Turn on TX OFF to key."

    private var txStatus: CapabilityStatus { capabilities.control(.transmit) }
    private var keyStatus: CapabilityStatus { capabilities.control(.txKeying) }
    private var levelStatus: CapabilityStatus { capabilities.control(.txLevels) }
    /// Console TX off: presses are logged by the engine, nothing keys.
    private var inert: Bool { !transmit.txLive }
    private var protection: TransmitProtectionState { TransmitProtectionState(transmit) }
    private var mox: MOXPresentation { MOXPresentation(state: transmit.state) }

    var body: some View {
        // Narrow windows put the protection grid into a menu.
        ViewThatFits(in: .horizontal) {
            deck(protectionMenu: false)
            deck(protectionMenu: true)
        }
        .padding(.horizontal, 14)
        .frame(height: ConsoleLayout.txDeckHeight)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LyraDS.Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(LyraDS.Palette.panelBorder, lineWidth: 1))
    }

    /// One fallback level. Internal so tests can measure the narrowest level's ideal width.
    func deck(protectionMenu: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(spacing: 4) {
                MOXButton(presentation: mox, status: keyStatus, inert: inert) { send(.transmitPress(.mox)) }
                TxLiveSwitch(live: transmit.txLive, status: keyStatus) {
                    if transmit.txLive { send(.setConsoleTxLive(false)) }
                    else if TxLiveSwitch.confirmTurnOn() { send(.setConsoleTxLive(true)) }
                }
            }
            VStack(spacing: 5) {
                ConsoleChip(title: "Tune", help: inert ? Self.inertHelp : "Tune carrier", fullWidth: true,
                            status: keyStatus) { send(.transmitPress(.tune)) }
                ConsoleChip(title: "2-Tone", help: inert ? Self.inertHelp : "Two-tone test", fullWidth: true,
                            status: keyStatus) { send(.transmitPress(.twoTone)) }
                ConsoleChip(title: "WF ID", help: Self.wfIdHelp(armed: transmit.wfIdArmed, inert: inert),
                            kind: transmit.wfIdArmed ? .armed : .plain, fullWidth: true,
                            status: keyStatus) { send(.setWaterfallIdArmed(!transmit.wfIdArmed)) }
            }
            .frame(width: 78)
            divider
            HStack(spacing: 10) {
                ConsoleThrottledDial("Drive", value: Double(transmit.drivePct), in: 0...100, step: 1,
                                     unit: "%", defaultValue: 100) { send(.setDrive(Int($0.rounded()))) }
                    .consoleAvailability(levelStatus, help: "Drive level (sets power; does not key)")
                    .fixedSize()
                ConsoleThrottledDial("Tune pwr", value: Double(transmit.tunePct), in: 0...100, step: 1,
                                     unit: "%", defaultValue: 50) { send(.setTunePower(Int($0.rounded()))) }
                    .consoleAvailability(levelStatus, help: "Tune power (used in tune-slider mode; does not key)")
                    .fixedSize()
                ConsoleThrottledDial("Mic", value: transmit.micGainDb, in: -40...10, step: 1,
                                     accent: LyraDS.Palette.magenta, defaultValue: 0,
                                     format: ConsoleFormat.signedDb) { send(.setMicGain($0)) }
                    .consoleAvailability(levelStatus, help: "Microphone gain")
                    .fixedSize()
                ConsoleThrottledDial("Monitor", value: transmit.monitorLevel, in: 0...1, step: 0.01,
                                     accent: LyraDS.Palette.purple, defaultValue: 0.4,
                                     format: { String(format: "%.2f", $0) }) { send(.setMonitorLevel($0)) }
                    .consoleAvailability(capabilities.control(.audio), help: "Transmit monitor level, heard only while keyed")
                    .fixedSize()
            }
            divider
            if protectionMenu {
                TransmitProtectionMenu(state: protection, monitorTx: monitorTx, feedback: transmit.psFeedback,
                                       status: txStatus, monitorStatus: capabilities.control(.audio),
                                       toggleMonitor: { send(.setMonitor(!monitorTx)) },
                                       setProtection: { send(.setTxProtection($0, $1)) })
            } else {
                TransmitProtectionGrid(state: protection, monitorTx: monitorTx, feedback: transmit.psFeedback,
                                       status: txStatus, monitorStatus: capabilities.control(.audio),
                                       toggleMonitor: { send(.setMonitor(!monitorTx)) },
                                       setProtection: { send(.setTxProtection($0, $1)) })
            }
            divider
            TransmitMeters(transmit: transmit, live: mox.metersLive, detail: mox.headerDetail)
            divider
            KeyerStrip(model: keyer, compact: protectionMenu, status: txStatus,
                       sample: capabilities.status(.keyer) == .mocked, openPanels: openTools,
                       panelStatus: { TopBarView.toolStatus($0, base: capabilities.control(.tools),
                                                            txLive: transmit.txLive) },
                       togglePanel: { send(.toggleTool($0)) })
        }
    }

    private var divider: some View {
        Rectangle().fill(LyraDS.Palette.panelBorder).frame(width: 1).padding(.vertical, 4)
    }
}

/// 92 x 92 MOX key. Lit (filled, glowing) only when the presentation says so.
/// Gated on `.txKeying`. While console TX is off, `inert` swaps the tooltip for that reason (the
/// engine then only logs the press).
struct MOXButton: View {
    let presentation: MOXPresentation
    let status: CapabilityStatus
    var inert: Bool = false
    var action: () -> Void = {}

    nonisolated static let normalHelp = "Transmit (Space) \u{2014} keys only after the radio confirms"

    /// The key's one tooltip: the unavailability reason while disabled, the TX INERT reason while
    /// inert, else how to key.
    nonisolated static func help(_ status: CapabilityStatus, inert: Bool = false) -> String {
        ConsoleAvailability.help(status, normal: inert ? TransmitDeckView.inertHelp : normalHelp)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button(action: action) {
            VStack(spacing: 2) {
                Text(presentation.label)
                    .font(.system(size: 22, weight: .semibold)).tracking(1.32)
                Text(presentation.caption ?? "Space")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(presentation.isLit ? LyraDS.Palette.txText : LyraDS.Palette.moxHint)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(presentation.isLit ? LyraDS.Palette.txText : LyraDS.Palette.pink)
            .padding(.horizontal, 4)
            .frame(width: 92, height: 92)
            .background(shape.fill(presentation.isLit ? LyraDS.Palette.txFill : LyraDS.Palette.moxIdleFill))
            .overlay(shape.strokeBorder(LyraDS.Palette.pink, lineWidth: 2))
            .shadow(color: presentation.isLit ? LyraDS.Palette.pink.opacity(0.45) : .clear, radius: 12)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(presentation.label)
        .accessibilityValue(presentation.headerDetail)
        .disabled(ConsoleAvailability.isDisabled(status))
        .help(Self.help(status, inert: inert))
    }
}

/// The console's TX enable switch under the MOX key: yellow TX OFF (presses only log) or red
/// TX LIVE (MOX, TUN and 2-Tone key the radio). Turning it on asks first; off is immediate.
struct TxLiveSwitch: View {
    let live: Bool
    let status: CapabilityStatus
    let action: () -> Void

    /// Asks before console TX goes live. An AppKit alert, not `.confirmationDialog`: SwiftUI
    /// presentations did not appear in the hybrid app (likely the Qt-owned run loop, or the
    /// `ViewThatFits` wrapper), while `NSAlert.runModal` runs its own modal loop.
    @MainActor static func confirmTurnOn() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Turn console transmit on?"
        alert.informativeText = "MOX, TUN and 2-Tone will key the radio. Use a dummy load or a matched antenna."
        alert.addButton(withTitle: "Turn TX on")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    nonisolated static func help(live: Bool) -> String {
        live ? "Console TX is on: MOX, TUN and 2-Tone key the radio. Click to turn it off."
             : TransmitDeckView.inertHelp
    }

    var body: some View {
        Button(action: action) {
            Text(live ? "TX LIVE" : "TX OFF")
                .font(.system(size: 10, weight: .bold)).tracking(0.8)
                .foregroundStyle(live ? LyraDS.Palette.txText : LyraDS.Palette.yellow)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Capsule().fill(live ? LyraDS.Palette.txFill : Color.clear))
                .overlay(Capsule().strokeBorder(live ? LyraDS.Palette.pink : LyraDS.Palette.yellow, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(live ? "Console transmit on" : "Console transmit off")
        .disabled(ConsoleAvailability.isDisabled(status))
        .help(ConsoleAvailability.help(status, normal: Self.help(live: live)))
    }
}

/// A rotary dial over an engine value with the slider rows' write throttle: at most one write per
/// 33 ms while it turns, the final value always sent, and the engine's value shown again after.
struct ConsoleThrottledDial: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let unit: String
    let accent: Color
    let defaultValue: Double?
    let format: (Double) -> String
    let send: (Double) -> Void

    @State private var state = ThrottledSliderState()

    init(_ label: String, value: Double, in range: ClosedRange<Double>, step: Double? = nil,
         unit: String = "", accent: Color = LyraDS.Palette.cyan, defaultValue: Double? = nil,
         format: @escaping (Double) -> String = { String(format: "%.0f", $0) },
         send: @escaping (Double) -> Void) {
        self.label = label; self.value = value; self.range = range; self.step = step
        self.unit = unit; self.accent = accent; self.defaultValue = defaultValue
        self.format = format; self.send = send
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        LyraRotaryDial(label, value: Binding(
            get: { state.shown(engine: value) },
            set: { new in
                let r = state.set(new, now: Self.now)
                if let out = r.send { send(out) }
                if let generation = r.trailing {
                    Task { @MainActor in
                        try? await Task.sleep(for: ThrottledSliderState.trailingDelay)
                        if let out = state.trailingFlush(generation: generation, now: Self.now) { send(out) }
                    }
                }
            }), in: range, step: step, unit: unit, accent: accent, defaultValue: defaultValue, format: format)
    }
}

#Preview("TX idle") { txDeckPreview(.idle) }
#Preview("TX requested") { txDeckPreview(.requested) }
#Preview("TX on air") { txDeckPreview(.onAir) }
#Preview("TX releasing") { txDeckPreview(.releasing) }
#Preview("TX blocked") { txDeckPreview(.blocked("TX inhibit")) }
#Preview("TX 1264 wide") { txDeckPreview(.idle, width: 1264) }

@MainActor private func txDeckPreview(_ state: TransmitState, width: CGFloat = 1584) -> some View {
    var s = RadioSnapshot.sample
    s.transmit.state = state
    if state == .onAir { s.transmit.fwdPowerW = 62; s.transmit.swr = 1.3; s.transmit.alcDb = -8; s.transmit.micLevelDb = -14 }
    return TransmitDeckView(transmit: s.transmit, keyer: .sample(), monitorTx: s.audio.monitorTx,
                            capabilities: .allMocked)
        .frame(width: width)
        .padding(8)
        .background(LyraDS.Palette.void)
}
