import Foundation
import Observation

// Stage 3 of the LP-100A work: an antenna sweep. Lyra is the rig, so there is no Hamlib. At each
// step it tunes RX1, keys a low-power Tune carrier through the console's own keying path (the
// engine's TxController, so console TX must be on), reads the LP-100A, unkeys, and moves on. At the
// end, or on any error or Stop, it unkeys and puts back the frequency, drive and tune power.
//
// Limits: whole sweep inside one amateur band, at most `maxPoints` steps, drive and tune power
// lowered for the sweep, and the carrier dropped at once if the meter reads more than the power
// cap, goes quiet, the radio reports the carrier out of band, or the radio refuses to key.

/// What the meter gives the sweep.
@MainActor
protocol LP100ASweepMeter: AnyObject {
    var isLive: Bool { get }
    var reading: LP100AReading? { get }
    /// When `reading` arrived.
    var readingAt: Date? { get }
}

extension LP100AModel: LP100ASweepMeter {
    var isLive: Bool { state == .live }
}

/// One measured step.
struct LP100ASweepPoint: Equatable, Sendable {
    var hz: Int64
    var forwardW: Double
    var swr: Double?
    var impedanceOhm: Double
    var phaseDeg: Double

    var resistanceOhm: Double { impedanceOhm * cos(phaseDeg * .pi / 180) }
    var reactanceOhm: Double { impedanceOhm * sin(phaseDeg * .pi / 180) }

    /// The reflection coefficient against 50 Ω, for the Smith chart.
    var gamma: (re: Double, im: Double) {
        let r = resistanceOhm, x = reactanceOhm, z0 = 50.0
        let den = (r + z0) * (r + z0) + x * x
        guard den > 0 else { return (0, 0) }
        return (((r * r - z0 * z0) + x * x) / den, (2 * x * z0) / den)
    }
}

struct LP100ASweepPlan: Equatable, Sendable {
    var startHz: Int64
    var stopHz: Int64
    var stepHz: Int64
    /// Drive and tune power, percent, while the sweep runs. Drive scales the signal's amplitude,
    /// and the HL2's PA is steeper still, so watts fall much faster than the percent: on 40 m, 50 %
    /// gave about 0.4 W of the radio's ~4 W. The watts cap below, not this range, bounds the power.
    var drivePct = 60
    /// Unkey and stop if the meter reads more than this.
    var maxForwardW = 5.0
    /// Keyed time at each step; the second half is averaged.
    var dwell: TimeInterval = 0.8
    /// Wait after retuning before keying.
    var settle: TimeInterval = 0.25
    /// Wait after unkeying before the next step.
    var gap: TimeInterval = 0.3

    nonisolated static let maxPoints = 101
    nonisolated static let minStepHz: Int64 = 1_000
    nonisolated static let drivePctRange = 1...100
    nonisolated static let maxForwardRange = 1.0...100.0
    /// How far inside a band edge the sweep stays. The radio's band check counts the whole TX
    /// passband (an LSB signal at 7.000 MHz reaches down to 6.997), so a step on the edge itself
    /// trips its "over the edge" warning even though the carrier is in band.
    nonisolated static let edgeMarginHz: Int64 = 5_000

    /// The frequencies, start to stop; the last step lands on stop.
    var frequencies: [Int64] {
        guard stepHz > 0, stopHz >= startHz else { return [] }
        var out = Array(stride(from: startHz, through: stopHz, by: Int(stepHz)))
        if out.last != stopHz { out.append(stopHz) }
        return out
    }

    /// A plan over a whole band, about 40 steps on round kHz.
    nonisolated static func covering(_ band: LP100ASweepBand) -> LP100ASweepPlan {
        let span = band.highHz - band.lowHz
        let raw = max(span / 40, minStepHz)
        let step: Int64 = [1_000, 2_000, 5_000, 10_000, 20_000, 25_000, 50_000, 100_000].first { $0 >= raw } ?? 100_000
        let low = band.lowHz + edgeMarginHz, high = band.highHz - edgeMarginHz
        // Round inward onto the step, so the points land on round kHz.
        let start = (low + step - 1) / step * step
        let stop = high / step * step
        return LP100ASweepPlan(startHz: start, stopHz: max(stop, start), stepHz: step)
    }
}

