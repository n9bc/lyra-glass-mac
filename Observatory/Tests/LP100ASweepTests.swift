import Foundation
import Observation
import Testing
@testable import Observatory

/// A radio that tunes and keys the way the live one does, and records every command.
@MainActor
@Observable
final class FakeSweepRadio: RadioBackend {
    let capabilities = BackendCapabilities.allMocked
    var snapshot: RadioSnapshot
    private(set) var sent: [RadioCommand] = []
    /// When false the radio ignores tune commands (a stuck VFO).
    var tunes = true
    /// Why the engine would refuse to key.
    var refuses: String?

    init() {
        var s = RadioSnapshot.sample
        s.main.frequencyHz = 14_195_000
        s.main.splitTx = false
        s.sub.splitTx = false
        s.session.vfoLocked = false
        s.main.mode = .lsb
        s.transmit.txLive = true
        s.transmit.state = .idle
        s.transmit.drivePct = 80
        s.transmit.tunePct = 40
        s.display.txBandWarning = nil
        snapshot = s
    }

    var keyed: Bool { snapshot.transmit.state == .onAir }

    func send(_ c: RadioCommand) {
        sent.append(c)
        switch c {
        case .tune(.main, let delta): if tunes { snapshot.main.frequencyHz += delta }
        case .transmitPress(.tune):
            snapshot.transmit.keyRefusedText = refuses
            if snapshot.transmit.txLive, refuses == nil { snapshot.transmit.state = .onAir }
        case .transmitPress(.pttUp): snapshot.transmit.state = .idle
        case .setDrive(let p): snapshot.transmit.drivePct = p
        case .setTunePower(let p): snapshot.transmit.tunePct = p
        default: break
        }
    }

    var keyCount: Int { sent.filter { $0 == .transmitPress(.tune) }.count }
}

@MainActor
final class FakeSweepMeter: LP100ASweepMeter {
    var isLive = true
    var reading: LP100AReading?
    var readingAt: Date?
}

@MainActor
struct LP100ASweepTests {
    let clock = FakeLP100AScheduler()
    let radio = FakeSweepRadio()
    let meter = FakeSweepMeter()

    func make(_ plan: LP100ASweepPlan) -> LP100ASweep {
        LP100ASweep(radio: { [radio] in radio }, meter: meter, scheduler: clock, now: { [clock] in clock.date }, plan: plan)
    }

    /// The dial shown is the replay's then, and must not come back as the radio's.
    @Test func aBandReplayRefusesTheSweep() {
        meter.isLive = true
        radio.snapshot.session.live = LiveReceiver(carrierHz: 7_030_000, mode: "CWU")
        let sweep = make(.covering(LP100ASweepBand.all[4]))
        sweep.start()
        #expect(!sweep.isRunning)
        #expect(radio.sent.isEmpty)
        #expect(sweep.refusal()?.contains("Live") == true)
    }

    static func reading(_ w: Double, swr: Double = 1.1, z: Double = 52, phase: Double = 3) -> LP100AReading {
        LP100AReading(forwardW: w, impedanceOhm: z, phaseDeg: phase, alarm: 0, callsign: "", range: 1,
                      mode: 0, dBm: nil, swr: swr)
    }

    /// Runs the clock in 50 ms steps; while keyed the meter reports `watts` every step.
    func run(_ seconds: TimeInterval, watts: Double = 5, quietWhileKeyed: Bool = false) {
        var t = 0.0
        while t < seconds {
            if radio.keyed && !quietWhileKeyed {
                meter.reading = Self.reading(watts)
                meter.readingAt = clock.date
            }
            clock.advance(by: 0.05)
            t += 0.05
        }
    }

    var plan: LP100ASweepPlan { LP100ASweepPlan(startHz: 7_100_000, stopHz: 7_120_000, stepHz: 10_000) }

