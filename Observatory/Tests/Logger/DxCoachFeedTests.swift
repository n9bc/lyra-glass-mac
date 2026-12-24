import Foundation
import Testing
@testable import Observatory

/// The radio's spots reaching the DX Coach, and the coach saying its best new pick.
@Suite("DX Coach fed by the radio's spots") @MainActor
struct DxCoachFeedTests {
    nonisolated static let reference = try! ReferenceData.load(from: ReferenceData.bundledFolder)
    nonisolated static let start = UtcTime.make(2026, 12, 21, 15)
    let store: QsoStore
    let settings = LoggerSettingsStore(url: nil)
    let board = FakeSpotBoard()
    let clock = Locked(DxCoachFeedTests.start)
    let home = StationIdentity(callsign: "W1AW", grid: "FN31")
    let spotLists = Locked<[SpotsModel]>([])

    init() throws { store = try LoggerTest.store() }

    /// The spot list and the coach, wired the way the logger wires them.
    private func wired(_ qsos: [Qso] = []) async throws -> (DxCoachModel, WorkedLog) {
        try await store.createBulk(qsos)
        let cty: @Sendable () -> CtyDatabase = { Self.reference.cty }
        let worked = WorkedLog(store: store, cty: cty, settings: settings, station: OperatorStation(settings: settings))
        await worked.rebuild()
        let hot = HotListModel(settings: settings, cty: cty, announcer: FakeAnnouncer())
        let spots = SpotsModel(board: board, radio: nil, worked: worked, hotList: hot, settings: settings, cty: cty, feeds: nil)
        let clock = clock
        let coach = DxCoachModel(settings: settings, heardMe: nil, now: { clock.withLock { $0 } })
        let home = home
        coach.home = { home }
        coach.follow(spots, worked: worked, cty: cty)
        spots.start()
        // The spot list is held by the board's change hook only in the app; keep it alive here too.
        spotLists.withLock { $0.append(spots) }
        return (coach, worked)
    }

    private func spot(_ call: String, _ hz: Int64, spotter: String = "", heardHere: Bool = false, ago: TimeInterval = 60) -> BoardSpot {
        BoardSpot(call: call, frequencyHz: hz, mode: "CW", comment: "", spottedAt: clock.withLock { $0 }.addingTimeInterval(-ago),
                  spotter: spotter, heardHere: heardHere)
    }

    /// Lyra's propagation panel already has the solar flux and K index, and the dial's band.
    @Test func theCoachUsesTheRadiosSolarIndicesAndBand() async throws {
        let (coach, _) = try await wired()
        board.spots = [spot("JA1ABC", 14_030_000, spotter: "JA1YYY")]
        let before = try #require(coach.opportunities.first)
        #expect(before.propagation.reliability == nil && !before.onRigBand)
        coach.radio = { RadioReading(connected: true, frequencyHz: 14_074_000, mode: "USB", transmitting: false,
                                     sfi: 150, kIndex: 2) }
        let after = try #require(coach.opportunities.first)
        #expect(after.propagation.reliability != nil && after.onRigBand)
    }

    /// The dial's band is ranked first, so a click that changes it would shuffle the list.
    @Test func aClickedChanceDoesNotReorderTheList() async throws {
        let (coach, _) = try await wired()
        board.spots = [spot("JA1ABC", 14_030_000, ago: 60), spot("ZS6CCY", 21_012_000, ago: 120)]
        coach.rigBand = "20m"
        #expect(coach.opportunities.map(\.band) == ["20m", "15m"])
        coach.keepOrder(goingTo: "15m")
        coach.rigBand = "15m"
        #expect(coach.opportunities.map(\.band) == ["20m", "15m"] && coach.opportunities.map(\.onRigBand) == [false, true])
        clock.withLock { $0 += DxCoachModel.orderKept + 1 }
        #expect(coach.opportunities.map(\.band) == ["15m", "20m"])
        coach.keepOrder(goingTo: "20m")
        coach.rigBand = "40m"
        #expect(coach.opportunities.allSatisfy { !$0.onRigBand } && coach.opportunities.first?.band == "20m", "another band ranks as usual: the newest first")
    }

