import Foundation
import Testing
@testable import Observatory

/// Ported from SpotStatusServiceTests. "Unknown" from the reference is an empty verdict here, and
/// the reference's null for "worked on this band but not in this mode" is `newMode`.
@Suite("Worked status from the log")
struct WorkedLogTests {
    static let reference = try! ReferenceData.load(from: ReferenceData.bundledFolder)
    let store: QsoStore
    let settings = LoggerSettingsStore(url: nil)

    init() throws { store = try LoggerTest.store() }

    private func qso(_ call: String, country: String?, band: String, mode: String, grid: String? = nil,
                     _ setup: (inout Qso) -> Void = { _ in }) -> Qso {
        LoggerTest.qso(call, band: band, mode: mode) {
            $0.country = country
            $0.grid = grid
            setup(&$0)
        }
    }

    /// A worked log over `qsos`, read once.
    private func log(_ qsos: [Qso] = [], myCall: String? = nil) async throws -> WorkedLog {
        try await store.createBulk(qsos)
        let log = WorkedLog(store: store, cty: { Self.reference.cty }, settings: settings,
                            station: OperatorStation(settings: settings, lyra: StationIdentity(callsign: myCall ?? "")))
        await log.rebuild()
        return log
    }

    private func entity(_ log: WorkedLog, _ call: String, _ country: String?, _ khz: Double, _ mode: String?) -> WorkedVerdict.Entity? {
        log.verdict(callsign: call, country: country, frequencyHz: Int64(khz * 1000), mode: mode, grid: nil).entity
    }
    private func zone(_ log: WorkedLog, _ call: String, _ khz: Double) -> WorkedVerdict.Award? {
        log.verdict(callsign: call, country: nil, frequencyHz: Int64(khz * 1000), mode: nil, grid: nil).zone
    }
    private func grid(_ log: WorkedLog, _ grid: String?, _ khz: Double) -> WorkedVerdict.Award? {
        log.verdict(callsign: "", country: nil, frequencyHz: Int64(khz * 1000), mode: nil, grid: grid).grid
    }

    // MARK: Before the log is read

    @Test func noVerdictBeforeTheLogIsRead() {
        let log = WorkedLog(store: store, cty: { Self.reference.cty }, settings: settings, station: OperatorStation(settings: settings))
        #expect(!log.isReady)
        #expect(log.verdict(callsign: "YU7DX", country: "Serbia", frequencyHz: 3_700_000, mode: "SSB", grid: "FN42") == WorkedVerdict())
    }

    // MARK: Entity

    @Test(arguments: [nil, ""] as [String?])
    func noFeedCountryUsesTheCallsEntity(_ feed: String?) async throws {
        let log = try await log([qso("K1JAK", country: "United States", band: "40m", mode: "SSB")])
        #expect(entity(log, "W1ABC", feed, 14000, "SSB") == .newBand)
    }

    @Test func noCountryAnywhereHasNoVerdict() async throws {
        let log = try await log()
        #expect(entity(log, "#####", nil, 14000, "SSB") == nil)
    }

    @Test func outsideTheBandsHasNoVerdict() async throws {
        let log = try await log()
        #expect(entity(log, "W1ABC", "United States", 500, "SSB") == nil)
    }

    @Test func neverWorkedIsNewDxcc() async throws {
        #expect(entity(try await log(), "W1ABC", "United States", 14000, "SSB") == .newDxcc)
        let germany = try await log([qso("DL1ABC", country: "Germany", band: "20m", mode: "SSB")])
        #expect(entity(germany, "W1ABC", "United States", 14000, "SSB") == .newDxcc)
    }

    @Test func workedOnAnotherBandIsNewBand() async throws {
        let log = try await log([qso("W1ABC", country: "United States", band: "40m", mode: "SSB")])
        #expect(entity(log, "W2XYZ", "United States", 14000, "SSB") == .newBand)
    }

    @Test func sameEntityBandAndModeIsWorkedWhateverTheCall() async throws {
        let log = try await log([qso("w1abc", country: "united states", band: "20m", mode: "ssb")])
        #expect(entity(log, "W1ABC", "United States", 14000, "SSB") == .worked)
        #expect(entity(log, "W9XYZ", "United States", 14000, "SSB") == .worked)
    }

    @Test(arguments: [("USB", "SSB"), ("LSB", "SSB"), ("PSK31", "PSK"), ("PSK63", "PSK"), ("PSK125", "PSK"), ("SSB", "USB"), ("CW", "CWU")])
    func modesAreCompared(logged: String, spotted: String) async throws {
        let log = try await log([qso("W1ABC", country: "United States", band: "20m", mode: logged)])
        #expect(entity(log, "W1ABC", "United States", 14000, spotted) == .worked)
    }

