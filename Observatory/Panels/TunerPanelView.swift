import SwiftUI

// The Tuner panel: the manual-ATU memory (points are Settings → Tuner's `TunerPoint`). It follows the dial against the active antenna's stored
// Input / Inductor / Output settings and shows the matching point, or the nearest one, with the
// live SWR. Bound to the engine's TunerMemory ("tuner"). Nothing here keys the radio: the SWR is
// only a reading, and storing a point only saves text.

/// The panel's arithmetic, kept apart from the view so it can be tested.
enum TunerMath {
    /// How the live SWR reads.
    enum SwrTier: Equatable { case none, good, fair, poor }

    /// The Qt pill's colour bands: up to 1.5 good, up to 2.4 fair, worse above.
    static func swrTier(_ swr: Double?) -> SwrTier {
        guard let swr, swr >= 0 else { return .none }
        if swr <= 1.5 { return .good }
        if swr <= 2.4 { return .fair }
        return .poor
    }

    /// "7.074.000": the dial grouped as MHz.kHz.Hz, as TunerMemory::fmtFreq writes it.
    static func freqText(_ hz: Double) -> String {
        let v = Int64(hz.rounded())
        return String(format: "%lld.%03lld.%03lld", v / 1_000_000, (v % 1_000_000) / 1000, v % 1000)
    }

    static func swrText(_ swr: Double?) -> String {
        guard let swr, swr >= 0 else { return "SWR —" }
        return String(format: "SWR %.1f:1", swr)
    }

    /// "+1.5 kHz", "-0.3 kHz".
    static func deltaText(_ hz: Double) -> String {
        let k = hz / 1000
        return (k >= 0 ? "+" : "") + String(format: "%.1f kHz", k)
    }

    /// The stored points that bracket the dial: up to `each` just below, the exact match when
    /// the dial sits on one, and up to `each` just above. Each carries its index into the full
    /// (frequency-sorted) list, which is what TunerMemory's edit and delete take. Not the whole
    /// list: an antenna can hold hundreds of points; Settings → Tuner shows them all.
    static func nearby(_ points: [TunerPoint], currentHz: Double, matchIndex: Int, matchExact: Bool,
                       each: Int = 1) -> [(index: Int, point: TunerPoint)] {
        var below: [(Int, TunerPoint)] = []
        var above: [(Int, TunerPoint)] = []
        var exact: (Int, TunerPoint)?
        for (i, p) in points.enumerated() {
            if matchExact && i == matchIndex { exact = (i, p); continue }
            if p.freqHz <= currentHz { below.append((i, p)) } else { above.append((i, p)) }
        }
        var out = Array(below.suffix(max(each, 0)))
        if let exact { out.append(exact) }
        out += above.prefix(max(each, 0))
        return out.map { (index: $0.0, point: $0.1) }
    }
}

struct TunerPanelView: View {
    @Environment(\.showsPanelTitles) private var showsTitle
    let tuner: PanelObjectStore
    /// The live SWR, nil while there is no reading (receive).
    let swr: @MainActor () -> Double?

    /// The store-a-new-point editor is open.
    @State private var adding = false
    @State private var draft = TunerPoint(freqHz: 0)
    /// The new point's box being typed in, by its placeholder.
    @FocusState private var typing: String?
    /// Editing stored rows: only the one clicked is editable.
    @State private var editRows = false
    @State private var editIndex: Int?
    @State private var rowDraft = TunerPoint(freqHz: 0)
    @State private var confirmDelete: Int?

    private var points: [TunerPoint] { tuner.value("points")?.listValue.map { TunerPoint($0) } ?? [] }
    private var matchValid: Bool { tuner.bool("matchValid") }
    private var matchExact: Bool { tuner.bool("matchExact") }
    private var collapsed: Bool { tuner.bool("collapsed") }

    private var matchColor: Color {
        !matchValid ? LyraDS.Palette.textDim : (matchExact ? LyraDS.Palette.green : LyraDS.Palette.yellow)
    }

    var body: some View {
        Group {
            if showsTitle { window } else { card }
        }
        .onChange(of: tuner.int("activeAntenna")) { _, _ in
            editIndex = nil
            confirmDelete = nil
        }
    }

    // MARK: In a card

