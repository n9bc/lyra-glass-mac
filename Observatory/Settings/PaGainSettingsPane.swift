import SwiftUI

/// One band's row of the PA Gain page (`pa.bands`).
struct PaBandRow: Equatable {
    var band = 0
    var name = ""
    var midMHz = 0.0
    var gain = 100.0
    var fullW = 0.0
    var trim = 1.0
    var tuned = false

    init(band: Int = 0, name: String = "", midMHz: Double = 0, gain: Double = 100, fullW: Double = 0,
         trim: Double = 1, tuned: Bool = false) {
        self.band = band; self.name = name; self.midMHz = midMHz; self.gain = gain
        self.fullW = fullW; self.trim = trim; self.tuned = tuned
    }

    init(_ v: SettingValue) {
        band = v["band"]?.intValue ?? 0
        name = v["name"]?.stringValue ?? ""
        midMHz = v["midMHz"]?.doubleValue ?? 0
        gain = v["gain"]?.doubleValue ?? 100
        fullW = v["fullW"]?.doubleValue ?? 0
        trim = v["trim"]?.doubleValue ?? 1
        tuned = v["tuned"]?.boolValue ?? false
    }
}

/// Settings → PA Gain, natively (SettingsDialog::buildPaGainTab), in the order you set it up:
/// calibrate the PWR meter, then PA gain per band, then the amp cap.
///
/// Nothing here keys the radio. Calibration reads the carrier you key with TUN.
struct PaGainSettingsPane: View {
    @Bindable var store: SettingsStore
    /// "Your watt-meter reads", as typed (the classic tab starts it at 5 W).
    @State private var meterWatts = 5.0
    /// The cap to restore when Limit is turned back on.
    @State private var capDraft = 2.5
    @State private var calResult: (text: String, ok: Bool)?

    enum Tone: Equatable { case ready, caution, stop }

    /// The setup traps that make a calibration TUN give no or low RF, checked before you key.
    nonisolated static func readiness(_ st: SettingValue) -> (chip: String, detail: String, tone: Tone) {
        let pct = st["drivePct"]?.intValue ?? 0
        let source = st["driveSource"]?.stringValue ?? "TX Drive"
        if st["split"]?.boolValue == true {
            let tx = bandOrUnknown(st["txBand"])
            return ("SPLIT ON: TX \(tx)",
                    "Split is on, so RF is on VFO B (\(tx)). Turn Split off before you calibrate, or every band gets that same reading.",
                    .stop)
        }
        if st["inCw"]?.boolValue == true {
            return ("IN CW", "You're in CW. Switch to SSB, AM or FM to calibrate; CW won't make a steady tune carrier.", .stop)
        }
        if pct < 100 {
            return ("\(pct)%: NOT FULL", "\(source) is at \(pct)%. Set it to 100% before you calibrate.", .caution)
        }
        return ("READY", "\(source) is at 100%. Ready to calibrate.", .ready)
    }

    /// What Lyra reads on the RX band right now, or the sample it latched while you tuned.
    nonisolated static func readingLine(_ st: SettingValue) -> String {
        let rx = st["rxBand"]?.stringValue ?? ""
        if st["split"]?.boolValue == true {
            return "Split on: RX \(rx.isEmpty ? "?" : rx), TX \(bandOrUnknown(st["txBand"])). Turn Split off, then TUN and calibrate."
        }
        guard !rx.isEmpty else { return "Tune to an amateur band or 11 m, TUN a full-drive carrier, then calibrate." }
        let live = st["liveW"]?.doubleValue ?? 0
        if st["keyed"]?.boolValue == true, live >= 0.25 {
            let full = st["fullDrive"]?.boolValue == true
            return "Transmitting on \(rx): Lyra reads \(watts(live)) raw"
                + (full ? ", full drive." : ". Go to full drive to set Full Output too.")
        }
        let captured = st["capturedW"]?.doubleValue ?? 0
        guard captured > 0 else { return "On \(rx). TUN a full-drive carrier to capture a reading." }
        let full = st["capturedFullDrive"]?.boolValue == true
        return "Captured \(watts(captured)) raw on \(rx)" + (full ? " at full drive" : ", not at full drive")
            + ". Enter your watt-meter reading and calibrate."
    }