/// The US amateur bands the sweep may transmit in (60 m is channelised, so it is left out).
struct LP100ASweepBand: Equatable, Sendable, Identifiable {
    var name: String
    var lowHz: Int64
    var highHz: Int64
    var id: String { name }

    nonisolated static let all: [LP100ASweepBand] = [
        .init(name: "160 m", lowHz: 1_800_000, highHz: 2_000_000),
        .init(name: "80 m", lowHz: 3_500_000, highHz: 4_000_000),
        .init(name: "40 m", lowHz: 7_000_000, highHz: 7_300_000),
        .init(name: "30 m", lowHz: 10_100_000, highHz: 10_150_000),
        .init(name: "20 m", lowHz: 14_000_000, highHz: 14_350_000),
        .init(name: "17 m", lowHz: 18_068_000, highHz: 18_168_000),
        .init(name: "15 m", lowHz: 21_000_000, highHz: 21_450_000),
        .init(name: "12 m", lowHz: 24_890_000, highHz: 24_990_000),
        .init(name: "10 m", lowHz: 28_000_000, highHz: 29_700_000),
        .init(name: "6 m", lowHz: 50_000_000, highHz: 54_000_000),
    ]

    nonisolated static func containing(_ hz: Int64) -> LP100ASweepBand? {
        all.first { hz >= $0.lowHz && hz <= $0.highHz }
    }
}

@MainActor
@Observable
final class LP100ASweep {
    enum Phase: Equatable {
        case idle
        /// Measuring step `index` of `count`.
        case running(index: Int, count: Int)
        case finished
        /// Stopped early; the reason is shown.
        case stopped(String)
    }

    private(set) var phase = Phase.idle
    private(set) var points: [LP100ASweepPoint] = []
    var plan: LP100ASweepPlan

    var isRunning: Bool { if case .running = phase { true } else { false } }

    @ObservationIgnored private let radio: () -> (any RadioBackend)?
    @ObservationIgnored private let meter: any LP100ASweepMeter
    @ObservationIgnored private let scheduler: any LP100AScheduler
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var timer: (any LP100ATimer)?
    @ObservationIgnored private var restore: (hz: Int64, drivePct: Int, tunePct: Int)?
    @ObservationIgnored private var frequencies: [Int64] = []
    @ObservationIgnored private var keyedAt: Date?
    @ObservationIgnored private var samples: [LP100AReading] = []
    @ObservationIgnored private var lastSampleAt: Date?
    @ObservationIgnored private var tuneTries = 0
    @ObservationIgnored private var unkeyWaits = 0

    nonisolated static let tick: TimeInterval = 0.05
    /// Below this the carrier did not reach the meter.
    nonisolated static let minimumForwardW = 0.2
    /// A meter reading older than this while keyed counts as silence.
    nonisolated static let meterSilence: TimeInterval = 0.6

    init(radio: @escaping () -> (any RadioBackend)?, meter: any LP100ASweepMeter,
         scheduler: any LP100AScheduler = LP100AMainScheduler(), now: @escaping () -> Date = Date.init,
         plan: LP100ASweepPlan? = nil) {
        self.radio = radio
        self.meter = meter
        self.scheduler = scheduler
        self.now = now
        self.plan = plan ?? .covering(LP100ASweepBand.all[2])
    }

    /// Why the sweep can't start now, or nil when it can.
    func refusal() -> String? {
        Self.refusal(plan: plan, snapshot: radio()?.snapshot, meterLive: meter.isLive)
    }

