import Foundation

/// Lyra Glass's "What's wrong?": the operator picks a problem, and this says from the radio's state what is likely to
/// cause it and how to put it right. It only reads. Each rule follows what the engine does with that setting, and one
/// that the state can't settle is `.check`, never `.stopping`: a wrong answer is worse than none.
enum WhatsWrong {
    enum Problem: String, CaseIterable, Identifiable, Sendable {
        case noSound, noPower, cwWontSend, weakReceive, noSpectrum
        nonisolated var id: String { rawValue }
        nonisolated var title: String {
            switch self {
            case .noSound: "No sound"
            case .noPower: "No power out"
            case .cwWontSend: "CW won\u{2019}t send"
            case .weakReceive: "Weak or distorted receive"
            case .noSpectrum: "No spectrum"
            }
        }
    }

    struct Finding: Equatable, Identifiable, Sendable {
        enum Kind: Equatable, Sendable { case stopping, check }
        var kind: Kind
        var cause: String
        var fix: String
        /// Where to put it right, if Lyra can open that.
        var place: Place?
        nonisolated var id: String { cause }
    }

    /// A card, or a page of Settings by its id.
    enum Place: Equatable, Sendable {
        case card(Card), settings(String)
        enum Card: Sendable { case levels, receiver, secondReceiver, noiseAndLevels, dsp, filter, frequency, bandAndMode, spectrum, transmit, transmitMeters }
    }

    /// What the snapshot doesn't hold: a few settings, and how the Spectrum card is drawn.
    struct Facts: Equatable, Sendable {
        /// "mic1" (the radio's jack), "micpc" (this Mac) or "tci" (a digital-modes app).
        var micSource = "micpc"
        /// Prefs' tune drive: 0 the Drive slider, 1 the Tune slider, 2 `fixedTunePct`.
        var tuneDriveMode = 0
        var fixedTunePct = 100
        /// The armed Max cap in watts, or 0.
        var powerLimitW = 0.0
        /// Either one sends a tone, not the microphone.
        var tuneOn = false, twoToneOn = false
        var mutesOnTransmit = true
        var radioInUse = false
        var spectrumShown = true
        /// The trace's share of the Spectrum card, over the waterfall.
        var spectrumShare = 0.5
        /// Whether Auto gain climbs back after an overload, and the seconds it waits before each dB of that.
        var autoClimbs = true, autoHoldS = 4
        /// Whether the snapshot's overload is there now, or only remembered (`OverloadMemory`).
        var overloadIsNow = true

        /// The ones that Settings has.
        @MainActor mutating func read(_ store: SettingsStore) {
            micSource = store.string("micSource")
            tuneDriveMode = store.int("tuneDriveMode")
            fixedTunePct = store.int("fixedTuneDrivePct")
            // As the engine has it: a cap does nothing until it is armed.
            powerLimitW = store.page("pa.capArmed", .bool(false)).boolValue == true ? store.page("pa.maxOutputW", .double(0)).doubleValue ?? 0 : 0
            autoClimbs = store.page("hw.autoLnaUndo", .bool(true)).boolValue ?? true
            autoHoldS = store.page("hw.autoLnaHoldSec", .int(4)).intValue ?? 4
            mutesOnTransmit = store.page("hw.autoMuteOnTx", .bool(true)).boolValue ?? true
        }
    }

    /// The likely causes, first what stops it.
    nonisolated static func findings(_ problem: Problem, _ s: RadioSnapshot, _ facts: Facts = Facts()) -> [Finding] {
        // Without data the readings are old, so nothing else is worth saying yet.
        if let link = connection(s.connection.phase, inUse: facts.radioInUse) { return [link] }
        let all = switch problem {
        case .noSound: sound(s, facts)
        case .noPower: power(s, facts)
        case .cwWontSend: cw(s)
        case .weakReceive: receive(s, facts)
        case .noSpectrum: spectrum(s, facts)
        }
        return all.filter { $0.kind == .stopping } + all.filter { $0.kind == .check }
    }

    private nonisolated static func stop(_ cause: String, _ fix: String, _ place: Place? = nil) -> Finding { Finding(kind: .stopping, cause: cause, fix: fix, place: place) }
    private nonisolated static func check(_ cause: String, _ fix: String, _ place: Place? = nil) -> Finding { Finding(kind: .check, cause: cause, fix: fix, place: place) }

