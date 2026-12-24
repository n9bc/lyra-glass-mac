import Foundation

/// Lyra Glass's corrections and rules for its tuning controls. Lyra Mac Edition does not use them.
///
/// With CTUN on, the radio listens RIT away from the dial, but the snapshot's marker, passband and zero beat
/// leave RIT out (without CTUN it is in the display's centre). A click then put the marker RIT away from where
/// it was aimed. These put RIT back.
extension RadioSnapshot {
    /// How far RIT moves what is heard from where a held spectrum's marker is reported.
    nonisolated var heldRitHz: Int64 {
        session.ctunEnabled && main.ritEnabled ? Int64(main.ritOffsetHz) : 0
    }
}

extension DisplaySnapshot {
    /// The marker, passband and zero beat where the main receiver listens.
    nonisolated func movedByRit(_ hz: Int64) -> DisplaySnapshot {
        guard hz != 0 else { return self }
        var d = self
        d.mainCarrierHz += hz
        d.mainPassband = (d.mainPassband.lowerBound + hz)...(d.mainPassband.upperBound + hz)
        d.mainZeroBeatHz += hz
        return d
    }
}

extension RadioCommand {
    /// A passband edge dragged on a display drawn by `movedByRit`, as the planner measures it.
    nonisolated func withoutRit(_ hz: Int64) -> RadioCommand {
        guard case .dragPassbandEdge(let edge, let offset) = self else { return self }
        return .dragPassbandEdge(edge, offsetHz: offset - Double(hz))
    }
}

/// The RX/TX width lock. The engine copies the receive width to the transmit one as the lock goes on, and each to the
/// other as it changes, but keeps the widths of each kind of mode apart, so after a mode change they can differ.
extension RadioSnapshot {
    /// The narrowest these controls make a transmit filter. The engine ignores one narrower than its low cut (up to
    /// 500 Hz) and goes on using the last.
    nonisolated static let leastTxWidthHz = 1000

    /// The lock is on and does what it says.
    nonisolated var widthsLocked: Bool {
        // While the band replays, the main receiver shown is the replay's.
        filter.bwLocked && filter.txBandwidthHz == session.live?.mainFilterHz ?? main.filterHz
    }

    /// What a press on the lock sends. Pressed on with the widths apart, it matches them again.
    nonisolated var widthLockPress: [RadioCommand] {
        if widthsLocked { return [.setBandwidthLock(false)] }
        let raise: [RadioCommand] = widthIsTransmitted && main.filterHz < Self.leastTxWidthHz
            ? [.setFilter(.main, hz: Self.leastTxWidthHz)] : []
        return raise + (filter.bwLocked ? [.setBandwidthLock(false)] : []) + [.setBandwidthLock(true)]
    }

    /// A passband edge dragged with the lock on sets the transmit width too, so it stops at the least one.
    /// Takes offsets as the planner does (see `withoutRit`).
    nonisolated func keepingTxWide(_ command: RadioCommand) -> RadioCommand {
        guard case .dragPassbandEdge(let edge, let offset) = command, offset.isFinite,
              filter.bwLocked, session.live == nil, widthIsTransmitted else { return command }
        // On a sideband the inner edge is the low cut, not the width.
        switch main.mode {
        case .usb, .digu: if edge == .low { return command }
        case .lsb, .digl: if edge == .high { return command }
        default: break
        }
        let centre = (display.spanLowHz + display.spanHighHz) / 2
        let dial = session.ctunEnabled ? Double(main.frequencyHz - centre) : 0
        return SpectrumGestureModel.bandwidthForEdge(offset - dial, mode: main.mode.rawValue) < Self.leastTxWidthHz
            ? .setFilter(.main, hz: Self.leastTxWidthHz) : command
    }

    /// On CW and FM something else sets how wide the signal is.
    private nonisolated var widthIsTransmitted: Bool { main.mode != .cwu && main.mode != .cwl && main.mode != .fm }
}

/// The receive filter widths offered in a mode,and how a drag on the filter's picture sets one.
struct FilterScale: Equatable, Sendable {
    let widths: [Int]
    /// The width that fills the picture.
    let widest: Int
    /// Widths go in steps of this.
    let step: Int

    nonisolated static let voice = [2700, 3000, 3600, 4000]

    nonisolated init(mode: RadioMode) {
        switch mode {
        case .cwu, .cwl: widths = [100, 250, 500, 750, 1000]
        case .am, .sam, .dsb, .fm: widths = [4000, 6000, 8000, 10000, 12000]
        default: widths = Self.voice
        }
        widest = widths == Self.voice ? 4000 : widths[widths.count - 1] * 5 / 4
        step = mode == .cwu || mode == .cwl ? 10 : 50
    }

    /// The width after pulling a side `out` points outward on a picture `span` points wide. Both sides move.
    nonisolated func width(from start: Int, out: Double, span: Double, least: Int) -> Int {
        guard span > 0 else { return start }
        let new = start + Int(2 * out / span * Double(widest))
        return min(max(new / step * step, least), widest)
    }

    /// "500", "2.7k".
    nonisolated static func label(_ hz: Int) -> String {
        hz >= 1000 ? String(format: "%.1fk", Double(hz) / 1000) : "\(hz)"
    }
}
