import Foundation

/// Listening on a repeater's output and transmitting on its input. The engine does it as a split: VFO B is the
/// input, and `rptActive` marks why the split is on, so that leaving the band ends it.
struct RepeaterSnapshot: Equatable, Sendable {
    /// The band the dial is in, or "" where a repeater can't be worked (not FM, or no amateur or transverter band).
    var band = ""
    var on = false
    /// How far the input is from the output; below zero is under it.
    var shiftHz = 0
    /// Where the radio transmits now, XIT included, whatever set it.
    var txHz: Int64 = 0
    /// The dial and the band's edges, for what a shift would do.
    var dialHz: Int64 = 0
    var edges: ClosedRange<Int64> = 0...0
    /// XIT, zero while it is off.
    var xitHz = 0
    /// `txHz` is in no band the radio may use there: for a repeater the band heard, else any.
    var txOutside = false
    /// The frequency shown is in no band either.
    var heardOutside = false
    /// Why the shift ended by itself or took XIT with it, until the operator picks another, changes bands, or enters
    /// or leaves FM.
    var note: String?

    var offered: Bool { !band.isEmpty }
    /// Transmitting in no band, and not already there on the frequency shown, which is then plain to see. With a split
    /// the frequency shown says nothing about it.
    func warnsOutside(split: Bool) -> Bool { txOutside && (on || split || !heardOutside) }
    /// Whether the input of a repeater heard here would still be in the band, with XIT and without it, so that
    /// switching XIT off never moves it out.
    nonisolated func allows(shiftHz: Int) -> Bool {
        let input = dialHz + Int64(shiftHz)
        return !band.isEmpty && edges.contains(input) && edges.contains(input + Int64(xitHz))
    }
}

enum Repeater {
    /// The offsets Lyra always listed.
    nonisolated static let offsets = [100_000, 500_000, 600_000, 1_000_000, 5_000_000, 7_600_000]

    /// The usual offset where the dial is; repeaters nearly always listen below the frequency they transmit on.
    nonisolated static func usualHz(at hz: Int64) -> Int {
        switch hz {
        case 50_000_000...54_000_000: 1_000_000
        case 144_000_000...148_000_000: 600_000
        case 420_000_000...450_000_000: 7_600_000
        default: 100_000
        }
    }

    /// The amateur band, or a transverter's, that holds the dial. Never 11 m, where Lyra only listens.
    nonisolated static func band(_ hz: Int64, _ e: EngineState) -> (name: String, edges: ClosedRange<Int64>)? {
        if let t = e.transverters.first(where: { $0.lowHz <= hz && hz <= $0.highHz }) { return (t.name, t.lowHz...t.highHz) }
        return e.bands.first { !$0.name.hasPrefix("cb_") && $0.lowHz <= hz && hz <= $0.highHz && $0.lowHz <= $0.highHz }
            .map { (LiveSnapshotMapper.bandLabel($0.name), Int64($0.lowHz)...Int64($0.highHz)) }
    }

    nonisolated static func snapshot(_ e: EngineState) -> RepeaterSnapshot {
        let r = e.radio, dial = Int64(r.rx1Hz), xit = r.xitEnabled ? Int64(r.xitHz) : 0
        var s = RepeaterSnapshot()
        s.on = r.rptActive && r.splitEnabled
        s.shiftHz = s.on ? Int(Int64(r.vfoBHz) - dial) : 0
        s.txHz = (r.splitEnabled ? r.vfoBCarrierHz : dial + Int64(r.markerOffsetHz)) + xit
        (s.dialHz, s.xitHz) = (dial, Int(xit))
        let heard = band(dial, e)
        if e.filter.mode == "FM", let heard { (s.band, s.edges) = heard }
        s.txOutside = s.on ? heard?.edges.contains(s.txHz) != true : band(s.txHz, e) == nil
        s.heardOutside = band(dial + Int64(r.markerOffsetHz), e) == nil
        return s
    }

    nonisolated static func keyed(_ e: EngineState) -> Bool { e.transmit.moxActive || e.transmit.txDisplayActive }

    /// The transmit frequency goes first, so the split never points at an old VFO B.
    nonisolated static func calls(shiftHz: Int, _ e: EngineState) -> [EngineCall] {
        guard !keyed(e), snapshot(e).allows(shiftHz: shiftHz) else { return [] }
        return [.setVfoBHz(UInt32(clamping: Int64(e.radio.rx1Hz) + Int64(shiftHz))), .setSplitEnabled(true), .setRptActive(true)]
    }

    /// Back to transmitting on the dial, with VFO B put there too. After every one of these calls the transmit frequency
    /// is in the band heard: where XIT would take it out from the dial, VFO B first goes to the nearest place that is
    /// inside with XIT and without it, and XIT goes off before the split does. VFO lock does not hold it up: the lock
    /// is for the dial, which stays, and an old input left in VFO B would be where the next split transmits.
    nonisolated static func end(_ e: EngineState) -> [EngineCall] {
        let r = e.radio, dial = Int64(r.rx1Hz), xit = r.xitEnabled ? Int64(r.xitHz) : 0
        let simplex: [EngineCall] = [.setSplitEnabled(false), .setVfoBHz(r.rx1Hz)]
        guard let edges = band(dial, e)?.edges, !edges.contains(dial + xit) else { return simplex }
        let inside = min(max(dial, edges.lowerBound - min(xit, 0)), edges.upperBound - max(xit, 0))
        return [.setRptActive(false), .setVfoBHz(UInt32(clamping: inside)), .setXitEnabled(false)] + simplex
    }