    // MARK: The connection

    private nonisolated static func connection(_ phase: ConnectionPhase, inUse: Bool) -> Finding? {
        let taken = "Another program is using the radio"
        switch phase {
        case .streaming: return nil
        case .disconnected: return stop("The radio is not connected", "Click Connect at the top left.")
        case .discovering, .connecting, .socketOpen: return stop("Lyra is still connecting to the radio", "Wait a few seconds.")
        case .stalled:
            let again = "Then click Disconnect, and Connect."
            return inUse ? stop(taken, "Quit the other program. \(again)") : stop("No data is arriving from the radio", "Check the radio\u{2019}s power and its network cable. \(again)")
        case .error(let reason):
            return inUse ? stop(taken, "Quit the other program. Then click Connect.") : stop(reason.hasSuffix(".") ? String(reason.dropLast()) : reason, "Check the radio\u{2019}s power, its network cable and its address. Then click Connect.", .settings("hardware"))
        }
    }

    // MARK: Receiving

    private nonisolated static func sound(_ s: RadioSnapshot, _ facts: Facts) -> [Finding] {
        let a = s.audio
        var out: [Finding] = []
        // The engine mutes on MOX alone, which also gives the spectrum to the transmitter. CW without MOX, from the key
        // or typed, is on the air too, but the receiver plays on between the letters.
        if s.display.txAxis, facts.mutesOnTransmit {
            out.append(stop("The radio is transmitting, which silences the receiver", "Stop transmitting to hear the band again.", .card(.transmit)))
        }
        let silentA = a.muted || a.volume <= 0, silentB = a.muted2 || a.volume2 <= 0
        if s.sub.enabled {
            // The engine then puts VFO A on the left and VFO B on the right, each with its own volume and mute.
            let on = "Turn Mute off and raise the volume"
            if silentA, silentB {
                out.append(stop("Both receivers are muted or turned all the way down", "\(on) on the Levels card for VFO A, and on the Second Receiver card for VFO B.", .card(.levels)))
            } else if silentA {
                out.append(check("VFO A is silent, and with RX2 on it is your left side", "\(on) on the Levels card.", .card(.levels)))
            } else if silentB {
                out.append(check("VFO B is silent, and with RX2 on it is your right side", "\(on) on the Second Receiver card.", .card(.secondReceiver)))
            }
        } else {
            if a.muted { out.append(stop("Mute is on", "Click Mute on the Levels card to turn it off.", .card(.levels))) }
            if a.volume <= 0 { out.append(stop("Vol is at 0", "Raise Vol on the Levels card.", .card(.levels))) }
        }
        out += squelch(s) + replay(s)
        if a.outputDeviceIndex == 0, !a.outputDevices.isEmpty {
            // The list starts with the radio's jack, so alone it means that the Mac had nothing to offer.
            out.append(a.outputDevices.count > 1
                ? check("Sound goes to the radio\u{2019}s own headphone jack, not to this Mac", "If you listen on the Mac, choose its speaker in Settings.", .settings("audio"))
                : check("Lyra found no speaker on this Mac", "Connect one, then click Refresh beside the audio output in Settings.", .settings("audio")))
        }
        if !silentA, loudnessDb(a) <= -45 { out.append(check("Vol is low, at \(percent(a.volume))", "Raise Vol on the Levels card.", .card(.levels))) }
        if abs(a.balance) >= 0.9 {
            out.append(check("Balance is all the way to the \(a.balance < 0 ? "left" : "right")", "The other side is silent. Put Balance back in the middle on the Noise and Levels card.", .card(.noiseAndLevels)))
        }
        return out + agc(s) + noReading(s)
    }