    nonisolated static func refusal(plan: LP100ASweepPlan, snapshot s: RadioSnapshot?, meterLive: Bool) -> String? {
        guard let s, s.connection.phase == .streaming else { return "Lyra isn't connected to the radio." }
        guard s.session.live == nil else { return "Transmit is off while the band replays. Click Live first." }
        guard meterLive else { return "The LP-100A isn't reading. Connect it first." }
        guard s.transmit.txLive else { return "Console TX is off. Turn on TX in the transmit deck first." }
        guard s.transmit.state == .idle else { return "The radio is already keyed." }
        guard !s.main.splitTx, !s.sub.splitTx else { return "Split is on, so Tune would key VFO B. Turn split off." }
        guard !s.session.vfoLocked else { return "The VFO is locked, so the sweep can't tune." }
        // In CW, Tune hands the carrier to the radio's own keyer, which Tune never presses: the radio
        // keys with no RF. Sideband modes put the Tune tone on air.
        guard s.main.mode != .cwl, s.main.mode != .cwu else {
            return "Tune makes no carrier in CW. Switch to LSB or USB to sweep."
        }
        guard plan.stepHz >= LP100ASweepPlan.minStepHz else { return "The step must be at least 1 kHz." }
        guard plan.stopHz > plan.startHz else { return "Stop must be above start." }
        guard let band = LP100ASweepBand.containing(plan.startHz),
              plan.stopHz <= band.highHz else { return "The sweep must stay inside one amateur band." }
        guard plan.startHz >= band.lowHz + LP100ASweepPlan.edgeMarginHz,
              plan.stopHz <= band.highHz - LP100ASweepPlan.edgeMarginHz else {
            return "Keep the sweep at least 5 kHz inside the \(band.name) edges (\(mhz(band.lowHz + LP100ASweepPlan.edgeMarginHz))"
                + " to \(mhz(band.highHz - LP100ASweepPlan.edgeMarginHz))), so the signal doesn't cross them."
        }
        guard plan.frequencies.count <= LP100ASweepPlan.maxPoints else {
            return "That's \(plan.frequencies.count) steps; the most is \(LP100ASweepPlan.maxPoints). Use a bigger step."
        }
        guard LP100ASweepPlan.drivePctRange.contains(plan.drivePct) else { return "Sweep drive must be 1–100 %." }
        guard LP100ASweepPlan.maxForwardRange.contains(plan.maxForwardW) else { return "The power cap must be 1–100 W." }
        return nil
    }

    func start() {
        guard !isRunning else { return }
        if let why = refusal() {
            phase = .stopped(why)
            return
        }
        guard let s = radio()?.snapshot else { return }
        restore = (s.main.frequencyHz, s.transmit.drivePct, s.transmit.tunePct)
        frequencies = plan.frequencies
        points = []
        send(.setDrive(plan.drivePct))
        send(.setTunePower(plan.drivePct))
        retune(0)
    }

    /// Stops at once: unkeys, then puts the radio back.
    func stop() {
        guard isRunning else { return }
        abort("Stopped.")
    }

    // MARK: Steps

    private func send(_ c: RadioCommand) { radio()?.send(c) }

    private func schedule(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        timer?.cancel()
        timer = scheduler.after(seconds) { [weak self] in
            guard self != nil else { return }
            action()
        }
    }

    private func retune(_ i: Int) {
        phase = .running(index: i, count: frequencies.count)
        tuneTries = 0
        tune(to: frequencies[i])
        schedule(plan.settle) { [weak self] in self?.checkTuned(i) }
    }

    private func tune(to hz: Int64) {
        guard let s = radio()?.snapshot else { return }
        let delta = hz - s.main.frequencyHz
        if delta != 0 { send(.tune(.main, deltaHz: delta)) }
    }

    private func checkTuned(_ i: Int) {
        guard let s = radio()?.snapshot else { return abort("Lost the radio.") }
        let target = frequencies[i]
        if abs(s.main.frequencyHz - target) > 5 {
            tuneTries += 1
            guard tuneTries < 4 else {
                return abort("Lyra didn't reach \(Self.mhz(target)).")
            }
            tune(to: target)
            return schedule(plan.settle) { [weak self] in self?.checkTuned(i) }
        }
        guard s.transmit.state == .idle else { return abort("The radio was keyed by something else.") }
        guard s.transmit.txLive else { return abort("Console TX was turned off.") }
        samples = []
        lastSampleAt = nil
        keyedAt = now()
        send(.transmitPress(.tune))
        schedule(Self.tick) { [weak self] in self?.watch(i) }
    }

