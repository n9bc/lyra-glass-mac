import Foundation
import Testing
@testable import Observatory

/// Ported from SatParserAndGeometryTests.
@Suite struct SatProtocolTests {
    @Test func messages() {
        #expect(SatMessage("SAT,BOOT,SN1234,2.45") == .boot(serial: "SN1234", firmware: "2.45"))
        #expect(SatMessage("SAT,START TRACK,SO-50,27607") == .startTrack(satellite: "SO-50", catalogNumber: "27607"))
        #expect(SatMessage("SAT,AOS,212.5") == .aos(azimuth: "212.5") && SatMessage("SAT,LOS,33.0") == .los(azimuth: "33.0"))
        #expect(SatMessage("SAT,TRANSPONDER,Mode V/U,145950000,FM,436795000,FM")
            == .transponder(name: "Mode V/U", uplink: "145950000", uplinkMode: "FM", downlink: "436795000", downlinkMode: "FM"))
        #expect(SatMessage("SAT,STOP") == .stop && SatMessage(" sat,stop \r\n") == .stop)
        #expect(SatMessage("SAT,QSO,SO-50,k5p,EM12,fm,nice pass,59,57,145850000,436795000,Bob")
            == .qso(SatQso(satellite: "SO-50", callsign: "K5P", grid: "EM12", mode: "FM", comment: "nice pass", rstSent: "59",
                           rstReceived: "57", uplinkHz: "145850000", downlinkHz: "436795000", name: "Bob")))
    }

    @Test(arguments: ["", "garbage", "SAT", "SAT,BOOT", "SAT,UNKNOWN,1,2,3", "XYZ,QSO,a,b,c,d,e,f,g,h,i,j"])
    func badMessagesAreNothing(text: String) {
        #expect(SatMessage(text) == nil)
    }

    @Test func footprintIsHalfTheControllersDiameter() {
        #expect(abs(SatGeometry.footprintRadiusKm(altitudeKm: 605.9) - 5352.8 / 2) < 15)
        #expect(SatGeometry.footprintRadiusKm(altitudeKm: 0) == 0 && SatGeometry.footprintRadiusKm(altitudeKm: -5) == 0)
    }

    private func subpoint(_ az: Double, _ el: Double, _ range: Double) -> SatGeometry.Point? {
        SatGeometry.subpoint(stationLatitude: 40, stationLongitude: -84, azimuth: az, elevation: el, rangeKm: range)
    }

    @Test func subpoints() throws {
        let above = try #require(subpoint(0, 90, 500))
        #expect(abs(above.latitude - 40) < 0.01 && abs(above.longitude + 84) < 0.01 && abs(above.altitudeKm - 500) < 1)
        let north = try #require(subpoint(0, 10, 1500))
        #expect(north.latitude > 40 && abs(north.longitude + 84) < 1 && north.altitudeKm > 0)
        #expect(subpoint(0, 45, 0) == nil)
    }

    @Test func aPassIsInPlayInsideTheLeadAndUntilLos() throws {
        func inPlay(_ json: String) throws -> Bool { try #require(SatTrack(Data(json.utf8))).isPassInPlay(lead: 90) }
        #expect(try !inPlay(#"{"mode":1,"ttaos":5400,"ttlos":6000}"#))
        #expect(try inPlay(#"{"mode":1,"ttaos":80,"ttlos":700}"#))
        #expect(try inPlay(#"{"mode":1,"ttaos":0,"ttlos":300}"#))
        #expect(try !inPlay(#"{"mode":1,"ttaos":0,"ttlos":0}"#))
        #expect(try !inPlay(#"{"mode":0,"ttaos":0,"ttlos":300}"#))
        #expect(SatTrack(Data("<html>".utf8)) == nil)
    }
}