    private nonisolated static func receive(_ s: RadioSnapshot, _ facts: Facts) -> [Finding] {
        let rx = s.focusedReceiver, front = s.frontEnd, hasLna = s.connection.protocolVersion == 1
        let cw = isCW(rx.mode), gain = ConsoleFormat.signedDb(Double(front.lnaDb))
        func on(_ f: DSPFunction) -> Bool { s.dsp.toggles.contains { $0.id == f.rawValue && $0.isOn } }
        var out = (hasLna ? overload(front, facts) : overloadP2(front)) + squelch(s) + replay(s)
        if hasLna, front.lnaDb <= 0, front.overloadTier != .sustained {
            out.append(check("LNA gain is low, at \(gain)", front.autoLna && facts.autoClimbs ? "Auto gain lowers it for strong signals, and raises it again by itself a little at a time." : "Raise LNA gain on the Receiver card. Near +20 dB is a good start.", .card(.receiver)))
        }
        if let least = leastFilterHz(rx.mode), rx.filterHz < least {
            out.append(check("The filter is narrow for \(rx.mode.rawValue), at \(rx.filterHz) Hz", "Choose a wider one on the Filter card.", .card(.filter)))
        }
        if s.main.ritEnabled, s.main.ritOffsetHz != 0 {
            let by = s.main.ritOffsetHz
            out.append(check("RIT is on, so you hear \(abs(by)) Hz \(by < 0 ? "below" : "above") the dial", "If voices sound off pitch, turn RIT off on the Frequency card.", .card(.frequency)))
        }
        out += agc(s)
        if cw, on(.anf) { out.append(check("ANF is on, and it removes CW", "It takes out steady tones. Turn ANF off on the DSP card.", .card(.dsp))) }
        if [on(.nr) || on(.nnr), on(.lms), s.dsp.noiseApply].filter({ $0 }).count > 1 {
            out.append(check("More than one noise reduction is on", "Together they can make voices sound watery. Keep one of NR, NNR, LMS and the captured noise.", .card(.dsp)))
        }
        // AGC brings signals up to full scale, and the engine cuts off what goes above it. Before that it turns the
        // radio's own jack down (kHl2OutAtten in src/wdsp_engine.cpp).
        if s.main.agc != .off, !s.audio.muted, loudnessDb(s.audio) - (s.audio.outputDeviceIndex == 0 ? 10.5 : 0) >= 6 {
            out.append(check("The sound is turned up until it distorts", "Lower AF on the Levels card, and turn up the speaker instead.", .card(.levels)))
        }
        if hasLna, front.selectedInput == "Alt" {
            out.append(check("The receive input is set to Alt, not the main antenna", "If your antenna is on the main connector, choose RF1 as the receive input in Settings.", .settings("hardware")))
        }
        return out + noReading(s)
    }

    private nonisolated static func overload(_ front: FrontEndSnapshot, _ facts: Facts) -> [Finding] {
        let gain = ConsoleFormat.signedDb(Double(front.lnaDb))
        // Auto may have put right what is only remembered.
        let sure = front.autoLna && !facts.overloadIsNow ? check : stop
        switch front.overloadTier {
        case .sustained where front.lnaDb <= -6:
            // Auto stops at -9 dB, and by hand there is little left below this.
            return [sure("The antenna\u{2019}s signal is too strong for the receiver", "The LNA gain is already low. Use an attenuator or another antenna, or move away from the strong station.", nil)]
        case .sustained where front.autoLna && facts.autoClimbs:
            // Finding the edge now and then is how it works, and it backs off in the same moment.
            return [check("Auto gain raises the LNA until the receiver overloads", "Turn Auto gain off on the Noise and Levels card. Then lower LNA gain on the Receiver card until the red light goes out.", .card(.noiseAndLevels))]
        case .sustained where front.autoLna:
            return [sure("The receiver is overloaded, with the LNA at \(gain)", "Auto gain turns it down by itself. If this stays here, reduce the signal from the antenna.", nil)]
        case .sustained:
            return [stop("The receiver is overloaded, with the LNA at \(gain)", "Lower LNA gain on the Receiver card until the red light goes out.", .card(.receiver))]
        case _ where front.autoLna && front.lnaDb >= 40:
            return [check(facts.autoClimbs ? "Auto gain has raised the LNA to \(gain)" : "LNA gain is high, at \(gain)", "Strong stations can then distort everything. Turn Auto gain off on the Noise and Levels card, and set LNA gain near +20 dB on the Receiver card.", .card(.noiseAndLevels))]
        case .recent where !front.autoLna:
            return [check("The receiver was overloaded a moment ago", "If it keeps happening, lower LNA gain on the Receiver card.", .card(.receiver))]
        default: return []
        }
    }

