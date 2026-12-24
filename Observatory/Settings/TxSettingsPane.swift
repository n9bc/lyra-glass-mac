import SwiftUI

/// Settings → TX, natively (SettingsDialog::buildTxTab): protection, TR sequencing, tune and
/// digital drive, the mic and speech chain, and AM / FM.
///
/// Every control configures how a transmission behaves; none starts one. TX Inhibit only locks
/// keying out, and releasing it asks first. The Waterfall ID's level and repeat live here; the
/// console's WF ID chip arms it.
struct TxSettingsPane: View {
    @Bindable var store: SettingsStore

    /// Prefs::micSourceTokens(), with the Mac's names for them.
    nonisolated static let micSources: [(value: String, title: String)] = [
        ("mic1", "Mic In (radio jack)"), ("tci", "TCI (digital modes)"), ("micpc", "Mac microphone"),
    ]

    /// Prefs::TuneDrive* (0 TX Drive slider, 1 Tune slider, 2 fixed).
    nonisolated static let tuneDriveModes: [(value: Int, title: String)] = [
        (0, "Use TX Drive slider"), (1, "Use Tune slider"), (2, "Use fixed drive"),
    ]

    /// The standard CTCSS tones (HL2Stream snaps to this table); 0 is no encode.
    nonisolated static let ctcssTones: [Double] = [
        67.0, 69.3, 71.9, 74.4, 77.0, 79.7, 82.5, 85.4, 88.5, 91.5,
        94.8, 97.4, 100.0, 103.5, 107.2, 110.9, 114.8, 118.8, 123.0, 127.3,
        131.8, 136.5, 141.3, 146.2, 151.4, 156.7, 159.8, 162.2, 165.5, 167.9,
        171.3, 173.8, 177.3, 179.9, 183.5, 186.2, 189.9, 192.8, 196.6, 199.5,
        203.5, 206.5, 210.7, 218.1, 225.7, 229.1, 233.6, 241.8, 250.3, 254.1,
    ]

    nonisolated static var ctcssOptions: [(value: Double, title: String)] {
        [(0, "None")] + ctcssTones.map { ($0, String(format: "%.1f Hz", $0)) }
    }

    /// The menu entry for a stored tone: the nearest table tone, or None.
    nonisolated static func ctcssSelection(_ hz: Double) -> Double {
        guard hz > 0.5 else { return 0 }
        return ctcssTones.min { abs($0 - hz) < abs($1 - hz) } ?? 0
    }

    /// Names the two standard deviations, as the classic readout does.
    nonisolated static func deviationName(kHz: Double) -> String? {
        switch kHz {
        case 5.0: "Wide (US)"
        case 2.5: "Narrow (US / EU)"
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            micCard
            speechCard
            driveCard
            inhibitCard
            protectionCard
            sequencingCard
            modesCard
            waterfallIdCard
        }
    }

    // MARK: - Safety

    private var inhibitCard: some View {
        let inhibited = store.page("tx.inhibit", .bool(false)).boolValue ?? false
        return SettingsCard("TX Inhibit", subtitle: "Lock out all transmit") {
            SettingsCheck("Inhibit transmit", isOn: Binding(get: { inhibited }, set: { setInhibit($0) }))
                .help("While on, nothing can key the radio: MOX, foot switch, CW, TUN or TCI. Use it to protect another receiver or instrument sharing your antenna. Turning it on while transmitting drops to receive at once. Lyra remembers it across restarts.")
            if inhibited {
                SettingsNote("Transmit is locked out. The console shows TX INHIBIT until you turn this off.",
                             tone: LyraDS.Palette.pink)
            }
        }
    }

