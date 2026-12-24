import Foundation
import Testing
@testable import Observatory

/// The reference has no tests for these three; the messages are the ones its services document.
@Suite struct GeniusProtocolTests {
    @Test func linesAreToldApart() {
        #expect(GeniusLine("V4.0.22 AG") == .version("4.0.22"))
        #expect(GeniusLine("R12|0|antenna 1 name=A") == .reply(to: 12, code: "0", text: "antenna 1 name=A"))
        #expect(GeniusLine("R12|0|") == .reply(to: 12, code: "0", text: ""))
        #expect(GeniusLine("S0|relay tx=00") == .news("relay tx=00") && GeniusLine("S|state=IDLE") == .news("state=IDLE"))
        #expect(GeniusLine("noise") == nil && GeniusLine("Rx|0|") == nil && GeniusLine("") == nil)
    }

    @Test func returnLossBecomesSwr() {
        #expect(abs(GeniusLine.swr(returnLoss: -9.542) - 2) < 0.001)
        #expect(abs(GeniusLine.swr(returnLoss: 60) - 1.002) < 0.001)
        #expect(GeniusLine.swr(returnLoss: 0) == 99.9)
        #expect(abs(GeniusLine.watts(dBm: 50) - 100) < 0.001)
    }

    @Test func boxesAnnounceThemselves() {
        #expect(AntennaGeniusStatus.announcement("AG ip=192.168.1.39 port=9007 v=4.0.22 serial=9A-3A-DC name=Ranko_4O3A ports=2 antennas=8 mode=master uptime=3034")
            == GeniusAnnouncement(serial: "9A-3A-DC", name: "Ranko 4O3A", port: 9007))
        #expect(TunerGeniusStatus.announcement("TunerGenius ip=10.0.0.249 v=1.2.17 serial=241257-1 nickname=Tuner_Genius_XL")
            == GeniusAnnouncement(serial: "241257-1", name: "Tuner Genius XL"))
        // Its control port is fixed, whatever it announces.
        #expect(PowerGeniusStatus.announcement("PGXL ip=10.0.0.7 port=1234 serial=7 name=Amp") == GeniusAnnouncement(serial: "7", name: "Amp"))
        #expect(PowerGeniusStatus.announcement("x model=PowerGeniusXL serial_num=8") == GeniusAnnouncement(serial: "8"))
        #expect(PowerGeniusStatus.announcement("AG ip=1.2.3.4 serial=1") == nil)
    }

    @Test func anAnnouncementWithoutASerialIsIgnored() {
        #expect(AntennaGeniusStatus.announcement("AG ip=192.168.1.39 port=9007 name=Box") == nil)
        #expect(AntennaGeniusStatus.announcement("AG ip=192.168.1.39 serial= name=Box") == nil)
        #expect(TunerGeniusStatus.announcement("TunerGenius ip=10.0.0.249 v=1.2.17") == nil)
        #expect(PowerGeniusStatus.announcement("PGXL ip=10.0.0.7 port=9008 name=Amp") == nil)
    }

    @Test func antennaListsAndPorts() {
        var s = AntennaGeniusStatus()
        s.take(reply: ["antenna 1 name=Hex_Beam tx=0000 rx=0001 inband=0000", "junk", "antenna 2 name=80m_Dipole tx=0000 rx=0001 inband=0000"], to: "antenna list")
        s.take(reply: ["band 0 name=None freq_start=0.000000 freq_stop=0.000000", "band 5 name=20m freq_start=14.000000 freq_stop=14.350000"], to: "band list")
        s.take(reply: ["port 1 auto=1 source=AUTO band=5 rxant=1 txant=2 inband=0 tx=0 inhibit=0"], to: "port get 1")
        #expect(s.antennas == [.init(id: 1, name: "Hex Beam"), .init(id: 2, name: "80m Dipole")])
        #expect(s.bandName(port: 1) == "20m" && s.bandName(port: 2) == nil)
        #expect(s.ports[1] == .init(band: 5, rxAntenna: 1, txAntenna: 2))
        #expect(s.take(news: "port 2 auto=1 source=AUTO band=0 rxant=0 txant=0 inband=0 tx=1 inhibit=1") == nil)
        #expect(s.ports[2]?.isTransmitting == true && s.ports[2]?.isInhibited == true && s.bandName(port: 2) == nil)
        #expect(s.take(news: "relay tx=00 rx=04 state=04") == nil && s.take(news: "antenna reload") == "antenna list")
    }

    @Test func tunerStatus() {
        var s = TunerGeniusStatus()
        s.take(reply: ["status fwd=50.0 swr=-60.0000 freqA=14025.0 bandA=20 freqB=0 bandB=40 pttA=1 pttB=0 state=1 active=2 tuning=1 bypass=0 relayL=12 relayC1=34 relayC2=255"], to: "status")
        #expect(s.forwardWatts == 100 && s.swr == 1 && s.isOperating && s.isTuning && !s.isBypassed && s.activeRadio == 2)
        #expect(s.radioA == .init(mhz: 14.025, reportedBand: "20m", isTransmitting: true))
        #expect(s.radioA.band == "20m" && s.radioB.band == "40m" && s.radioB.isPresent)
        #expect(s.inductor == 12 && s.inputCapacitor == 34 && s.outputCapacitor == 255)
        // A message carries only some of the keys; the rest stay.
        s.take(reply: ["status fwd=20 swr=0 bandB=0"], to: "status")
        #expect(s.forwardWatts == 0 && s.swr == 99.9 && !s.radioB.isPresent && s.isOperating)
        let before = s
        s.take(reply: ["fwd=50.0 state=0"], to: "autotune")
        #expect(s == before)
    }

    @Test(arguments: [("STANDBY", false, false), ("IDLE", true, false), ("TRANSMIT_A", true, true), ("FAULT", false, false)])
    func amplifierState(state: String, operating: Bool, transmitting: Bool) {
        var s = PowerGeniusStatus()
        #expect(!s.isOperating)
        #expect(s.take(news: "state=\(state)") == nil)
        #expect(s.isOperating == operating && s.isTransmitting == transmitting && s.isFaulted == (state == "FAULT"))
    }

    @Test func amplifierStatus() throws {
        var s = PowerGeniusStatus()
        s.take(reply: ["nickname=Shack_Amp fan=AUTO led=5"], to: "setup read")
        s.take(reply: ["state=TRANSMIT_A bandA=20 bandB=0 biasA=RADIO_AB biasB=AUTO_AAB fwd=60.0 swr=-20.0 drv=40.0 id=31.5 temp=44.2 meffa=HIGH_SWR"], to: "status")
        #expect(s.nickname == "Shack Amp" && s.band == "20m" && s.biasA == "AB" && s.biasB == "AAB")
        #expect(abs(s.forwardWatts - 1000) < 0.01 && s.drainAmps == 31.5 && s.temperature == 44.2)
        #expect(abs(try #require(s.swr) - 1.222) < 0.001)
        #expect(s.highSwr && !s.overTemperature && !s.overCurrent)
        s.take(reply: ["state=IDLE fwd=0 meffa=OK bandA=0"], to: "status")
        #expect(s.swr == nil && s.forwardWatts == 0 && !s.highSwr && s.band == nil)
    }
}