    /// On Protocol 2 the front end's dB is attenuation, 0 to 31, and Auto adds it. A single clipped reading is enough
    /// for the red light there, so an overload is never certain.
    private nonisolated static func overloadP2(_ front: FrontEndSnapshot) -> [Finding] {
        let how = "add attenuation. On this radio the LNA gain slider on the Receiver card does that: move it to the right."
        let cause = "The receiver reports an overload, with \(front.lnaDb) dB of attenuation"
        switch front.overloadTier {
        // Auto stops at 28 to 30.
        case .sustained where front.lnaDb >= 28: return [check(cause, "The attenuation is already high. Use another antenna, or move away from the strong station.")]
        case .sustained where front.autoLna: return [check(cause, "Auto gain adds attenuation by itself. If this stays here, reduce the signal from the antenna.")]
        case .sustained: return [check(cause, "If the red light stays on, \(how)", .card(.receiver))]
        case .recent where !front.autoLna: return [check("The receiver was overloaded a moment ago", "If it keeps happening, \(how)", .card(.receiver))]
        default: return []
        }
    }

    private nonisolated static func spectrum(_ s: RadioSnapshot, _ facts: Facts) -> [Finding] {
        let range = s.display.dbRange
        var out: [Finding] = []
        if !facts.spectrumShown {
            out.append(stop("The Spectrum card is closed, or too small to draw it", "Open it from View, or drag its corner to make it bigger.", .card(.spectrum)))
        } else if facts.spectrumShare <= 0.15 {
            out.append(check("The waterfall has nearly all of the Spectrum card", "Double-click the frequency scale between them for the usual split.", .card(.spectrum)))
        }
        if s.display.txAxis {
            // The range is then the one for transmitting, which starts at -80 dB.
            out.append(check("The spectrum shows your own signal while you transmit", "The band comes back when you stop."))
        } else if !range.auto, range.floor >= -80 {
            // Glass can't put the bottom above -70 dB; a quiet band is then below it.
            out.append(check("The spectrum is set so that only strong signals show", "Move Noise floor to the right, under the waterfall.", .card(.spectrum)))
        }
        return out + replay(s) + noReading(s)
    }

    /// Whether it is open right now the engine doesn't report.
    private nonisolated static func squelch(_ s: RadioSnapshot) -> [Finding] {
        guard s.dsp.squelchOn, s.dsp.squelchLevel != 0 else { return [] }
        return [check("Squelch is on" + (s.dsp.squelchLevel.map { ", at \(percent($0))" } ?? ""), "It silences anything weaker than its level. Turn SQ off on the DSP card, or right-click it to lower the level.", .card(.dsp))]
    }

    private nonisolated static func replay(_ s: RadioSnapshot) -> [Finding] {
        s.session.live == nil ? [] : [check("The band is replaying, so this is not live", "Click Live at the top of the window.")]
    }

    private nonisolated static func agc(_ s: RadioSnapshot) -> [Finding] {
        if s.main.agc == .off { return [check("AGC is off", "Weak signals then stay quiet and strong ones are loud. Choose Med on the Receiver card.", .card(.receiver))] }
        // The most AGC may add: about 80 dB at the usual -100 dB, and less as the level goes up.
        guard !s.dsp.autoAgc, let most = s.dsp.agcGainDb, most <= 45, let level = s.dsp.agcThresholdDbfs else { return [] }
        return [check("AGC level is high, at \(ConsoleFormat.signedDb(level))", "Weak signals then stay quiet. Lower AGC level on the Receiver card: near \u{2212}100 dB is usual.", .card(.receiver))]
    }

    /// Nothing at the meter's bottom is either no antenna or no receiver.
    private nonisolated static func noReading(_ s: RadioSnapshot) -> [Finding] {
        guard s.main.signalDbm == nil, s.transmit.state != .onAir else { return [] }
        return [check("The S-Meter reads nothing at all", "Check the antenna and its cable. If they are connected, click Disconnect, and Connect.")]
    }

    /// Vol runs from -60 dB to 0, and AF adds up to 40 dB. The radio's own jack is turned down only because it is that
    /// much louder, so to the ear this holds there too.
    private nonisolated static func loudnessDb(_ a: AudioSnapshot) -> Double { -60 * (1 - a.volume) + a.afGainDb }

