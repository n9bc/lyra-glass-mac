import SwiftUI

/// One row of the J16 table (`oc.grid`): an amateur band, a transverter chip or an SWL band.
struct OcRow: Equatable, Identifiable {
    var kind = "hf"
    var index = 0
    var name = ""
    var detail = ""
    var rx = 0
    var tx = 0
    var enabled = true

    var id: String { "\(kind)\(index)" }

    init(kind: String = "hf", index: Int = 0, name: String = "", detail: String = "", rx: Int = 0, tx: Int = 0,
         enabled: Bool = true) {
        self.kind = kind; self.index = index; self.name = name; self.detail = detail
        self.rx = rx; self.tx = tx; self.enabled = enabled
    }

    init(_ v: SettingValue) {
        kind = v["kind"]?.stringValue ?? "hf"
        index = v["index"]?.intValue ?? 0
        name = v["name"]?.stringValue ?? ""
        detail = v["detail"]?.stringValue ?? ""
        rx = v["rx"]?.intValue ?? 0
        tx = v["tx"]?.intValue ?? 0
        enabled = v["enabled"]?.boolValue ?? true
    }

    /// Whether J16 pin `pin` (1...7) is ticked in this row's RX or TX mask.
    nonisolated static func has(_ mask: Int, pin: Int) -> Bool { (mask >> (pin - 1)) & 1 == 1 }

    /// The `oc.setPin` argument for one cell.
    func pin(_ pin: Int, tx: Bool, on: Bool) -> SettingValue {
        .map(["kind": .string(kind), "index": .int(index), "pin": .int(pin), "tx": .bool(tx), "on": .bool(on)])
    }
}

/// Settings → Filters / BCD, natively (SettingsDialog::buildFiltersBcdTab): the J16 open-collector
/// table that switches an external filter board per band, the transmit-pin actions, the HL2 IO
/// board and the J3 Band Volts bit.
///
/// Nothing here keys the radio, but a wrong pin is a wrong filter on transmit, so replacing the
/// table asks first. Left out on the Mac: USB-BCD (Windows-only FTDI driver), the Protocol 2
/// radio-filter lamps (ANAN / Brick3 display), the inert split-pins box and the IO board's
/// transverter policy, which no longer changes what's sent.
struct FiltersSettingsPane: View {
    @Bindable var store: SettingsStore

    /// OcAccessory (0 Off, 1 N2ADR, 2 Custom).
    nonisolated static let accessories: [(value: Int, title: String)] = [(0, "Off"), (1, "N2ADR"), (2, "Custom")]

    /// TxPinAction, in its stored order.
    nonisolated static let pinActions: [(value: Int, title: String)] = [
        (0, "MOX"), (1, "Tune"), (2, "2-Tone"), (3, "MOX / Tune"), (4, "MOX / 2-Tone"),
        (5, "Tune / 2-Tone"), (6, "MOX / Tune / 2-Tone"),
    ]

    /// What each pin switches on the stock N2ADR board.
    nonisolated static let n2adrPins = [
        "160 m LPF", "80 m LPF", "60 / 40 m LPF", "30 / 20 m LPF", "17 / 15 m LPF", "12 / 10 m LPF",
        "3 MHz HPF (receive on 80–10 m)",
    ]

    /// "Live J16: 20m", naming the row the dial is on.
    nonisolated static func liveText(_ live: SettingValue, rows: [OcRow]) -> String {
        let kind = live["kind"]?.stringValue ?? ""
        let index = live["index"]?.intValue ?? -1
        guard let row = rows.first(where: { $0.kind == kind && $0.index == index }) else {
            return "Live J16: none (general coverage, CB or outside the table). All pins off."
        }
        switch kind {
        case "xvtr": return "Live J16: \(row.name). Empty ticks leave the pins off, so an HF amplifier on J16 won't follow the IF."
        case "swl": return "Live J16: \(row.name) (SWL row)."
        default: return "Live J16: \(row.name)."
        }
    }

    nonisolated static func ioStatusText(_ code: String) -> String {
        switch code {
        case "detected": "Detected"
        case "forced": "Forced present"
        case "protocol2": "Protocol 2: not used"
        default: "Not detected"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            boardCard
            pinActionCard
            ioBoardCard
            bandVoltsCard
        }
    }

    // MARK: - J16 table