/// Each box against a stand-in on loopback.
@Suite struct GeniusDeviceTests {
    private func settings(_ port: Int, host: String = "127.0.0.1") -> LoggerSettings.Device {
        var s = LoggerSettings.Device(port: port)
        s.enabled = true
        s.host = host
        return s
    }

    /// Splits "C5|status" into its number and command.
    private static func parse(_ line: String) -> (n: String, command: String) {
        let p = line.dropFirst().split(separator: "|", maxSplits: 1).map(String.init)
        return (p[0], p.count > 1 ? p[1] : "")
    }

    /// The commands sent, without their numbers.
    private func commands(_ device: FakeDevice) -> [String] { device.received.map { Self.parse($0).command } }

    private func antennaBox() async throws -> FakeDevice {
        try await FakeDevice.start(greeting: "V4.0.22 AG\r\n") { line in
            let (n, command) = Self.parse(line)
            switch command {
            case "antenna list": return "R\(n)|0|antenna 1 name=Hex_Beam tx=0 rx=1 inband=0\r\nR\(n)|0|antenna 2 name=Dipole tx=0 rx=1 inband=0\r\nR\(n)|0|\r\n"
            case "band list": return "R\(n)|0|band 5 name=20m freq_start=14.0 freq_stop=14.35\r\nR\(n)|0|\r\n"
            case "port get 1": return "R\(n)|0|port 1 auto=1 source=AUTO band=5 rxant=1 txant=1 tx=0 inhibit=0\r\n"
            case "port get 2": return "R\(n)|0|port 2 auto=1 source=AUTO band=0 rxant=0 txant=0 tx=0 inhibit=0\r\n"
            case "port set 1 rxant=2 txant=2":
                return "R\(n)|0|\r\nS0|port 1 auto=1 source=AUTO band=5 rxant=2 txant=2 inband=0 tx=0 inhibit=0\r\n"
            case "port set 1 rxant=9 txant=9": return "R\(n)|50000015|no such antenna\r\n"
            default: return "R\(n)|0|\r\n"
            }
        }
    }