    /// Below this a signal of that mode loses what makes it readable. Digital modes are often narrow on purpose.
    private nonisolated static func leastFilterHz(_ mode: RadioMode) -> Int? {
        switch mode {
        case .lsb, .usb: 1800
        case .cwl, .cwu: 100
        case .dsb, .am, .sam: 4000
        case .fm: 8000
        case .digl, .digu: nil
        }
    }

    // MARK: Transmitting

    /// What the engine's key-down gate (src/engine/TxRules.cpp) refuses for, in its order. The engine gives its reason
    /// only after a press, so these are read from the state. The rest of its reasons are only ever in its own words.
    enum Lock: CaseIterable {
        case inhibit, transverter, elevenMeters, replay, txOff, cwDrive
        /// The engine's words for it, so that it is not said twice.
        nonisolated var engine: String? {
            switch self {
            case .inhibit: "TX Inhibit is on. Turn it off to transmit."
            case .transverter: "This transverter is set to receive only."
            case .elevenMeters: "11 m is receive only."
            case .replay: nil
            case .txOff: "TX is off. Turn it on to transmit."
            case .cwDrive: "Drive is at 0%. Raise it to send CW."
            }
        }
    }

    /// `tuneHasDrive`: TUNE makes power whatever the Drive slider says. Only while something else is on the air is that
    /// slider then certain to be the cause.
    private nonisolated static func locks(_ s: RadioSnapshot, tuneHasDrive: Bool = false, tuneOn: Bool = false) -> [Finding] {
        let t = s.transmit, tx = s.repeater.txHz, slot = transverter(s)
        var found: [(Lock, Finding)] = []
        if t.inhibited != nil { found.append((.inhibit, stop("TX Inhibit is on", "It may be protecting equipment that shares your antenna. Once that is disconnected, turn off Inhibit transmit in Settings.", .settings("tx")))) }
        if let slot, slot.receiveOnly {
            found.append((.transverter, stop("The \(slot.name) transverter is set to receive only", "Choose another band, or turn off Receive only for it in Settings.", .settings("transverters"))))
        }
        // The engine's edges (HL2Stream::txBlockedOnEleven). Lyra Glass always has this lock on.
        if (26_955_000...27_415_000).contains(tx) { found.append((.elevenMeters, stop("11 m is receive only", "Tune to another band to transmit.", .card(.bandAndMode)))) }
        if s.session.live != nil { found.append((.replay, stop("The band is replaying", "Click Live at the top of the window. Transmit is off until then."))) }
        if !t.txLive { found.append((.txOff, stop("TX is off", "Click TX off on the Transmit card to turn it on.", .card(.transmit)))) }
        if t.drivePct <= 0, tuneHasDrive {
            found.append((.cwDrive, (t.state == .onAir && !tuneOn ? stop : check)("Drive is at 0%, which stops everything but TUNE", "Raise Drive on the Transmit card to send anything else.", .card(.transmit))))
        } else if t.drivePct <= 0 {
            found.append((.cwDrive, stop("Drive is at 0%", isCW(s.main.mode) ? "Raise Drive on the Transmit card. At 0% no CW goes out, not even from the KEY jack." : "Raise Drive on the Transmit card.", .card(.transmit))))
        }

        var out = found.map(\.1)
        if let why = t.keyRefusedText, !found.contains(where: { $0.0.engine == why }) {
            // One sentence is the advice alone, about a key that was down before TX came on.
            out.append(t.keyRefusedByKey && !why.contains(". ") ? stop("A key or foot switch is still down", why) : engineSays(why))
        }
        if let why = t.cwStopText { out.append(engineSays(why)) }
        if let trip = t.swrTrip, t.cwStopText.map({ $0 != t.withTrip($0) }) ?? true {
            out.append(trip.hasPrefix("PWR ")
                ? stop("Lyra cut the power: \(trip.dropFirst(4)) is over your limit", "That limit protects your amplifier. Lower Drive on the Transmit card, or raise the limit in Settings if the amplifier can take more.", .settings("pagain"))
                : stop("Lyra cut the power: \(trip)", "Check the antenna, its cable and the tuner. Then transmit again."))
        }
        return out
    }