    @Test func boardSpotsReachTheCoachAndAreRanked() async throws {
        let (coach, _) = try await wired([LoggerTest.qso("DL1ABC", band: "40m", mode: "CW") { $0.country = "Germany" }])
        board.spots = [
            spot("DL2XYZ", 14_025_000, spotter: "W3LPL-2"),         // new band, heard on my continent
            spot("JA1ABC", 14_030_000, spotter: "JA1YYY"),          // new country, heard only in Asia
            spot("DL3QQ", 7_020_000, spotter: "W3LPL"),             // Germany on 40 m is worked: no gap
            spot("ZS6CCY", 21_012_000, heardHere: true),           // new country, my own CW Skim hears it
            spot("VK2ABC", 14_040_000, ago: 120),                  // new country, nobody says who spotted it
        ]
        let list = coach.opportunities
        #expect(list.map(\.spot.dxCall) == ["ZS6CCY", "JA1ABC", "VK2ABC", "DL2XYZ"])

        let zs = try #require(list.first)
        #expect(zs.reasons.first?.kind == .newDxcc && zs.evidence.confidence == .heardNear)
        #expect(zs.evidence.detail.contains("Your CW Skim") && zs.evidence.detail.contains("0 km from you"))
        #expect(zs.spot.cqZone == 38 && zs.spot.dx != nil && zs.spot.country == "South Africa")

        let dl = try #require(list.last)
        #expect(dl.reasons.first?.kind == .newBand && dl.evidence.confidence == .heardRegion)
        #expect(dl.spot.spotter == "W3LPL-2" && dl.evidence.label == "Heard in NA")

        let ja = try #require(list.first { $0.spot.dxCall == "JA1ABC" })
        #expect(ja.spot.spotterContinent == "AS" && !ja.spot.heardFromMyContinent && ja.evidence.confidence == .unknown)
        // An unknown spotter falls back to the forecast, which has no solar data here.
        let vk = try #require(list.first { $0.spot.dxCall == "VK2ABC" })
        #expect(vk.spot.spotter.isEmpty && vk.spot.spotterPlace == nil && vk.evidence.confidence == .unknown)
    }

    @Test func theCoachFollowsTheListAndTheLog() async throws {
        let (coach, worked) = try await wired()
        worked.start()
        board.spots = [spot("JA1ABC", 14_030_000)]
        #expect(coach.opportunities.map(\.spot.dxCall) == ["JA1ABC"])
        try await store.create(LoggerTest.qso("JA1ABC", band: "20m", mode: "CW"))
        #expect(try await LoggerTest.eventually { coach.opportunities.isEmpty }, "Japan on 20 m is now in the log")
        board.spots = []
        #expect(coach.spots.isEmpty)
    }

    // MARK: Voice

    private func speaking(_ coach: DxCoachModel) -> Locked<[String]> {
        let said = Locked<[String]>([])
        coach.speak = { text in said.withLock { $0.append(text) } }
        return said
    }

    @Test func silentWhileTheVoiceIsOff() async throws {
        let (coach, _) = try await wired()
        let said = speaking(coach)
        board.spots = [spot("ZS6CCY", 21_012_000)]
        #expect(said.withLock { $0 }.isEmpty)
    }

    @Test func saysTheTopNewPickOnceThenWaitsOutTheCooldown() async throws {
        let (coach, _) = try await wired()
        let said = speaking(coach)
        board.spots = [spot("JA1ABC", 14_030_000)]
        try settings.update { $0.dxCoach.voice = true }
        #expect(try await LoggerTest.eventually { coach.voice })
        #expect(said.withLock { $0 }.isEmpty, "what is already listed when the voice comes on is not read out")

        board.spots += [spot("ZS6CCY", 21_012_000, heardHere: true), spot("VK2ABC", 14_040_000)]
        #expect(said.withLock { $0 } == ["New D X C C. Z S 6 C C Y. South Africa. 15 meters."], "only the top pick of the update")

        clock.withLock { $0 += 5 * 60 }
        board.spots = board.spots.map { var s = $0; s.spottedAt = clock.withLock { $0 }; return s }
        #expect(said.withLock { $0 }.count == 1, "each pick at most once within the cooldown, and VK2ABC was passed over")

        clock.withLock { $0 += 6 * 60 }
        board.spots = board.spots.map { var s = $0; s.spottedAt = clock.withLock { $0 }; return s }
        #expect(said.withLock { $0 }.count == 2 && said.withLock { $0 }.last?.hasPrefix("New D X C C. Z S 6 C C Y.") == true)
    }

    @Test func aStaleSpotOrABandFillIsNotSaid() async throws {
        let (coach, _) = try await wired([LoggerTest.qso("DL1ABC", band: "40m", mode: "CW") { $0.country = "Germany" }])
        let said = speaking(coach)
        try settings.update { $0.dxCoach.voice = true }
        #expect(try await LoggerTest.eventually { coach.voice })
        board.spots = [spot("JA1ABC", 14_030_000, ago: 10 * 60), spot("DL2XYZ", 14_025_000)]
        #expect(said.withLock { $0 }.isEmpty)
        board.spots += [spot("VK2ABC", 14_040_000)]
        #expect(said.withLock { $0 } == ["New D X C C. V K 2 A B C. Australia. 20 meters."])
    }

    @Test func aNewZoneIsSaidWithItsNumber() {
        let o = DxCoach.opportunities([DxCoach.Spot(dxCall: "UA0ABC", spotter: "", frequencyKhz: 7012, time: Self.start, zoneNeed: .newZone, cqZone: 19)],
                                      options: .init(), DxCoach.Context(now: Self.start))
        #expect(DxCoach.spoken(try! #require(o.first)) == "New zone 19. U A 0 A B C. 40 meters.")
    }
}
