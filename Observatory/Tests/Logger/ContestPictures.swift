import Foundation
import SwiftUI
import Testing
@testable import Observatory

/// Pictures of the contest window, drawn only when LOGGER_PICTURES names a folder.
@MainActor
struct ContestPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func contest() async throws {
        let bench = try ContestBench(), service = bench.service, radio = FakeRadio()
        radio.reading = RadioReading(connected: true, frequencyHz: 14_025_300, mode: "CWU", transmitting: false)
        let model = ContestEntryModel(service: service, radio: radio, pause: .zero)
        func draw(_ name: String, _ width: CGFloat, _ height: CGFloat, spots: [ContestSpot] = []) throws {
            try PanelPictures.draw(ContestPanelView(model: model, spots: spots), name: name, size: CGSize(width: width, height: height))
        }

        try draw("contest-setup", 620, 480)
        try await service.start("cq-ww-cw", exchange: ContestMyExchange(cqZone: 4, power: "LOW"))
        for c in ContestServiceTests.recorded { try await bench.log(c.call, band: c.band, ["rst": "599", "zone": c.zone]) }
        await model.refreshSuggestions()
        let now = bench.clock.now
        let spots = [("DL1ABC", 14_012.4, 2.0), ("JA1XYZ", 14_018.0, 1), ("G4ABC", 14_021.7, 6), ("ZS6ABC", 14_033.1, 12), ("K1ABC", 14_040, 4)]
            .map { ContestSpot(callsign: $0.0, frequencyHz: Int64($0.1 * 1000), mode: "CW", time: now - $0.2 * 60) }
        model.type(call: "ZS6ABC")
        model.type("38", in: model.fields[1])
        try draw("contest-wide", 900, 900, spots: spots)
        model.type(call: "DL1AB")
        model.type(call: "DL1ABC")
        model.radioChanged()
        radio.reading.connected = false
        try draw("contest-narrow", 520, 1300, spots: spots)
        model.clear()
        try PanelPictures.draw(LoggerPanelFrame {
            ContestExchangeCard(service: service, session: service.session!, definition: service.definition!)
            ContestSettingsCard(service: service)
        }, name: "contest-settings", size: CGSize(width: 520, height: 330))

        try await service.start("naqp-ssb", exchange: ContestMyExchange(state: "WI", name: "SAM"))
        radio.reading = RadioReading(connected: true, frequencyHz: 7_185_000, mode: "LSB", transmitting: false)
        for (call, name, state) in [("K1ABC", "JOHN", "NH"), ("VE3XYZ", "ANNE", "ON"), ("W6ABC", "LEE", "CA")] {
            try await bench.log(call, band: "40m", mode: "SSB", ["name": name, "state": state])
        }
        try draw("contest-naqp", 900, 760)
        try await service.stop()
        try draw("contest-sessions", 620, 640)
    }
}
