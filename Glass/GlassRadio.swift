// Lyra Glass: working a repeater, the S-Meter card's other faces, transverter bands, the radio's supply, and the check
// for a new version of the original Lyra. What they decide is in Observatory/Backend (Repeater, Transverters,
// MeterCard) and Observatory/Console/UpdateCheck.swift, where it is tested.
import AppKit
import SwiftUI

// MARK: Repeater

/// On the Transmit card in FM: which way the repeater's input is, how far, and the tone that opens it.
struct RepeaterRow: View {
    @Environment(GlassDesk.self) private var desk
    @State private var picked: [String: Int] = [:]

    var body: some View {
        let s = desk.backend.snapshot, r = s.repeater, offset = offset(r)
        // VFO lock stops a new transmit frequency, but not going back to the one heard, as with Split.
        let idle = !MOXPresentation(state: s.transmit.state).isLit, free = idle && !s.session.vfoLocked, back = free || idle && s.main.splitTx
        HStack(spacing: 4) {
            shift("\u{2212}", "below", -offset, r, free)
            Chip(title: "Simplex", on: !r.on && !s.main.splitTx, fill: true) { send(0) }
                .frame(minWidth: 50).help("Transmit on the frequency you hear")
                .disabled(!back).opacity(back ? 1 : 0.5)
            shift("+", "above", offset, r, free)
            Menu {
                Picker("Offset", selection: Binding(get: { offset }, set: { pick($0, r) })) {
                    ForEach(Set(Repeater.offsets + [offset]).sorted(), id: \.self) { Text(Self.title($0)).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: { Text(Self.title(offset)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                .help("How far the repeater\u{2019}s input is from its output")
                .disabled(!free).opacity(free ? 1 : 0.5)
            if let settings = desk.settings { ToneMenu(store: settings).disabled(!free).opacity(free ? 1 : 0.5) }
        }
        .menuStyle(.button).menuIndicator(.hidden).controlSize(.small).font(glassFont(10, .bold))
    }

    private func shift(_ title: String, _ side: String, _ hz: Int, _ r: RepeaterSnapshot, _ free: Bool) -> some View {
        let on = r.on && r.shiftHz.signum() == hz.signum(), ok = on || r.allows(shiftHz: hz)
        return Chip(title: title, on: on, fill: true) { send(hz) }.frame(maxWidth: 30)
            .disabled(!ok || !free).opacity(!ok ? 0.4 : free ? 1 : 0.5)
            .help(ok ? "Transmit \(Self.title(abs(hz))) \(side) the frequency you hear" : "That would transmit outside the band")
            .accessibilityLabel("Repeater input \(Self.title(abs(hz))) \(side)").accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The offset in use, else the one last picked on this band, else the band's usual one.
    private func offset(_ r: RepeaterSnapshot) -> Int {
        if r.on, r.shiftHz != 0 { return abs(r.shiftHz) }
        if let hz = picked[r.band] { return hz }
        let saved = UserDefaults.standard.integer(forKey: key(r.band))
        return saved > 0 ? saved : Repeater.usualHz(at: r.dialHz)
    }
    private func pick(_ hz: Int, _ r: RepeaterSnapshot) {
        picked[r.band] = hz
        UserDefaults.standard.set(hz, forKey: key(r.band))
        if r.on { send(r.shiftHz < 0 ? -hz : hz) }
    }
    private func key(_ band: String) -> String { "repeaterOffset." + band }
    private func send(_ hz: Int) { desk.backend.send(.setRepeater(shiftHz: hz)) }

    static func title(_ hz: Int) -> String {
        hz < 1_000_000 ? "\((Double(hz) / 1000).formatted(.number.grouping(.never))) kHz" : "\((Double(hz) / 1_000_000).formatted(.number.grouping(.never))) MHz"
    }
}

/// The CTCSS tone, which Settings > Microphone and Drive has too.
private struct ToneMenu: View {
    @Bindable var store: SettingsStore
    var body: some View {
        let on = store.page("tx.ctcssOn", .bool(false)).boolValue ?? false
        let hz = TxSettingsPane.ctcssSelection(store.page("tx.ctcssToneHz", .double(0)).doubleValue ?? 0)
        let now = on ? hz : 0
        Menu {
            Picker("Tone", selection: Binding(get: { now }, set: { set($0) })) {
                Text("No tone").tag(0.0)
                ForEach(TxSettingsPane.ctcssTones, id: \.self) { Text(String(format: "%.1f Hz", $0)).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { Text(now > 0 ? String(format: "%.1f", now) : "No tone").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
            .tint(now > 0 ? lit : nil).help("The tone sent with your voice, which many repeaters need")
            .accessibilityLabel("Repeater tone").accessibilityValue(now > 0 ? String(format: "%.1f hertz", now) : "Off")
    }
    /// The tone goes first, so the wrong one is never sent.
    private func set(_ hz: Double) {
        if hz > 0 { store.setPage("tx.ctcssToneHz", .double(hz)) }
        store.setPage("tx.ctcssOn", .bool(hz > 0))
    }
}

/// The Transmit card's one line of words: where the radio transmits, in FM or out of the band, beside its power on the
/// air, or why a repeater's shift ended (in any mode, since leaving FM can take XIT with it).
/// A frequency out of the band is never left out for the rest.
struct TransmitLine: View {
    let repeater: RepeaterSnapshot, fm: Bool, split: Bool, power: String?
    private var outside: Bool { repeater.warnsOutside(split: split) }
    var body: some View {
        if fm || outside || power != nil || repeater.note != nil {
            HStack(spacing: 8) {
                if power == nil, !outside, let note = repeater.note {
                    Text(note).foregroundStyle(OverloadLamp.amber)
                        .help(note == Repeater.xitOff ? "With XIT on, Lyra would have transmitted outside the band from the frequency you hear, so it switched XIT off."
                              : "The repeater\u{2019}s input would have left the band, so Lyra transmits on the frequency you hear again. Press \u{2212} or + to work a repeater here.")
                    frequency(short: true)
                } else {
                    if outside || fm { frequency(short: false).layoutPriority(1) }
                    if let power { Text(power).font(glassFont(11)) }
                }
            }
            .font(glassFont(10, .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
    }
    private func frequency(short: Bool) -> some View {
        let mhz = String(format: "%.4f", Double(repeater.txHz) / 1e6)
        return Text(outside ? "TX \(mhz)\(short ? "" : " MHz,") out of band" : short ? "TX \(mhz)" : "Transmits on \(mhz) MHz")
            .foregroundStyle(outside ? AnyShapeStyle(OverloadLamp.amber) : AnyShapeStyle(.foreground))
    }
}

/// In that line's place, why the radio won't transmit, whole, after the frequency where that matters: out of the band
/// always, and in FM as far as there is room.
struct TransmitProblem: View {
    let why: String, repeater: RepeaterSnapshot, fm: Bool, split: Bool
    var body: some View {
        let outside = repeater.warnsOutside(split: split), mhz = "TX " + String(format: "%.4f", Double(repeater.txHz) / 1e6)
        let red = Text(why).foregroundStyle(P.txFill)
        WholeText {
            outside ? Text("\(Text(mhz + " out of band").foregroundStyle(OverloadLamp.amber))  \(red)") : fm ? Text("\(mhz)  \(red)") : red
        } short: {
            // Amber alone says that it is out of the band, as the help does.
            outside ? Text("\(Text(mhz).foregroundStyle(OverloadLamp.amber))  \(red)") : red
        }
        .monospacedDigit().multilineTextAlignment(.center)
        .help(outside ? why + "\nThis would transmit out of the band" : why)
        .accessibilityElement(children: .ignore).accessibilityLabel(outside ? "\(why) \(mhz) is out of the band" : why)
    }
}

// MARK: S-Meter faces

/// The S-Meter card with a face picked in Settings > Meters.
struct MeterCardFace: View {
    let meter: MeterCardReading
    var body: some View {
        switch meter.style {
        case .arc: MeterArc(meter: meter)
        case .bar: MeterBar(meter: meter)
        case .ladder: MeterLadder(meter: meter)
        }
    }

    static let red = Color(red: 0.93, green: 0.27, blue: 0.25)
    /// The marks there is room to write along a scale this long, and where each goes: never past the ends by more than `over`.
    static func spaced(_ marks: [MeterCardReading.Mark], length: CGFloat, over: CGFloat) -> [(label: String, x: CGFloat)] {
        var out: [(label: String, x: CGFloat)] = [], end = -CGFloat.infinity
        for m in marks.sorted(by: { $0.position < $1.position }) {
            let half = CGFloat(m.label.count) * 3.3 + 1, x = min(max(length * m.position, half - over), length - half + over)
            if x - half >= end + 3 { out.append((m.label, x)); end = x + half }
        }
        return out
    }
}

private struct MeterArc: View {
    let meter: MeterCardReading
    var body: some View {
        Canvas { c, size in
            // A shallow arc over the readout, as wide as the card lets it be.
            let half = 62.0 * .pi / 180
            let r = min((size.width - 58) / (2 * sin(half)), (size.height - 16) / (1 - cos(half) + 0.36))
            let mid = CGPoint(x: size.width / 2, y: 15 + r)
            func at(_ v: Double, _ radius: CGFloat) -> CGPoint {
                let a = -Double.pi / 2 + (v * 2 - 1) * half
                return CGPoint(x: mid.x + radius * cos(a), y: mid.y + radius * sin(a))
            }
            func arc(_ from: Double, _ to: Double, _ color: Color) {
                guard to > from else { return }
                var p = Path()
                p.addArc(center: mid, radius: r, startAngle: .radians(-.pi / 2 + (from * 2 - 1) * half), endAngle: .radians(-.pi / 2 + (to * 2 - 1) * half), clockwise: false)
                c.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 7, lineCap: .butt))
            }
            func tick(_ v: Double, _ color: Color, _ width: CGFloat, from: CGFloat, to: CGFloat) {
                var p = Path()
                p.move(to: at(v, r + from)); p.addLine(to: at(v, r + to))
                c.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            arc(0, 1, .white.opacity(0.13))
            if meter.danger > 0 { arc(meter.danger, 1, MeterCardFace.red.opacity(0.4)) }
            arc(0, meter.level, lit)
            let length = r * 2 * half
            for m in MeterCardFace.spaced(meter.marks, length: length, over: 40) {
                // Further out at the sides, where the figures lie along the arc's edge.
                let v = m.x / length
                c.draw(Text(m.label).font(glassFont(9, .bold)).foregroundStyle(.white.opacity(0.7)), at: at(v, r + 11 + 6 * abs(v * 2 - 1)))
            }
            if meter.peak > 0 { tick(meter.peak, .white, 2, from: -5, to: 5) }
            if let most = meter.most, most > 0 { tick(most, MeterCardFace.red, 2.5, from: -5, to: 5) }
            tick(meter.level, .white, 2, from: -r * 0.36, to: 3)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 0) {
                if !meter.name.isEmpty { Text(meter.name).font(glassFont(10, .bold)).opacity(0.65) }
                Text(meter.text).font(glassFont(24)).minimumScaleFactor(0.6)
                Text(meter.lines.isEmpty ? " " : meter.lines.joined(separator: "   ")).font(glassFont(10, .bold)).opacity(0.7).minimumScaleFactor(0.8)
            }
            .lineLimit(1).monospacedDigit()
        }
        .modifier(Spoken(meter: meter))
    }
}

private struct MeterBar: View {
    let meter: MeterCardReading
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(meter.text).font(glassFont(32)).minimumScaleFactor(0.6)
                if !meter.name.isEmpty { Text(meter.name).font(glassFont(11, .bold)).opacity(0.65) }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 0) { ForEach(Array(meter.lines.enumerated()), id: \.offset) { Text($1) } }
                    .font(glassFont(11, .bold)).opacity(0.7)
            }
            .lineLimit(1).monospacedDigit()
            GeometryReader { g in
                let w = g.size.width
                Capsule().fill(.white.opacity(0.13)).frame(height: 18)
                if meter.danger > 0, meter.danger < 1 {
                    MeterCardFace.red.opacity(0.35).frame(width: w * (1 - meter.danger), height: 18).offset(x: w * meter.danger)
                        .mask(alignment: .topLeading) { Capsule().frame(width: w, height: 18) }
                }
                Rectangle().fill(lit).frame(width: w * meter.level, height: 18).frame(width: w, alignment: .leading).clipShape(.capsule)
                if meter.peak > 0 { post(meter.peak, .white, w) }
                if let most = meter.most, most > 0 { post(most, MeterCardFace.red, w) }
                ForEach(MeterCardFace.spaced(meter.marks, length: w, over: 0), id: \.x) { m in
                    Text(m.label).font(glassFont(9, .bold)).opacity(0.6).fixedSize().position(x: m.x, y: 28)
                }
            }
            .frame(height: 36)
        }
        .modifier(Spoken(meter: meter))
    }
    private func post(_ at: Double, _ color: Color, _ width: CGFloat) -> some View {
        Capsule().fill(color).frame(width: 3, height: 22).offset(x: min(max(width * at - 1.5, 0), width - 3), y: -2)
    }
}

/// Every reading at once, a line each.
private struct MeterLadder: View {
    let meter: MeterCardReading
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(meter.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 7) {
                    Text(row.label).opacity(0.65).frame(width: 38, alignment: .leading)
                    GeometryReader { g in
                        Capsule().fill(.white.opacity(0.13))
                        Capsule().fill(row.danger > 0 && row.level > row.danger ? MeterCardFace.red : lit).frame(width: g.size.width * row.level)
                    }
                    .frame(height: 7)
                    Text(row.value).monospacedDigit().frame(width: 62, alignment: .trailing)
                }
                .lineLimit(1).minimumScaleFactor(0.8).frame(maxHeight: 24)
                .accessibilityElement(children: .ignore).accessibilityLabel(row.label).accessibilityValue(row.value)
            }
        }
        .font(glassFont(10, .bold))
    }
}

/// A drawn face read out as one reading.
private struct Spoken: ViewModifier {
    let meter: MeterCardReading
    func body(content: Content) -> some View {
        content.accessibilityElement(children: .ignore).accessibilityLabel(meter.name.isEmpty ? "Signal" : meter.name)
            .accessibilityValue(([meter.text] + meter.lines).joined(separator: ", "))
    }
}

// MARK: Transverters and supply

/// A button for each transverter that is on; nothing without one.
struct TransverterChips: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let b = desk.backend.snapshot.band
        if !b.transverters.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 4)], spacing: 4) {
                ForEach(b.transverters) { t in
                    Chip(title: t.name, on: b.activeTransverter == t.slot, fill: true) { desk.backend.send(.tuneTransverter(t.slot)) }
                        .help("Transverter, \(BandModeColumnContent.megahertz(t.lowHz)) to \(BandModeColumnContent.megahertz(t.highHz))"
                              + (t.receiveOnly ? ". Receive only" : t.paOff ? ". The radio\u{2019}s amplifier stays off" : ". Transmits with the radio\u{2019}s amplifier"))
                }
            }
        }
    }
}

