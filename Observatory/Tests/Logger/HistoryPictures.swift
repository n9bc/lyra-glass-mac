import Foundation
import SwiftUI
import Testing
@testable import Observatory

@MainActor
struct LogHistoryPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func logHistory() async throws {
        let store = try LoggerTest.store(), settings = LoggerSettingsStore(url: nil), book = LogBook(store: store)
        let people: [(String, String, String, Double, String, String, String, String)] = [
            ("DL6KVA", "20m", "CW", 14025.3, "Axel", "JO64", "Germany", "Nice signal, POTA hunt"),
            ("JA1NUT", "15m", "CW", 21020, "Shin", "PM95", "Japan", ""),
            ("W1AW", "40M", "SSB", 7230, "Hiram", "FN31", "United States", "Bulletin station on the long path, very strong all evening"),
            ("VP8/F6KKR/P", "10m", "FT8", 28074, "", "GD18", "South Shetland Islands", ""),
            ("K7RA", "6m", "MSK144", 50260, "Tad", "CN87", "United States", "Meteor scatter"),
            ("ZL2IFB", "20m", "FT4", 14080, "Gary", "RF80", "New Zealand", ""),
            ("G4XYZ", "2m", "FM", 145500, "Nigel", "IO91", "England", "Repeater"),
        ]
        let now = Date()
        try await store.createBulk((0..<140).map { i in
            let p = people[i % people.count]
            return LoggerTest.qso(p.0, band: p.1, mode: p.2, date: now - Double(i) * 41_000) {
                ($0.frequency, $0.name, $0.grid, $0.country, $0.comment) = (p.3, p.4, p.5, p.6, p.7)
                ($0.rstSent, $0.rstRcvd) = p.2 == "CW" ? ("599", "579") : p.2.hasPrefix("F") ? ("-07", "-12") : ("59", "57")
                $0.radioSource = "Lyra"
                if i % 7 == 0 { $0.qsl = QslStatus(rcvd: "Y", lotw: .init(rcvd: "Y"), eqsl: .init(rcvd: "Y"), qrz: .init(rcvd: "Y")) }
                if i % 7 == 2 { $0.qsl = QslStatus(lotw: .init(rcvd: "Y")) }
                if i % 3 == 0 {
                    $0.qslSync = QslSyncLedger(
                        clubLog: .init(status: .synced, syncedAt: now), hrdLog: .init(failureKind: .pending),
                        eqsl: .init(lastError: "server error", failureKind: .temporary, attempts: 2),
                        qrz: .init(lastError: "invalid key", failureKind: .auth, attempts: 1))
                }
                if i % 5 == 4 { $0.contest = ContestInfo(contestId: "ARRL-FIELD-DAY", stationCallsign: "W1XX") }
            }
        })
        let model = LogHistoryModel(book: book, settings: settings)
        model.myCall = { "K1ABC" }
        model.setShown(true)
        await model.settled()
        let entry = LogEntryModel(book: book, radio: FakeRadio(), settings: settings)
        func draw(_ name: String, more: Bool = false, width: CGFloat = 1120) throws {
            let view = LogHistoryPanelView(model: model, entry: entry, exportSelected: { _ in }, importFile: {},
                                           retryUpload: { _, _ in }, showsMoreFilters: more)
            try PanelPictures.draw(view, name: name, size: CGSize(width: width, height: 620))
        }
        try draw("history")
        model.selection = [model.rows[2].id]
        await model.delete([model.rows[9].id, model.rows[10].id])
        model.filter.confirmation = .confirmed
        model.filter.fromDate = now - 40 * 86_400
        await model.settled()
        model.selection = [model.rows[1].id]
        try draw("history-filters", more: true, width: 900)
        model.clearFilter()
        await model.settled()
        await model.beginEdit(model.rows[0].id)
        model.problem = "Not saved: Not in 20m (14–14.35 MHz)"
        try draw("history-edit")
        model.filter.callsign = "NOBODY"
        await model.settled()
        model.cancelEdit()
        model.problem = nil
        try draw("history-none", width: 900)
    }
}