    @Test func antennaGeniusSelectsAnAntenna() async throws {
        let device = try await antennaBox()
        defer { device.stop() }
        let box = AntennaGenius(timing: .test)
        await box.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        var r = await box.reading
        #expect(r.version == "4.0.22" && r.status.antennas.map(\.name) == ["Hex Beam", "Dipole"])
        #expect(r.status.bandName(port: 1) == "20m" && r.status.ports[1]?.rxAntenna == 1)
        #expect(Array(commands(device).prefix(6)) == ["antenna list", "band list", "port get 1", "port get 2", "sub port all", "sub relay"])
        try await box.select(antenna: 2, port: 1)
        #expect(try await LoggerTest.eventually { await box.reading.status.ports[1]?.txAntenna == 2 })
        await #expect(throws: DeviceError.refused("no such antenna")) { try await box.select(antenna: 9, port: 1) }
        let lists = commands(device).filter { $0 == "antenna list" }.count
        try await device.say("S0|antenna reload\r\n")
        #expect(try await LoggerTest.eventually { commands(device).filter { $0 == "antenna list" }.count == lists + 1 })
        r = await box.reading
        #expect(r.link == .connected && r.status.antennas.count == 2)
        await box.disconnect()
        #expect(await box.reading == GeniusReading())
        await #expect(throws: DeviceError.notConnected) { try await box.select(antenna: 1, port: 1) }
    }

    /// A free port, so the test shares none with a real box on the network.
    private func freeUdpPort() async throws -> Int {
        let probe = try await UdpListener.start(port: 0, localOnly: true)
        defer { probe.stop() }
        return probe.port
    }