/// What the radio is fed, and what its amplifier draws. A dash where it doesn't say.
struct SupplyLine: View {
    @Environment(GlassDesk.self) private var desk
    var body: some View {
        let t = desk.backend.snapshot.telemetry
        HStack(spacing: 8) {
            reading("Supply", t.supplyV.map { String(format: "%.1f V", $0) })
            Spacer(minLength: 4)
            reading("PA current", t.paCurrentA.map { String(format: "%.2f A", $0) })
        }
        .font(glassFont(10, .bold)).lineLimit(1)
    }
    private func reading(_ title: String, _ value: String?) -> some View {
        HStack(spacing: 6) { Text(title).opacity(0.65); Text(value ?? "\u{2014}").monospacedDigit() }
            .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(value ?? "Not reported")
    }
}

// MARK: Updates

/// Lyra Glass > Check for Updates…: one question to GitHub, only when it is chosen, and the answer in words.
@MainActor enum UpdatePrompt {
    private static var asking = false

    static func run() {
        guard !asking else { return }
        asking = true
        Task {
            defer { asking = false }
            let session = URLSession(configuration: .ephemeral)
            let result = await UpdateCheck.latest { try await session.data(for: $0) }
            session.finishTasksAndInvalidate()
            let answer = UpdateCheck.answer(result, builtOn: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            let alert = NSAlert()
            alert.messageText = answer.title
            alert.informativeText = answer.text
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Open Release Page")
            if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(answer.page) }
        }
    }
}