    private var protectionCard: some View {
        let swrOn = store.pageBool("tx.swrProtect", true)
        let fold = store.pageInt("tx.swrAction", 0)
        let attOn = store.pageBool("tx.attOnTx", true)
        return SettingsCard("Protection", subtitle: "Set once for your station") {
            SettingsCheck("SWR protection", isOn: swrOn)
                .help("Watches reflected power while you transmit and acts when SWR stays over the limit: a bad antenna, an open feedline or a tuner that didn't latch. It ignores the first moments after key-down and low power, so it doesn't false-trigger. The TX panel's PROT lamp shows it armed (green) or tripped (red).")
            Group {
                SettingsRow("Limit", help: "The SWR at which protection acts once it persists. Most antennas run under 3:1, so the default 5:1 means something is really wrong.") {
                    SettingsNumberField("SWR limit", value: store.pageDouble("tx.swrLimit", 5), range: 1.5...10,
                                        step: 0.1, decimals: 1, suffix: ": 1")
                }
                SettingsRow("On high SWR", help: "Cut TX unkeys at once (safest). Fold back halves the drive in steps to stay on the air, and cuts if it reaches the fold floor still over the limit. Folded drive comes back on your next key-down.") {
                    SettingsMenuPicker("On high SWR", selection: fold,
                                       options: [(0, "Cut TX (unkey)"), (1, "Fold back power")])
                }
                SettingsRow("Fold floor", help: "The lowest drive fold back steps down to before it cuts TX. Default 10%.") {
                    SettingsNumberField("Fold floor", value: store.pageInt("tx.foldFloorPct", 10), range: 1...90,
                                        suffix: "%")
                }
                .disabled(fold.wrappedValue != 1)
                SettingsCheck("Protect during tune (TUN)", isOn: store.pageBool("tx.swrDuringTune", true))
                    .help("Also act on the TUN carrier. Turn off only if you tune into a known high-SWR load on purpose and don't want the carrier cut from under the tuner.")
            }
            .disabled(!swrOn.wrappedValue)

            SettingsSubheading("Receiver protection while transmitting")
            SettingsCheck("Attenuate the receiver on TX", isOn: attOn)
                .help("Sets the HL2's step attenuator for every transmission, so your own carrier can't blind the receiver's ADC. The TX panel's ATT lamp shows it. Leave it on unless you have a reason not to.")
            SettingsRow("Attenuation", help: "31 dB is the most protection.") {
                SettingsNumberField("ATT on TX", value: store.pageInt("tx.attOnTxDb", 31), range: 0...31, suffix: "dB")
            }
            .disabled(!attOn.wrappedValue)
            if store.bool("dualAdc") {
                SettingsCheck("Ground the RX2 antenna while transmitting", isOn: store.pageBool("tx.rx2GroundOnTx", true))
                    .help("On two-converter radios, also disconnects the RX2 jack during TX so your signal can't couple into the second receiver.")
            }
        }
    }

    // MARK: - Timing and drive

    private var sequencingCard: some View {
        SettingsCard("TR sequencing", subtitle: "Key-down and key-up timing for your amplifier and relays") {
            SettingsNote("RF delay protects an external amplifier: lowering it below your amplifier's relay settle time can hot-switch RF and destroy the PA.",
                         tone: LyraDS.Palette.yellow)
            delayRow("MOX delay", key: "tx.moxDelayMs", fallback: 15,
                     help: "From PTT to the radio's TX bit, giving the attenuator and filter-board relays time to settle before any RF. Default 15 ms.")
            delayRow("RF delay", key: "tx.rfDelayMs", fallback: 50,
                     help: "From the TX bit to RF on the antenna, so an external amplifier's T/R relay settles first. Solid-state HF linears typically need 30 to 50 ms. Default 50 ms.")
            delayRow("Space MOX delay", key: "tx.spaceMoxDelayMs", fallback: 13,
                     help: "How long after you unkey the radio stays in TX, so a quick re-key (a CW dot or a pause in speech) doesn't cycle the relays. Default 13 ms.")
            delayRow("PTT-out delay", key: "tx.pttOutDelayMs", fallback: 5,
                     help: "After TX ends, before the receiver front end opens again, so external relays finish switching back. Default 5 ms.")
            delayRow("TX-stop delay", key: "tx.txStopDelayMs", fallback: 10,
                     help: "Time for transmit packets already on the network to reach the radio before it leaves TX. Default 10 ms; lower only on a very fast, direct network.")
            HStack {
                SettingsNote("Changes apply from the next key-down or key-up.")
                Spacer()
                Button("Restore safe defaults") { restoreDelays() }
                    .buttonStyle(ConsoleChipButtonStyle(.warn))
                    .help("MOX 15, RF 50, Space MOX 13, PTT-out 5, TX-stop 10 ms: safe for typical solid-state HF linears.")
            }
        }
    }

    private func delayRow(_ title: String, key: String, fallback: Int, help: String) -> some View {
        SettingsRow(title, help: help) {
            SettingsNumberField(title, value: store.pageInt(key, fallback), range: 1...500, suffix: "ms")
        }
    }