    /// Rearranges itself for the card's size: the stored points go beside the match when there is width, more
    /// of them show when there is height, and the least needed parts go first when there is neither.
    private var card: some View {
        GeometryReader { g in
            let wide = g.size.width >= 640, narrow = g.size.width < 330
            Group {
                if adding || editRows {
                    // Being typed in, so nothing may come and go: it scrolls instead.
                    ScrollView { cardStack(rows: 2, wide: wide, narrow: narrow) }
                } else {
                    ViewThatFits(in: .vertical) {
                        if !collapsed {
                            ForEach([8, 6, 5, 4, 3, 2, 1], id: \.self) { cardStack(rows: $0, wide: wide, narrow: narrow) }
                        }
                        // No room for the list: the three settings get bigger instead of leaving a gap.
                        ForEach([44, 34, 28, 22], id: \.self) { cardStack(rows: 0, wide: false, narrow: narrow, digits: $0) }
                        ForEach([34, 28, 22], id: \.self) { digits in
                            VStack(alignment: .leading, spacing: 8) { contextLine; tiles(digits, fill: true) }
                        }
                        tiles(22, fill: true)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
    }

    /// `rows`: stored points to show each side of the dial; 0 leaves the list out.
    @ViewBuilder private func cardStack(rows: Int, wide: Bool, narrow: Bool, digits: CGFloat = 22) -> some View {
        let match = VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                if collapsed { Spacer(minLength: 0) } else { FlowLayout(spacing: 6) { antennaButtons } .frame(maxWidth: .infinity, alignment: .leading) }
                HStack(spacing: 6) { swrPill; headerButtons }.fixedSize()
            }
            outOfBand
            contextLine
            tiles(digits, fill: (rows == 0 || wide) && !adding)
            if adding { newPointEditor }
        }
        if rows == 0 { match } else if wide {
            HStack(alignment: .top, spacing: 12) {
                match.frame(maxWidth: .infinity)
                table(each: rows, narrow: false).frame(maxWidth: .infinity)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) { match; table(each: rows, narrow: narrow) }
        }
    }

    // MARK: In a window

    private var window: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                if !collapsed { antennas }
                outOfBand
                contextLine
                tiles()
                if adding { newPointEditor }
                if !collapsed { table(each: 1, narrow: false) }
            }
            .padding(14)
        }
    }

    @ViewBuilder private var outOfBand: some View {
        if !collapsed && !tuner.bool("activeCovers") && tuner.double("currentFreqHz") > 0 {
            Label("Antenna out of band", systemImage: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LyraDS.Palette.yellow)
        }
    }

    // MARK: Header

    private var header: some View {
        PanelHeader("Tuner", subtitle: showsTitle ? "manual ATU memory" : nil) {
            swrPill
            headerButtons
        }
    }

    @ViewBuilder private var headerButtons: some View {
        if !collapsed {
            Button {
                editRows.toggle()
                editIndex = nil
                confirmDelete = nil
            } label: { Image(systemName: "pencil") }
            .buttonStyle(ConsoleChipButtonStyle(editRows ? .on : .plain, height: 22))
            .help("Edit or delete stored points")
        }
        Button {
            tuner.set("collapsed", .bool(!collapsed))
        } label: { Image(systemName: collapsed ? "chevron.down" : "chevron.up") }
        .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
        .help(collapsed ? "Show antennas and stored points" : "Show the basics only")
    }

    private var swrPill: some View {
        let value = swr()
        let color: Color = switch TunerMath.swrTier(value) {
        case .none: LyraDS.Palette.textMuted
        case .good: LyraDS.Palette.green
        case .fair: LyraDS.Palette.yellow
        case .poor: LyraDS.Palette.pink
        }
        return Text(TunerMath.swrText(value))
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(color.opacity(0.1)))
            .overlay(Capsule().strokeBorder(color.opacity(0.45), lineWidth: 1))
            .help("Live SWR while transmitting")
    }

    // MARK: Antennas

    private var antennas: some View {
        HStack(spacing: 6) {
            Text("Antenna")
                .font(.system(size: 11))
                .foregroundStyle(LyraDS.Palette.textMuted)
            antennaButtons
            Spacer(minLength: 0)
        }
    }

    private var antennaButtons: some View {
        let names = tuner.value("antennaNames")?.listValue.compactMap(\.stringValue) ?? []
        let active = tuner.int("activeAntenna")
        let hz = tuner.double("currentFreqHz")
        return ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                let covers = tuner.read("antennaCoversFreq", .int(i), .double(hz))?.boolValue ?? false
                // Only the chosen antenna is lit. One that covers the dial has a dot: lit too, it looked stuck on.
                Button { tuner.set("activeAntenna", .int(i)) } label: {
                    HStack(spacing: 4) {
                        if covers && i != active { Circle().fill(LyraDS.Palette.textMuted).frame(width: 4, height: 4) }
                        Text(name)
                    }
                }
                    .buttonStyle(ConsoleChipButtonStyle(i == active ? .on : .plain, height: 22))
                    .accessibilityAddTraits(i == active ? .isSelected : [])
                    .help(covers ? "\(name) covers this frequency" : name)
            }
    }

    // MARK: Match

    /// The words about the match drop under the frequency when there is no room beside it.
    private var contextLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) { dial; matchWords; Spacer(minLength: 8); storeButton }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 10) { dial; Spacer(minLength: 4); storeButton }
                matchWords
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private var dial: some View {
        Text(tuner.string("currentBand").isEmpty ? "—" : tuner.string("currentBand"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(LyraDS.Palette.cyan)
        Text(tuner.string("currentFreqText"))
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(LyraDS.Palette.textPrimary)
    }

    private var matchWords: some View {
        HStack(spacing: 5) {
            Circle().fill(matchColor).frame(width: 7, height: 7)
            Text(!matchValid ? "nothing stored"
                 : (matchExact ? "exact match" : "nearest " + TunerMath.deltaText(tuner.double("matchDeltaHz"))))
                .font(.system(size: 11))
                .foregroundStyle(matchValid ? matchColor : LyraDS.Palette.textMuted)
        }
    }

    @ViewBuilder private var storeButton: some View {
        if !adding && !(matchValid && matchExact) {
            Button("Store") { startAdding() }
                .buttonStyle(ConsoleChipButtonStyle(.on, height: 22))
                .help("Save this frequency's tuner setting for the selected antenna")
        }
    }

    /// `fill`: the tiles take whatever height is left.
    private func tiles(_ digits: CGFloat = 22, fill: Bool = false) -> some View {
        HStack(spacing: 8) {
            tile("Input", tuner.string("matchInput"), digits, fill)
            tile("Inductor", tuner.string("matchInductor"), digits, fill)
            tile("Output", tuner.string("matchOutput"), digits, fill)
        }
    }

    private func tile(_ title: String, _ value: String, _ digits: CGFloat, _ fill: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // "IND" where "INDUCTOR" would be cut short.
            ViewThatFits(in: .horizontal) {
                Text(title.uppercased())
                Text(title.prefix(3).uppercased())
            }
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(LyraDS.Palette.textMuted)
            .lineLimit(1)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: digits, weight: .semibold).monospacedDigit())
                .foregroundStyle(value.isEmpty ? LyraDS.Palette.textDim : matchColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .leading)
        .consolePanel(padding: 10)
    }

    // MARK: New point

    private func startAdding() {
        draft = TunerPoint(freqHz: tuner.double("currentFreqHz"))
        adding = true
    }

    private var newPointEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("New point · \(tuner.string("currentBand")) · \(tuner.string("currentFreqText"))")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LyraDS.Palette.textPrimary)
            HStack(spacing: 8) {
                field("Input", $draft.input)
                field("Inductor", $draft.inductor)
                field("Output", $draft.output)
            }
            field("Note (optional)", $draft.note)
            HStack {
                Spacer()
                Button("Cancel") { adding = false }
                    .buttonStyle(ConsoleChipButtonStyle(.plain, height: 24))
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    // The dial at Store time, so tuning while typing does not move the point.
                    tuner.call("storePoint", .double(draft.freqHz), .string(draft.input),
                               .string(draft.output), .string(draft.inductor), .string(draft.note))
                    adding = false
                }
                .buttonStyle(ConsoleChipButtonStyle(.on, height: 24))
                .disabled(draft.freqHz <= 0)
            }
        }
        .consolePanel(padding: 12)
    }

    private func field(_ placeholder: String, _ text: Binding<String>) -> some View {
        TextField(placeholder, text: text, prompt: LoggerStyle.prompt(placeholder))
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(LyraDS.Palette.textPrimary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(LyraDS.Palette.textBox))
            .overlay(TextBoxOutline(focused: typing == placeholder))
            .focused($typing, equals: placeholder)
            .accessibilityLabel(placeholder)
    }

    // MARK: Stored points

    private func table(each: Int, narrow: Bool) -> some View {
        let all = points
        let near = TunerMath.nearby(all, currentHz: tuner.double("currentFreqHz"),
                                    matchIndex: tuner.int("matchIndex"), matchExact: matchExact, each: each)
        return VStack(alignment: .leading, spacing: 4) {
            row(band: "Band", freq: "Freq", input: "In", inductor: "Ind", output: "Out", header: true, narrow: narrow)
            Divider().overlay(LyraDS.Palette.border)
            ForEach(near, id: \.index) { item in
                storedRow(item.index, item.point, narrow: narrow)
            }
            HStack {
                if near.isEmpty || all.count > near.count {
                    Text(near.isEmpty ? "No stored points near this frequency."
                         : "Nearest stored points · the full list is in Settings → \(SettingsCatalog.name("tuner"))")
                        .font(.system(size: 11))
                        .foregroundStyle(LyraDS.Palette.textMuted)
                }
                Spacer()
                if !adding {
                    Button("Add current freq") { startAdding() }
                        .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                }
            }
            .padding(.top, 4)
            if editRows {
                Text("Click a row to edit it. Return saves.")
                    .font(.system(size: 10))
                    .foregroundStyle(LyraDS.Palette.textDim)
            }
        }
        .consolePanel(padding: 12)
    }

    @ViewBuilder
    private func storedRow(_ index: Int, _ p: TunerPoint, narrow: Bool) -> some View {
        let here = tuner.int("matchIndex") == index
        if editRows && editIndex == index {
            HStack(spacing: 8) {
                Text(p.band).frame(width: 44, alignment: .leading)
                Text(TunerMath.freqText(p.freqHz)).frame(width: 100, alignment: .leading)
                field("In", $rowDraft.input).onSubmit { saveRow(index) }
                field("Ind", $rowDraft.inductor).onSubmit { saveRow(index) }
                field("Out", $rowDraft.output).onSubmit { saveRow(index) }
                Button { saveRow(index) } label: { Image(systemName: "checkmark") }
                    .buttonStyle(ConsoleChipButtonStyle(.on, height: 22))
                    .help("Save this point")
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(LyraDS.Palette.textPrimary)
        } else {
            HStack(spacing: 8) {
                row(band: p.band, freq: TunerMath.freqText(p.freqHz), input: p.input, inductor: p.inductor,
                    output: p.output, header: false, here: here, narrow: narrow)
                if editRows { deleteControl(index) }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard editRows else { return }
                confirmDelete = nil
                rowDraft = p
                editIndex = index
            }
        }
    }

    private func saveRow(_ index: Int) {
        tuner.call("updatePoint", .int(index), .string(rowDraft.input), .string(rowDraft.output),
                   .string(rowDraft.inductor), .string(rowDraft.note))
        editIndex = nil
    }

    @ViewBuilder
    private func deleteControl(_ index: Int) -> some View {
        if confirmDelete == index {
            Button("Delete") {
                confirmDelete = nil
                editIndex = nil
                tuner.call("deletePoint", .int(index))
            }
            .buttonStyle(ConsoleChipButtonStyle(.hot, height: 22))
            Button { confirmDelete = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                .help("Keep this point")
        } else {
            Button { confirmDelete = index } label: { Image(systemName: "trash") }
                .buttonStyle(ConsoleChipButtonStyle(.plain, height: 22))
                .help("Delete this point")
        }
    }

    private func row(band: String, freq: String, input: String, inductor: String, output: String,
                     header: Bool, here: Bool = false, narrow: Bool = false) -> some View {
        let color = header ? LyraDS.Palette.textMuted : (here ? LyraDS.Palette.cyan : LyraDS.Palette.textPrimary)
        return HStack(spacing: 8) {
            if !narrow {
                Text(band).frame(width: 44, alignment: .leading)
                    .foregroundStyle(header ? color : (here ? LyraDS.Palette.cyan : LyraDS.Palette.textMuted))
            }
            Text(freq).frame(width: narrow ? 78 : 100, alignment: .leading)
            Text(input.isEmpty ? "—" : input).frame(maxWidth: .infinity, alignment: .leading)
            Text(inductor.isEmpty ? "—" : inductor).frame(maxWidth: .infinity, alignment: .leading)
            Text(output.isEmpty ? "—" : output).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: header ? 11 : 12, weight: here ? .semibold : .regular).monospacedDigit())
        .foregroundStyle(color)
        .frame(minHeight: 24)
    }
}