    /// The engine says the cause first, then what to do.
    private nonisolated static func engineSays(_ why: String) -> Finding {
        guard let end = why.range(of: ". ") else {
            let cause = why.hasSuffix(".") ? String(why.dropLast()) : why
            return why.contains("receive only") ? stop(cause, "Tune to another band to transmit.", .card(.bandAndMode)) : stop(cause, "Then try again.")
        }
        return stop(String(why[..<end.lowerBound]), String(why[end.upperBound...]))
    }

    /// What voice, Tune and CW have in common, after the locks. An old ANAN speaks Protocol 1 too and can't be told
    /// from a Hermes Lite 2 here, so what is true of only that one names it.
    private nonisolated static func amplifier(_ s: RadioSnapshot) -> [Finding] {
        guard s.connection.protocolVersion == 1, !s.transmit.paCapture else { return [] }
        return [stop("The radio\u{2019}s power amplifier is switched off", "On a Hermes Lite 2 almost nothing goes out without it. Turn PA on, on the Transmit Meters card.", .card(.transmitMeters))]
    }

    private nonisolated static func power(_ s: RadioSnapshot, _ facts: Facts) -> [Finding] {
        let t = s.transmit, mode = s.session.live == nil ? s.main.mode : nil
        let onAir = t.state == .onAir, voice = mode.map { ![.cwl, .cwu, .digl, .digu].contains($0) } ?? false
        let tunePct = switch facts.tuneDriveMode { case 1: t.tunePct; case 2: facts.fixedTunePct; default: t.drivePct }
        // In CW an HL2 makes no power with TUNE either.
        let tuneHasDrive = tunePct > 0 && !(mode.map(isCW) == true && s.connection.protocolVersion == 1)
        var out = locks(s, tuneHasDrive: tuneHasDrive, tuneOn: facts.tuneOn) + amplifier(s)
        if let mode, isCW(mode), s.connection.protocolVersion == 1, !(onAir && (t.fwdPowerW ?? 0) >= 0.5) {
            // The key does make power there, so it is the cause for certain only while TUNE is on.
            out.append((facts.tuneOn ? stop : check)("TUNE makes no power in CW", "A Hermes Lite 2 sends no carrier for it there. Choose LSB or USB, then press TUNE.", .card(.bandAndMode)))
        }
        if voice {
            if facts.micSource == "tci" {
                out.append(check("Lyra takes its sound from a digital-modes app, not from a microphone", "To talk, click Mic on the Levels card and choose your microphone.", .card(.levels)))
            } else if onAir, !facts.tuneOn, !facts.twoToneOn, let level = t.micLevelDb, level < -60 {
                out.append(check("Hardly any sound is reaching the transmitter", "Speak, and check the microphone chosen under Mic on the Levels card.", .card(.levels)))
            }
            if t.micGainDb <= -30 { out.append(check("Mic is turned far down, to \(ConsoleFormat.signedDb(t.micGainDb))", "Raise Mic on the Levels card.", .card(.levels))) }
        }
        out += lowDrive(t)
        switch facts.tuneDriveMode {
        case 1 where t.tunePct <= 0: out.append(check("Tune is at 0%", "TUNE then makes no power. Raise Tune on the Transmit card.", .card(.transmit)))
        case 2 where facts.fixedTunePct <= 0: out.append(check("The fixed drive for TUNE is 0%", "TUNE then makes no power. Raise Fixed drive in Settings.", .settings("tx")))
        default: break
        }
        if facts.powerLimitW > 0, facts.powerLimitW < t.ratedPowerW / 2 {
            out.append(check("Lyra holds the power to \(facts.powerLimitW.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))) W", "That is the limit you set to protect an amplifier. Change it in Settings.", .settings("pagain")))
        }
        if let slot = transverter(s), slot.paOff, !slot.receiveOnly {
            out.append(check("The radio\u{2019}s amplifier stays off for the \(slot.name) transverter", "Most transverters need only that little drive. You can allow the amplifier in Settings.", .settings("transverters")))
        }
        return out + frequency(s)
    }

