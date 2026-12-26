import Foundation
import Testing
@testable import Observatory

/// Lyra Glass's "What's wrong?": from a problem and the radio's state to the likely causes.
@MainActor
struct WhatsWrongTests {
    typealias W = WhatsWrong

    /// A radio with nothing in the way of anything.
    static let well: RadioSnapshot = {
        var s = RadioSnapshot.sample
        s.main.ritEnabled = false
        s.main.ritOffsetHz = 0
        s.dsp.toggles = s.dsp.toggles.map { QuickToggle(id: $0.id, label: $0.label, isOn: $0.id == "NR") }
        s.frontEnd.overloadTier = .quiet
        s.transmit.txLive = true
        s.transmit.paCapture = true
        s.repeater.txHz = s.main.frequencyHz
        return s
    }()

    private func find(_ p: W.Problem, _ facts: W.Facts = W.Facts(), _ change: (inout RadioSnapshot) -> Void = { _ in }) -> [W.Finding] {
        var s = Self.well
        change(&s)
        return W.findings(p, s, facts)
    }

    /// The one finding there is.
    private func only(_ p: W.Problem, _ facts: W.Facts = W.Facts(), _ change: (inout RadioSnapshot) -> Void = { _ in }) -> W.Finding? {
        let all = find(p, facts, change)
        #expect(all.count == 1, "\(all.map(\.cause))")
        return all.first
    }

    private func cw(_ s: inout RadioSnapshot) { s.main.mode = .cwu; s.main.filterHz = 500 }

    // MARK: Nothing found

    @Test(arguments: W.Problem.allCases) func allIsWell(_ p: W.Problem) {
        #expect(find(p) { if p == .cwWontSend { cw(&$0) } }.isEmpty)
        #expect(W.byHand(p, Self.well).count >= 3)
    }

    @Test func whatToCheckByHandFollowsTheRadio() {
        var s = Self.well
        #expect(W.byHand(.noSound, s).contains { $0.contains("MacBook Pro Speakers") })
        #expect(W.byHand(.noSound, s).contains { $0.contains("mute key") })
        #expect(!W.byHand(.weakReceive, s).contains { $0.contains("NR") })
        s.dsp.toggles = s.dsp.toggles.map { QuickToggle(id: $0.id, label: $0.label, isOn: false) }
        #expect(W.byHand(.weakReceive, s).contains { $0.contains("NR") })
        #expect(!W.byHand(.noPower, s).contains { $0.contains("4.8 W") })
        s.transmit.state = .onAir
        s.transmit.fwdPowerW = 4.8
        #expect(W.byHand(.noPower, s).first?.contains("4.8 W") == true)
        #expect(W.byHand(.noPower, s, W.Facts(micSource: "micpc")).contains { $0.contains("System Settings") })
        #expect(W.byHand(.noPower, s, W.Facts(micSource: "mic1")).contains { $0.contains("jack on the radio") })
    }

    // MARK: The connection

    /// Without data every reading is old, so it is the only thing said.
    @Test(arguments: W.Problem.allCases) func noConnectionComesAlone(_ p: W.Problem) {
        for phase in [ConnectionPhase.disconnected, .discovering, .connecting, .socketOpen, .stalled, .error("No radio answered at 10.0.0.5")] {
            let f = only(p) { $0.connection.phase = phase; $0.audio.muted = true; $0.transmit.txLive = false; $0.dsp.squelchOn = true }
            #expect(f?.kind == .stopping)
        }
    }

    @Test func theConnectionSaysWhichTroubleItIs() {
        func cause(_ phase: ConnectionPhase, inUse: Bool = false) -> String? { only(.noSound, W.Facts(radioInUse: inUse)) { $0.connection.phase = phase }?.cause }
        #expect(cause(.disconnected) == "The radio is not connected")
        #expect(cause(.connecting) == "Lyra is still connecting to the radio")
        #expect(cause(.stalled) == "No data is arriving from the radio")
        #expect(cause(.error("No radio answered at 10.0.0.5")) == "No radio answered at 10.0.0.5")
        #expect(cause(.stalled, inUse: true) == "Another program is using the radio")
        #expect(cause(.error("x"), inUse: true) == "Another program is using the radio")
    }

    // MARK: No sound

    @Test func muteAndVolumeStopTheSound() {
        let mute = only(.noSound) { $0.audio.muted = true }
        #expect(mute?.kind == .stopping && mute?.cause == "Mute is on" && mute?.place == .card(.levels))
        let volume = only(.noSound) { $0.audio.volume = 0 }
        #expect(volume?.kind == .stopping && volume?.cause == "Vol is at 0")
    }

    /// With RX2 on, VFO A is the left side and VFO B the right.
    @Test func oneOfTwoReceiversIsOnlyWorthChecking() {
        let a = only(.noSound) { $0.sub.enabled = true; $0.audio.muted = true }
        #expect(a?.kind == .check && a?.cause.contains("left") == true && a?.place == .card(.levels))
        let b = only(.noSound) { $0.sub.enabled = true; $0.audio.volume2 = 0 }
        #expect(b?.kind == .check && b?.cause.contains("right") == true && b?.place == .card(.secondReceiver))
        let both = only(.noSound) { $0.sub.enabled = true; $0.audio.muted = true; $0.audio.muted2 = true }
        #expect(both?.kind == .stopping)
        #expect(find(.noSound) { $0.audio.muted2 = true }.isEmpty)
    }

    /// The engine mutes on MOX alone, and gives the spectrum to the transmitter on the same signal. CW from the key or
    /// typed is sent without MOX on Protocol 1, and the receiver plays on between the letters.
    @Test func transmittingSilencesTheReceiver() {
        func mox(_ s: inout RadioSnapshot) { s.transmit.state = .onAir; s.display.txAxis = true }
        let f = only(.noSound, change: mox)
        #expect(f?.kind == .stopping && f?.cause.contains("transmitting") == true)
        #expect(find(.noSound, W.Facts(mutesOnTransmit: false), mox).isEmpty)
        #expect(find(.noSound) { cw(&$0); $0.transmit.state = .onAir }.isEmpty)
    }