    /// Repeats an announcement until cancelled.
    private func announce(_ text: String, on port: Int) throws -> Task<Void, any Error> {
        let sender = try UdpSender(host: "127.0.0.1", port: port)
        return Task {
            defer { sender.close() }
            while true {
                try? await sender.send(Data(text.utf8))
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    @Test func aBoxIsFoundAndReachedWhereItsPacketCameFrom() async throws {
        let device = try await antennaBox()
        defer { device.stop() }
        let port = try await freeUdpPort(), box = AntennaGenius(timing: .test, discoveryPort: port)
        await box.apply(settings(1, host: ""))
        #expect(try await LoggerTest.eventually { await box.reading.link == .searching })
        // The address it names is another machine's (a documentation address nobody has).
        let announcing = try announce("AG ip=203.0.113.9 port=\(device.port) serial=1 name=My_Box", on: port)
        defer { announcing.cancel() }
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        let r = await box.reading
        #expect(r.name == "My Box" && r.host == "127.0.0.1")
        device.dropConnections()
        #expect(try await LoggerTest.eventually { device.connectionCount >= 2 })
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        await box.disconnect()
    }

    @Test func anotherSerialMayNotTakeOverABox() async throws {
        let real = try await antennaBox(), other = try await antennaBox()
        defer {
            real.stop()
            other.stop()
        }
        let port = try await freeUdpPort(), box = AntennaGenius(timing: .test, discoveryPort: port)
        await box.apply(settings(1, host: ""))
        let first = try announce("AG port=\(real.port) serial=1 name=Mine", on: port)
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        first.cancel()
        _ = await first.result
        // The box goes away while the other one keeps calling.
        let intruder = try announce("AG port=\(other.port) serial=2 name=Other", on: port)
        defer { intruder.cancel() }
        real.dropConnections()
        #expect(try await LoggerTest.eventually { await box.reading.link == .searching })
        try await Task.sleep(for: .milliseconds(100))
        #expect(other.connectionCount == 0)
        #expect(await box.reading.link == .searching)
        let back = try announce("AG port=\(real.port) serial=1 name=Mine", on: port)
        defer { back.cancel() }
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        #expect(other.connectionCount == 0)
        await box.disconnect()
    }

    @Test(arguments: [true, false]) func tunerCommandsAndStatus(numbered: Bool) async throws {
        let state = Locked((operating: false, bypassed: false, radio: 1))
        let device = try await FakeDevice.start(greeting: "V1.2.17 TG\n") { line in
            let (n, command) = Self.parse(line)
            return state.withLock { s in
                switch command {
                case "operate set=1": s.operating = true
                case "bypass set=1": s.bypassed = true
                case "activate ch=2": s.radio = 2
                case "status":
                    return "S\(numbered ? n : "0")|status fwd=50.0 swr=-20.0 freqA=14025.0 state=\(s.operating ? 1 : 0) bypass=\(s.bypassed ? 1 : 0) active=\(s.radio) tuning=0\n"
                default: break
                }
                return "R\(n)|0|\n"
            }
        }
        defer { device.stop() }
        let box = TunerGenius(timing: .test)
        await box.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        let r = await box.reading
        #expect(r.status.forwardWatts == 100 && r.version == "1.2.17")
        // Only the operator starts anything.
        #expect(Set(commands(device)) == ["status"])
        try await box.set(operating: true)
        try await box.set(bypassed: true)
        try await box.activate(radio: 2)
        try await box.autotune()
        #expect(try await LoggerTest.eventually {
            let s = await box.reading.status
            return s.isOperating && s.isBypassed && s.activeRadio == 2
        })
        #expect(commands(device).filter { $0 != "status" } == ["operate set=1", "bypass set=1", "activate ch=2", "autotune"])
        await box.disconnect()
    }

    @Test func amplifierOperatesOnlyWhenAsked() async throws {
        let state = Locked("STANDBY")
        let device = try await FakeDevice.start(greeting: "V3.8.9 PGXL\r\n") { line in
            let (n, command) = Self.parse(line)
            switch command {
            case "operate=1": state.withLock { $0 = "IDLE" }
            case "operate=0": state.withLock { $0 = "STANDBY" }
            case "setup read": return "R\(n)|0|nickname=Shack_Amp\r\n"
            case "status": return "R\(n)|0|state=\(state.withLock { $0 }) bandA=20 temp=30.5\r\n"
            default: break
            }
            return "R\(n)|0|\r\n"
        }
        defer { device.stop() }
        let box = PowerGenius(timing: .test)
        await box.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        let r = await box.reading
        #expect(r.status.nickname == "Shack Amp" && !r.status.isOperating)
        #expect(Set(commands(device)) == ["ping", "setup read", "status"])
        try await box.set(operating: true)
        #expect(try await LoggerTest.eventually { await box.reading.status.isOperating })
        device.dropConnections()
        #expect(try await LoggerTest.eventually { device.connectionCount >= 2 })
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        try await box.set(operating: false)
        #expect(try await LoggerTest.eventually { await box.reading.status.state == "STANDBY" })
        // Reconnecting repeated no command.
        #expect(commands(device).filter { $0.hasPrefix("operate") } == ["operate=1", "operate=0"])
        await box.disconnect()
    }

    @Test func aSilentBoxIsConnectedToAfresh() async throws {
        let device = try await antennaBox()
        defer { device.stop() }
        var timing = DeviceTiming.test
        timing.reply = .milliseconds(30)
        let box = AntennaGenius(timing: timing)
        await box.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        device.mute(true)
        #expect(try await LoggerTest.eventually { device.connectionCount >= 2 })
        // The box clears what it showed when it drops the silent link, which can land just after the new connection.
        #expect(try await LoggerTest.eventually { await box.reading.status.antennas.isEmpty })
        device.mute(false)
        #expect(try await LoggerTest.eventually { await box.reading.link == .connected })
        await box.disconnect()
    }
}