    /// While keyed: check the limits, gather readings, unkey at the end of the dwell.
    private func watch(_ i: Int) {
        guard let keyedAt, let s = radio()?.snapshot else { return abort("Lost the radio.") }
        let t = now()
        let elapsed = t.timeIntervalSince(keyedAt)
        if let why = s.transmit.keyRefusedText { return abort("The radio refused to key: \(why)") }
        if case .blocked(let why) = s.transmit.state { return abort("The radio refused to key: \(why)") }
        if let w = s.display.txBandWarning { return abort("The radio warned \(w.title.lowercased()): \(w.detail).") }
        guard meter.isLive else { return abort("The LP-100A stopped reading.") }
        if let r = meter.reading, let at = meter.readingAt, at > keyedAt {
            if r.forwardW > plan.maxForwardW {
                return abort(String(format: "%.1f W is over the %.0f W cap.", r.forwardW, plan.maxForwardW))
            }
            if elapsed >= plan.dwell / 2, at != lastSampleAt {
                samples.append(r)
                lastSampleAt = at
            }
        }
        if elapsed > Self.meterSilence, (meter.readingAt.map { t.timeIntervalSince($0) > Self.meterSilence } ?? true) {
            return abort("The LP-100A went quiet while keyed.")
        }
        guard elapsed >= plan.dwell else {
            return schedule(Self.tick) { [weak self] in self?.watch(i) }
        }
        send(.transmitPress(.pttUp))
        self.keyedAt = nil
        guard let point = Self.average(samples, hz: frequencies[i]),
              point.forwardW >= Self.minimumForwardW else {
            return abort("No RF reached the meter at \(Self.mhz(frequencies[i])). Check the tune drive setting.")
        }
        points.append(point)
        unkeyWaits = 0
        schedule(plan.gap) { [weak self] in self?.next(after: i) }
    }

    private func next(after i: Int) {
        guard let s = radio()?.snapshot else { return abort("Lost the radio.") }
        if s.transmit.state != .idle {
            unkeyWaits += 1
            guard unkeyWaits < 10 else { return abort("The radio didn't unkey.") }
            send(.transmitPress(.pttUp))
            return schedule(Self.tick * 2) { [weak self] in self?.next(after: i) }
        }
        if i + 1 < frequencies.count {
            retune(i + 1)
        } else {
            finish(.finished)
        }
    }

    private func abort(_ reason: String) {
        send(.transmitPress(.pttUp))
        keyedAt = nil
        finish(.stopped(reason))
    }

    private func finish(_ end: Phase) {
        timer?.cancel()
        timer = nil
        if let r = restore {
            send(.setDrive(r.drivePct))
            send(.setTunePower(r.tunePct))
            tune(to: r.hz)
        }
        restore = nil
        phase = end
    }

    // MARK: Results

    /// The mean of the readings taken at one step; SWR from the mean forward and reflected power.
    nonisolated static func average(_ readings: [LP100AReading], hz: Int64) -> LP100ASweepPoint? {
        guard !readings.isEmpty else { return nil }
        let n = Double(readings.count)
        let fwd = readings.map(\.forwardW).reduce(0, +) / n
        let z = readings.map(\.impedanceOhm).reduce(0, +) / n
        let ph = readings.map(\.phaseDeg).reduce(0, +) / n
        let swrs = readings.compactMap(\.swr)
        let swr = swrs.isEmpty ? nil : swrs.reduce(0, +) / Double(swrs.count)
        return LP100ASweepPoint(hz: hz, forwardW: fwd, swr: swr, impedanceOhm: z, phaseDeg: ph)
    }

    /// The lowest-SWR step, for the summary line.
    var best: LP100ASweepPoint? {
        points.filter { $0.swr != nil }.min { ($0.swr ?? .infinity) < ($1.swr ?? .infinity) }
    }

    nonisolated static func csv(_ points: [LP100ASweepPoint]) -> String {
        var out = "frequency_hz,forward_w,swr,z_ohm,phase_deg,r_ohm,x_ohm\n"
        for p in points {
            out += String(format: "%lld,%.2f,%@,%.1f,%.1f,%.1f,%.1f\n", p.hz, p.forwardW,
                          p.swr.map { String(format: "%.3f", $0) } ?? "", p.impedanceOhm, p.phaseDeg,
                          p.resistanceOhm, p.reactanceOhm)
        }
        return out
    }

    nonisolated static func mhz(_ hz: Int64) -> String { String(format: "%.3f MHz", Double(hz) / 1e6) }
}
