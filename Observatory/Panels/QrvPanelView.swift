import SwiftUI

// The QRV board: publish this station (QRV) or leave it (QRT), and see who else is on. The live
// engine (`LyraEngineFacade`, see `Bridge/LyraEngineFacade+Panels.swift`) and `MockQrvBackend`
// conform. Same client, wording and rules as the Qt dock (src/qrv/QrvPanel.cpp).

struct QrvRow: Equatable, Identifiable, Sendable {
    var call: String
    var band: String
    var mode: String
    /// Nil when the station did not share a frequency.
    var hz: Int64?
    var app: String
    var note: String
    /// A Lyra row that shared its frequency: double-click tunes to it.
    var spottable: Bool

    /// Call and app: the Qt dock keeps a selection by the same pair across roster refreshes.
    var id: String { "\(call)|\(app)|\(band)|\(mode)" }
}

struct QrvState: Equatable, Sendable {
    var optIn = false
    var publishing = false
    var callsign = ""
    var lastError = ""
    var rows: [QrvRow] = []
}

@MainActor
protocol QrvBackend: AnyObject {
    /// Nil when the client is not built.
    func qrvState() -> QrvState?
    func setQrvPublishing(_ on: Bool)
    /// The roster is fetched only while a QRV panel is showing.
    func setQrvRosterWatching(_ on: Bool)
    func tuneQrvSpot(hz: Int64, mode: String)
}

enum QrvMath {
    static func status(_ s: QrvState) -> String {
        if !s.optIn { return "QRV is off in Settings." }
        if s.publishing { return "QRV as \(s.callsign) — heartbeat ~30 s" }
        return "Not publishing. Click QRV when the radio is running."
    }

    static func buttonHelp(_ s: QrvState) -> String {
        s.optIn
            ? "Publish this station on the QRV board (POST heartbeat). QRT removes it at once."
            : "Turn on QRV in Settings → \(SettingsCatalog.name("network")) first."
    }

    /// This station's own Lyra row, drawn in the accent colour.
    static func isMine(_ row: QrvRow, callsign: String) -> Bool {
        !callsign.isEmpty && row.app == "Lyra"
            && row.call.caseInsensitiveCompare(callsign) == .orderedSame
    }

    static func rowHelp(_ row: QrvRow) -> String {
        guard row.spottable, let hz = row.hz else { return "Tune is only a Lyra row that shared frequency." }
        return "Double-click to tune the focused receiver to \(row.call) at \(hz) Hz \(row.mode)"
    }

    static func hzText(_ row: QrvRow) -> String { row.hz.map(String.init) ?? "—" }
}

@MainActor @Observable
final class QrvPanelModel {
    private let backend: any QrvBackend
    private(set) var state = QrvState()
    private(set) var available = true

    init(backend: any QrvBackend) {
        self.backend = backend
        reload()
    }

    func reload() {
        if let s = backend.qrvState() {
            if s != state { state = s }
            available = true
        } else {
            available = false
        }
    }

    func toggle() {
        guard state.optIn else { return }
        backend.setQrvPublishing(!state.publishing)
        reload()
    }

    func watch(_ on: Bool) {
        backend.setQrvRosterWatching(on)
        if on { reload() }
    }

    func tune(_ row: QrvRow) {
        guard row.spottable, let hz = row.hz, hz > 0 else { return }
        backend.tuneQrvSpot(hz: hz, mode: row.mode)
    }
}

struct QrvPanelView: View {
    let model: QrvPanelModel
    @State private var selection: QrvRow.ID?

    static let mine = Color(hex: "#00e5ff")

    var body: some View {
        let s = model.state
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader("QRV", subtitle: model.available ? QrvMath.status(s) : "QRV is not available in this build.") {
                Button(s.publishing ? "QRT" : "QRV") { model.toggle() }
                    .buttonStyle(ConsoleChipButtonStyle(s.publishing ? .armed : .plain))
                    .disabled(!s.optIn || !model.available)
                    .help(QrvMath.buttonHelp(s))
            }
            if !s.lastError.isEmpty {
                Text(s.lastError)
                    .font(.system(size: 12))
                    .foregroundStyle(LyraDS.Palette.pink)
                    .textSelection(.enabled)
            }
            if s.rows.isEmpty {
                Text("(nobody QRV)")
                    .font(.system(size: 13))
                    .foregroundStyle(LyraDS.Palette.textMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .help("Tune is only a Lyra row that shared frequency.")
            } else {
                roster(s)
            }
        }
        .padding(14)
    }

    private func roster(_ s: QrvState) -> some View {
        Table(s.rows, selection: $selection) {
            TableColumn("Call") { cell($0.call, $0, s) }.width(min: 70, ideal: 90)
            TableColumn("Band") { cell($0.band, $0, s) }.width(min: 40, ideal: 50)
            TableColumn("Mode") { cell($0.mode, $0, s) }.width(min: 40, ideal: 54)
            TableColumn("Hz") { cell(QrvMath.hzText($0), $0, s, mono: true) }.width(min: 70, ideal: 90)
            TableColumn("App") { cell($0.app, $0, s) }.width(min: 40, ideal: 60)
            TableColumn("Note") { cell($0.note, $0, s) }
        }
        .contextMenu(forSelectionType: QrvRow.ID.self) { _ in
        } primaryAction: { ids in
            guard let id = ids.first, let row = s.rows.first(where: { $0.id == id }) else { return }
            model.tune(row)
        }
    }

    private func cell(_ text: String, _ row: QrvRow, _ s: QrvState, mono: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 12, design: mono ? .monospaced : .default))
            .foregroundStyle(QrvMath.isMine(row, callsign: s.callsign) ? Self.mine : LyraDS.Palette.chipText)
            .help(QrvMath.rowHelp(row))
    }
}

/// An in-memory QRV client for sample data and tests.
@MainActor
final class MockQrvBackend: QrvBackend {
    var state: QrvState?
    private(set) var watching = false
    private(set) var tuned: [(hz: Int64, mode: String)] = []

    init(_ state: QrvState? = QrvState()) { self.state = state }

    func qrvState() -> QrvState? { state }
    func setQrvPublishing(_ on: Bool) {
        guard state?.optIn == true else { return }
        state?.publishing = on
    }
    func setQrvRosterWatching(_ on: Bool) { watching = on }
    func tuneQrvSpot(hz: Int64, mode: String) { tuned.append((hz, mode)) }
}