    private var driveCard: some View {
        let mode = store.intBinding("tuneDriveMode")
        let digitalOn = store.boolBinding("digitalDriveEnabled")
        return SettingsCard("Tune and digital drive") {
            SettingsRow("TUN transmits at", help: "TX Drive slider: your normal drive. Tune slider: the per-band Tune drive below, remembered per band. Fixed drive: one level on every band. The last two put your TX drive back when you release TUN.") {
                SettingsMenuPicker("Tune drive", selection: mode, options: Self.tuneDriveModes)
            }
            SettingsRow("Tune slider", help: "Used with “Use Tune slider”. 25% into a dummy load is a safe start. Remembered per band.") {
                SettingsNumberField("Tune slider drive", value: store.intBinding("tuneDrivePct"), range: 0...100, suffix: "%")
            }
            .disabled(mode.wrappedValue != 1)
            SettingsRow("Fixed drive", help: "Used with “Use fixed drive”, on every band.") {
                SettingsNumberField("Fixed tune drive", value: store.intBinding("fixedTuneDrivePct"), range: 0...100, suffix: "%")
            }
            .disabled(mode.wrappedValue != 2)
            SettingsSubheading("Digital modes")
            SettingsCheck("Reduce drive in DIGU / DIGL", isOn: digitalOn)
                .help("Transmit at a fraction of the band's drive in digital modes (FT8, JS8 and so on) without touching your voice drive. Your dial and per-band drive don't change.")
            SettingsRow("Digital drive", help: "Percent of the band's drive used in DIGU / DIGL.") {
                SettingsNumberField("Digital drive", value: store.intBinding("digitalDrivePct"), range: 10...100, suffix: "%")
            }
            .disabled(!digitalOn.wrappedValue)
        }
    }

    // MARK: - Audio

    private var micCard: some View {
        SettingsCard("Mic and ALC", subtitle: "Source, gain and the output limiter") {
            SettingsRow("Mic source", help: "Mic In is the radio's jack. TCI takes TX audio from a digital-modes app. Mac microphone uses a mic on the Mac, such as a USB mic or headset.") {
                SettingsMenuPicker("Mic source", selection: store.stringBinding("micSource"), options: Self.micSources)
            }
            if store.stringBinding("micSource").wrappedValue == "micpc" {
                SettingsRow("Mac mic", help: "The Mac input that feeds TX. For a mic plugged in after Lyra started, press Refresh. The first time, macOS asks whether Lyra Mac Edition may use the microphone.") {
                    let devices = store.page("audio.micDevices", .list([])).listValue.compactMap(\.stringValue)
                    HStack(spacing: 8) {
                        SettingsMenuPicker("Mac mic", selection: store.pageInt("audio.micDevice", 0),
                                           options: devices.enumerated().map { ($0.offset, $0.element) })
                        Button("Refresh") { store.perform("audio.refreshDevices") }
                            .buttonStyle(ConsoleChipButtonStyle(.plain))
                    }
                }
            }
            SettingsCheck("Mic boost (+20 dB in the radio)", isOn: store.pageBool("tx.micBoost", false))
                .help("The HL2's hardware mic preamp, for a quiet hand or headset mic. Mic In only; the Mac microphone and TCI bypass it.")
            SettingsRow("Mic gain", help: "Software mic gain, the same as the TX panel's slider. 0 dB is unity; SSB voice typically runs +10 to +20 dB.") {
                SettingsNumberField("Mic gain", value: store.pageDouble("tx.micGainDb", 0), range: -90...40, step: 0.5,
                                    decimals: 1, suffix: "dB")
            }
            SettingsRow("ALC max gain", help: "The most the output limiter may amplify, as a plain factor (not dB): 1 is unity, 3 (the default) allows about +9.5 dB. Lower gives tighter splatter protection; higher gives more headroom.") {
                SettingsNumberField("ALC max gain", value: store.pageDouble("tx.alcMaxGain", 3), range: 0...120)
            }
            SettingsRow("ALC decay", help: "How fast the limiter lets go after a peak. Lower breathes more; higher holds steadier. Default 10 ms.") {
                SettingsNumberField("ALC decay", value: store.pageInt("tx.alcDecayMs", 10), range: 1...50, suffix: "ms")
            }
        }
    }

    private var speechCard: some View {
        let leveler = store.pageBool("tx.levelerOn", false)
        return SettingsCard("Speech processing") {
            SettingsCheck("Leveler", isOn: leveler)
                .help("Lifts quiet passages before the limiter for steadier loudness, without riding the mic gain.")
            Group {
                SettingsRow("Leveler max gain", help: "The most the leveler boosts, as a plain factor: 15 (the default) is about +23.5 dB.") {
                    SettingsNumberField("Leveler max gain", value: store.pageDouble("tx.levelerMaxGain", 15), range: 0...20)
                }
                SettingsRow("Leveler decay", help: "How fast the leveler lets go of its boost. Default 100 ms.") {
                    SettingsNumberField("Leveler decay", value: store.pageInt("tx.levelerDecayMs", 100), range: 1...5000,
                                        step: 10, suffix: "ms")
                }
            }
            .disabled(!leveler.wrappedValue)
            SettingsCheck("Phase rotator", isOn: store.pageBool("tx.phrot", true))
                .help("Evens out lopsided speech waveforms so more average power gets through under the same peak limit. Lyra turns it off for you in digital modes.")
        }
    }