    /// The Calibrate button's outcome, worded; `ok` is false when nothing was written.
    nonisolated static func calibrationMessage(_ r: SettingValue?) -> (text: String, ok: Bool) {
        let band = r?["band"]?.stringValue ?? "?"
        switch r?["result"]?.stringValue {
        case "ok":
            let w = watts(r?["watts"]?.doubleValue ?? 0)
            if r?["fullOutputSet"]?.boolValue == true {
                return ("\(band) calibrated: the meter reads \(w), and Full Output is set to \(w) for the amp cap.", true)
            }
            return ("\(band) meter calibrated to \(w). Full Output isn't set: TUN at 100% drive to set it too.", true)
        case "noBand": return ("Tune to an amateur band or 11 m first.", false)
        case "split":
            return ("Split is on: RF is on VFO B (\(bandOrUnknown(r?["txBand"]))), but this would calibrate \(band). Turn Split off, TUN the band you mean, then calibrate.", false)
        case "cw": return ("Switch out of CW to calibrate. CW won't make the tune carrier.", false)
        case "capArmed": return ("Disarm the Max cap to calibrate; an armed cap holds the drive down.", false)
        case "noReading": return ("No reading yet. TUN this band at full drive first, then calibrate.", false)
        default: return ("Enter a reading between 0.1 and 200 W.", false)
        }
    }

    /// Arming a fresh cap needs a cap value and at least one band's Full Output; an armed cap can
    /// always be disarmed (the engine enforces the same rule).
    nonisolated static func canToggleArm(capOn: Bool, armed: Bool, anyMeasured: Bool) -> Bool {
        capOn && (anyMeasured || armed)
    }

    /// "×1.042", or nil for an uncalibrated band (trim 1.0).
    nonisolated static func trimText(_ trim: Double) -> String? {
        abs(trim - 1) < 1e-3 ? nil : String(format: "×%.3f", trim)
    }

    nonisolated static func watts(_ w: Double) -> String { String(format: "%.1f W", w) }

    private nonisolated static func bandOrUnknown(_ v: SettingValue?) -> String {
        let s = v?.stringValue ?? ""
        return s.isEmpty ? "?" : s
    }