    @Test func noModeOnABandAlreadyWorkedHasNoEntityVerdict() async throws {
        let log = try await log([qso("W1ABC", country: "United States", band: "20m", mode: "SSB")])
        #expect(entity(log, "W1ABC", "United States", 14000, nil) == nil)
        #expect(entity(log, "W1ABC", "United States", 14000, "DIGU") == nil, "a rig mode says nothing")
        #expect(entity(log, "W1ABC", "United States", 14000, "CW") == .newMode)
    }

    @Test(arguments: [("United Arab Emirates", "UAE"), ("Trinidad and Tobago", "Trinidad & Tobago"), ("Cote d'Ivoire", "Ivory Coast")])
    func feedSpellingsOfACountryMatch(logged: String, spotted: String) async throws {
        let log = try await log([qso("W1ABC", country: logged, band: "20m", mode: "SSB")])
        #expect(entity(log, "W1ABC", spotted, 14000, "SSB") == .worked)
    }

    @Test func englandIsWorkedAndNewOnAnotherBand() async throws {
        let log = try await log([qso("G4ABC", country: "England", band: "20m", mode: "CW"),
                                 qso("G4ABC", country: "England", band: "40m", mode: "SSB")])
        #expect(entity(log, "M7JTV", "England", 14000, "CW") == .worked)
        #expect(entity(log, "M7JTV", "England", 28000, "CW") == .newBand)
    }

    @Test func aLoggedNameAndCtyDatsNameBothCount() async throws {
        let log = try await log([qso("DL1ABC", country: "Germany", band: "20m", mode: "SSB")])
        #expect(entity(log, "DL2RH", "Fed. Rep. of Germany", 14000, "SSB") == .worked)
    }

    @Test func aFeedsOwnSpellingIsResolvedFromTheCall() async throws {
        let log = try await log([qso("K1JAK", country: "United States", band: "10m", mode: "FT8")])
        #expect(entity(log, "KE8SRV", "United States of America", 28074, "FT8") == .worked)
        #expect(entity(log, "K1DC", "United States of America", 14074, "FT8") == .newBand)
        #expect(entity(log, "TK4TH", "Corsica", 28096, "RTTY") == .newDxcc)
    }

    @Test(arguments: [(14000.0, "United States", "20m"), (7000, "Germany", "40m"), (21000, "Japan", "15m"), (28000, "Brazil", "10m")])
    func theBandComesFromTheFrequency(khz: Double, country: String, band: String) async throws {
        let log = try await log([qso("W1ABC", country: country, band: band, mode: "CW")])
        #expect(entity(log, "W1ABC", country, khz, "CW") == .worked)
    }

    // MARK: Zones

    @Test func zones() async throws {
        #expect(zone(try await log(), "DL1ABC", 14000) == .new)
        let on40 = try await log([qso("DL1ABC", country: "Germany", band: "40m", mode: "SSB")])
        #expect(zone(on40, "DL2XYZ", 14000) == .newOnBand)
        #expect(zone(on40, "DL2XYZ", 7000) == nil)
        #expect(on40.verdict(callsign: "DL2XYZ", country: nil, frequencyHz: 14_000_000, mode: nil, grid: nil).zone == .newOnBand)
    }

    // MARK: Grids

    @Test(arguments: [nil, "", "FN", "4242"] as [String?])
    func aMissingOrBadGridHasNoVerdict(_ g: String?) async throws {
        #expect(grid(try await log(), g, 14000) == nil)
    }

    @Test func grids() async throws {
        #expect(grid(try await log(), "FN42", 14000) == .new)
        let on20 = try await log([qso("W1ABC", country: "United States", band: "20m", mode: "FT8", grid: "FN42dx")])
        #expect(grid(on20, "fn42", 14000) == nil, "six characters and lower case come down to the square")
        let other = try await log([qso("W1ABD", country: "United States", band: "40m", mode: "FT8", grid: "EM79")])
        #expect(grid(other, "EM79", 14000) == .newOnBand)
    }

    @Test func theStationRecordsGridCounts() async throws {
        let log = try await log([qso("W1ABC", country: "United States", band: "20m", mode: "FT8") { $0.station = StationInfo(grid: "FN42") }])
        #expect(grid(log, "FN42", 14000) == nil)
        #expect(grid(log, "EM79", 14000) == .new)
    }

    // MARK: Following the log

