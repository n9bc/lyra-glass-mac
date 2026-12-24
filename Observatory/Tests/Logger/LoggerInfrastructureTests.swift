import Foundation
import Testing
@testable import Observatory

@Suite struct LoggerInfrastructureTests {
    // Settings

    @Test func settingsSurviveARestart() throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a/settings.json")
        let when = UtcTime.make(2026, 1, 2, 3, 4, 5)
        try LoggerSettingsStore(url: url).update {
            $0.station.callsign = "W1AW"
            $0.station.latitude = 41.5
            $0.lotw.lastUploadAt = when
            $0.decodeAlerts.rules = [.init()]
        }
        let again = LoggerSettingsStore(url: url)
        #expect(again.current.station.callsign == "W1AW" && again.current.station.latitude == 41.5)
        #expect(again.current.lotw.lastUploadAt == when && again.current.decodeAlerts.rules.count == 1)
        #expect(again.loadProblem == nil)
    }

    @Test func missingUnknownAndDamagedKeysTakeTheirDefaults() throws {
        let s = try LoggerSettingsStore.decode(Data("""
            {"station": {"callsign": "W1AW", "ituRegion": "two"}, "backup": 7, "future": {"x": 1}, "rotator": {"port": 4001}}
            """.utf8))
        #expect(s.station.callsign == "W1AW" && s.station.ituRegion == 2)
        #expect(s.backup == .init() && s.rotator.port == 4001 && s.rotator.presets.count == 4)
    }

    @Test func anUnreadableSettingsFileIsKept() throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "settings.json")
        try Data("not json".utf8).write(to: url)
        let store = LoggerSettingsStore(url: url)
        #expect(store.current == LoggerSettings() && store.loadProblem != nil)
        #expect(try String(contentsOf: folder.appending(path: "settings.unreadable.json"), encoding: .utf8) == "not json")
    }

    @Test func aChangeIsAnnouncedOnceAndANonChangeNever() async throws {
        let store = LoggerSettingsStore(url: nil)
        var changes = store.changes.stream().makeAsyncIterator()
        try store.update { _ in }
        try store.update { $0.station.callsign = "K1ABC" }
        #expect(await changes.next()?.station.callsign == "K1ABC")
    }

    @Test func noSettingHoldsASecret() throws {
        let text = String(decoding: try LoggerSettingsStore.encode(LoggerSettings()), as: UTF8.self).lowercased()
        for word in ["password", "apikey", "token", "uploadcode", "secret"] { #expect(!text.contains(word)) }
    }

    @Test func aBlankSecretIsNoSecret() throws {
        let s = MemorySecretStore([.qrzPassword: "sk-test-000"])
        #expect(s.read(.qrzPassword) == "sk-test-000")
        try s.write(.qrzPassword, "  ")
        #expect(s.read(.qrzPassword) == nil)
    }

    // Web

    @Test func formFieldsAreEscapedAndSentInTheBody() async throws {
        let http = FakeHttpTransport("ok")
        let r = try await http.postForm(URL(string: "https://example.test/x")!, [("a", "1 & 2=3"), ("é", "+/~")])
        #expect(r.text == "ok" && r.isSuccess)
        #expect(http.bodies == ["a=1%20%26%202%3D3&%C3%A9=%2B%2F~"])
        #expect(http.requests[0].url?.query == nil && http.requests[0].httpMethod == "POST")
    }

    // Sockets

    @Test func tcpCarriesLinesBothWays() async throws {
        let server = try await TcpServer.start()
        let client = try await TcpConnection.connect(host: "127.0.0.1", port: server.port)
        var clients = server.connections.makeAsyncIterator()
        let peer = try #require(await clients.next())
        try await peer.send("one\r\ntwo\nthr")
        try await peer.send("ee\nlogin: ")
        var lines: [String] = [], splitter = LineSplitter()
        for try await data in client.received {
            lines += splitter.add(data)
            if splitter.remainder == "login: " { break }
        }
        #expect(lines == ["one", "two", "three"])
        try await client.send("hello")
        var received = peer.received.makeAsyncIterator()
        #expect(try await received.next() == Data("hello".utf8))
        client.close()
        #expect(try await received.next() == nil)
    }

    @Test func aRefusedConnectionFailsQuickly() async throws {
        let server = try await TcpServer.start()
        let port = server.port
        server.stop()
        try await Task.sleep(for: .milliseconds(50))
        let took = await ContinuousClock().measure {
            await #expect(throws: (any Error).self) { try await TcpConnection.connect(host: "127.0.0.1", port: port, timeout: 3) }
        }
        #expect(took < .seconds(4))
    }

    @Test func udpIsReceivedAndAnswered() async throws {
        let listener = try await UdpListener.start(port: 0, localOnly: true)
        let sender = try UdpSender(host: "127.0.0.1", port: listener.port)
        try await sender.send(Data("ping".utf8))
        try await sender.send(Data("again".utf8))
        var got: [String] = []
        for await d in listener.datagrams {
            got.append(String(decoding: d.data, as: UTF8.self))
            try await listener.reply(Data("pong".utf8), to: d.from)
            if got.count == 2 { break }
        }
        #expect(got == ["ping", "again"])
        listener.stop()
        sender.close()
    }

    @Test func aBadPortIsAnErrorNotACrash() async {
        await #expect(throws: SocketError.self) { try await TcpConnection.connect(host: "127.0.0.1", port: 70_000) }
    }

    @Test func extrasMatchNamesInAnyCaseAndKeepTheirOrder() {
        var e: AdifExtra = ["Prop_Mode": "SAT", "SAT_NAME": "AO-91"]
        #expect(e["PROP_MODE"] == "SAT")
        e["prop_mode"] = "ES"
        e["IOTA"] = "NA-001"
        #expect(e.map(\.name) == ["Prop_Mode", "SAT_NAME", "IOTA"] && e["Prop_Mode"] == "ES")
        e["sat_name"] = nil
        #expect(e.count == 2)
    }
}