    private var boardCard: some View {
        let accessory = store.page("oc.accessory", .int(0)).intValue ?? 0
        let rows = store.list("oc.grid").map(OcRow.init)
        let swlOpen = store.pageBool("qs:hw/ocSwlRowsOpen", false)
        return SettingsCard("Filter board", subtitle: "J16 open-collector pins, per band") {
            HStack(spacing: 12) {
                SettingsMenuPicker("OC accessory", selection: Binding(get: { accessory }, set: { setAccessory($0, from: accessory) }),
                                   options: Self.accessories)
                    .help("Off sends no pins (the table is kept). N2ADR loads the stock HF low-pass map, and each SWL row gets the filter of the ham band above it. Custom sends the table as ticked; editing an N2ADR tick switches to Custom.")
                Spacer()
                Text("Live pins").font(.system(size: 11)).foregroundStyle(LyraDS.Palette.textMuted)
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let pins = store.read("oc.live")?["pins"]?.intValue ?? 0
                    HStack(spacing: 3) {
                        ForEach(1...7, id: \.self) { p in
                            lamp(p, on: OcRow.has(pins, pin: p))
                        }
                    }
                }
            }
            SettingsNote("Check the receive and transmit pins match your board's wiring, at low power on every band, before you key an amplifier. A wrong pin is a wrong filter: out-of-band emissions or a burned low-pass relay.",
                         tone: LyraDS.Palette.yellow)
            SettingsNote("On a stock N2ADR board: " + Self.n2adrPins.enumerated().map { "\($0.offset + 1) \($0.element)" }
                .joined(separator: ", ") + ". 6 m has all pins off. For a radio DB9 / ACC cable, tick the cells that match your cable; the Yaesu example only gives a starting grid.")
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let live = store.read("oc.live") ?? .map([:])
                VStack(alignment: .leading, spacing: 8) {
                    grid(rows, live: live, swlOpen: swlOpen)
                        .disabled(accessory == 0)
                    SettingsNote(Self.liveText(live, rows: rows), tone: LyraDS.Palette.chipText)
                }
            }
            HStack(spacing: 8) {
                Button("Load N2ADR") { load("oc.loadN2adr", "Load the N2ADR map?", "Replaces the amateur and SWL rows with the stock N2ADR filter map. Transverter rows are kept.") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                Button("Yaesu A–D example") { load("oc.loadYaesuExample", "Load the Yaesu A–D example?", "Replaces the amateur rows with a starting grid: pins 1–4 are A–D, 160 m = 1 through 10 m = 9, 6 m = 10. Check it against your amplifier at low power. Transverter rows stay empty.") }
                    .buttonStyle(ConsoleChipButtonStyle(.plain))
                Button("Clear all") { clearAll() }
                    .buttonStyle(ConsoleChipButtonStyle(.warn))
                Spacer()
                SettingsCheck("Allow hot switching", isOn: store.pageBool("oc.allowHotSwitch", false))
                    .help("Let transmit-pin edits take effect while you're transmitting. Off is safer: edits apply at the next key-down.")
            }
        }
    }

    private func grid(_ rows: [OcRow], live: SettingValue, swlOpen: Binding<Bool>) -> some View {
        let liveId = "\(live["kind"]?.stringValue ?? "")\(live["index"]?.intValue ?? -1)"
        let hf = rows.filter { $0.kind == "hf" }
        let xvtr = rows.filter { $0.kind == "xvtr" }
        let swl = rows.filter { $0.kind == "swl" }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                Text("Band").frame(width: 96, alignment: .leading)
                Text("Receive pins").foregroundStyle(LyraDS.Palette.green).frame(width: 7 * 24, alignment: .center)
                Color.clear.frame(width: 14)
                Text("Transmit pins").foregroundStyle(LyraDS.Palette.pink).frame(width: 7 * 24, alignment: .center)
            }
            .font(.system(size: 10, weight: .bold)).tracking(0.5).foregroundStyle(LyraDS.Palette.textMuted)
            HStack(spacing: 0) {
                Color.clear.frame(width: 96, height: 1)
                pinNumbers
                Color.clear.frame(width: 14, height: 1)
                pinNumbers
            }
            ForEach(hf) { gridRow($0, live: $0.id == liveId) }
            sectionLabel("Transverter chips (empty leaves the pins off)")
            ForEach(xvtr) { gridRow($0, live: $0.id == liveId) }
            Button {
                swlOpen.wrappedValue.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: swlOpen.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                    Text("SWL broadcast rows (\(swl.count)). A ham row wins where they overlap.")
                }
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(LyraDS.Palette.cyan)
                .padding(.top, 6)
            }
            .buttonStyle(.plain)
            .help("Used only when the dial is outside every ham band and transverter chip. N2ADR seeds each row with the filter of the ham band above it. CB and general coverage keep the pins off.")
            if swlOpen.wrappedValue {
                ForEach(swl) { gridRow($0, live: $0.id == liveId) }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(LyraDS.Palette.void.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LyraDS.Palette.chipBorder))
    }

    private var pinNumbers: some View {
        HStack(spacing: 0) {
            ForEach(1...7, id: \.self) { p in
                Text("\(p)").font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LyraDS.Palette.textMuted).frame(width: 24)
                    .help(Self.n2adrPins[p - 1] + " (N2ADR)")
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(LyraDS.Palette.cyan).padding(.top, 6)
    }

    private func gridRow(_ row: OcRow, live: Bool) -> some View {
        HStack(spacing: 0) {
            Text(row.enabled ? row.name : "\(row.name) (off)")
                .font(.system(size: 12, weight: live ? .bold : .regular))
                .foregroundStyle(live ? LyraDS.Palette.void : (row.enabled ? LyraDS.Palette.chipText : LyraDS.Palette.textMuted))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(live ? LyraDS.Palette.green : .clear))
                .frame(width: 96, alignment: .leading)
                .help(row.detail)
            pins(row, tx: false)
            Rectangle().fill(LyraDS.Palette.chipBorder).frame(width: 1, height: 16).padding(.horizontal, 6.5)
            pins(row, tx: true)
        }
    }

    private func pins(_ row: OcRow, tx: Bool) -> some View {
        let mask = tx ? row.tx : row.rx
        return HStack(spacing: 0) {
            ForEach(1...7, id: \.self) { p in
                let on = OcRow.has(mask, pin: p)
                Button { store.perform("oc.setPin", row.pin(p, tx: tx, on: !on)) } label: {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(on ? (tx ? LyraDS.Palette.pink : LyraDS.Palette.green) : LyraDS.Palette.chipFill)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(LyraDS.Palette.chipBorder))
                        .frame(width: 16, height: 16)
                        .frame(width: 24, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(row.name) \(tx ? "transmit" : "receive") pin \(p)")
                .accessibilityValue(on ? "on" : "off")
            }
        }
    }

    private func lamp(_ pin: Int, on: Bool) -> some View {
        Text("\(pin)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(on ? LyraDS.Palette.void : LyraDS.Palette.textMuted)
            .frame(width: 20, height: 20)
            .background(RoundedRectangle(cornerRadius: 4).fill(on ? LyraDS.Palette.green : LyraDS.Palette.chipFill))
            .help(Self.n2adrPins[pin - 1] + " (N2ADR)")
            .accessibilityLabel("Pin \(pin) \(on ? "on" : "off")")
    }

    // MARK: - Pin actions

    private var pinActionCard: some View {
        let pins = store.list("oc.pins")
        return SettingsCard("Transmit pin actions", subtitle: "Which transmit states drive each pin") {
            SettingsNote("PA·RX and PA·TX: when ticked, the pin is driven in receive or transmit only while the PA is on.")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text("Pin").frame(width: 30, alignment: .leading)
                    Text("Transmit action").frame(width: 190, alignment: .leading)
                    Text("PA·RX").frame(width: 50)
                    Text("PA·TX").frame(width: 50)
                }
                .font(.system(size: 10, weight: .bold)).tracking(0.5).foregroundStyle(LyraDS.Palette.textMuted)
                ForEach(Array(pins.enumerated()), id: \.offset) { i, p in
                    let pin = i + 1
                    HStack(spacing: 10) {
                        Text("\(pin)").font(.system(size: 12, weight: .semibold)).foregroundStyle(LyraDS.Palette.chipText)
                            .frame(width: 30, alignment: .leading)
                            .help(Self.n2adrPins[i] + " (N2ADR)")
                        SettingsMenuPicker("Pin \(pin) transmit action", selection: Binding(
                            get: { p["action"]?.intValue ?? 6 },
                            set: { store.perform("oc.setPinAction", .map(["pin": .int(pin), "action": .int($0)])) }),
                            options: Self.pinActions)
                            .frame(width: 190, alignment: .leading)
                        paToggle(pin, tx: false, on: p["paRx"]?.boolValue ?? false)
                        paToggle(pin, tx: true, on: p["paTx"]?.boolValue ?? false)
                    }
                }
            }
        }
    }

    private func paToggle(_ pin: Int, tx: Bool, on: Bool) -> some View {
        LyraToggle("", isOn: Binding(get: { on }, set: {
            store.perform("oc.setPinPa", .map(["pin": .int(pin), "tx": .bool(tx), "on": .bool($0)]))
        }), accent: LyraDS.Palette.cyan)
        .labelsHidden()
        .frame(width: 50)
        .accessibilityLabel("Pin \(pin) PA \(tx ? "transmit" : "receive")")
    }

    // MARK: - IO board and Band Volts

    private var ioBoardCard: some View {
        let status = store.page("io.status", .string("none")).stringValue ?? "none"
        return SettingsCard("HL2 IO board", subtitle: "HL2IOBoard on I2C 0x1D, Protocol 1") {
            SettingsRow("Status") {
                Text(Self.ioStatusText(status)).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(status == "none" ? LyraDS.Palette.textMuted : LyraDS.Palette.green)
            }
            SettingsNote("While the board answers (or is forced present), Lyra writes the TX frequency, the RF1 / Alt RX input and the RX frequency codes about every 350 ms, as deskHPSDR does. With no board, nothing is written.")
            SettingsCheck("Send RX frequency codes (registers 13 and 14)", isOn: store.pageBool("io.sendRxCodes", true))
                .help("Register 13 is RX1's frequency code, 14 is RX2's (or RX1's when SUB is off). Firmware that follows the RX band, such as K7MDL's Pico GPIO, uses them.")
            SettingsCheck("Force the IO board present", isOn: store.pageBool("io.forcePresent", false))
                .help("Skips detection and writes 0x1D every cycle. Only for a DIY Pico on I2C bus 2 without the PCA9536.")
        }
    }

    private var bandVoltsCard: some View {
        SettingsCard("J3 Band Volts", subtitle: "IO board fan header only, not the Pico or J4 analog") {
            SettingsNote("Leave this off for a stock N2ADR Pico, an M0AWS DB9 or a GP100 / GPA100 on J4: their analog comes from the IO board above. Turn it on only if your amplifier is wired to IO board J3, which then carries band volts instead of running a fan. Needs gateware 72p5 or later with the band-volts block.",
                         tone: LyraDS.Palette.yellow)
            SettingsCheck("Band Volts on J3 (fan PWM pin)", isOn: store.pageBool("io.bandVolts", false))
                .help("Sets the HL2's ADC dither bit, which the band-volts gateware uses to drive J3 with band voltage instead of fan speed.")
        }
    }

    // MARK: - Actions

    /// Picking N2ADR replaces the table, so it asks first when the table was custom.
    private func setAccessory(_ value: Int, from current: Int) {
        if value == 1, current == 2,
           !SettingsDialogs.confirm("Load the N2ADR map?",
                                    "Your custom ticks on the amateur and SWL rows will be replaced. Transverter rows are kept.",
                                    button: "Load N2ADR", destructive: true) {
            return
        }
        store.setPage("oc.accessory", .int(value))
    }

    private func load(_ action: String, _ title: String, _ message: String) {
        guard SettingsDialogs.confirm(title, message, button: "Load", destructive: true) else { return }
        store.perform(action)
    }

    private func clearAll() {
        guard SettingsDialogs.confirm("Clear every pin?",
                                      "Unticks every row, including transverter rows, and switches to Custom. No filter is selected until you tick them again.",
                                      button: "Clear all", destructive: true) else { return }
        store.perform("oc.clearAll")
    }
}

#Preview("Filters") {
    let backend = MockSettingsBackend()
    backend.pageValues["oc.accessory"] = .int(1)
    backend.actionResults["oc.grid"] = .list([
        .map(["kind": .string("hf"), "index": .int(0), "name": .string("160m"), "rx": .int(1), "tx": .int(1)]),
        .map(["kind": .string("hf"), "index": .int(5), "name": .string("20m"), "rx": .int(72), "tx": .int(8)]),
        .map(["kind": .string("xvtr"), "index": .int(0), "name": .string("2m"), "enabled": .bool(false)]),
    ])
    backend.actionResults["oc.live"] = .map(["kind": .string("hf"), "index": .int(5), "pins": .int(72)])
    backend.actionResults["oc.pins"] = .list(Array(repeating: .map(["action": .int(6)]), count: 7))
    return FiltersSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