    @Test func aNewContactCountsAtOnce() async throws {
        let log = try await log([qso("W1ABC", country: "United States", band: "40m", mode: "SSB")])
        #expect(entity(log, "W2XYZ", "United States", 14000, "SSB") == .newBand)
        #expect(grid(log, "FN30", 14000) == .new)
        await log.apply(.added([qso("W2XYZ", country: "United States", band: "20m", mode: "SSB", grid: "FN30")]))
        #expect(entity(log, "W2XYZ", "United States", 14000, "SSB") == .worked)
        #expect(grid(log, "FN30", 14000) == nil)
        await log.apply(.added([qso("DL1ABC", country: "Germany", band: "20m", mode: "CW")]))
        #expect(entity(log, "DL2RH", "Fed. Rep. of Germany", 14000, "CW") == .worked)
        await log.apply(.added([qso("JA1XYZ", country: "Japan", band: "20m", mode: "SSB")]))
        #expect(log.isWorked(callsign: "JA1XYZ", frequencyHz: 14_200_000))
    }

    @Test func followsTheStoreAndTheRule() async throws {
        let log = try await log()
        log.start()
        #expect(entity(log, "W1ABC", "United States", 14000, "SSB") == .newDxcc)
        try await store.create(qso("W1ABC", country: "United States", band: "20m", mode: "SSB"))
        #expect(try await LoggerTest.eventually { entity(log, "W1ABC", "United States", 14000, "SSB") == .worked })
        // Counting only confirmed contacts puts the unconfirmed entity back on the needed list.
        try settings.update { $0.spots.needUntil = ConfirmationRule.awardRules.rawValue }
        #expect(try await LoggerTest.eventually { entity(log, "W1ABC", "United States", 14000, "SSB") == .newDxcc })
        #expect(log.isWorked(callsign: "W1ABC", frequencyHz: 14_100_000), "the station itself is still worked")
    }

    @Test func confirmationRules() async throws {
        let card = qso("DL1ABC", country: "Germany", band: "20m", mode: "SSB") { $0.qsl = QslStatus(rcvd: "Y") }
        let eqsl = qso("JA1ABC", country: "Japan", band: "20m", mode: "SSB") { $0.qsl = QslStatus(eqsl: .init(rcvd: "Y")) }
        try settings.update { $0.spots.needUntil = "awardRules" }
        let award = try await log([card, eqsl])
        #expect(entity(award, "DL2XYZ", nil, 14000, "SSB") == .worked)
        #expect(entity(award, "JA2XYZ", nil, 14000, "SSB") == .newDxcc, "eQSL is not an award confirmation")
        try settings.update { $0.spots.needUntil = "any" }
        await award.rebuild()
        #expect(entity(award, "JA2XYZ", nil, 14000, "SSB") == .worked)
    }

    // MARK: Whose contacts count

    @Test func contactsUnderAnotherCallDoNotCount() async throws {
        let club = qso("DL1ABC", country: "Germany", band: "20m", mode: "SSB") { $0.contest = ContestInfo(stationCallsign: "W1AW") }
        #expect(entity(try await log([club], myCall: "N9BC"), "DL1ABC", "Germany", 14000, "SSB") == .newDxcc)
    }

    @Test func contactsUnderTheOwnCallCount() async throws {
        let own = qso("DL1ABC", country: "Germany", band: "20m", mode: "SSB") { $0.contest = ContestInfo(stationCallsign: "N9BC") }
        #expect(entity(try await log([own], myCall: "N9BC"), "DL1ABC", "Germany", 14000, "SSB") == .worked)
    }

    // MARK: The station on this band

    @Test func theStationIsWorkedOnTheBandItWasLoggedOn() async throws {
        let log = try await log([qso("DL1ABC", country: "Germany", band: "40m", mode: "CW")])
        #expect(log.isWorked(callsign: "dl1abc", frequencyHz: 7_012_000))
        #expect(!log.isWorked(callsign: "DL1ABC", frequencyHz: 14_025_000))
        #expect(!log.isWorked(callsign: "DL2XYZ", frequencyHz: 7_012_000))
    }

    // MARK: WSJT-X

    @Test @MainActor func wsjtxGetsItsVerdictsFromTheLog() async throws {
        let log = try await log([qso("JA1ABC", country: "Japan", band: "20m", mode: "FT8")])
        let m = WsjtxModel(settings: settings, book: LogBook(store: store), reference: Self.reference, worked: log)
        m.reconcile()
        for d in [WsjtxDatagram.status(dial: 14_074_000), WsjtxDatagram.decode("CQ JA2XYZ PM95"), WsjtxDatagram.decode("CQ DL1XYZ JO31")] {
            m.handle(try #require(WsjtxMessage(datagram: d)), from: WsjtxPeer(port: 50_000), link: 0)
        }
        let byCall = Dictionary(uniqueKeysWithValues: m.decodes.map { ($0.callsign, $0.verdict) })
        #expect(byCall["JA2XYZ"]?.entity == .worked)
        #expect(byCall["DL1XYZ"]?.badge == .newDxcc)
    }
}
