import SwiftUI

/// Each QSL service: on or not, what is waiting, what failed and why, and the buttons to send now
/// and to fetch confirmations.
struct QslPanelView: View {
    let model: QslPanelModel

    var body: some View {
        LoggerPanelFrame(scrolls: true) {
            if let m = model.message { LoggerNote(m.text, kind: m.good ? .good : .problem) }
            if let stop = model.clubLogStopped {
                LoggerNote("Club Log uploads are stopped: \(stop). Save a new token or call, or test the login, to start them again.",
                           kind: .problem)
            }
            ForEach(model.rows) { row in card(row) }
            confirmations
        }
        .task { await model.refresh() }
    }

    private func card(_ row: QslPanelModel.Row) -> some View {
        LoggerCard(row.service.title, icon: row.service.icon, tint: row.service.tint) {
            status(row)
        } content: {
            if let reason = row.notReady {
                LoggerNote(reason)
            } else {
                HStack(spacing: 20) {
                    LoggerStat(row.service == .lotw ? "Not yet sent" : "Waiting", "\(row.waiting)")
                    LoggerStat("Failed", "\(row.failed.count)")
                    if let next = row.nextAttempt { LoggerStat("Next try", UtcTime.hhmmss(next).prefix(4) + "Z") }
                    Spacer()
                    Button(model.isBusy(sending: row.service) ? "Sending…" : "Send now") { Task { await model.sendNow(row.service) } }
                        .buttonStyle(.loggerBold(row.service.tint))
                        .disabled(model.isBusy(sending: row.service) || (row.waiting == 0 && row.failed.isEmpty))
                }
            }
            ForEach(row.failed.prefix(5)) { f in failure(f, row.service) }
            if row.failed.count > 5 { LoggerNote("and \(row.failed.count - 5) more") }
            if let last = row.lastResult { LoggerNote("Last: \(last)") }
        }
    }

    @ViewBuilder private func status(_ row: QslPanelModel.Row) -> some View {
        if row.notReady != nil {
            LoggerPill("Off", color: LoggerStyle.gray)
        } else if !row.failed.isEmpty {
            LoggerPill("Needs a look", color: LoggerStyle.red)
        } else if row.waiting > 0 {
            LoggerPill("Waiting", color: LoggerStyle.orange)
        } else {
            LoggerPill("Up to date", color: LoggerStyle.green)
        }
    }

    private func failure(_ f: QslPanelModel.Failure, _ service: QslService) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(f.callsign)  \(f.band) \(f.mode)  \(UtcTime.isoDay(f.date))")
                    .font(LoggerStyle.text(13, .bold)).monospacedDigit()
                Text(f.reason).font(LoggerStyle.text(12)).foregroundStyle(LoggerStyle.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Send again") { Task { await model.retryUpload([f.id], service) } }
                .buttonStyle(.loggerPlain)
                .help(f.kind == .auth ? "Fix the login in \(SettingsCatalog.log("qsl")) first" : "Send this contact again now")
        }
        .padding(10)
        .background(LoggerStyle.field, in: RoundedRectangle(cornerRadius: LoggerStyle.fieldRadius, style: .continuous))
    }

    private var confirmations: some View {
        LoggerCard("Confirmations", icon: "checkmark.seal.fill", tint: LoggerStyle.green) {
            ForEach(model.downloads) { d in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(d.source.title).font(LoggerStyle.text(14, .heavy)).frame(width: 56, alignment: .leading)
                    LoggerNote(d.lastResult ?? (d.ready ? "Not fetched yet" : "Needs a login in \(SettingsCatalog.log("qsl"))"))
                    Spacer(minLength: 8)
                    Button(model.isBusy(fetching: d.source) ? "Fetching…" : "Fetch") { Task { await model.fetch(d.source) } }
                        .buttonStyle(.loggerPlain)
                        .disabled(!d.ready || model.isBusy(fetching: d.source))
                }
            }
        }
    }
}

extension QslService {
    var icon: String {
        switch self {
        case .clubLog: "globe.europe.africa.fill"
        case .hrdLog: "list.bullet.rectangle.fill"
        case .eqsl: "envelope.fill"
        case .qrz: "person.text.rectangle.fill"
        case .lotw: "seal.fill"
        }
    }

    var tint: Color {
        switch self {
        case .clubLog: LoggerStyle.purple
        case .hrdLog: LoggerStyle.gray
        case .eqsl: LoggerStyle.orange
        case .qrz: LoggerStyle.blue
        case .lotw: LoggerStyle.green
        }
    }
}