    /// Prefs' ceiling for the Waterfall ID level; the pane shows the level as a percent of it.
    nonisolated static let wfIdLevelMax = 0.065

    private var waterfallIdCard: some View {
        let levelPct = Binding(
            get: { ((store.page("tx.wfIdLevel", .double(0.06)).doubleValue ?? 0.06) / Self.wfIdLevelMax * 100).rounded() },
            set: { store.setPage("tx.wfIdLevel", .double(min(max($0, 0), 100) / 100 * Self.wfIdLevelMax)) })
        return SettingsCard("Waterfall ID", subtitle: "Your callsign as a picture on other stations' waterfalls") {
            SettingsRow("Level", help: "How hard the ID drives the transmitter, as a percent of the safe ceiling. It is a full-duty multitone, so keep it low; ALC still limits it.") {
                SettingsNumberField("Waterfall ID level", value: levelPct, range: 0...100, suffix: "%")
            }
            SettingsRow("Repeat", help: "Minutes between IDs while the WF ID chip is armed. 0 sends once each time you arm it.") {
                SettingsNumberField("Waterfall ID repeat", value: store.pageInt("tx.wfIdIntervalMin", 0), range: 0...20, suffix: "min")
            }
            SettingsNote("Arm it with WF ID on the console. It sends only in USB or LSB inside a ham band, uses the callsign from Settings › Hardware, and is off at every launch.")
        }
    }

    private var modesCard: some View {
        let deviationKHz = Binding(
            get: { (store.page("tx.fmDeviationHz", .double(5000)).doubleValue ?? 5000) / 1000 },
            set: { store.setPage("tx.fmDeviationHz", .double($0 * 1000)) })
        let ctcssOn = store.pageBool("tx.ctcssOn", false)
        let tone = Binding(
            get: { Self.ctcssSelection(store.page("tx.ctcssToneHz", .double(0)).doubleValue ?? 0) },
            set: { store.setPage("tx.ctcssToneHz", .double($0)) })
        return SettingsCard("AM and FM") {
            SettingsRow("AM carrier", help: "Carrier level in AM and SAM, as a percent of a standard AM carrier. Lower moves toward reduced carrier (0% is about DSB); higher is a heavier carrier.") {
                SettingsNumberField("AM carrier", value: store.pageDouble("tx.amCarrierPct", 100), range: 0...100, suffix: "%")
            }
            SettingsRow("FM deviation", help: "5 kHz is wide (the US standard on 10 m and 6 m); 2.5 kHz is narrow (US narrowband and much of Europe). Match your region or the repeater.") {
                HStack(spacing: 8) {
                    SettingsNumberField("FM deviation", value: deviationKHz, range: 1...6, step: 0.5, decimals: 1, suffix: "kHz")
                    if let name = Self.deviationName(kHz: deviationKHz.wrappedValue) {
                        SettingsNote(name)
                    }
                }
            }
            SettingsRow("Pre-emphasis", help: "Comm is the usual 6 dB per octave voice curve. Off is flat, for data (packet, VARA FM).") {
                SettingsMenuPicker("FM pre-emphasis", selection: store.pageInt("tx.fmEmphasis", 1),
                                   options: [(0, "Off (flat, data)"), (1, "Comm (voice)")])
            }
            SettingsCheck("CTCSS tone (repeater access)", isOn: ctcssOn)
                .help("Sends a sub-audible tone to open a tone-protected repeater. Off for simplex.")
            SettingsRow("Tone") {
                SettingsMenuPicker("CTCSS tone", selection: tone, options: Self.ctcssOptions)
            }
            .disabled(!ctcssOn.wrappedValue)
        }
    }

    // MARK: - Actions

    private func setInhibit(_ on: Bool) {
        if !on {
            guard SettingsDialogs.confirm(
                "Allow transmit again?",
                "TX Inhibit may be protecting equipment that shares your antenna. Release it only when that's disconnected. The console's TX LIVE switch still has to be on to transmit.",
                button: "Allow transmit", destructive: true) else { return }
        }
        store.setPage("tx.inhibit", .bool(on))
    }

    private func restoreDelays() {
        guard SettingsDialogs.confirm("Restore the safe TR delays?",
                                      "MOX 15, RF 50, Space MOX 13, PTT-out 5 and TX-stop 10 ms.",
                                      button: "Restore") else { return }
        store.perform("tx.restoreDelays")
    }
}

#Preview("TX") {
    TxSettingsPane(store: SettingsStore(backend: MockSettingsBackend()))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