    private nonisolated static func cw(_ s: RadioSnapshot) -> [Finding] {
        var out = locks(s) + amplifier(s)
        // Transmit takes the main receiver's mode, and while the band replays the mode shown is the replay's.
        if s.session.live == nil, !isCW(s.main.mode) {
            out.append(stop("The radio is in \(s.main.mode.rawValue)", "Lyra sends CW only in CWL or CWU. Choose one on the Band and Mode card.", .card(.bandAndMode)))
        }
        return out + lowDrive(s.transmit) + frequency(s)
    }

    private nonisolated static func lowDrive(_ t: TransmitSnapshot) -> [Finding] {
        (1...10).contains(t.drivePct) ? [check("Drive is only \(t.drivePct)%", "Raise Drive on the Transmit card.", .card(.transmit))] : []
    }

    /// The radio does transmit there, but perhaps not where the operator thinks.
    private nonisolated static func frequency(_ s: RadioSnapshot) -> [Finding] {
        let at = String(format: "%.4f MHz", Double(s.repeater.txHz) / 1e6), xit = s.main.xitEnabled ? s.main.xitOffsetHz : 0
        var out: [Finding] = []
        if s.repeater.txOutside, s.session.live == nil { out.append(check("You would transmit outside the band, on \(at)", "Tune inside the band. Filters and amplifiers may stop a signal out there.", .card(.frequency))) }
        if s.main.splitTx, !s.repeater.on { out.append(check("Split is on, so you transmit on \(at)", "If you didn\u{2019}t mean that, turn Split off on the Frequency card.", .card(.frequency))) }
        if xit != 0 { out.append(check("XIT is on, so you transmit \(abs(xit)) Hz \(xit < 0 ? "lower" : "higher")", "If you didn\u{2019}t mean that, turn XIT off on the Second Receiver card.", .card(.secondReceiver))) }
        return out
    }

    /// The one that holds the transmit frequency, as the engine picks it.
    private nonisolated static func transverter(_ s: RadioSnapshot) -> Transverter? {
        s.band.transverters.first { $0.lowHz <= s.repeater.txHz && s.repeater.txHz <= $0.highHz }
    }

    private nonisolated static func isCW(_ mode: RadioMode) -> Bool { mode == .cwl || mode == .cwu }
    private nonisolated static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    // MARK: By hand

    /// What Lyra can't see.
    nonisolated static func byHand(_ problem: Problem, _ s: RadioSnapshot, _ facts: Facts = Facts()) -> [String] {
        let antenna = "The antenna and its cable, and any antenna switch or tuner between them."
        switch problem {
        case .noSound:
            let out = s.audio.outputDevice
            return ["The speaker or headphones: plugged in, switched on and turned up." + (out.isEmpty ? "" : " Lyra plays on \(out)."),
                    s.audio.outputDeviceIndex == 0 ? "The cable in the radio\u{2019}s headphone jack." : "The Mac\u{2019}s own volume and its mute key.",
                    antenna]
        case .noPower:
            var out: [String] = []
            if s.transmit.state == .onAir, let watts = s.transmit.fwdPowerW, watts >= 0.5 {
                out.append(String(format: "The radio reads %.1f W going out, so look at what comes after it.", watts))
            }
            out += ["On voice, power goes out only while you speak. TUNE on LSB or USB makes it steady.",
                    antenna,
                    "The amplifier, if you use one: switched on, in line and on the right band.",
                    "The radio\u{2019}s power supply."]
            if facts.micSource == "mic1" { out.append("The microphone: Lyra uses the one in the jack on the radio.") }
            if facts.micSource == "micpc" { out.append("The microphone: plugged in, and allowed for Lyra Glass in the Mac\u{2019}s System Settings, under Privacy & Security.") }
            return out
        case .cwWontSend:
            return ["The key or paddle: plugged all the way into the KEY jack on the radio.",
                    "A straight key or outside keyer needs Iambic keyer off, in Settings on the CW Keyer page.",
                    antenna,
                    "The amplifier, if you use one: switched on, in line and on the right band."]
        case .weakReceive:
            var out = [antenna, "Noise in the house: switch off chargers, lights and power supplies one at a time.", "Another band. This one may be closed now."]
            if !s.dsp.toggles.contains(where: { ["NR", "NNR"].contains($0.id) && $0.isOn }) { out.append("On a noisy band, try NR on the DSP card.") }
            return out
        case .noSpectrum:
            return ["Click Disconnect at the top left, wait a moment, and click Connect.",
                    antenna,
                    "If it stays empty, quit Lyra Glass and open it again."]
        }
    }
}

