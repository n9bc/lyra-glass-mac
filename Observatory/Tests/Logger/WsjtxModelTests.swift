import Foundation
import Testing
@testable import Observatory

/// Ported from WsjtxServiceTests, with the network, the limits and the commands added.
@Suite("WSJT-X link") @MainActor
struct WsjtxModelTests {
    let clock = TestClock(UtcTime.make(2026, 11, 20, 23, 33))
    let off = UtcTime.make(2026, 11, 20, 23, 32)
    let store: QsoStore
    let settings = LoggerSettingsStore(url: nil)
    let worked = FakeWorkedStatus()
    let announcer = FakeAnnouncer()
    static let reference = try! ReferenceData.load(from: ReferenceData.bundledFolder)

    init() throws { store = try LoggerTest.store(now: clock.read) }

    private func model(_ lookup: FakeLookup? = nil) -> WsjtxModel {
        let m = WsjtxModel(settings: settings, book: LogBook(store: store, now: clock.read), reference: Self.reference, lookup: lookup,
                           worked: worked, announcer: announcer)
        m.reconcile()
        return m
    }
    private func hear(_ m: WsjtxModel, _ data: Data, link: Int = 0) throws {
        m.handle(try #require(WsjtxMessage(datagram: data)), from: WsjtxPeer(port: 50_000), link: link)
    }
    /// The log once every reported contact has been dealt with.
    private func log(_ m: WsjtxModel) async throws -> [Qso] {
        #expect(try await LoggerTest.eventually { m.pendingContacts == 0 })
        return try await store.recent()
    }

    // MARK: Contacts

    @Test func aLoggedContactIsStored() async throws {
        let m = model()
        try hear(m, WsjtxDatagram.logged("JA1ABC", off: off))
        let q = try #require(try await log(m).first)
        #expect(q.callsign == "JA1ABC" && q.band == "20m" && q.mode == "FT8" && q.frequency == 14074 && q.qsoDate == off - 120)
        #expect(q.displayCountry == "Japan" && q.radioSource == "WSJT-X" && q.adifExtra["TX_PWR"] == "50")
        #expect(m.links[0].lastLogged?.id == q.id && m.notice?.good == true)
    }

    @Test func oneContactIsLoggedOnceHoweverItArrives() async throws {
        let m = model()
        let data = WsjtxDatagram.logged("JA1ABC", off: off)
        try hear(m, data)
        try hear(m, data)
        try hear(m, WsjtxDatagram(12).text("<call:6>JA1ABC <band:3>20m <mode:3>FT8 <eor>").data)
        // Both sources listening to the same program.
        try hear(m, data, link: 1)
        #expect(try await log(m).count == 1)
        clock.advance(120)
        try hear(m, data)
        #expect(try await log(m).count == 1)
    }

    @Test func aContactTheLogHasIsNotLoggedAgain() async throws {
        // Another program's copy came first, with its own spelling of time and mode.
        try await store.create(LoggerTest.qso("JA1ABC", mode: "MFSK", date: off - 90, timeOn: "233030"))
        let m = model()
        try hear(m, WsjtxDatagram.logged("JA1ABC", off: off))
        #expect(try await log(m).count == 1)
    }

    @Test func theSameStationLaterOrOnAnotherBandIsLogged() async throws {
        try await store.create(LoggerTest.qso("JA1ABC", mode: "FT8", date: off - 1800))
        try await store.create(LoggerTest.qso("JA1ABC", band: "40m", mode: "FT8", date: off - 120))
        let m = model()
        try hear(m, WsjtxDatagram.logged("JA1ABC", off: off))
        #expect(try await log(m).count == 3)
    }

    @Test func theCallbookFillsOnlyTheGaps() async throws {
        var info = LogEntryModelTests.info("W1AW", "Hiram Maxim")
        info.grid = "FN31pr"
        let m = model(FakeLookup(answers: ["W1AW": info, "K1ABC": info]))
        try hear(m, WsjtxDatagram.qso("W1AW", off: off, grid: "FN31").data)
        try hear(m, WsjtxDatagram.qso("K1ABC", off: off, grid: "EN61", name: "Ann").data)
        let log = try await log(m)
        let home = try #require(log.first { $0.callsign == "W1AW" }), away = try #require(log.first { $0.callsign == "K1ABC" })
        #expect(home.name == "Hiram Maxim" && home.grid == "FN31" && home.station?.qth == "Newington, CT")
        #expect(away.name == "Ann" && away.grid == "EN61" && away.station?.qth == nil)
    }

    @Test func autoLogCanBeOff() async throws {
        try settings.update { $0.wsjtx.source1.autoLog = false }
        let m = model()
        try hear(m, WsjtxDatagram.logged("JA1ABC", off: off))
        #expect(try await log(m).isEmpty)
    }

    @Test func aProgramGoneWrongCannotFillTheLog() async throws {
        let m = model()
        for n in 0..<50 { try hear(m, WsjtxDatagram.logged("K1A\(n)", off: off)) }
        #expect(try await log(m).count == WsjtxModel.contactsPerMinute)
        #expect(m.contactProblem?.contains("was not logged") == true)
        clock.advance(61)
        try hear(m, WsjtxDatagram.logged("K2ABC", off: off))
        #expect(try await log(m).count == WsjtxModel.contactsPerMinute + 1)
    }

    @Test func aContactThatCouldNotBeSavedIsNotLostSilently() async throws {
        let m = model()
        await store.close()
        try hear(m, WsjtxDatagram.logged("JA1ABC", off: off))
        #expect(try await LoggerTest.eventually { m.contactProblem != nil })
        #expect(m.contactProblem?.contains("NOT saved") == true && m.notice == nil)
        m.dismissContactProblem()
        #expect(m.contactProblem == nil)
    }

    // MARK: Decodes

    @Test func aDecodeIsPlacedByTheDialAndTheAudioOffset() throws {
        let m = model()
        worked.answers.withLock { $0["K1ABC"] = WorkedVerdict(entity: .worked, grid: .new) }
        try hear(m, WsjtxDatagram.status(dial: 14_074_000))
        // "~" is all a decode says of its mode: the worked lookup must get the name.
        try hear(m, WsjtxDatagram.decode("CQ POTA K1ABC FN42", mode: "~"))
        let d = try #require(m.decodes.first)
        #expect(d.callsign == "K1ABC" && d.grid == "FN42" && d.cq == "CQ POTA" && d.frequencyHz == 14_075_500 && d.band == "20m" && d.mode == "FT8")
        #expect(d.country == "United States" && d.continent == "NA" && d.verdict.badge == .newGrid && d.verdict.isNeeded)
        #expect(worked.asked.withLock { $0 } == [.init(callsign: "K1ABC", country: "United States", frequencyHz: 14_075_500, mode: "FT8", grid: "FN42")])
    }

    @Test func withoutAStatusTheBandIsUnknownAndTheModeComesFromTheCode() throws {
        let m = model()
        try hear(m, WsjtxDatagram.decode("CQ DL1XYZ JO31", mode: "+"))
        try hear(m, WsjtxDatagram.decode("CQ VK2DEF QF56", mode: "§"))
        #expect(m.decodes.map(\.mode) == [nil, "FT4"], "newest first")
        #expect(m.decodes.allSatisfy { $0.frequencyHz == nil && $0.band == nil })
    }

    @Test func onlyNewDecodesOffTheAirThatNameAStationAreListed() throws {
        let m = model()
        try hear(m, WsjtxDatagram.decode("TNX 73 GL"))
        try hear(m, WsjtxDatagram.decode("CQ K1ABC FN42", isNew: false))
        try hear(m, WsjtxDatagram.decode("CQ K1ABC FN42", offAir: true))
        #expect(m.decodes.isEmpty)
        try hear(m, WsjtxDatagram.decode("CQ K1ABC FN42"))
        try hear(m, WsjtxDatagram.decode("CQ K1ABC FN42"))
        #expect(m.decodes.count == 1, "the copy sent on a second interface")
        for n in 0..<400 { try hear(m, WsjtxDatagram.decode("CQ K1ABC FN42", ms: UInt32(n))) }
        #expect(m.decodes.count == WsjtxModel.decodeLimit)
    }

    @Test func filters() throws {
        var rule = LoggerSettings.DecodeAlerts.Rule()
        (rule.newGrid, rule.continents) = (true, ["NA"])
        try settings.update { $0.decodeAlerts = .init(enabled: true, rules: [rule]) }
        worked.answers.withLock { $0 = ["K1ABC": .init(grid: .new), "DL1XYZ": .init(grid: .new), "W9XYZ": .init(entity: .newMode)] }
        let m = model()
        for text in ["CQ POTA K1ABC FN42", "CQ DL1XYZ JO31", "K1ABC W9XYZ -15"] { try hear(m, WsjtxDatagram.decode(text)) }
        func calls(_ change: (WsjtxModel) -> Void) -> [String] {
            (m.neededOnly, m.cqOnly, m.cqText, m.matchesAlertsOnly) = (false, false, "", false)
            change(m)
            return m.visibleDecodes.map(\.callsign)
        }
        #expect(calls { _ in } == ["W9XYZ", "DL1XYZ", "K1ABC"])
        #expect(calls { $0.neededOnly = true } == ["DL1XYZ", "K1ABC"])
        #expect(calls { $0.cqOnly = true } == ["DL1XYZ", "K1ABC"])
        #expect(calls { $0.cqText = "pota" } == ["K1ABC"] && calls { $0.cqText = "cq" } == ["DL1XYZ", "K1ABC"])
        #expect(calls { $0.matchesAlertsOnly = true } == ["K1ABC"])
        try settings.update { $0.decodeAlerts.enabled = false }
        m.reconcile()
        #expect(calls { $0.matchesAlertsOnly = true }.count == 3, "with no rules there is nothing to match")
    }

    @Test func anAlertShowsSoundsAndSpeaksAsItsRuleSays() throws {
        var rule = LoggerSettings.DecodeAlerts.Rule()
        (rule.newDxcc, rule.voice) = (true, true)
        try settings.update { $0.decodeAlerts = .init(enabled: true, rules: [rule]) }
        worked.answers.withLock { $0["3Y0J"] = .init(entity: .newDxcc) }
        let m = model()
        var shown: [String] = []
        m.onAlert = { shown.append($0.text) }
        try hear(m, WsjtxDatagram.decode("CQ 3Y0J JD15"))
        try hear(m, WsjtxDatagram.decode("CQ 3Y0J JD15", ms: 1))
        #expect(m.alerts.count == 1 && shown == ["New DXCC: 3Y0J · JD15 · Bouvet"])
        #expect(announcer.chimes == 1 && announcer.said == ["New DXCC. 3 Y 0 J."])
        m.dismiss(m.alerts[0])
        #expect(m.alerts.isEmpty)
    }

    // MARK: Programs

    @Test func aChangedDxCallIsPickedOnce() throws {
        let m = model()
        var picks: [LogEntryModel.Pick] = []
        m.onPick = { picks.append($0) }
        try hear(m, WsjtxDatagram.status(dial: 14_074_000))
        #expect(picks.isEmpty)
        try hear(m, WsjtxDatagram.status(dial: 14_074_000, dxCall: "K1ABC"))
        try hear(m, WsjtxDatagram.status(dial: 14_074_000, dxCall: "k1abc"))
        #expect(picks == [.init(callsign: "K1ABC", frequencyHz: 14_074_000, mode: "FT8")])
    }

    @Test func programsComeAndGo() throws {
        let m = model()
        try hear(m, WsjtxDatagram.heartbeat())
        #expect(m.links[0].programs.map(\.id) == ["JTDX"] && m.links[0].programs[0].version == "2.2.160")
        try hear(m, WsjtxDatagram(6, id: "JTDX").data)
        #expect(m.links[0].programs.isEmpty)
        for n in 0..<20 { try hear(m, WsjtxDatagram.heartbeat(id: "P\(n)")) }
        #expect(m.links[0].programs.count == 8, "made-up names do not pile up")
    }

    @Test func aBadPortOrGroupIsReportedUntilTheSourceIsOff() throws {
        let m = model()
        for (port, group) in [(-1, ""), (0, ""), (70_000, ""), (2237, "10.0.0.1"), (2237, "nonsense")] {
            try settings.update { ($0.wsjtx.source1.enabled, $0.wsjtx.source1.port, $0.wsjtx.source1.multicastGroup) = (true, port, group) }
            m.reconcile()
            #expect(m.links[0].problem != nil && !m.links[0].isListening && m.health(of: m.links[0], at: clock.now).state == .failed)
        }
        try settings.update { $0.wsjtx.source1.enabled = false }
        m.reconcile()
        #expect(m.links[0].problem == nil && m.health(of: m.links[0], at: clock.now).state == .off)
    }

    // MARK: Over the network

    /// A port that was free a moment ago.
    private func freePort() throws -> Int {
        let s = try WsjtxSocket(port: 0)
        defer { s.stop() }
        return s.port
    }

    private func listening(_ change: (inout LoggerSettings.Wsjtx.Source) -> Void = { _ in }) throws -> (WsjtxModel, port: Int) {
        let port = try freePort()
        try settings.update {
            ($0.wsjtx.source1.enabled, $0.wsjtx.source1.port) = (true, port)
            change(&$0.wsjtx.source1)
        }
        let m = model()
        try #require(m.links[0].isListening, "\(m.links[0].problem ?? "")")
        return (m, port)
    }

    @Test func aRecordedSessionEndsInTheLog() async throws {
        let (m, port) = try listening()
        #expect(m.health(of: m.links[0], at: clock.now).state == .listening)
        let wsjtx = WsjtxStandIn(port: port)
        for data in [WsjtxDatagram.heartbeat(id: "WSJT-X"), Data([1, 2, 3]), WsjtxDatagram.status(dial: 14_074_000, dxCall: "JA1ABC"),
                     WsjtxDatagram.decode("CQ JA1ABC PM95"), WsjtxDatagram.logged("JA1ABC", off: off), WsjtxDatagram.logged("JA1ABC", off: off),
                     WsjtxDatagram(12).text("<call:6>JA1ABC <eor>").data, WsjtxDatagram.decode("CQ K1ABC FN42")] { wsjtx.send(data) }
        #expect(try await LoggerTest.eventually { m.decodes.count == 2 })
        #expect(try await log(m).map(\.callsign) == ["JA1ABC"])
        #expect(m.health(of: m.links[0], at: clock.now + 45).state == .connected && m.health(of: m.links[0], at: clock.now + 46).state == .quiet)
        m.stop()
        #expect(m.links[0].programs.isEmpty && !m.links[0].isListening)
        m.reconcile()
        #expect(m.links[0].isListening, "the port was free again at once")
        m.stop()
    }

    @Test func commandsReachTheProgramThatSentTheDecode() async throws {
        let (m, port) = try listening { $0.highlight = true }
        worked.answers.withLock { $0["K1ABC"] = .init(entity: .newDxcc) }
        let wsjtx = WsjtxStandIn(port: port)
        func next() async throws -> Data? {
            var data: Data?
            _ = try await LoggerTest.eventually { data = wsjtx.received(); return data != nil }
            return data
        }
        wsjtx.send(WsjtxDatagram.decode("CQ K1ABC FN42"))
        wsjtx.send(WsjtxDatagram.decode("CQ K1ABC FN42", ms: 1))
        #expect(try await LoggerTest.eventually { m.decodes.count == 2 })
        #expect(try await next() == WsjtxCommand.highlight(callsign: "K1ABC", background: WorkedBadge.newDxcc.rgb).datagram(id: "WSJT-X"))
        m.call(m.decodes[0])
        #expect(try await next() == WsjtxCommand.reply(to: m.decodes[0].decode).datagram(id: "WSJT-X"), "the colour was not sent twice")
        m.haltTx()
        #expect(try await next() == WsjtxCommand.haltTx(auto: false).datagram(id: "WSJT-X"))
        m.freeText("TNX 73", transmit: false, to: m.links[0].programs[0], link: m.links[0])
        #expect(try await next() == WsjtxCommand.freeText("TNX 73", send: false).datagram(id: "WSJT-X"))
        let last = m.decodes[0]
        m.stop()
        #expect(try await next() == WsjtxCommand.highlight(callsign: "K1ABC", background: nil).datagram(id: "WSJT-X"), "its colours go back")
        m.call(last)
        #expect(m.notice?.good == false)
    }

    @Test func aMulticastGroupWorksBothWaysAndIsShared() async throws {
        let (m, port) = try listening { $0.multicastGroup = "239.255.77.77" }
        let other = try WsjtxSocket(port: port, group: "239.255.77.77")
        let wsjtx = WsjtxStandIn(host: "239.255.77.77", port: port)
        #expect(wsjtx.send(WsjtxDatagram.logged("JA1ABC", off: off)))
        #expect(try await LoggerTest.eventually { try await store.count() == 1 })
        var heard = other.packets.makeAsyncIterator()
        #expect(await heard.next()?.message.id == "WSJT-X")
        m.haltTx()
        #expect(try await LoggerTest.eventually { wsjtx.received() == WsjtxCommand.haltTx(auto: false).datagram(id: "WSJT-X") })
        other.stop()
        m.stop()
    }

    @Test func aBusyPortIsSaidAndTriedAgain() throws {
        let holder = try WsjtxSocket(port: 0)
        try settings.update { ($0.wsjtx.source1.enabled, $0.wsjtx.source1.port) = (true, holder.port) }
        let m = model()
        #expect(m.links[0].problem == "Port \(holder.port) is in use by another program")
        holder.stop()
        m.reconcile()
        #expect(m.links[0].isListening && m.links[0].problem == nil)
        m.stop()
    }

    @Test func settingsAreFollowed() async throws {
        let m = model()
        m.start()
        let port = try freePort()
        try settings.update { ($0.wsjtx.source2.enabled, $0.wsjtx.source2.port) = (true, port) }
        #expect(try await LoggerTest.eventually { m.links[1].isListening })
        try settings.update { $0.wsjtx.source2.enabled = false }
        #expect(try await LoggerTest.eventually { !m.links[1].isListening })
        m.stop()
    }

    /// An address of this Mac that other computers can reach.
    private nonisolated static let lan = WsjtxSocket.multicastInterfaces().first { $0 != WsjtxPeer.loopback }

    // A datagram to that address, or out of its interface, looks to the socket just like one from
    // the network. Each is followed by one on loopback, which must be the first a closed socket hears.

    @Test(.enabled(if: lan != nil)) func aPortIsClosedToOtherComputers() async throws {
        let host = String(cString: inet_ntoa(in_addr(s_addr: Self.lan!)))
        for allowed in [false, true] {
            let s = try WsjtxSocket(port: 0, allowOthers: allowed)
            WsjtxStandIn(host: host, port: s.port).send(WsjtxDatagram.heartbeat(id: "far"))
            WsjtxStandIn(port: s.port).send(WsjtxDatagram.heartbeat(id: "near"))
            var packets = s.packets.makeAsyncIterator()
            #expect(await packets.next()?.message.id == (allowed ? "far" : "near"))
            s.stop()
        }
    }

    @Test(.enabled(if: lan != nil)) func aGroupIsClosedToOtherComputers() async throws {
        let group = "239.255.77.78", port = try freePort()
        // Both at once: one program's membership on the network must not open the group to another.
        let open = try WsjtxSocket(port: port, group: group, allowOthers: true)
        let closed = try WsjtxSocket(port: port, group: group)
        #expect(WsjtxStandIn(host: group, port: port, interface: Self.lan!).send(WsjtxDatagram.heartbeat(id: "far")))
        #expect(WsjtxStandIn(host: group, port: port).send(WsjtxDatagram.heartbeat(id: "near")))
        var heard = open.packets.makeAsyncIterator(), kept = closed.packets.makeAsyncIterator()
        #expect(await heard.next()?.message.id == "far")
        #expect(await kept.next()?.message.id == "near")
        closed.joinGroup()
        #expect(WsjtxStandIn(host: group, port: port, interface: Self.lan!).send(WsjtxDatagram.heartbeat(id: "far")))
        #expect(WsjtxStandIn(host: group, port: port).send(WsjtxDatagram.heartbeat(id: "again")))
        #expect(await kept.next()?.message.id == "again", "joining again opens nothing")
        open.stop()
        closed.stop()
    }

    // MARK: Who a program is

    /// A program is known by the name it sends, which anyone on the network can send too.
    @Test func aSecondAddressCannotTakeOverAProgramWhileTheFirstTalks() async throws {
        let (m, port) = try listening()
        let real = WsjtxStandIn(port: port), forged = WsjtxStandIn(port: port)
        func next(_ s: WsjtxStandIn) async throws -> Data? {
            var data: Data?
            _ = try await LoggerTest.eventually(within: 2) { data = s.received(); return data != nil }
            return data
        }
        real.send(WsjtxDatagram.heartbeat(id: "WSJT-X"))
        #expect(try await LoggerTest.eventually { m.links[0].programs.count == 1 })
        forged.send(WsjtxDatagram.decode("CQ K9FAKE EN50"))
        forged.send(WsjtxDatagram.status(dial: 7_074_000, dxCall: "K9FAKE"))
        real.send(WsjtxDatagram.decode("CQ K1ABC FN42"))
        #expect(try await LoggerTest.eventually { m.decodes.count == 1 })
        #expect(m.decodes.map(\.callsign) == ["K1ABC"] && m.links[0].programs[0].dxCall == nil)

        m.call(m.decodes[0])
        #expect(try await next(real) == WsjtxCommand.reply(to: m.decodes[0].decode).datagram(id: "WSJT-X"))
        #expect(forged.received() == nil)

        // A halt goes everywhere the name was heard lately, in case the wrong one was believed.
        m.haltTx()
        let halt = WsjtxCommand.haltTx(auto: false).datagram(id: "WSJT-X")
        #expect(try await next(real) == halt)
        #expect(try await next(forged) == halt)
        #expect(m.notice?.text.contains("sent") == true && m.notice?.text.contains("stopped") == false)

        // The first address went quiet for three heartbeats: the program moved.
        clock.advance(WsjtxModel.peerSilence + 1)
        forged.send(WsjtxDatagram.heartbeat(id: "WSJT-X"))
        #expect(try await LoggerTest.eventually { m.links[0].programs[0].lastHeard == clock.now })
        m.freeText("TNX 73", transmit: false, to: m.links[0].programs[0], link: m.links[0])
        #expect(try await next(forged) == WsjtxCommand.freeText("TNX 73", send: false).datagram(id: "WSJT-X"))
        #expect(real.received() == nil)

        // Long after, only the address in use is sent a halt.
        clock.advance(31)
        forged.send(WsjtxDatagram.heartbeat(id: "WSJT-X"))
        #expect(try await LoggerTest.eventually { m.links[0].programs[0].lastHeard == clock.now })
        m.haltTx()
        #expect(try await next(forged) == halt)
        #expect(real.received() == nil)
        m.stop()
    }

    @Test func aCloseFromAnotherAddressIsIgnored() throws {
        let m = model()
        let real = WsjtxPeer(port: 50_000), forged = WsjtxPeer(port: 50_001)
        m.handle(try #require(WsjtxMessage(datagram: WsjtxDatagram.heartbeat(id: "WSJT-X"))), from: real, link: 0)
        m.handle(.close(id: "WSJT-X"), from: forged, link: 0)
        #expect(m.links[0].programs.map(\.id) == ["WSJT-X"])
        m.handle(.close(id: "WSJT-X"), from: real, link: 0)
        #expect(m.links[0].programs.isEmpty)
    }

    private func heartbeat(_ m: WsjtxModel, id: String = "WSJT-X", from peer: WsjtxPeer) throws {
        m.handle(try #require(WsjtxMessage(datagram: WsjtxDatagram.heartbeat(id: id))), from: peer, link: 0)
    }

    /// WSJT-X sends a heartbeat every 15 s: a gap between two is not silence.
    @Test func aGapBetweenHeartbeatsIsNoTakeover() throws {
        let m = model()
        let real = WsjtxPeer(port: 50_000), forged = WsjtxPeer(port: 50_001)
        try heartbeat(m, from: real)
        for _ in 0..<3 {
            clock.advance(15)
            try heartbeat(m, from: forged)
            #expect(m.links[0].programs[0].peer == real)
            clock.advance(1)
            try heartbeat(m, from: real)
        }
        clock.advance(WsjtxModel.peerSilence)
        try heartbeat(m, from: forged)
        #expect(m.links[0].programs[0].peer == forged, "the real one went quiet")
    }

    @Test func newNamesCannotPushOutAProgramThatIsTalking() throws {
        let m = model()
        let real = WsjtxPeer(port: 50_000)
        try heartbeat(m, from: real)
        for n in 0..<40 {
            clock.advance(1)
            try heartbeat(m, id: "FAKE\(n)", from: WsjtxPeer(port: UInt16(51_000 + n / 2)))
            try heartbeat(m, id: "FAKE-\(n)", from: WsjtxPeer(address: (0x7F02_0000 + UInt32(n)).bigEndian, port: 52_000))
            if n % 10 == 0 { try heartbeat(m, from: real) }
        }
        let programs = m.links[0].programs
        #expect(programs.count <= 8)
        #expect(programs.first { $0.id == "WSJT-X" }?.peer == real)
        // Once its own talking stops, the name may go, and then a new address may take it fresh.
        clock.advance(WsjtxModel.peerSilence + 1)
        try heartbeat(m, id: "OTHER", from: WsjtxPeer(port: 53_000))
        #expect(m.links[0].programs.contains { $0.id == "OTHER" })
    }

    /// Every address here is in 127/8, so nothing leaves this Mac.
    @Test func aHaltStillReachesTheRealProgramAmongManyAddresses() async throws {
        let (m, _) = try listening()
        let forged = WsjtxPeer(port: 50_001), real = WsjtxPeer(address: UInt32(0x7F00_00FE).bigEndian, port: 50_000)
        // The forger spoke first, so commands go to it; the halt must still find the real one.
        try heartbeat(m, from: forged)
        for port in 0..<200 { try heartbeat(m, from: WsjtxPeer(port: UInt16(54_000 + port))) }
        try heartbeat(m, from: real)
        let program = try #require(m.links[0].programs.first)
        #expect(program.recentPeers(at: clock.now).contains(real))
        #expect(program.recentPeers(at: clock.now).count < 20, "one machine's ports are capped")

        // Too many machines to keep: the halt says some may have been missed.
        for n in 0..<100 { try heartbeat(m, from: WsjtxPeer(address: (0x7F01_0000 + UInt32(n)).bigEndian, port: 50_000)) }
        m.haltTx()
        #expect(m.notice?.good == false)
        #expect(m.notice?.text.contains("may not") == true)
        m.stop()
    }

    /// Addresses on another network, never sent to: these tests only hand datagrams to the model.
    private static func machine(_ n: Int, port: UInt16 = 2237) -> WsjtxPeer {
        WsjtxPeer(address: (0x0A00_0000 + UInt32(n)).bigEndian, port: port)
    }

    @Test func anotherMachineCannotFillTheTableFromManyPorts() throws {
        let m = model()
        try heartbeat(m, from: WsjtxPeer(port: 50_000))
        for port in 0..<40 { try heartbeat(m, id: "FAKE\(port)", from: Self.machine(9, port: UInt16(40_000 + port))) }
        #expect(m.links[0].programs.filter { $0.peer.address == Self.machine(9).address }.count == WsjtxModel.namesPerMachine)
        for n in 10..<40 { try heartbeat(m, id: "FAR\(n)", from: Self.machine(n)) }
        #expect(m.links[0].programs.filter { $0.peer.address != WsjtxPeer.loopback }.count <= WsjtxModel.programLimit - WsjtxModel.keptForThisMac)
        // Room is kept for programs on this Mac.
        try heartbeat(m, id: "JTDX", from: WsjtxPeer(port: 50_001))
        try heartbeat(m, id: "MSHV", from: WsjtxPeer(port: 50_002))
        #expect(Set(m.links[0].programs.map(\.id)).isSuperset(of: ["WSJT-X", "JTDX", "MSHV"]))
        // Those turned away are still sent a halt, and the operator is told.
        let targets = m.haltTargets(link: 0)
        #expect(targets.contains { $0.id == "FAR39" && $0.peer == Self.machine(39) })
        #expect(targets.contains { $0.id == "FAKE2" }, "the first turned away from each computer")
        #expect(m.notice?.good == false && m.notice?.text.contains("not added") == true)
    }

    @Test func oneWarningInAHaltIsNotHiddenByLaterSuccess() async throws {
        let (m, _) = try listening()
        try heartbeat(m, from: WsjtxPeer(port: 50_001))
        for n in 0..<100 { try heartbeat(m, from: WsjtxPeer(address: (0x7F01_0000 + UInt32(n)).bigEndian, port: 50_000)) }
        try heartbeat(m, id: "JTDX", from: WsjtxPeer(port: 50_002))
        #expect(m.links[0].programs.map(\.id) == ["WSJT-X", "JTDX"])
        m.haltTx()
        #expect(m.notice?.good == false && m.notice?.text.contains("may not") == true)
        m.stop()
    }
}
