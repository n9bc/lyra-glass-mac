import SwiftUI

/// One stored tuner setting (TunerMemory::points()).
struct TunerPoint: Equatable {
    var freqHz = 0.0
    var band = ""
    var input = ""
    var output = ""
    var inductor = ""
    var note = ""

    init(freqHz: Double = 0, band: String = "", input: String = "", output: String = "",
         inductor: String = "", note: String = "") {
        self.freqHz = freqHz; self.band = band; self.input = input
        self.output = output; self.inductor = inductor; self.note = note
    }

    init(_ v: SettingValue) {
        freqHz = v["freqHz"]?.doubleValue ?? 0
        band = v["band"]?.stringValue ?? ""
        input = v["input"]?.stringValue ?? ""
        output = v["output"]?.stringValue ?? ""
        inductor = v["inductor"]?.stringValue ?? ""
        note = v["note"]?.stringValue ?? ""
    }

    /// The edit action's argument for row `index`.
    func edit(_ index: Int) -> SettingValue {
        .map(["index": .int(index), "freqHz": .double(freqHz), "input": .string(input),
              "output": .string(output), "inductor": .string(inductor), "note": .string(note)])
    }

    /// "14.100000", the classic Freq (MHz) cell.
    nonisolated static func mhz(_ hz: Double) -> String { String(format: "%.6f", hz / 1e6) }

    /// MHz text to Hz; nil for anything that isn't a positive number (the classic cell reverts).
    nonisolated static func hz(fromMHz text: String) -> Double? {
        guard let v = Double(text.trimmingCharacters(in: .whitespaces)), v > 0 else { return nil }
        return v * 1e6
    }
}

/// Settings → Tuner, natively (SettingsDialog::buildTunerTab): the manual-ATU memory, per antenna.
struct TunerSettingsPane: View {
    @Bindable var store: SettingsStore
    @State private var selected: Int?

    private var names: [String] { store.page("tuner:antennaNames", .list([])).listValue.compactMap(\.stringValue) }
    private var points: [TunerPoint] { store.page("tuner:points", .list([])).listValue.map(TunerPoint.init) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            antennaCard
            pointsCard
        }
        .onChange(of: points) { _, list in if let s = selected, s >= list.count { selected = nil } }
    }

    private var antennaCard: some View {
        let active = store.pageInt("tuner:activeAntenna", 0)
        return SettingsCard("Antenna") {
            SettingsRow("Active antenna") {
                SettingsMenuPicker("Active antenna", selection: Binding(
                    get: { active.wrappedValue },
                    set: { active.wrappedValue = $0; selected = nil }),
                    options: names.enumerated().map { ($0.offset, $0.element) })
            }
            SettingsRow("Name") {
                SettingsTextField("Antenna name", text: Binding(
                    get: { names.indices.contains(active.wrappedValue) ? names[active.wrappedValue] : "" },
                    set: { store.perform("tuner.rename", .map(["index": .int(active.wrappedValue), "name": .string($0)])) }),
                    placeholder: "Antenna name")
            }
            SettingsRow("Match window (±)", help: "How close the dial must be to a stored point to count as an exact (green) match. Tune farther than this and the nearest point is shown amber with the offset.") {
                SettingsNumberField("Match window", value: store.pageDouble("tuner:matchToleranceHz", 1000),
                                    range: 50...20000, step: 50, suffix: "Hz")
            }
        }
    }

    private static let columns: [(title: String, width: CGFloat)] = [
        ("Freq (MHz)", 100), ("Band", 50), ("Input", 80), ("Output", 80), ("Inductor", 80), ("Note", 170),
    ]

    private var pointsCard: some View {
        let list = points
        return SettingsCard("Stored tuner settings", subtitle: "Edit a cell, then press Return") {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    ForEach(Self.columns, id: \.title) { c in
                        Text(c.title).font(.system(size: 10, weight: .bold)).tracking(0.5)
                            .foregroundStyle(LyraDS.Palette.textMuted).frame(width: c.width, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 4)
                ForEach(Array(list.enumerated()), id: \.offset) { i, p in row(i, p) }
                if list.isEmpty {
                    SettingsNote("No stored points for this antenna yet. Tune, set the tuner, then Add current freq.")
                        .padding(8)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8).fill(LyraDS.Palette.void.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LyraDS.Palette.chipBorder))
            HStack(spacing: 8) {
                Button("Add current freq") { store.perform("tuner.addCurrent") }
                    .buttonStyle(ConsoleChipButtonStyle(.on))
                Button("Delete") {
                    if let s = selected { store.perform("tuner.delete", .int(s)); selected = nil }
                }
                .buttonStyle(ConsoleChipButtonStyle(.plain)).disabled(selected == nil)
                Spacer()
                Button("Clear all") { clearAll() }
                    .buttonStyle(ConsoleChipButtonStyle(.warn)).disabled(list.isEmpty)
            }
        }
    }

    private func row(_ i: Int, _ p: TunerPoint) -> some View {
        let isSel = selected == i
        return HStack(spacing: 6) {
            cell(i, width: 100, text: { TunerPoint.mhz($0.freqHz) }) { v, q in
                guard let hz = TunerPoint.hz(fromMHz: v) else { return nil }
                q.freqHz = hz
                return q
            }
            Text(p.band).font(.system(size: 12)).foregroundStyle(LyraDS.Palette.textMuted)
                .frame(width: 50, alignment: .leading)
            cell(i, width: 80, text: \.input) { v, q in q.input = v; return q }
            cell(i, width: 80, text: \.output) { v, q in q.output = v; return q }
            cell(i, width: 80, text: \.inductor) { v, q in q.inductor = v; return q }
            cell(i, width: 170, text: \.note) { v, q in q.note = v; return q }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSel ? LyraDS.Palette.cyan.opacity(0.18) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { selected = isSel ? nil : i }
    }

    /// An editable cell, read live from the stored row; `apply` returns the edited row, or nil
    /// to refuse the text (the field then shows the stored value again).
    private func cell(_ i: Int, width: CGFloat, text: @escaping (TunerPoint) -> String,
                      apply: @escaping (String, inout TunerPoint) -> TunerPoint?) -> some View {
        SettingsTextField("Tuner point \(i + 1)", text: Binding(
            get: { points.indices.contains(i) ? text(points[i]) : "" },
            set: { v in
                guard points.indices.contains(i) else { return }
                var q = points[i]
                if let edited = apply(v, &q) { store.perform("tuner.edit", edited.edit(i)) }
            }),
            width: width)
    }

    private func clearAll() {
        guard SettingsDialogs.confirm("Clear tuner memory", "Delete all stored points for this antenna?",
                                      button: "Delete all", destructive: true) else { return }
        store.perform("tuner.clear")
        selected = nil
    }
}

#Preview("Tuner") {
    let backend = MockSettingsBackend()
    backend.pageValues["tuner:antennaNames"] = .list([.string("Hex beam"), .string("80m dipole")])
    backend.pageValues["tuner:points"] = .list([
        .map(["freqHz": .double(14_100_000), "band": .string("20 M"), "input": .string("42"),
              "output": .string("58"), "inductor": .string("3"), "note": .string("low SWR")]),
    ])
    return TunerSettingsPane(store: SettingsStore(backend: backend))
        .padding(20)
        .frame(width: 900)
        .background(LyraDS.Palette.void)
}