    private var rows: [PaBandRow] { store.list("pa.bands").map(PaBandRow.init) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsNote("Per-band transmit calibration. Drive % stays the dial; this page makes it read true watts on each band. Work into a dummy load with your amplifier out of line, in this order: calibrate the meter, adjust PA gain, then set the amp cap.",
                         tone: LyraDS.Palette.chipText)
            meterCard
            gainCard
            capCard
        }
        .onAppear {
            let cap = store.page("pa.maxOutputW", .double(0)).doubleValue ?? 0
            if cap > 0 { capDraft = cap }
        }
    }

    // MARK: - 1. PWR meter calibration

    private var meterCard: some View {
        SettingsCard("1 · PWR meter calibration", subtitle: "Makes the on-screen watts match your watt-meter. Doesn't change your power.") {
            SettingsNote("Into a dummy load, amplifier out, at 100% drive, PA gain left at 100. Disarm the Max cap and turn Split off. Not in CW: use SSB, AM or FM. At full drive this one step also sets the band's Full Output for the amp cap.",
                         tone: LyraDS.Palette.yellow)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let st = store.read("pa.calStatus") ?? .map([:])
                let ready = Self.readiness(st)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        chip(ready.chip, tone: ready.tone)
                        SettingsNote(ready.detail, tone: color(ready.tone))
                    }
                    SettingsNote(Self.readingLine(st), tone: LyraDS.Palette.chipText)
                }
            }
            SettingsRow("Your watt-meter reads", help: "Key TUN on the band at 100% drive, read your external watt-meter, type it here and press Calibrate. You can unkey first: Lyra keeps the reading it took while you tuned.") {
                HStack(spacing: 8) {
                    SettingsNumberField("Watt-meter reading", value: $meterWatts, range: 0.1...200, step: 0.1,
                                        decimals: 1, suffix: "W")
                    Button("Calibrate this band") { calibrate() }
                        .buttonStyle(ConsoleChipButtonStyle(.on))
                }
            }
            if let calResult {
                SettingsNote(calResult.text, tone: calResult.ok ? LyraDS.Palette.green : LyraDS.Palette.yellow)
            }
            table(columns: [("Band", 60), ("Mid-band", 100), ("Meter trim", 110), ("", 70)]) {
                ForEach(rows, id: \.band) { r in
                    HStack(spacing: 6) {
                        bandLabel(r.name, width: 60)
                        Text(String(format: "%.3f MHz", r.midMHz))
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(LyraDS.Palette.textMuted)
                            .frame(width: 100, alignment: .leading)
                        Text(Self.trimText(r.trim) ?? "—")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(Self.trimText(r.trim) == nil ? LyraDS.Palette.textMuted : LyraDS.Palette.green)
                            .frame(width: 110, alignment: .leading)
                        Button("Clear") { store.perform("pa.clearTrim", .int(r.band)) }
                            .buttonStyle(ConsoleChipButtonStyle(.plain))
                            .disabled(Self.trimText(r.trim) == nil)
                            .help("Forget this band's meter trim (back to ×1.000).")
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    // MARK: - 2. PA gain by band

    private var gainCard: some View {
        SettingsCard("2 · PA gain by band", subtitle: "100 is neutral. Lower tames a hot band; higher pushes a weak one.") {
            SettingsNote("Key each band into the dummy load, watch the PWR meter, and nudge its PA gain until the power reads true. A change applies at once on the band you're transmitting on. Full Output is the watts at 100% drive; calibrating the meter at full drive fills it in.")
            TimelineView(.periodic(from: .now, by: 0.6)) { _ in
                let list = rows
                let capOn = (store.page("pa.maxOutputW", .double(0)).doubleValue ?? 0) > 0
                table(columns: [("Band", 60), ("PA gain", 130), ("Full output", 130), ("Cap", 44), ("", 70)]) {
                    ForEach(list, id: \.band) { r in
                        HStack(spacing: 6) {
                            bandLabel(r.name, width: 60)
                            SettingsNumberField("\(r.name) PA gain", value: Binding(
                                get: { r.gain },
                                set: { store.perform("pa.setGain", .map(["band": .int(r.band), "value": .double($0)])) }),
                                range: 0...200, step: 0.5, decimals: 1)
                                .frame(width: 130, alignment: .leading)
                            SettingsNumberField("\(r.name) full output", value: Binding(
                                get: { r.fullW },
                                set: { store.perform("pa.setFullOutput", .map(["band": .int(r.band), "value": .double($0)])) }),
                                range: 0...200, step: 0.1, decimals: 1, suffix: "W", zeroText: "—")
                                .frame(width: 130, alignment: .leading)
                            tunedMark(capOn: capOn, tuned: r.tuned)
                            Button("Clear") { store.perform("pa.clearBand", .int(r.band)) }
                                .buttonStyle(ConsoleChipButtonStyle(.plain))
                                .help("PA gain back to 100, Full Output unmeasured, and the band's learned cap ceiling forgotten so TUN re-learns it.")
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }

    private func tunedMark(capOn: Bool, tuned: Bool) -> some View {
        Group {
            if capOn {
                Image(systemName: tuned ? "checkmark" : "minus")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(tuned ? LyraDS.Palette.green : LyraDS.Palette.pink)
                    .help(tuned ? "Locked to your cap." : "Not tuned for the current cap yet: key TUN on this band.")
            } else {
                Text("")
            }
        }
        .frame(width: 44, alignment: .leading)
    }

    // MARK: - 3. Max output

    private var capCard: some View {
        let cap = store.page("pa.maxOutputW", .double(0)).doubleValue ?? 0
        let capOn = cap > 0
        let armed = store.page("pa.capArmed", .bool(false)).boolValue ?? false
        let anyMeasured = rows.contains { $0.fullW > 0 }
        return SettingsCard("3 · Max output", subtitle: "Amplifier protection") {
            SettingsNote("Calibrate into a dummy load with your amplifier out of line. Tuning a band walks the power up from below to find your cap: check it settles correctly on every band before you put the amplifier back in.",
                         tone: LyraDS.Palette.yellow)
            HStack(spacing: 10) {
                SettingsCheck("Limit TX output to", isOn: Binding(
                    get: { capOn },
                    set: { store.setPage("pa.maxOutputW", .double($0 ? capDraft : 0)) }))
                SettingsNumberField("Max output", value: Binding(
                    get: { capOn ? cap : capDraft },
                    set: { capDraft = $0; if capOn { store.setPage("pa.maxOutputW", .double($0)) } }),
                    range: 0.1...200, step: 0.5, decimals: 1, suffix: "W")
                    .disabled(!capOn)
            }
            .help("The most watts Lyra lets out on any band. Turning it off also disarms it.")
            SettingsCheck("Arm the Max cap", isOn: Binding(
                get: { armed },
                set: { store.setPage("pa.capArmed", .bool($0)) }))
                .disabled(!Self.canToggleArm(capOn: capOn, armed: armed, anyMeasured: anyMeasured))
                .help("The cap does nothing until it's armed. You can arm it once at least one band has a Full Output.")
            if capOn && armed && !anyMeasured {
                SettingsNote("The cap is armed but no band is calibrated, so Lyra holds every band to a safe ~30% drive and power reads low. Calibrate each band's Full Output, then TUN it to lock the cap. If you don't run an amplifier, turn the limit off.",
                             tone: LyraDS.Palette.yellow)
            }
            if capOn && !armed && !anyMeasured {
                SettingsNote("To arm the cap, calibrate at least one band's Full Output first (step 1 at 100% drive).")
            }
            SettingsSubheading("Setting it up")
            SettingsNote("""
            1. Calibrate each band at 100% drive (step 1). That also fills in its Full Output.
            2. Turn on Limit TX output and set your cap.
            3. Arm the Max cap.
            4. Key TUN on each band you use. Lyra walks the power up and parks it just under your cap; the band gets a green check in step 2.
            Other modes then hold each tuned band at that level. An untuned band runs conservatively under the cap until you tune it. Changing the cap clears every check: key TUN on each band again.
            """)
            SettingsSubheading("Why it lands a little under")
            SettingsNote("The Hermes Lite's drive has about 16 hardware steps, and each step is a different number of watts on each band. Your cap usually falls between two steps, so Lyra picks the one just under it, the safe side for your amplifier. While the cap is armed, the TX panel shows a CAP chip: amber while learning, cyan once locked.")
        }
    }

    // MARK: - Pieces

    private func calibrate() {
        let r = store.perform("pa.calibrate", .double(meterWatts))
        calResult = Self.calibrationMessage(r)
        if r?["result"]?.stringValue == "split", let calResult {
            SettingsDialogs.notify("Split is on", calResult.text, warning: true)
        }
    }

    private func table<Rows: View>(columns: [(title: String, width: CGFloat)],
                                   @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                ForEach(columns.indices, id: \.self) { i in
                    Text(columns[i].title).font(.system(size: 10, weight: .bold)).tracking(0.5)
                        .foregroundStyle(LyraDS.Palette.textMuted).frame(width: columns[i].width, alignment: .leading)
                }
            }
            .padding(.bottom, 2)
            rows()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(LyraDS.Palette.void.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LyraDS.Palette.chipBorder))
    }

    private func bandLabel(_ name: String, width: CGFloat) -> some View {
        Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(LyraDS.Palette.chipText)
            .frame(width: width, alignment: .leading)
    }

    private func color(_ tone: Tone) -> Color {
        switch tone {
        case .ready: LyraDS.Palette.green
        case .caution: LyraDS.Palette.yellow
        case .stop: LyraDS.Palette.pink
        }
    }

    private func chip(_ text: String, tone: Tone) -> some View {
        let c = color(tone)
        return Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(c)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(c.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(c, lineWidth: 1.5))
            .fixedSize()
    }
}

#Preview("PA Gain") {
    let backend = MockSettingsBackend()
    backend.actionResults["pa.bands"] = .list([
        .map(["band": .int(5), "name": .string("20m"), "midMHz": .double(14.175), "gain": .double(100),
              "fullW": .double(5.2), "trim": .double(1.042), "tuned": .bool(true)]),
        .map(["band": .int(6), "name": .string("17m"), "midMHz": .double(18.118), "gain": .double(96.5),
              "fullW": .double(0), "trim": .double(1), "tuned": .bool(false)]),
    ])
    backend.actionResults["pa.calStatus"] = .map(["drivePct": .int(100), "driveSource": .string("TX Drive"),
                                                  "rxBand": .string("20m"), "capturedW": .double(4.9),
                                                  "capturedFullDrive": .bool(true)])
    backend.pageValues["pa.maxOutputW"] = .double(5)
    backend.pageValues["pa.capArmed"] = .bool(true)
    return PaGainSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
