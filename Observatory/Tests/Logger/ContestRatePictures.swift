import Foundation
import SwiftUI
import Testing
@testable import Observatory

/// Pictures of the Score card's rate and graph, drawn only when LOGGER_PICTURES names a folder.
@MainActor
struct ContestRatePictures {
    // Lyra Glass's Ice, and its Yaesu, which has the darkest accent.
    private static let ice = LoggerLook.Scheme(accent: Color(hex: "#7ADCEB"), glassTop: Color(hex: "#3B3B3B"), glassBottom: Color(hex: "#171717"))
    private static let yaesu = LoggerLook.Scheme(accent: Color(hex: "#7478FF"), glassTop: Color(hex: "#2A2B30"), glassBottom: Color(hex: "#0B0B0E"))

    /// The panel as a Lyra Glass card draws it, `scale` being how much its letters have grown.
    private func draw(_ view: some View, host: String?, _ name: String, _ width: CGFloat, _ height: CGFloat, scale: CGFloat = 1) throws {
        let card = view.environment(\.loggerHostTitle, host).frame(width: width / scale, height: height / scale)
            .scaleEffect(scale, anchor: .topLeading).frame(width: width, height: height, alignment: .topLeading)
        try PanelPictures.draw(card, name: "rate-\(name)", size: CGSize(width: width, height: height))
    }

    @Test(.enabled(if: PanelPictures.folder != nil)) func score() async throws {
        defer { LoggerLook.shared.scheme = nil }
        let radio = FakeRadio()
        radio.reading = RadioReading(connected: true, frequencyHz: 14_025_300, mode: "CWU", transmitting: false)

        // A one-hour CWT, 48 minutes in, with a lull.
        let cwt = try ContestBench(), run = cwt.service
        var me = ContestMyExchange(name: "BRENT")
        me.sentFields = ["exch1": "WI"]
        try await run.start("cwops-cwt", exchange: me)
        let score = ContestScorePanelView(service: run, openContest: {})
        LoggerLook.shared.scheme = Self.ice
        try draw(score, host: "Contest Score", "score-empty", 376, 400)
        for i in 0..<52 where !(20...26).contains(i) {
            cwt.clock.advance(-5)
            try await cwt.log("K\(i % 10)\(String(UnicodeScalar(UInt8(65 + i % 26))))AB", ["name": "JOHN", "exch1": "\(i + 100)"])
            if i == 19 { cwt.clock.advance(420) }
        }
        let entry = ContestPanelView(model: ContestEntryModel(service: run, radio: radio, pause: .zero))
        try draw(entry, host: "Contest Entry", "entry-cwt-cw-wide", 1131, 785, scale: 1.279)
        try draw(entry, host: "Contest Entry", "entry-cwt-narrow", 520, 1100)
        for (name, w, h) in [("least", 316.0, 192.0), ("default", 376, 252), ("taller", 376, 330), ("tall", 376, 420), ("wide", 900, 420)] {
            try draw(score, host: "Contest Score", "score-\(name)", w, h)
        }
        LoggerLook.shared.scheme = Self.yaesu
        try draw(score, host: "Contest Score", "score-yaesu", 376, 420)
        LoggerLook.shared.scheme = nil
        try draw(score, host: nil, "score-mac-window", 400, 280)
        try draw(score, host: nil, "score-mac-tall", 400, 440)

        // Left idle: the question in place of the figures.
        LoggerLook.shared.scheme = Self.ice
        let asked = ContestEntryModel(service: run, radio: radio, pause: .zero)
        cwt.clock.advance(2 * 3600)
        try draw(ContestScorePanelView(service: run, entry: asked, openContest: {}), host: "Contest Score", "score-earlier", 316, 192)
        try draw(ContestMultPanelView(model: asked, openContest: {}), host: "Multipliers", "mults-earlier", 376, 252)

        // CQ WW, whose multipliers fill the panel.
        let ww = try ContestBench(), service = ww.service
        try await service.start("cq-ww-cw", exchange: ContestMyExchange(cqZone: 4, power: "LOW"))
        for c in ContestServiceTests.recorded { try await ww.log(c.call, band: c.band, ["rst": "599", "zone": c.zone]) }
        let model = ContestEntryModel(service: service, radio: radio, pause: .zero)
        LoggerLook.shared.scheme = Self.ice
        // Contest Entry as "Contest CW Wide" and "Run" lay it out.
        try draw(ContestPanelView(model: model), host: "Contest Entry", "entry-ww-cw-wide", 1131, 785, scale: 1.279)
        try draw(ContestPanelView(model: model), host: "Contest Entry", "entry-ww-run", 1153, 602, scale: 1.12)
    }
}