    /// What the operator asked for, with the shift ended first where it would move the repeater's input out of the band:
    /// tuning VFO B, XIT, or another band for RX2, which shares VFO B while the split is on. Turning the dial is not
    /// here: it leaves the input where it is, and `RepeaterTracker` moves it after. `note` says why the shift ended.
    nonisolated static func guarded(_ calls: [EngineCall], _ e: EngineState) -> (calls: [EngineCall], note: String?) {
        let r = e.radio
        guard r.rptActive, r.splitEnabled, !r.replaying else { return (calls, nil) }
        // These make it an ordinary split, or none. Simplex may take XIT with it.
        if calls.contains(.setSplitEnabled(false)) { return (calls, calls.contains(.setXitEnabled(false)) ? note(calls) : nil) }
        if calls.contains(.setRptActive(false)) { return (calls, nil) }
        let edges = band(Int64(r.rx1Hz), e)?.edges
        var input = Int64(r.vfoBHz), xit = r.xitHz, xitOn = r.xitEnabled, leaves = false, onlyXIT = true
        for call in calls {
            switch call {
            case .tuneTransverter(_, rx2: true), .recallBand(_, _, rx2: true):
                if keyed(e) { return ([], nil) }
                let ending = end(e)
                return (ending + calls, note(ending, "Shift ended: RX2 changed bands"))
            case .setVfoBHz(let hz): (input, onlyXIT) = (Int64(hz), false)
            case .setRx2Hz(let hz) where r.subEnabled: (input, onlyXIT) = (Int64(hz), false)
            case .setXitEnabled(let on): xitOn = on
            case .setXitOffsetHz(let hz): xit = hz
            case .nudgeXitOffsetHz(let hz): xit = LiveCommandPlanner.clampOffset(xit + hz)
            default: continue
            }
            let tx = input + (xitOn ? Int64(xit) : 0)
            if edges?.contains(input) != true || edges?.contains(tx) != true { leaves = true }
        }
        guard leaves else { return (calls, nil) }
        if keyed(e) { return ([], nil) }
        // XIT is still wanted, where the radio transmits from now on.
        let wanted = onlyXIT && edges?.contains(Int64(r.rx1Hz) + (xitOn ? Int64(xit) : 0)) == true
        let ending = end(e)
        return (ending + (wanted ? calls : []), note(ending))
    }

    /// XIT going off comes before `otherwise`: the operator did not ask for it, whatever ended the shift.
    nonisolated static func note(_ ending: [EngineCall], _ otherwise: String = "Shift ended: input outside the band") -> String {
        ending.contains(.setXitEnabled(false)) ? xitOff : otherwise
    }
    nonisolated static let xitOff = "Shift and XIT off: XIT would leave the band"
}

/// Keeps a repeater's input the same distance from the dial as the operator tunes, and ends the shift when they leave
/// FM or the input would leave the band. The engine ends it on a band change; the rest was in the tuning panel that went
/// with the Qt windows. Between the dial moving and VFO B following, the radio is set to transmit on the old input, which
/// is still in the band. It never moves a transmission under way: that is done on the next change after it.
struct RepeaterTracker: Equatable, Sendable {
    /// The distance to keep; nil while there is no repeater.
    private var shiftHz: Int64?
    private var input: UInt32 = 0
    /// Why the shift ended, and the band that was in.
    private(set) var note: String?
    private var notePlace = ""

    nonisolated init() {}

    nonisolated mutating func say(_ text: String?, _ e: EngineState) {
        (note, notePlace) = (text, Self.place(e))
    }
    /// The band the dial is in, and whether a repeater can be worked there.
    private nonisolated static func place(_ e: EngineState) -> String {
        (Repeater.band(Int64(e.radio.rx1Hz), e)?.name ?? "") + (e.filter.mode == "FM" ? " FM" : "")
    }

    nonisolated mutating func observe(_ e: EngineState) -> [EngineCall] {
        let r = e.radio
        // An old stretch of the band has a dial of its own.
        if r.replaying { return [] }
        let now = Repeater.snapshot(e), keyed = Repeater.keyed(e)
        guard now.on else {
            if r.splitEnabled || Self.place(e) != notePlace || (r.xitEnabled && note == Repeater.xitOff) { note = nil }
            guard shiftHz != nil else { return [] }
            // Ended some other way, such as the Split button. VFO B goes to the dial, unless it is a split of the
            // operator's own now or something else has moved it.
            if keyed, !r.splitEnabled { return [] }
            shiftHz = nil
            return r.splitEnabled || r.vfoBHz != input || r.vfoBHz == r.rx1Hz ? [] : [.setVfoBHz(r.rx1Hz)]
        }
        note = nil
        // New, or VFO B was moved: that is the shift from here on.
        let shift = shiftHz.flatMap { r.vfoBHz == input ? $0 : nil } ?? Int64(r.vfoBHz) - Int64(r.rx1Hz)
        (shiftHz, input) = (shift, r.vfoBHz)
        if keyed { return [] }
        guard now.allows(shiftHz: Int(shift)) else {
            shiftHz = nil
            let ending = Repeater.end(e)
            // Leaving FM is the operator's own doing, but XIT going off with it is not.
            if e.filter.mode == "FM" || ending.contains(.setXitEnabled(false)) { say(Repeater.note(ending), e) }
            return ending
        }
        let next = UInt32(clamping: now.dialHz + shift)
        if next == input { return [] }
        input = next
        return [.setVfoBHz(next)]
    }
}