/// The first six are ported from SatControllerServiceTests.
@Suite struct SatControllerTests {
    private static let qso = "SAT,QSO,SO-50,K5P,EM12,FM,nice pass,59,57,145850000,436795000,Bob"
    private static let pass = #"""
        {"mode":1,"satname":"SO-50 ","catno":27607,"fw":2.45,"ttaos":0,"ttlos":412.4,"aosAZ":212.5,"losAZ":33,
         "az":0,"el":0,"satAZ":180,"satEL":35.5,"rng":950.2,"satAlt":605.9,"satFootprint":5352.8,"rssi":-97,
         "satLat":0.5235987755982988,"satLon":-1.4660765716752369,
         "freq":[{"descr":"Beacon","downFreq":436800000},
                 {"descr":"FM voice","upFreq":145850000,"upMode":"FM","downFreq":436795000,"downMode":"FM","dop_up":1318.4,"dop_down":-3950,"off_up":100,"off_down":0}]}
        """#

    private let saved = Locked<[Qso]>([])
    private let clock = TestClock()

    private func controller(_ http: FakeHttpTransport = FakeHttpTransport(status: 404, ""), parse: @escaping @Sendable (String) -> [Qso] = { _ in [] },
                            failing: Locked<Bool> = Locked(false)) -> SatController {
        let saved = saved
        return SatController(http: http, logbook: SatLogbook(
            log: { q in
                if failing.withLock({ $0 }) { throw SocketError(message: "disk full") }
                saved.withLock { $0.append(q) }
            },
            parseAdif: parse, entity: { _ in ("United States", "NA") }, position: { (40, -84) }),
            timing: .init(track: .milliseconds(5), watch: .milliseconds(5), reopen: .milliseconds(20)), now: clock.read)
    }

    @Test func aPassFromTrackingToLos() async {
        let sat = controller()
        await sat.take("SAT,BOOT,SN1,2.45")
        #expect(await sat.state.firmware == "2.45")
        await sat.take("SAT,START TRACK,SO-50,27607")
        var s = await sat.state
        #expect(s.phase == .tracking && s.satellite == "SO-50")
        await sat.take("SAT,AOS,212.5")
        s = await sat.state
        #expect(s.phase == .inPass && s.passBegan == clock.now && s.aosAzimuth == 212.5)
        await sat.take(Self.qso)
        #expect(await sat.state.contacts.map(\.callsign) == ["K5P"])
        await sat.take("SAT,LOS,33.0")
        #expect(await sat.state.phase == .passOver)
    }

    @Test func aContactIsLoggedWithItsSatelliteFields() async throws {
        await controller().take(Self.qso)
        let q = try #require(saved.withLock { $0 }.first)
        #expect(q.callsign == "K5P" && q.mode == "FM" && q.band == "70cm" && q.frequency == 436_795)
        #expect(q.qsoDate == clock.now && q.timeOn == "1200" && q.rstSent == "59" && q.rstRcvd == "57")
        #expect(q.adifExtra["SAT_NAME"] == "SO-50" && q.adifExtra["PROP_MODE"] == "SAT" && q.adifExtra["FREQ_RX"] == "145.850000")
        #expect(q.country == "United States" && q.displayGrid == "EM12" && q.displayName == "Bob")
    }

    @Test func aRepeatedContactIsLoggedOnce() async {
        let sat = controller()
        clock.advance(59)
        await sat.take(Self.qso)
        // The next UTC minute, two seconds later.
        clock.advance(2)
        await sat.take(Self.qso)
        #expect(saved.withLock { $0.count } == 1)
        clock.advance(120)
        await sat.take(Self.qso)
        #expect(saved.withLock { $0.count } == 2)
    }

    @Test func aNewSatelliteClearsThePass() async {
        let sat = controller()
        await sat.take(Self.qso)
        await sat.take("SAT,TRANSPONDER,V/U,145950000,FM,436795000,FM")
        #expect(await sat.state.uplinkHz == 145_950_000)
        await sat.take("SAT,START TRACK,AO-91,43017")
        let s = await sat.state
        #expect(s.contacts.isEmpty && s.transponder == nil && s.uplinkHz == nil && s.satellite == "AO-91")
    }

    @Test func garbageIsIgnored() async {
        let sat = controller()
        await sat.take("not a sat message")
        #expect(await sat.state == SatState() && saved.withLock { $0.isEmpty })
    }

    @Test func anAdifContactGetsItsPropagationMode() async {
        let sat = controller(parse: { _ in [LoggerTest.qso("VP8XYZ", band: "2m", mode: "FM"), LoggerTest.qso(" ")] })
        await sat.takeAdif("<call:6>VP8XYZ <eor>")
        let q = saved.withLock { $0 }
        #expect(q.map(\.callsign) == ["VP8XYZ"] && q.first?.adifExtra["PROP_MODE"] == "SAT")
    }

    @Test func aContactThatCouldNotBeSavedIsReportedAndMayBeSentAgain() async {
        let failing = Locked(true)
        let sat = controller(failing: failing)
        await sat.take(Self.qso)
        #expect(await sat.state.problems["log"] == "K5P was not logged: disk full")
        failing.withLock { $0 = false }
        await sat.take(Self.qso)
        #expect(await sat.state.problems.isEmpty && saved.withLock { $0.count } == 1)
    }

    @Test func trackFillsThePass() throws {
        var s = SatState()
        s.take(try #require(SatTrack(Data(Self.pass.utf8))), at: clock.now, station: (40, -84))
        #expect(s.phase == .inPass && s.satellite == "SO-50" && s.catalogNumber == "27607" && s.firmware == "2.45")
        #expect(s.track?.azimuth == 180 && s.track?.elevation == 35.5 && s.track?.antennaAzimuth == 0 && s.maxElevation == 35.5)
        #expect(abs((s.track?.latitude ?? 0) - 30) < 1e-9 && abs((s.track?.longitude ?? 0) + 84) < 1e-9)
        #expect(s.transponder == "FM voice" && s.uplinkHz == 145_850_000 && s.downlinkHz == 436_795_000)
        #expect(s.liveUplinkHz == 145_851_418.4 && s.liveDownlinkHz == 436_791_050)
        #expect(try #require(s.subpoint).latitude < 40 && s.footprintRadiusKm! > 2000)
        // No shift at the closest approach: the name still finds the transponder.
        s.take(try #require(SatTrack(Data(#"{"mode":1,"satname":"SO-50","ttaos":0,"ttlos":200,"satEL":20,"freq":[{"descr":"Beacon","downFreq":1},{"descr":"fm VOICE","upFreq":145850000,"downFreq":436795000}]}"#.utf8))),
               at: clock.now, station: nil)
        #expect(s.liveDownlinkHz == 436_795_000 && s.maxElevation == 35.5)
        s.take(try #require(SatTrack(Data(#"{"mode":0,"satname":""}"#.utf8))), at: clock.now, station: nil)
        #expect(s.phase == .idle)
    }

    /// Two ports nothing else uses.
    private func settings(auto: Bool = false) async throws -> LoggerSettings.Sat {
        let a = try await UdpListener.start(port: 0), b = try await UdpListener.start(port: 0)
        defer {
            a.stop()
            b.stop()
        }
        var s = LoggerSettings.Sat()
        s.enabled = true
        s.controllerIp = "10.9.8.7"
        s.autoActivate = auto
        s.udpPort = a.port
        s.adifPort = b.port
        return s
    }

    /// Two senders on this Mac, one of them the controller. Each case shows that the other's packets
    /// arrive, so the stranger's are dropped and not merely lost.
    @Test(arguments: [("127.0.0.1", "127.0.0.1", "::1"), ("[::1]", "::1", "127.0.0.1")])
    func broadcastsFromAnotherHostAreDropped(address: String, own: String, stranger: String) async throws {
        let sat = controller()
        var s = try await settings()
        s.controllerIp = address
        try await hears(sat, s, port: s.udpPort, own: own, stranger: stranger) { Self.qso.replacing("K5P", with: $0) }
        #expect(await Set(sat.state.contacts.map(\.callsign)) == ["K5P"])
        await sat.disconnect()
    }

    @Test(arguments: [("127.0.0.1", "127.0.0.1", "::1"), ("[::1]", "::1", "127.0.0.1")])
    func contactsFromAnotherHostAreDropped(address: String, own: String, stranger: String) async throws {
        let sat = controller(parse: { [LoggerTest.qso($0)] })
        var s = try await settings()
        s.controllerIp = address
        try await hears(sat, s, port: s.adifPort, own: own, stranger: stranger) { $0 }
        await sat.disconnect()
    }

    /// Sends N0BAD from the stranger ahead of every K5P from the controller, and expects K5P alone.
    private func hears(_ sat: SatController, _ s: LoggerSettings.Sat, port: Int, own: String, stranger: String,
                       _ text: (String) -> String) async throws {
        await sat.apply(s)
        await sat.set(active: true)
        let good = try UdpSender(host: own, port: port), bad = try UdpSender(host: stranger, port: port)
        defer {
            good.close()
            bad.close()
        }
        for _ in 0..<2 {
            let before = saved.withLock { $0.count }
            #expect(try await LoggerTest.eventually {
                try? await bad.send(Data(text("N0BAD").utf8))
                try? await good.send(Data(text("K5P").utf8))
                return saved.withLock { $0.count } > before
            })
            // Past the minute in which a repeat is one contact.
            clock.advance(120)
        }
        #expect(saved.withLock { $0.allSatisfy { $0.callsign == "K5P" } })
    }

    @Test func withoutAnAddressNothingIsTakenFromTheNetwork() async throws {
        let sat = controller(parse: { [LoggerTest.qso($0)] })
        var s = try await settings()
        s.controllerIp = " "
        await sat.apply(s)
        await sat.set(active: true)
        #expect(try await LoggerTest.eventually { await sat.state.problems["address"]?.contains("no contacts are logged") == true })
        let broadcasts = try UdpSender(host: "127.0.0.1", port: s.udpPort), contacts = try UdpSender(host: "127.0.0.1", port: s.adifPort)
        for _ in 0..<20 {
            try? await broadcasts.send(Data(Self.qso.utf8))
            try? await contacts.send(Data("K1ABC".utf8))
            try await Task.sleep(for: .milliseconds(5))
        }
        broadcasts.close()
        contacts.close()
        #expect(saved.withLock { $0.isEmpty })
        // Giving the address clears it.
        s.controllerIp = "127.0.0.1"
        await sat.apply(s)
        #expect(try await LoggerTest.eventually { await sat.state.problems["address"] == nil })
        await sat.disconnect()
    }

    @Test func addressesAreComparedInOneForm() async {
        #expect(HostAddress.text(.hostPort(host: "::ffff:192.168.1.60", port: 9932)) == "192.168.1.60")
        #expect(await HostAddress.resolve("::ffff:192.168.1.60") == ["192.168.1.60"])
        #expect(await HostAddress.resolve("localhost").contains("127.0.0.1"))
        var filter = SenderFilter(host: "192.168.1.60")
        #expect(await filter.accepts(.hostPort(host: "::ffff:192.168.1.60", port: 1)))
        #expect(await !filter.accepts(.hostPort(host: "192.168.1.61", port: 1)))
    }

    @Test func whileActiveItListensAndPolls() async throws {
        let http = FakeHttpTransport(Self.pass)
        let sat = controller(http, parse: { text in text.contains("K1ABC") ? [LoggerTest.qso("K1ABC")] : [] })
        var s = try await settings()
        s.controllerIp = "localhost"
        await sat.apply(s)
        #expect(await !sat.state.isActive)
        await sat.set(active: true)
        #expect(try await LoggerTest.eventually { await sat.state.track != nil })
        #expect(http.requests[0].url?.absoluteString == "http://localhost/track")
        let broadcasts = try UdpSender(host: "127.0.0.1", port: s.udpPort), contacts = try UdpSender(host: "127.0.0.1", port: s.adifPort)
        // Sent until heard: the ports open in their own time.
        #expect(try await LoggerTest.eventually {
            try? await broadcasts.send(Data(Self.qso.utf8))
            try? await contacts.send(Data("<call:5>K1ABC<eor>".utf8))
            return saved.withLock { $0.count } == 2
        })
        broadcasts.close()
        contacts.close()
        await sat.set(active: false)
        let off = await sat.state
        #expect(!off.isActive && off.phase == .idle && off.track == nil && off.liveUplinkHz == nil && off.contacts.count == 2)
        await sat.disconnect()
    }

    @Test func itStartsAndEndsWithThePassAndHonoursTheOperator() async throws {
        let body = Locked(#"{"mode":1,"ttaos":3600}"#)
        let http = FakeHttpTransport { _ in HttpResponse(status: 200, body: Data(body.withLock { $0 }.utf8)) }
        let sat = controller(http)
        func waitForPolls() async throws {
            let n = http.requests.count
            #expect(try await LoggerTest.eventually { http.requests.count >= n + 3 })
        }
        await sat.apply(try await settings(auto: true))
        try await waitForPolls()
        #expect(await !sat.state.isActive)
        body.withLock { $0 = Self.pass }
        #expect(try await LoggerTest.eventually { await sat.state.isActive })
        try await waitForPolls()
        #expect(await sat.state.isActive)
        body.withLock { $0 = #"{"mode":0}"# }
        #expect(try await LoggerTest.eventually { await !sat.state.isActive })

        // Switched off by hand in a pass: it stays off until the next one.
        body.withLock { $0 = Self.pass }
        #expect(try await LoggerTest.eventually { await sat.state.isActive })
        await sat.set(active: false)
        try await waitForPolls()
        #expect(await !sat.state.isActive)
        body.withLock { $0 = #"{"mode":0}"# }
        try await waitForPolls()
        body.withLock { $0 = Self.pass }
        #expect(try await LoggerTest.eventually { await sat.state.isActive })

        // Switched on by hand: the end of the pass does not switch it off.
        await sat.set(active: true)
        body.withLock { $0 = #"{"mode":0}"# }
        try await waitForPolls()
        #expect(await sat.state.isActive)
        await sat.disconnect()
        #expect(await !sat.state.isActive)
    }
}