    @Test func sweepsEachStepThenPutsTheRadioBack() {
        let s = make(plan)
        s.start()
        #expect(s.isRunning)
        #expect(radio.snapshot.transmit.drivePct == 60 && radio.snapshot.transmit.tunePct == 60)
        run(10)
        #expect(s.phase == .finished)
        #expect(s.points.map(\.hz) == [7_100_000, 7_110_000, 7_120_000])
        #expect(s.points.allSatisfy { abs($0.forwardW - 5) < 1e-9 && abs(($0.swr ?? 0) - 1.1) < 1e-9 })
        #expect(radio.keyCount == 3)
        #expect(!radio.keyed)
        // Restored.
        #expect(radio.snapshot.main.frequencyHz == 14_195_000)
        #expect(radio.snapshot.transmit.drivePct == 80 && radio.snapshot.transmit.tunePct == 40)
        // Every key is followed by an unkey before the next key.
        var keyed = false
        for c in radio.sent {
            if c == .transmitPress(.tune) { #expect(!keyed); keyed = true }
            if c == .transmitPress(.pttUp) { keyed = false }
        }
    }

    @Test func refusesUnsafeStarts() {
        func why(_ change: (inout RadioSnapshot) -> Void, plan p: LP100ASweepPlan? = nil, live: Bool = true) -> String? {
            var snap = radio.snapshot
            change(&snap)
            return LP100ASweep.refusal(plan: p ?? plan, snapshot: snap, meterLive: live)
        }
        #expect(why({ _ in }) == nil)
        #expect(why({ $0.transmit.txLive = false })?.contains("Console TX is off") == true)
        #expect(why({ _ in }, live: false)?.contains("LP-100A") == true)
        #expect(why({ $0.main.splitTx = true })?.contains("Split") == true)
        #expect(why({ $0.session.vfoLocked = true })?.contains("locked") == true)
        #expect(why({ $0.main.mode = .cwl })?.contains("CW") == true)
        #expect(why({ $0.main.mode = .cwu })?.contains("CW") == true)
        #expect(why({ $0.connection.phase = .disconnected }) != nil)
        #expect(why({ _ in }, plan: LP100ASweepPlan(startHz: 7_250_000, stopHz: 7_350_000, stepHz: 10_000))?
            .contains("one amateur band") == true)
        #expect(why({ _ in }, plan: LP100ASweepPlan(startHz: 5_000_000, stopHz: 5_100_000, stepHz: 10_000)) != nil)
        #expect(why({ _ in }, plan: LP100ASweepPlan(startHz: 28_010_000, stopHz: 29_690_000, stepHz: 1_000))?
            .contains("steps") == true)
        #expect(why({ _ in }, plan: LP100ASweepPlan(startHz: 7_100_000, stopHz: 7_110_000, stepHz: 500)) != nil)
        // A step on the band edge trips the radio's TX-bandwidth check, so the plan keeps 5 kHz in.
        #expect(why({ _ in }, plan: LP100ASweepPlan(startHz: 7_000_000, stopHz: 7_020_000, stepHz: 10_000))?
            .contains("inside the 40 m edges") == true)
        #expect(why({ _ in }, plan: LP100ASweepPlan(startHz: 7_280_000, stopHz: 7_300_000, stepHz: 10_000)) != nil)
        #expect(why({ _ in }, plan: LP100ASweepPlan(startHz: 7_005_000, stopHz: 7_295_000, stepHz: 5_000)) == nil)

        // A refused start keys nothing.
        radio.snapshot.transmit.txLive = false
        let s = make(plan)
        s.start()
        #expect(radio.sent.isEmpty)
        if case .stopped = s.phase {} else { Issue.record("expected stopped") }
    }

    @Test func overPowerUnkeysAtOnce() {
        let s = make(plan)
        s.start()
        run(0.4)
        #expect(radio.keyed)
        run(0.1, watts: 30)
        #expect(!radio.keyed)
        guard case .stopped(let why) = s.phase else { Issue.record("expected stopped"); return }
        #expect(why.contains("cap"))
        #expect(radio.snapshot.transmit.drivePct == 80)
        #expect(radio.snapshot.main.frequencyHz == 14_195_000)
    }

    @Test func aSilentMeterUnkeys() {
        let s = make(plan)
        s.start()
        run(0.35)
        #expect(radio.keyed)
        run(1.0, quietWhileKeyed: true)
        #expect(!radio.keyed)
        guard case .stopped(let why) = s.phase else { Issue.record("expected stopped"); return }
        #expect(why.contains("quiet"))
    }

    /// Such as a key held down at the radio. It used to wait for power, then blame the tune drive.
    @Test func aRefusedKeyDownSaysWhyAtOnce() {
        let s = make(plan)
        s.start()
        radio.refuses = "A key is held down at the radio. Release it or check its cable."
        run(0.6)
        #expect(!radio.keyed && radio.keyCount == 1)
        #expect(s.phase == .stopped("The radio refused to key: A key is held down at the radio. Release it or check its cable."))
        #expect(radio.snapshot.transmit.drivePct == 80 && radio.snapshot.main.frequencyHz == 14_195_000)
    }

    @Test func noRFStops() {
        let s = make(plan)
        s.start()
        run(2, watts: 0.05)
        #expect(!radio.keyed)
        guard case .stopped(let why) = s.phase else { Issue.record("expected stopped"); return }
        #expect(why.contains("No RF"))
    }

    @Test func outOfBandWarningAndStopUnkey() {
        let s = make(plan)
        s.start()
        run(0.4)
        #expect(radio.keyed)
        radio.snapshot.display.txBandWarning = TxBandWarning(title: "OUT OF BAND", detail: "test")
        run(0.1)
        #expect(!radio.keyed)
        guard case .stopped(let why) = s.phase else { Issue.record("expected stopped"); return }
        #expect(why.contains("out of band") && why.contains("test"))

        let s2 = make(plan)
        radio.snapshot.display.txBandWarning = nil
        s2.start()
        run(0.4)
        #expect(radio.keyed)
        s2.stop()
        #expect(!radio.keyed)
        #expect(s2.phase == .stopped("Stopped."))
    }

    @Test func aVFOThatWontMoveNeverKeys() {
        radio.tunes = false
        let s = make(plan)
        s.start()
        run(3)
        #expect(radio.keyCount == 0)
        guard case .stopped(let why) = s.phase else { Issue.record("expected stopped"); return }
        #expect(why.contains("didn't reach"))
    }

    @Test func planAndResults() {
        #expect(LP100ASweepPlan(startHz: 7_000_000, stopHz: 7_025_000, stepHz: 10_000).frequencies
                == [7_000_000, 7_010_000, 7_020_000, 7_025_000])
        let p40 = LP100ASweepPlan.covering(LP100ASweepBand.all[2])
        // The HL2 tops out at 5 W, so that is the default cap.
        #expect(p40.maxForwardW == 5)
        #expect(p40.startHz == 7_010_000 && p40.stopHz == 7_290_000 && p40.stepHz == 10_000)
        // Every band's default plan passes the edge check.
        for band in LP100ASweepBand.all {
            #expect(LP100ASweep.refusal(plan: .covering(band), snapshot: radio.snapshot, meterLive: true) == nil, "\(band.name)")
        }
        #expect(LP100ASweepBand.containing(14_200_000)?.name == "20 m")
        #expect(LP100ASweepBand.containing(5_357_000) == nil)
        // 50 Ω resistive is the chart's centre; 25 Ω sits at Γ = -1/3.
        let match = LP100ASweepPoint(hz: 0, forwardW: 5, swr: 1, impedanceOhm: 50, phaseDeg: 0).gamma
        #expect(abs(match.re) < 1e-9 && abs(match.im) < 1e-9)
        let low = LP100ASweepPoint(hz: 0, forwardW: 5, swr: 2, impedanceOhm: 25, phaseDeg: 0).gamma
        #expect(abs(low.re + 1.0 / 3) < 1e-9)
        let csv = LP100ASweep.csv([LP100ASweepPoint(hz: 7_000_000, forwardW: 5, swr: 1.2, impedanceOhm: 50, phaseDeg: 0)])
        #expect(csv == "frequency_hz,forward_w,swr,z_ohm,phase_deg,r_ohm,x_ohm\n7000000,5.00,1.200,50.0,0.0,50.0,0.0\n")
    }
}