/// The worst overload of the last moments, because a cause that comes and goes can't be read. With Auto on the engine
/// says it for a tenth of a second at a time, so this has to be told of every change.
struct OverloadMemory: Equatable, Sendable {
    /// The engine also reports the clipping of the operator's own signal. Its count then takes about half a second to
    /// run down (HL2Stream::onAutoLnaTick), and on Protocol 2 six status packets, over a second. What it says
    /// that soon after a change of band or LNA can still be about the old one.
    private static let settles: TimeInterval = 1.5
    private var tier: OverloadTier?
    private var auto = false, onAir = false, lnaDb = 0, band = ""
    /// When each was last so.
    private var sustainedAt = -TimeInterval.infinity, recentAt = -TimeInterval.infinity, onAirAt = -TimeInterval.infinity
    /// The last change of band or LNA, while the engine may still be reporting what was so before it.
    private var changedAt: TimeInterval?

    mutating func update(_ s: RadioSnapshot, at now: TimeInterval) {
        // What was reported last has lasted until now.
        if onAir { onAirAt = now }
        else if hearsTheBand(now), changedAt.map({ now - $0 >= Self.settles }) ?? true {
            if tier == .sustained { sustainedAt = now }
            if tier == .recent { recentAt = now }
        }
        let front = s.frontEnd, nowOn = BandHelper.band(hz: s.main.frequencyHz)
        // Auto's own steps can't be told from the operator's, so with it on only the band counts.
        if tier != nil, nowOn != band || (!auto && !front.autoLna && front.lnaDb != lnaDb) {
            (sustainedAt, recentAt, changedAt) = (-.infinity, -.infinity, now)
        } else if front.overloadTier == .quiet || (front.overloadTier == .sustained && tier != .sustained) {
            changedAt = nil
        }
        (tier, auto, onAir, lnaDb, band) = (front.overloadTier, front.autoLna, s.transmit.state == .onAir, front.lnaDb, nowOn)
        if onAir || tier == nil { (sustainedAt, recentAt) = (-.infinity, -.infinity) }
    }

    /// Auto backs off 3 dB from an overload and climbs back into it one dB for each hold, sometimes one more, so with
    /// Auto on it is remembered that long. By hand a fix shows soon.
    func worst(_ facts: WhatsWrong.Facts, at now: TimeInterval) -> OverloadTier? {
        guard let tier else { return nil }
        guard hearsTheBand(now) else { return .quiet }
        let keep = auto && facts.autoClimbs ? TimeInterval(4 * facts.autoHoldS + 5) : 3
        if tier == .sustained || now - sustainedAt < keep { return .sustained }
        return tier == .recent || now - recentAt < keep ? .recent : .quiet
    }

    /// Whether a sustained overload is there now. The engine's red light can go on and off by tenths of a second.
    func isNow(at now: TimeInterval) -> Bool { hearsTheBand(now) && (tier == .sustained || now - sustainedAt < 1) }

    private func hearsTheBand(_ now: TimeInterval) -> Bool { !onAir && now - onAirAt >= Self.settles }
}

/// Follows every change of the overload and of transmitting from the start, since What's wrong? must know of one from
/// before it was opened.
@MainActor
final class OverloadFollower {
    private let backend: any RadioBackend
    private let now: () -> TimeInterval
    private var memory = OverloadMemory()

    init(_ backend: any RadioBackend, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        (self.backend, self.now) = (backend, now)
        watch()
    }

    private func watch() {
        withObservationTracking { note() } onChange: { [weak self] in Task { @MainActor [weak self] in self?.watch() } }
    }
    private func note() { memory.update(backend.snapshot, at: now()) }

    /// The radio as the rules are to see it: with the worst overload of the last moments.
    func radio(_ facts: inout WhatsWrong.Facts) -> RadioSnapshot {
        note()
        var radio = backend.snapshot
        radio.frontEnd.overloadTier = memory.worst(facts, at: now())
        facts.overloadIsNow = memory.isNow(at: now())
        return radio
    }
}