    /// Both of those as the engine has them: MOX, and CW without it.
    @Test func onlyMoxSilencesTheReceiver() {
        func found(mox: Bool) -> [String] {
            var e = EngineState.idle
            e.filter.mode = "CWU"
            (e.audio.volume, e.audio.outputDevices, e.audio.outputDeviceIndex) = (0.65, ["HL2 audio jack (AK4951)", "MacBook Pro Speakers"], 1)
            (e.transmit.moxActive, e.transmit.txDisplayActive, e.display.txOwnsAnalyzer) = (mox, true, mox)
            let s = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false, now: Date(timeIntervalSince1970: 1_795_425_449), timeZone: .gmt)
            #expect(s.transmit.state == .onAir)
            return W.findings(.noSound, s).map(\.cause).filter { $0.contains("transmitting") }
        }
        #expect(found(mox: true).count == 1 && found(mox: false).isEmpty)
    }

    /// What makes that so in the engine: one signal, from MOX, for the mute and for the spectrum.
    @Test func theEngineMutesOnMoxAlone() throws {
        let wiring = try #require(SwiftRangeSource.source("../src/engine/EngineHostWiringTx.cpp"))
        for slot in ["setTxMuted", "setTxOwnsAnalyzer"] {
            let signals = wiring.matches(of: /&lyra::ipc::HL2Stream::(\w+),\s*wdspEngine, &lyra::dsp::WdspEngine::(\w+)\)/).filter { $0.2 == slot }.map { String($0.1) }
            #expect(signals == ["moxActiveChanged"], "\(slot)")
        }
    }

    /// The engine doesn't say whether the squelch is open.
    @Test func squelchIsWorthChecking() {
        for p in [W.Problem.noSound, .weakReceive] {
            let f = only(p) { $0.dsp.squelchOn = true; $0.dsp.squelchLevel = 0.4 }
            #expect(f?.kind == .check && f?.cause == "Squelch is on, at 40%")
        }
        #expect(find(.noSound) { $0.dsp.squelchOn = true; $0.dsp.squelchLevel = 0 }.isEmpty)
    }

    @Test func soundGoingToTheRadiosJack() {
        let jack = only(.noSound) { $0.audio.outputDeviceIndex = 0; $0.audio.outputDevice = $0.audio.outputDevices[0] }
        #expect(jack?.kind == .check && jack?.cause.contains("radio\u{2019}s own") == true && jack?.place == .settings("audio"))
        let none = only(.noSound) { $0.audio.outputDevices = ["HL2 audio jack (AK4951)"]; $0.audio.outputDeviceIndex = 0 }
        #expect(none?.cause == "Lyra found no speaker on this Mac")
    }

    /// Vol runs from -60 dB to 0 and AF adds up to 40.
    @Test func aLowVolumeCountsWithAF() {
        #expect(only(.noSound) { $0.audio.volume = 0.2; $0.audio.afGainDb = 0 }?.cause == "Vol is low, at 20%")
        #expect(find(.noSound) { $0.audio.volume = 0.2; $0.audio.afGainDb = 20 }.isEmpty)
        // The radio's jack is louder by about what the engine takes off it, so there Vol counts the same.
        #expect(!find(.noSound) { $0.audio.volume = 0.3; $0.audio.outputDeviceIndex = 0 }.contains { $0.cause.hasPrefix("Vol") })
    }

    @Test func balanceAllTheWayOver() {
        #expect(only(.noSound) { $0.audio.balance = -1 }?.cause == "Balance is all the way to the left")
        #expect(only(.noSound) { $0.audio.balance = 0.95 }?.cause == "Balance is all the way to the right")
        #expect(find(.noSound) { $0.audio.balance = 0.5 }.isEmpty)
    }

    @Test func agcOffOrSetTooHighLeavesSignalsQuiet() {
        for p in [W.Problem.noSound, .weakReceive] {
            let off = only(p) { $0.main.agc = .off }
            #expect(off?.kind == .check && off?.cause == "AGC is off" && off?.place == .card(.receiver))
            let high = only(p) { $0.dsp.agcGainDb = 30; $0.dsp.agcThresholdDbfs = -50 }
            #expect(high?.kind == .check && high?.cause == "AGC level is high, at \u{2212}50 dB")
            #expect(find(p) { $0.dsp.agcGainDb = 30; $0.dsp.autoAgc = true }.isEmpty)
        }
    }

    @Test func aReceiverThatReadsNothing() {
        for p in [W.Problem.noSound, .weakReceive, .noSpectrum] {
            #expect(only(p) { $0.main.signalDbm = nil }?.kind == .check)
        }
        #expect(find(.noSpectrum) { $0.main.signalDbm = nil; $0.transmit.state = .onAir }.allSatisfy { !$0.cause.contains("S-Meter") })
    }

    @Test func aReplayIsNotTheLiveBand() {
        for p in [W.Problem.noSound, .weakReceive, .noSpectrum] {
            let f = only(p) { $0.session.live = LiveReceiver(carrierHz: 7_100_000, mode: "LSB") }
            #expect(f?.kind == .check && f?.fix.contains("Live") == true)
        }
    }

    // MARK: What stops any transmission

    /// The engine's gate, in its order. It reports a reason only after a refused press, so these come from the state.
    @Test func theLocksAreFoundBeforeAnyPress() {
        func lock(_ change: (inout RadioSnapshot) -> Void) -> W.Finding? { only(.cwWontSend) { cw(&$0); change(&$0) }.flatMap { $0.kind == .stopping ? $0 : nil } }
        #expect(lock { $0.transmit.state = .blocked("TX inhibited") }?.cause == "TX Inhibit is on")
        #expect(lock { $0.transmit.txLive = false }?.cause == "TX is off")
        #expect(lock { $0.transmit.drivePct = 0 }?.cause == "Drive is at 0%")
        #expect(lock { $0.repeater.txHz = 27_205_000 }?.cause == "11 m is receive only")
        #expect(lock { $0.session.live = LiveReceiver(carrierHz: 7_100_000, mode: "CWU") }?.cause == "The band is replaying")
        #expect(lock {
            $0.band.transverters = [Transverter(slot: 0, name: "2 m", lowHz: 144_000_000, highHz: 148_000_000, receiveOnly: true, paOff: false)]
            $0.repeater.txHz = 144_200_000
        }?.cause == "The 2 m transverter is set to receive only")
    }

    @Test func theLocksStopVoiceToo() {
        let inhibit = only(.noPower) { $0.transmit.state = .blocked("TX inhibited") }
        // It is there for other gear on the antenna, which has to be safe first.
        #expect(inhibit?.place == .settings("tx") && inhibit?.fix.contains("equipment that shares your antenna") == true)
        #expect(only(.noPower) { $0.transmit.txLive = false }?.place == .card(.transmit))
        #expect(only(.noPower) { $0.transmit.drivePct = 0 }?.kind == .stopping)
        #expect(only(.noPower) { $0.repeater.txHz = 27_205_000 }?.kind == .stopping)
        #expect(only(.noPower) { $0.session.live = LiveReceiver(carrierHz: 7_100_000, mode: "LSB") }?.kind == .stopping)
    }

    /// The same cause in the engine's words and ours is said once.
    @Test func aLockTheEngineAlsoReportsIsSaidOnce() {
        #expect(only(.noPower) { $0.transmit.txLive = false; $0.transmit.keyRefusedText = TransmitProblemTests.off }?.cause == "TX is off")
        #expect(only(.noPower) { $0.transmit.state = .blocked("TX inhibited"); $0.transmit.keyRefusedText = "TX Inhibit is on. Turn it off to transmit." } != nil)
        #expect(only(.cwWontSend) { cw(&$0); $0.transmit.drivePct = 0; $0.transmit.keyRefusedText = "Drive is at 0%. Raise it to send CW." } != nil)
        #expect(only(.noPower) { $0.repeater.txHz = 27_205_000; $0.transmit.keyRefusedText = "11 m is receive only." } != nil)
    }

    /// What only the engine knows comes in its own words.
    @Test func theEnginesOwnReasons() {
        let held = only(.cwWontSend) { cw(&$0); $0.transmit.keyRefusedText = TransmitProblemTests.held; $0.transmit.keyRefusedByKey = true }
        #expect(held?.kind == .stopping && held?.cause == "A key is held down at the radio" && held?.fix == "Release it or check its cable.")
        let down = only(.noPower) { $0.transmit.keyRefusedText = "Release the key or foot switch, then press it again."; $0.transmit.keyRefusedByKey = true }
        #expect(down?.cause == "A key or foot switch is still down" && down?.fix == "Release the key or foot switch, then press it again.")
        let busy = only(.noPower) { $0.transmit.keyRefusedText = "A recording is converting to MP4. Wait for it to finish." }
        #expect(busy?.cause == "A recording is converting to MP4" && busy?.fix == "Wait for it to finish.")
        // Trying again never helps with these.
        for why in ["This transverter is set to receive only.", "11 m is receive only."] {
            let only = only(.noPower) { $0.transmit.keyRefusedText = why }
            #expect(only?.cause == String(why.dropLast()) && only?.fix == "Tune to another band to transmit." && only?.place == .card(.bandAndMode))
        }
    }

    @Test func aTripAndACwStop() {
        let swr = only(.noPower) { $0.transmit.swrTrip = "SWR 5.2:1" }
        #expect(swr?.kind == .stopping && swr?.cause == "Lyra cut the power: SWR 5.2:1")
        let watts = only(.noPower) { $0.transmit.swrTrip = "PWR 5.2 W" }
        #expect(watts?.cause == "Lyra cut the power: 5.2 W is over your limit" && watts?.place == .settings("pagain"))
        #expect(watts?.fix.contains("protects your amplifier") == true)
        let both = only(.cwWontSend) { cw(&$0); $0.transmit.swrTrip = "SWR 5.2:1"; $0.transmit.cwStopText = TransmitProblemTests.stopped }
        #expect(both?.cause == "Stopped: SWR 5.2:1" && both?.fix == "Check the antenna, then key again.")
    }

    /// The words these rules know the engine's locks by are the engine's.
    @Test func theEngineStillSaysIt() throws {
        let file = SwiftRangeSource.root.deletingLastPathComponent().appending(path: "src/engine/TxRules.cpp")
        let rules = try String(contentsOf: file, encoding: .utf8)
        for words in W.Lock.allCases.compactMap(\.engine) { #expect(rules.contains("\"\(words)\""), "\(words)") }
    }

    // MARK: No power

    @Test(arguments: [W.Problem.noPower, .cwWontSend]) func theAmplifierSwitchedOff(_ p: W.Problem) {
        let f = find(p) { if p == .cwWontSend { cw(&$0) }; $0.transmit.paCapture = false }
        #expect(f.count == 1 && f[0].kind == .stopping && f[0].place == .card(.transmitMeters))
        #expect(find(p) { if p == .cwWontSend { cw(&$0) }; $0.transmit.paCapture = false; $0.connection.protocolVersion = 2 }.isEmpty)
    }

    @Test(arguments: [RadioMode.cwl, .cwu]) func tuneMakesNoPowerInCw(_ mode: RadioMode) {
        let f = only(.noPower) { $0.main.mode = mode }
        #expect(only(.noPower, W.Facts(tuneOn: true)) { $0.main.mode = mode; $0.transmit.state = .onAir }?.kind == .stopping)
        // The key does make power there.
        #expect(f?.kind == .check && f?.cause == "TUNE makes no power in CW" && f?.fix.contains("LSB or USB") == true && f?.place == .card(.bandAndMode))
        #expect(find(.noPower) { $0.main.mode = mode; $0.connection.protocolVersion = 2 }.isEmpty)
        // The key is making power as we look.
        #expect(find(.noPower) { $0.main.mode = mode; $0.transmit.state = .onAir; $0.transmit.fwdPowerW = 4 }.isEmpty)
    }

    /// An old ANAN speaks Protocol 1 too, and nothing here tells it from a Hermes Lite 2.
    @Test func whatOnlyAHermesLiteDoesIsSaidOfIt() {
        #expect(only(.noPower) { $0.transmit.paCapture = false }?.fix.hasPrefix("On a Hermes Lite 2 ") == true)
        #expect(only(.noPower) { $0.main.mode = .cwu }?.fix.hasPrefix("A Hermes Lite 2 ") == true)
        #expect(only(.weakReceive) { $0.frontEnd.selectedInput = "Alt" }?.cause == "The receive input is set to Alt, not the main antenna")
    }

    @Test func aMicrophoneSetToADigitalModesApp() {
        let f = only(.noPower, W.Facts(micSource: "tci"))
        #expect(f?.kind == .check && f?.fix.contains("Mic") == true && f?.place == .card(.levels))
        #expect(find(.noPower, W.Facts(micSource: "tci")) { $0.main.mode = .digu }.isEmpty)
        #expect(find(.noPower, W.Facts(micSource: "micpc")).isEmpty)
    }

    @Test func aQuietMicrophoneOnTheAir() {
        func quiet(_ s: inout RadioSnapshot) { s.transmit.state = .onAir; s.transmit.micLevelDb = -90 }
        #expect(only(.noPower, change: quiet)?.cause == "Hardly any sound is reaching the transmitter")
        #expect(find(.noPower, W.Facts(tuneOn: true), quiet).isEmpty && find(.noPower, W.Facts(twoToneOn: true), quiet).isEmpty)
        #expect(find(.noPower) { quiet(&$0); $0.transmit.micLevelDb = -20 }.isEmpty)
        #expect(find(.noPower) { $0.transmit.micLevelDb = -90 }.isEmpty)
    }
    private func only(_ p: W.Problem, change: (inout RadioSnapshot) -> Void) -> W.Finding? { only(p, W.Facts(), change) }

    @Test func micGainTurnedDown() {
        #expect(only(.noPower) { $0.transmit.micGainDb = -35 }?.cause == "Mic is turned far down, to \u{2212}35 dB")
        #expect(find(.noPower) { $0.transmit.micGainDb = -35; $0.main.mode = .digu }.isEmpty)
    }

    @Test func lowDriveAndTuneAtZero() {
        #expect(only(.noPower) { $0.transmit.drivePct = 5 }?.cause == "Drive is only 5%")
        #expect(only(.noPower, W.Facts(tuneDriveMode: 1)) { $0.transmit.tunePct = 0 }?.cause == "Tune is at 0%")
        #expect(only(.noPower, W.Facts(tuneDriveMode: 2, fixedTunePct: 0))?.place == .settings("tx"))
        // TUNE follows the Drive slider then.
        #expect(find(.noPower, W.Facts(tuneDriveMode: 0)) { $0.transmit.tunePct = 0 }.isEmpty)
    }

    /// TUNE can have a drive of its own, so then the Drive slider stops only the rest.
    @Test func noDriveButTuneHasItsOwn() {
        let own = [W.Facts(tuneDriveMode: 1), W.Facts(tuneDriveMode: 2, fixedTunePct: 25)]
        func drive(_ facts: W.Facts, _ change: (inout RadioSnapshot) -> Void = { _ in }) -> W.Finding? { find(.noPower, facts) { $0.transmit.drivePct = 0; $0.transmit.tunePct = 25; change(&$0) }.first { $0.cause.hasPrefix("Drive is at 0%") } }
        for var facts in own {
            #expect(drive(facts)?.kind == .check && drive(facts)?.cause == "Drive is at 0%, which stops everything but TUNE")
            // Anything else that is on the air is stopped by it.
            #expect(drive(facts) { $0.transmit.state = .onAir }?.kind == .stopping)
            facts.tuneOn = true
            #expect(drive(facts) { $0.transmit.state = .onAir }?.kind == .check)
            // In CW TUNE makes none either.
            #expect(drive(facts) { cw(&$0) }?.cause == "Drive is at 0%" && drive(facts) { cw(&$0) }?.kind == .stopping)
            #expect(only(.cwWontSend, facts) { cw(&$0); $0.transmit.drivePct = 0 }?.kind == .stopping)
        }
        // TUNE at 0% too, or on the Drive slider.
        #expect(drive(W.Facts(tuneDriveMode: 1)) { $0.transmit.tunePct = 0 }?.kind == .stopping)
        #expect(drive(W.Facts())?.kind == .stopping)
    }

    @Test func aPowerLimit() {
        #expect(only(.noPower, W.Facts(powerLimitW: 1)) { $0.transmit.ratedPowerW = 5 }?.cause == "Lyra holds the power to 1 W")
        #expect(find(.noPower, W.Facts(powerLimitW: 5)) { $0.transmit.ratedPowerW = 5 }.isEmpty)
    }

    @Test func aTransverterWithTheAmplifierOff() {
        let f = only(.noPower) {
            $0.band.transverters = [Transverter(slot: 0, name: "2 m", lowHz: 144_000_000, highHz: 148_000_000, receiveOnly: false, paOff: true)]
            $0.repeater.txHz = 144_200_000
        }
        #expect(f?.kind == .check && f?.place == .settings("transverters"))
    }

    @Test(arguments: [W.Problem.noPower, .cwWontSend]) func whereItWouldTransmit(_ p: W.Problem) {
        func check(_ change: (inout RadioSnapshot) -> Void) -> W.Finding? { only(p) { if p == .cwWontSend { cw(&$0) }; change(&$0) } }
        #expect(check { $0.repeater.txOutside = true; $0.repeater.txHz = 7_400_000 }?.cause == "You would transmit outside the band, on 7.4000 MHz")
        #expect(check { $0.main.splitTx = true; $0.repeater.txHz = 7_185_000 }?.cause == "Split is on, so you transmit on 7.1850 MHz")
        #expect(check { $0.main.xitEnabled = true; $0.main.xitOffsetHz = 500 }?.cause == "XIT is on, so you transmit 500 Hz higher")
        // A repeater's shift is a split that was asked for.
        #expect(find(p) { if p == .cwWontSend { cw(&$0) }; $0.main.splitTx = true; $0.repeater.on = true }.isEmpty)
    }

    // MARK: CW

    @Test func cwNeedsACwMode() {
        let f = only(.cwWontSend)
        #expect(f?.kind == .stopping && f?.cause == "The radio is in LSB" && f?.place == .card(.bandAndMode))
    }

    /// Transmit takes the main receiver's mode, whichever has the focus.
    @Test func theMainReceiversModeCounts() {
        #expect(find(.cwWontSend) { cw(&$0); $0.sub.enabled = true; $0.session.focused = .sub }.isEmpty)
    }

    // MARK: Weak or distorted

    @Test func overload() {
        let auto = only(.weakReceive) { $0.frontEnd.overloadTier = .sustained; $0.frontEnd.autoLna = true; $0.frontEnd.lnaDb = 30 }
        // Finding the edge now and then is how Auto works, so it is no certain cause.
        #expect(auto?.kind == .check && auto?.cause.contains("Auto gain") == true && auto?.place == .card(.noiseAndLevels))
        let hand = only(.weakReceive) { $0.frontEnd.overloadTier = .sustained; $0.frontEnd.autoLna = false; $0.frontEnd.lnaDb = 30 }
        #expect(hand?.kind == .stopping && hand?.place == .card(.receiver))
        // Nothing left to turn down.
        let floor = only(.weakReceive) { $0.frontEnd.overloadTier = .sustained; $0.frontEnd.autoLna = true; $0.frontEnd.lnaDb = -9 }
        #expect(floor?.kind == .stopping && floor?.fix.contains("attenuator") == true)
        let recent = only(.weakReceive) { $0.frontEnd.overloadTier = .recent; $0.frontEnd.autoLna = false }
        #expect(recent?.kind == .check)
    }

    /// There the front end's dB is attenuation: more of it is the cure, and one clipped reading is enough for red.
    @Test func overloadOnProtocol2() {
        func p2(_ tier: OverloadTier, auto: Bool, _ db: Int) -> W.Finding? {
            only(.weakReceive) { $0.connection.protocolVersion = 2; $0.frontEnd.lnaRange = 0...31; $0.frontEnd.overloadTier = tier; $0.frontEnd.autoLna = auto; $0.frontEnd.lnaDb = db }
        }
        let hand = p2(.sustained, auto: false, 0)
        #expect(hand?.cause == "The receiver reports an overload, with 0 dB of attenuation" && hand?.fix.contains("add attenuation") == true && hand?.place == .card(.receiver))
        let auto = p2(.sustained, auto: true, 12)
        #expect(auto?.cause == "The receiver reports an overload, with 12 dB of attenuation" && auto?.fix.contains("adds attenuation by itself") == true)
        let most = p2(.sustained, auto: true, 30)
        #expect(most?.fix.contains("attenuation is already high") == true)
        let recent = p2(.recent, auto: false, 0)
        #expect(recent?.cause == "The receiver was overloaded a moment ago" && recent?.fix.contains("add attenuation") == true)
        for f in [hand, auto, most, recent] {
            #expect(f?.kind == .check)
            #expect(f.map { !($0.cause + $0.fix).contains("ower LNA") && !$0.cause.contains("LNA") } == true)
        }
        #expect(find(.weakReceive) { $0.connection.protocolVersion = 2; $0.frontEnd.overloadTier = .recent; $0.frontEnd.autoLna = true; $0.frontEnd.lnaDb = 12 }.isEmpty)
    }

    /// With "creep gain back" off in Settings, Auto only ever turns the LNA down.
    @Test func anAutoGainThatDoesNotClimb() {
        let facts = W.Facts(autoClimbs: false)
        func auto(_ tier: OverloadTier, _ db: Int) -> W.Finding? { only(.weakReceive, facts) { $0.frontEnd.autoLna = true; $0.frontEnd.overloadTier = tier; $0.frontEnd.lnaDb = db } }
        let over = auto(.sustained, 30)
        #expect(over?.kind == .stopping && over?.cause == "The receiver is overloaded, with the LNA at +30 dB" && over?.fix.contains("Auto gain turns it down") == true)
        #expect(auto(.quiet, 44)?.cause == "LNA gain is high, at +44 dB")
        #expect(auto(.quiet, -6)?.fix.contains("raises it again") == false)
        #expect(only(.weakReceive) { $0.frontEnd.autoLna = true; $0.frontEnd.lnaDb = -6 }?.fix.contains("raises it again") == true)
    }

    /// Whatever the hold, and whether the overload is there now or only remembered.
    @Test(arguments: [1, 4, 5, 6, 60]) func autoFindingTheEdgeIsOnlyWorthChecking(_ hold: Int) {
        for now in [true, false] {
            let f = only(.weakReceive, W.Facts(autoHoldS: hold, overloadIsNow: now)) { $0.frontEnd.autoLna = true; $0.frontEnd.overloadTier = .sustained; $0.frontEnd.lnaDb = 30 }
            #expect(f?.kind == .check && f?.cause == "Auto gain raises the LNA until the receiver overloads")
        }
    }

    /// Where Auto can't help, or never climbs back, an overload is the cause while it lasts. By hand it is one until it is put right.
    @Test func aRememberedOverloadUnderAutoIsOnlyWorthChecking() {
        func kind(now: Bool, auto: Bool, climbs: Bool = true, _ db: Int) -> W.Finding.Kind? {
            only(.weakReceive, W.Facts(autoClimbs: climbs, overloadIsNow: now)) { $0.frontEnd.autoLna = auto; $0.frontEnd.overloadTier = .sustained; $0.frontEnd.lnaDb = db }?.kind
        }
        #expect(kind(now: true, auto: true, -9) == .stopping && kind(now: false, auto: true, -9) == .check)
        #expect(kind(now: true, auto: true, climbs: false, 30) == .stopping && kind(now: false, auto: true, climbs: false, 30) == .check)
        #expect(kind(now: false, auto: false, 30) == .stopping && kind(now: false, auto: false, -9) == .stopping)
    }

    @Test func autoGainNearItsTop() {
        let f = only(.weakReceive) { $0.frontEnd.autoLna = true; $0.frontEnd.lnaDb = 44 }
        #expect(f?.kind == .check && f?.cause == "Auto gain has raised the LNA to +44 dB")
        #expect(find(.weakReceive) { $0.frontEnd.autoLna = false; $0.frontEnd.lnaDb = 44 }.isEmpty)
    }

    @Test func lowGain() {
        #expect(only(.weakReceive) { $0.frontEnd.autoLna = false; $0.frontEnd.lnaDb = -6 }?.cause == "LNA gain is low, at \u{2212}6 dB")
        #expect(find(.weakReceive) { $0.frontEnd.lnaDb = 0; $0.connection.protocolVersion = 2 }.isEmpty)
    }

    @Test func aNarrowFilter() {
        let voice = only(.weakReceive) { $0.main.filterHz = 1500 }
        #expect(voice?.kind == .check && voice?.cause == "The filter is narrow for LSB, at 1500 Hz" && voice?.place == .card(.filter))
        #expect(find(.weakReceive) { cw(&$0) }.isEmpty)
        #expect(only(.weakReceive) { cw(&$0); $0.main.filterHz = 50 } != nil)
        #expect(only(.weakReceive) { $0.main.mode = .am; $0.main.filterHz = 3000 } != nil)
        #expect(find(.weakReceive) { $0.main.mode = .digu; $0.main.filterHz = 500 }.isEmpty)
        // The one the operator is using.
        #expect(only(.weakReceive) { $0.sub.enabled = true; $0.session.focused = .sub; $0.sub.filterHz = 1500 }?.cause.contains("USB") == true)
    }

    @Test func ritMovesWhatYouHear() {
        #expect(only(.weakReceive) { $0.main.ritEnabled = true; $0.main.ritOffsetHz = -120 }?.cause == "RIT is on, so you hear 120 Hz below the dial")
        #expect(find(.weakReceive) { $0.main.ritEnabled = true }.isEmpty)
    }

    @Test func filtersThatEatTheSignal() {
        func on(_ ids: Set<String>, _ s: inout RadioSnapshot) { s.dsp.toggles = s.dsp.toggles.map { QuickToggle(id: $0.id, label: $0.label, isOn: ids.contains($0.id)) } }
        #expect(only(.weakReceive) { cw(&$0); on(["ANF"], &$0) }?.cause == "ANF is on, and it removes CW")
        #expect(find(.weakReceive) { on(["ANF"], &$0) }.isEmpty)
        #expect(only(.weakReceive) { on(["NR", "LMS"], &$0) }?.cause == "More than one noise reduction is on")
        #expect(only(.weakReceive) { on(["NNR"], &$0); $0.dsp.noiseApply = true } != nil)
        #expect(find(.weakReceive) { on(["NNR"], &$0) }.isEmpty)
    }

    @Test func theOtherAntennaInput() {
        let f = only(.weakReceive) { $0.frontEnd.selectedInput = "Alt" }
        #expect(f?.kind == .check && f?.place == .settings("hardware"))
    }

    /// AGC brings signals up to full scale, so anything well above it is cut off.
    @Test func soundTurnedUpUntilItClips() {
        #expect(only(.weakReceive) { $0.audio.afGainDb = 30; $0.audio.volume = 0.9 }?.cause == "The sound is turned up until it distorts")
        #expect(find(.weakReceive) { $0.audio.afGainDb = 30; $0.audio.volume = 0.5 }.isEmpty)
        #expect(find(.weakReceive) { $0.audio.afGainDb = 30; $0.audio.volume = 0.9; $0.main.agc = .off }.map(\.cause) == ["AGC is off"])
        // The engine turns the radio's own jack down by 10.5 dB before it cuts off.
        #expect(find(.weakReceive) { $0.audio.afGainDb = 20; $0.audio.volume = 0.9; $0.audio.outputDeviceIndex = 0 }.isEmpty)
        #expect(find(.weakReceive) { $0.audio.afGainDb = 30; $0.audio.volume = 0.9; $0.audio.outputDeviceIndex = 0 }.count == 1)
    }

    // MARK: No spectrum

    @Test func theSpectrumCard() {
        let shut = only(.noSpectrum, W.Facts(spectrumShown: false))
        #expect(shut?.kind == .stopping && shut?.place == .card(.spectrum))
        #expect(only(.noSpectrum, W.Facts(spectrumShare: 0.1))?.kind == .check)
        let floor = only(.noSpectrum) { $0.display.dbRange = DbRange(floor: -70, ceiling: 40, auto: false) }
        #expect(floor?.kind == .check && floor?.fix.contains("Noise floor") == true)
        #expect(find(.noSpectrum) { $0.display.dbRange = DbRange(floor: -70, ceiling: 40, auto: true) }.isEmpty)
        // On the air it has a range of its own, from -80 dB.
        let onAir = only(.noSpectrum) { $0.transmit.state = .onAir; $0.display.txAxis = true; $0.display.dbRange = DbRange(floor: -80, ceiling: 20, auto: false) }
        #expect(onAir?.kind == .check && onAir?.cause.contains("your own signal") == true)
    }

    // MARK: All of them

    /// What stops it comes first, in the order the engine asks, and each cause once.
    @Test func order() {
        let all = find(.noPower, W.Facts(micSource: "tci")) {
            $0.main.splitTx = true
            $0.transmit.drivePct = 0
            $0.transmit.txLive = false
            $0.transmit.state = .blocked("TX inhibited")
            $0.transmit.paCapture = false
        }
        #expect(all.map(\.cause).prefix(4) == ["TX Inhibit is on", "TX is off", "Drive is at 0%", "The radio\u{2019}s power amplifier is switched off"])
        let kinds = all.map(\.kind)
        let stoppingFirst = kinds.sorted { (a, b) -> Bool in a == .stopping && b == .check }
        #expect(kinds == stoppingFirst)
        #expect(all.count == 6 && Set(all.map(\.id)).count == all.count)
    }

    /// Fixing one takes it away and leaves the rest.
    @Test func aFixedCauseGoes() {
        #expect(find(.noSound) { $0.audio.muted = true; $0.dsp.squelchOn = true; $0.dsp.squelchLevel = 0.3 }.count == 2)
        #expect(find(.noSound) { $0.dsp.squelchOn = true; $0.dsp.squelchLevel = 0.3 }.count == 1)
    }

    /// Whole sentences to read, and no page that Settings doesn't have.
    @Test func theWords() {
        let broken: (inout RadioSnapshot) -> Void = {
            $0.audio.muted = true; $0.dsp.squelchOn = true; $0.dsp.squelchLevel = 0.5; $0.main.agc = .off; $0.frontEnd.overloadTier = .sustained
            $0.transmit.txLive = false; $0.transmit.paCapture = false; $0.transmit.state = .blocked("TX inhibited"); $0.main.splitTx = true
            $0.frontEnd.selectedInput = "Alt"; $0.audio.outputDeviceIndex = 0; $0.transmit.swrTrip = "PWR 5.2 W"
        }
        for p in W.Problem.allCases {
            for f in find(p, W.Facts(micSource: "tci", spectrumShown: false), broken) {
                #expect(!f.cause.hasSuffix(".") && f.fix.hasSuffix("."), "\(f)")
                if case .settings(let id) = f.place { #expect(SettingsCatalog.together.contains { $0.id == id }, "\(id)") }
            }
        }
    }

    // MARK: Overloads that come and go

    private func radio(_ tier: OverloadTier?, auto: Bool = true, onAir: Bool = false, lna: Int = 20, hz: Int64 = 7_185_000) -> RadioSnapshot {
        var s = Self.well
        (s.frontEnd.lnaDb, s.main.frequencyHz) = (lna, hz)
        s.frontEnd.overloadTier = tier
        s.frontEnd.autoLna = auto
        s.transmit.state = onAir ? .onAir : .idle
        return s
    }

    /// With Auto on the engine says overload for a tenth of a second, every 12 to 16 s, and it must not flicker.
    @Test func overloadDoesNotFlicker() {
        var m = OverloadMemory()
        let facts = W.Facts()
        m.update(radio(.sustained), at: 0)
        m.update(radio(.recent), at: 0.1)
        m.update(radio(.quiet), at: 0.5)
        #expect(m.worst(facts, at: 0.5) == .sustained && m.worst(facts, at: 21) == .sustained)
        #expect(m.worst(facts, at: 21.6) == .quiet)
        // Switching Auto off is the first half of the fix.
        m.update(radio(.quiet, auto: false), at: 14)
        #expect(m.worst(facts, at: 14) == .quiet)
        // The radio has stopped reporting, and starts again.
        m.update(radio(.sustained), at: 30)
        m.update(radio(nil), at: 30.1)
        #expect(m.worst(facts, at: 30.1) == nil)
        m.update(radio(.quiet), at: 31)
        #expect(m.worst(facts, at: 31) == .quiet)
    }

    /// Auto climbs back the 3 dB, or one more, and its steps come a little late: found again then, it never went away.
    @Test(arguments: [1, 4, 10, 60]) func anOverloadThatAutoKeepsFindingStays(_ hold: Int) {
        for steps in [3, 4] {
            var m = OverloadMemory(), t = 0.0
            let every = Double(steps) * (Double(hold) + 0.2) + 0.5
            for _ in 0..<4 {
                m.update(radio(.sustained), at: t)
                m.update(radio(.recent), at: t + 0.1)
                m.update(radio(.quiet), at: t + 0.6)
                t += every
                #expect(m.worst(W.Facts(autoHoldS: hold), at: t) == .sustained, "hold \(hold), \(steps) steps")
            }
        }
    }

    /// The red light goes on and off by tenths of a second, and that is still now.
    @Test func whetherAnOverloadIsNow() {
        var m = OverloadMemory()
        #expect(!m.isNow(at: 0))
        m.update(radio(.sustained), at: 10)
        #expect(m.isNow(at: 10) && m.isNow(at: 30))
        m.update(radio(.recent), at: 30)
        #expect(m.isNow(at: 30.9) && !m.isNow(at: 31.1))
        #expect(m.worst(W.Facts(), at: 31.1) == .sustained)
    }

    /// Another band has other signals. What the engine still says of the old one is not remembered either.
    @Test(arguments: [true, false]) func anotherBandStartsAfresh(_ auto: Bool) {
        var m = OverloadMemory()
        m.update(radio(.sustained, auto: auto), at: 0)
        m.update(radio(.quiet, auto: auto), at: 2)
        // Tuning within the band keeps it.
        m.update(radio(.quiet, auto: auto, hz: 7_040_000), at: 2.5)
        #expect(m.worst(W.Facts(), at: 2.5) == .sustained)
        m.update(radio(.quiet, auto: auto, hz: 14_200_000), at: 3)
        #expect(m.worst(W.Facts(), at: 3) == .quiet)
        // The red light is still on as the band changes, and goes out through amber.
        m.update(radio(.sustained, auto: auto, hz: 14_200_000), at: 10)
        m.update(radio(.sustained, auto: auto, hz: 21_200_000), at: 12)
        m.update(radio(.recent, auto: auto, hz: 21_200_000), at: 12.1)
        m.update(radio(.quiet, auto: auto, hz: 21_200_000), at: 12.6)
        #expect(m.worst(W.Facts(), at: 12.6) == .quiet)
        // One that the new band makes counts at once.
        m.update(radio(.sustained, auto: auto, hz: 21_200_000), at: 12.8)
        m.update(radio(.quiet, auto: auto, hz: 21_200_000), at: 12.9)
        #expect(m.worst(W.Facts(), at: 13.5) == .sustained)
        // So does one that never stopped.
        m.update(radio(.sustained, auto: auto, hz: 21_200_000), at: 40)
        m.update(radio(.sustained, auto: auto, hz: 28_400_000), at: 41)
        m.update(radio(.quiet, auto: auto, hz: 28_400_000), at: 44)
        #expect(m.worst(W.Facts(), at: 45) == .sustained)
    }

    /// With Auto off only the operator, or a change of band, moves the LNA.
    @Test func turningTheLnaByHandStartsAfresh() {
        var m = OverloadMemory()
        m.update(radio(.sustained, auto: false, lna: 30), at: 0)
        m.update(radio(.sustained, auto: false, lna: 20), at: 5)
        // The red light is still on, so it is still said.
        #expect(m.worst(W.Facts(), at: 5) == .sustained)
        m.update(radio(.recent, auto: false, lna: 20), at: 5.1)
        m.update(radio(.quiet, auto: false, lna: 20), at: 5.6)
        #expect(m.worst(W.Facts(), at: 5.6) == .quiet)
    }

    /// Auto's own steps look just like the operator's, so with Auto on none of them clears it.
    @Test func autosStepsKeepIt() {
        var m = OverloadMemory()
        m.update(radio(.sustained, lna: 30), at: 0)
        m.update(radio(.recent, lna: 27), at: 0.1)
        m.update(radio(.quiet, lna: 27), at: 0.6)
        m.update(radio(.quiet, lna: 28), at: 4.7)
        #expect(m.worst(W.Facts(), at: 5) == .sustained)
        // The last of them can come together with Auto going off.
        m.update(radio(.sustained, lna: 28), at: 20)
        m.update(radio(.quiet, auto: false, lna: 25), at: 20.1)
        #expect(m.worst(W.Facts(), at: 20.2) == .sustained)
    }

    /// By hand it lasts, without another change to say so, and once it is put right that shows soon.
    @Test func anOverloadByHandLastsAsLongAsItLasts() {
        var m = OverloadMemory()
        m.update(radio(.sustained, auto: false), at: 0)
        #expect(m.worst(W.Facts(), at: 60) == .sustained)
        m.update(radio(.recent, auto: false), at: 60)
        m.update(radio(.quiet, auto: false), at: 60.4)
        #expect(m.worst(W.Facts(), at: 62.9) == .sustained)
        #expect(m.worst(W.Facts(), at: 63.1) == .recent)
        #expect(m.worst(W.Facts(), at: 63.5) == .quiet)
    }

    /// Auto climbs the 3 dB it backed off at one dB for each hold. One that never climbs has nothing to wait for.
    @Test func theMemoryIsAsLongAsAutosClimb() {
        var m = OverloadMemory()
        m.update(radio(.sustained), at: 0)
        m.update(radio(.quiet), at: 0.1)
        #expect(m.worst(W.Facts(autoHoldS: 10), at: 45) == .sustained && m.worst(W.Facts(autoHoldS: 10), at: 45.2) == .quiet)
        #expect(m.worst(W.Facts(autoHoldS: 1), at: 9) == .sustained && m.worst(W.Facts(autoHoldS: 1), at: 9.2) == .quiet)
        #expect(m.worst(W.Facts(autoClimbs: false), at: 3) == .sustained && m.worst(W.Facts(autoClimbs: false), at: 4) == .quiet)
    }

    /// The engine reports the clipping of the operator's own signal too, and for about half a second after it.
    @Test func ourOwnSignalIsNoOverload() {
        var m = OverloadMemory()
        m.update(radio(.sustained), at: 0)
        m.update(radio(.sustained, onAir: true), at: 1)
        #expect(m.worst(W.Facts(), at: 1) == .quiet)
        m.update(radio(.recent, onAir: true), at: 5)
        m.update(radio(.sustained, onAir: true), at: 6)
        m.update(radio(.sustained), at: 7)
        #expect(m.worst(W.Facts(), at: 7) == .quiet)
        m.update(radio(.recent), at: 7.1)
        m.update(radio(.quiet), at: 7.8)
        #expect(m.worst(W.Facts(), at: 7.8) == .quiet && m.worst(W.Facts(), at: 10) == .quiet)
        // One that goes on is the band's.
        m.update(radio(.sustained, onAir: true), at: 20)
        m.update(radio(.sustained), at: 21)
        #expect(m.worst(W.Facts(), at: 21.9) == .quiet && m.worst(W.Facts(), at: 23) == .sustained)
        m.update(radio(.quiet), at: 24)
        #expect(m.worst(W.Facts(), at: 24) == .sustained)
    }

    // MARK: What the desk hands to the rules

    /// Lets the watch's own tasks run.
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    /// Nobody asks while the window is closed, and the overload has come and gone by the time it opens.
    @Test func theWatchSeesAnOverloadThatNobodyAskedAbout() async {
        let engine = FakeEngineFacade()
        (engine.state.link.running, engine.state.link.datagramsPerSec) = (true, 380)
        engine.state.radio.rx1Hz = 7_185_000
        (engine.state.frontEnd.lnaDb, engine.state.frontEnd.autoLna) = (30, true)
        var clock = 100.0
        let backend = LiveRadioBackend(facade: engine, startTimer: false)
        let watch = OverloadFollower(backend) { clock }
        #expect(backend.snapshot.connection.phase == .streaming)
        func says(_ tier: Int, at t: Double) async {
            clock = t
            engine.state.frontEnd.adcOverloadTier = tier
            engine.fire(.radio)
            await settle()
        }
        // Twice, since a watch that stops after the first change sees the first one only.
        for start in [101.0, 201] {
            await says(2, at: start)
            await says(1, at: start + 0.1)
            await says(0, at: start + 0.6)
            clock = start + 10
            #expect(backend.snapshot.frontEnd.overloadTier == .quiet)
            var facts = W.Facts()
            #expect(watch.radio(&facts).frontEnd.overloadTier == .sustained && !facts.overloadIsNow)
            clock = start + 60
            facts = W.Facts()
            #expect(watch.radio(&facts).frontEnd.overloadTier == .quiet)
        }
        await says(2, at: 300)
        var facts = W.Facts(overloadIsNow: false)
        #expect(watch.radio(&facts).frontEnd.overloadTier == .sustained && facts.overloadIsNow)
    }

    /// Each fact from its setting, and none from a wrong name: those read as the default.
    @Test func theFactsComeFromSettings() {
        let backend = MockSettingsBackend()
        let store = SettingsStore(backend: backend)
        var facts = W.Facts()
        facts.read(store)
        #expect(facts.autoClimbs && facts.autoHoldS == 4 && facts.mutesOnTransmit && facts.powerLimitW == 0)
        for (key, value) in [("micSource", SettingValue.string("tci")), ("tuneDriveMode", .int(2)), ("fixedTuneDrivePct", .int(35))] { backend.values[key] = value }
        backend.pageValues = ["hw.autoLnaUndo": .bool(false), "hw.autoLnaHoldSec": .int(12), "hw.autoMuteOnTx": .bool(false), "pa.maxOutputW": .double(3)]
        store.refreshAll()
        facts.read(store)
        #expect(facts.micSource == "tci" && facts.tuneDriveMode == 2 && facts.fixedTunePct == 35)
        #expect(!facts.autoClimbs && facts.autoHoldS == 12 && !facts.mutesOnTransmit)
        // A cap does nothing until it is armed.
        #expect(facts.powerLimitW == 0)
        backend.pageValues["pa.capArmed"] = .bool(true)
        facts.read(store)
        #expect(facts.powerLimitW == 3)
    }

    /// The engine answers to those names.
    @Test func theEngineKnowsTheFactsNames() throws {
        let hardware = try #require(SwiftRangeSource.source("../src/bridge/settings_page_hardware.cpp"))
        for key in ["hw.autoLnaUndo", "hw.autoLnaHoldSec", "hw.autoMuteOnTx"] { #expect(hardware.contains("bind(t, \"\(key)\""), "\(key)") }
        let power = try #require(SwiftRangeSource.source("../src/bridge/settings_page_pagain.cpp"))
        for key in ["pa.maxOutputW", "pa.capArmed"] { #expect(power.contains("t.entries[\"\(key)\"]"), "\(key)") }
    }

    // MARK: The engine

    /// A new engine as the live console reads it, once the operator has chosen a speaker and switched transmit on.
    @Test func allIsWellOnTheEnginesDefaults() {
        var e = EngineState.idle
        e.bands = [EngineBand(name: "40m", lowHz: 7_000_000, highHz: 7_300_000, defaultHz: 7_074_000)]
        // Where each default comes from: the constructors of HL2Stream, WdspEngine and Prefs.
        e.radio.rx1Hz = 7_074_000
        e.radio.vfoBHz = 7_074_000
        e.filter.mode = "USB"
        e.filter.rxBandwidth = 2400
        (e.frontEnd.lnaDb, e.frontEnd.autoLna) = (19, true)
        (e.audio.volume, e.audio.volumeRx2, e.audio.afGainDb) = (0.65, 0.65, 0)
        e.audio.outputDevices = ["HL2 audio jack (AK4951)", "MacBook Pro Speakers"]
        (e.dsp.agcMode, e.dsp.agcThreshDb, e.dsp.agcMaxGainDb, e.dsp.squelchThreshold) = ("med", -100, 80, 0.2)
        e.meters.sMeterDbm = -110
        e.controls.txLive = true
        func found(_ p: W.Problem) -> [String] {
            let s = LiveSnapshotMapper.snapshot(from: e, phase: .streaming, vfoLocked: false, now: Date(timeIntervalSince1970: 1_795_425_449), timeZone: .gmt)
            return W.findings(p, s).map(\.cause)
        }
        // The sound starts on the radio's jack, the drive at 0% and the PA off.
        #expect(found(.noSound) == ["Sound goes to the radio\u{2019}s own headphone jack, not to this Mac"])
        #expect(found(.noPower) == ["Drive is at 0%", "The radio\u{2019}s power amplifier is switched off"])
        e.audio.outputDeviceIndex = 1
        (e.transmit.driveRaw, e.transmit.tuneDrivePct, e.controls.paEnabled) = (255, 25, true)
        for p in W.Problem.allCases where p != .cwWontSend { #expect(found(p).isEmpty, "\(p): \(found(p))") }
        (e.filter.mode, e.filter.rxBandwidth) = ("CWU", 250)
        #expect(found(.cwWontSend).isEmpty && found(.weakReceive).isEmpty)
    }

    /// The edges where the engine refuses 11 m are the ones used here.
    @Test func elevenMetersEdges() throws {
        let file = SwiftRangeSource.root.deletingLastPathComponent().appending(path: "src/hl2_stream.cpp")
        let engine = try String(contentsOf: file, encoding: .utf8)
        let edges = try #require(engine.firstMatch(of: /elevenRxOnly_ && hz >= (\d+)u && hz <= (\d+)u/))
        let low = try #require(Int64(edges.1)), high = try #require(Int64(edges.2))
        for (hz, blocked) in [(low - 1, false), (low, true), (high, true), (high + 1, false)] {
            #expect(find(.noPower) { $0.repeater.txHz = hz }.contains { $0.cause == "11 m is receive only" } == blocked, "\(hz)")
        }
    }
}
