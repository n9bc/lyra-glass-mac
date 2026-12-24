import Foundation
import Testing
@testable import Observatory

/// The call and grid in use: the logbook's own, with Lyra's filling the blanks.
@Suite("The operator's station")
@MainActor struct OperatorStationTests {
    /// Lyra's settings, as the engine reports them.
    private let lyra = Locked(StationIdentity(callsign: "N9BC", grid: "EN61"))

    /// A logbook inside the console, holding one contact made as W8CLUB.
    private func logbook() async throws -> (services: LoggerServices, panels: NativePanels) {
        let lyra = lyra
        let app = LoggerApp(radio: FakeRadio(), paths: nil, secrets: MemorySecretStore(), http: FakeHttpTransport(status: 503, ""),
                            lyraStation: lyra.withLock { $0 })
        let panels = NativePanels()
        panels.installLogger(app, lyraStation: { lyra.withLock { $0 } })
        let s = try app.services.get()
        try await s.store.create(LoggerTest.qso("DL1ABC", band: "20m", mode: "SSB") {
            $0.country = "Germany"
            $0.contest = ContestInfo(stationCallsign: "W8CLUB")
        })
        return (s, panels)
    }

    private func germany(_ s: LoggerServices) -> WorkedVerdict.Entity? {
        s.worked.verdict(callsign: "DL2XYZ", country: "Germany", frequencyHz: 14_200_000, mode: "SSB", grid: nil).entity
    }

    @Test func aNewCallInLyraRecountsWhatTheLogHasWorked() async throws {
        let (s, panels) = try await logbook()
        #expect(try await LoggerTest.eventually { germany(s) == .newDxcc })
        #expect(try await s.awardBook.result(for: .dxcc).table.worked() == 0)
        var changes = s.awardBook.changes.stream().makeAsyncIterator()

        lyra.withLock { $0 = StationIdentity(callsign: "W8CLUB", grid: "EM79") }
        panels.panelChanged("station")
        #expect(try await LoggerTest.eventually { germany(s) == .worked })
        await changes.next()
        #expect(try await s.awardBook.result(for: .dxcc).table.worked() == 1)
        #expect(s.station == StationIdentity(callsign: "W8CLUB", grid: "EM79"))
        #expect(s.qslCenter.account.stationCall() == "W8CLUB")
        #expect(s.contest.station() == .init(callsign: "W8CLUB", grid: "EM79"))
    }

    @Test func theLogbooksOwnCallWins() async throws {
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.station.callsign = "n8sdr" }
        let station = OperatorStation(settings: settings, lyra: StationIdentity(callsign: "N9BC", grid: "EN61"))
        #expect(station.current == StationIdentity(callsign: "N8SDR", grid: "EN61"))
        station.lyra = StationIdentity(callsign: "W8CLUB", grid: "EN61")
        #expect(station.current.callsign == "N8SDR")
        try settings.update { $0.station.callsign = "" }
        #expect(station.current.callsign == "W8CLUB")
    }

    @Test func onlyAChangeOfTheStationInUseIsAnnounced() async throws {
        let settings = LoggerSettingsStore(url: nil)
        try settings.update { $0.station.callsign = "N8SDR" }
        let station = OperatorStation(settings: settings, lyra: StationIdentity(callsign: "N9BC"))
        let sent = Locked(0), changes = station.changes.stream()
        let count = Task { for await _ in changes { sent.withLock { $0 += 1 } } }
        defer { count.cancel() }
        station.lyra = StationIdentity(callsign: "W8CLUB")   // hidden by the logbook's own
        try settings.update { $0.station.city = "Dayton" }
        try settings.update { $0.station.callsign = "" }
        #expect(try await LoggerTest.eventually { sent.withLock { $0 } == 1 })
        station.lyra = StationIdentity(callsign: "W8CLUB", grid: "EM79")
        #expect(try await LoggerTest.eventually { sent.withLock { $0 } == 2 })
    }
}
