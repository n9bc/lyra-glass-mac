import Foundation
import Testing
@testable import Observatory

/// Lines without a socket. An empty queue is "nothing came in time", so no test waits.
private actor FakeChannel: LineChannel {
    private var queue: [String]
    private let answer: @Sendable (String) -> [String]
    private(set) var sent: [String] = []
    private(set) var drained = 0

    init(waiting: [String] = [], _ answer: @escaping @Sendable (String) -> [String] = { _ in [] }) {
        queue = waiting
        self.answer = answer
    }

    @discardableResult func drain() -> Int {
        defer { queue = [] }
        drained += queue.count
        return queue.count
    }
    func send(_ text: String) {
        sent.append(text)
        queue += answer(text)
    }
    func nextLine(within time: Duration) -> String? { queue.isEmpty ? nil : queue.removeFirst() }
}

/// Ported from RotatorProtocolTests. Its locale test is covered by `aHeadingIsSentWithADot`:
/// Swift's number conversions here take no locale.
@Suite struct RotatorProtocolTests {
    private func rotctld(_ azimuth: String, elevation: String? = "0.0", waiting: [String] = []) -> FakeChannel {
        FakeChannel(waiting: waiting) { $0.hasPrefix("p") ? [azimuth] + (elevation.map { [$0] } ?? []) : ["RPRT 0"] }
    }

    @Test(arguments: [("+0090+0000", 90.0), ("+0270+0000", 270), ("+0359+0010", 359), ("+0000+0000", 0), ("+0180", 180)])
    func arcoReadsTheAzimuth(reply: String, expected: Double) async throws {
        let channel = FakeChannel { _ in [reply] }
        #expect(try await RotatorProtocol.arco.heading(from: channel) == expected)
        #expect(await channel.sent == ["C2\r"])
    }

    @Test(arguments: [["garbage"], ["?>"], [""], []])
    func arcoGivesNothingForAnUnusableReply(replies: [String]) async throws {
        #expect(try await RotatorProtocol.arco.heading(from: FakeChannel { _ in replies }) == nil)
    }

    @Test(arguments: [(5.0, "M005\r"), (270, "M270\r"), (270.6, "M270\r"), (359.9, "M359\r"), (0, "M000\r")])
    func arcoTurnsInWholeDegrees(heading: Double, expected: String) async throws {
        let channel = FakeChannel()
        try await RotatorProtocol.arco.turn(to: heading, over: channel)
        #expect(await channel.sent == [expected])
    }

    @Test func arcoStops() async throws {
        let channel = FakeChannel()
        try await RotatorProtocol.arco.stop(over: channel)
        #expect(await channel.sent == ["S\r"])
    }

    @Test func rotctldAsksWithABareLineFeed() async throws {
        let channel = rotctld("270.5")
        #expect(try await RotatorProtocol.rotctld.heading(from: channel) == 270.5)
        #expect(await channel.sent == ["p\n"])
    }

    @Test func rotctldNeedsNoElevation() async throws {
        #expect(try await RotatorProtocol.rotctld.heading(from: rotctld("147.0", elevation: nil)) == 147)
    }

    @Test func linesLeftFromEarlierAreNotTheAnswer() async throws {
        let channel = rotctld("300.0", waiting: ["10.0", "0.0", "RPRT 0"])
        #expect(try await RotatorProtocol.rotctld.heading(from: channel) == 300)
        #expect(await channel.drained == 3)
    }

    @Test func anExtraLinePerAnswerDoesNotPileUp() async throws {
        let headings = Locked(["10.0", "20.0", "30.0", "40.0", "50.0"])
        let channel = FakeChannel { _ in [headings.withLock { $0.removeFirst() }, "0.0", "RPRT 0"] }
        var last: Double?
        for _ in 0..<5 { last = try await RotatorProtocol.rotctld.heading(from: channel) }
        #expect(last == 50)
    }

    @Test(arguments: [["RPRT -1"], ["nan"], []])
    func rotctldGivesNothingForAnUnusableReply(replies: [String]) async throws {
        #expect(try await RotatorProtocol.rotctld.heading(from: FakeChannel { _ in replies }) == nil)
    }

    @Test func aHeadingIsSentWithADot() async throws {
        let channel = rotctld("0.0")
        try await RotatorProtocol.rotctld.turn(to: 270.6, over: channel)
        try await RotatorProtocol.rotctld.stop(over: channel)
        #expect(await channel.sent == ["P 270.6 0\n", "S\n"])
    }

    @Test func aRefusedCommandIsAnError() async {
        await #expect(throws: DeviceError.refused("RPRT -1")) {
            try await RotatorProtocol.rotctld.stop(over: FakeChannel { _ in ["RPRT -1"] })
        }
    }

    @Test func headingsWrap() {
        #expect(Heading.normalized(-75) == 285 && Heading.normalized(360) == 0 && Heading.normalized(725) == 5)
        #expect(Heading.difference(359, 1) == 2 && Heading.difference(10, 190) == 180)
        #expect(BeamPath.short.heading(short: 200) == 200 && BeamPath.long.heading(short: 200) == 20)
    }
}

/// Ported from RotatorConnectionTests, then the rotator itself against a stand-in controller.
@Suite struct RotatorConnectionTests {
    private func connected() async throws -> (TcpLineChannel, TcpConnection, TcpServer) {
        let server = try await TcpServer.start()
        let channel = try await TcpLineChannel.connect(host: "127.0.0.1", port: server.port, timeout: 2)
        var clients = server.connections.makeAsyncIterator()
        return (channel, try #require(await clients.next()), server)
    }

    @Test func linesArriveInOrderAndSilenceIsNil() async throws {
        let (channel, far, server) = try await connected()
        defer { server.stop() }
        try await far.send("270.0\n0.0\n")
        #expect(await channel.nextLine(within: .seconds(2)) == "270.0")
        #expect(await channel.nextLine(within: .seconds(2)) == "0.0")
        #expect(await channel.nextLine(within: .milliseconds(20)) == nil)
    }

    @Test func aControllerThatLeavesEndsTheWait() async throws {
        let (channel, far, server) = try await connected()
        defer { server.stop() }
        far.close()
        #expect(await channel.nextLine(within: .seconds(5)) == nil)
        #expect(await channel.isClosed)
    }

    @Test func drainingDiscardsWhatCame() async throws {
        let (channel, far, server) = try await connected()
        defer { server.stop() }
        try await far.send("stale-1\nstale-2\nstale-3\n")
        #expect(await channel.nextLine(within: .seconds(2)) == "stale-1")
        #expect(await channel.drain() == 2)
        try await far.send("fresh\n")
        #expect(await channel.nextLine(within: .seconds(2)) == "fresh")
    }

    @Test func writesDoNotInterleave() async throws {
        let (channel, far, server) = try await connected()
        defer { server.stop() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<20 { group.addTask { try await channel.send(i % 2 == 0 ? "p\n" : "P 123.0 0\n") } }
            try await group.waitForAll()
        }
        var seen: [String] = [], splitter = LineSplitter()
        for try await data in far.received {
            seen += splitter.add(data)
            if seen.count >= 20 { break }
        }
        #expect(seen.count == 20 && seen.allSatisfy { $0 == "p" || $0 == "P 123.0 0" })
    }

    // The rotator

    /// A rotctld whose antenna moves 30 degrees nearer its target each time it is asked.
    private func controller(at start: Double = 10) async throws -> FakeDevice {
        let state = Locked((at: start, target: start))
        return try await FakeDevice.start { line in
            state.withLock { s in
                if line == "p" {
                    s.at += min(max(s.target - s.at, -30), 30)
                    return "\(s.at)\n0.0\n"
                }
                if line.hasPrefix("P ") { s.target = Double(line.split(separator: " ")[1]) ?? s.target }
                if line == "S" { s.target = s.at }
                return "RPRT 0\n"
            }
        }
    }

    private func settings(_ port: Int, _ wire: String = "rotctld") -> LoggerSettings.Rotator {
        var s = LoggerSettings.Rotator()
        s.enabled = true
        s.port = port
        s.protocol = wire
        return s
    }

    @Test func itTurnsToABearing() async throws {
        let device = try await controller()
        defer { device.stop() }
        let rotator = Rotator(timing: .test)
        await rotator.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await rotator.status.heading == 10 })
        try await rotator.turn(to: 247.5)
        #expect(await rotator.status.target == 247.5)
        #expect(try await LoggerTest.eventually { await rotator.status.isMoving })
        #expect(try await LoggerTest.eventually { await rotator.status.heading == 247.5 })
        #expect(await rotator.status == RotatorStatus(link: .connected, heading: 247.5))
        #expect(device.received.contains("P 247.5 0"))
        await rotator.disconnect()
        #expect(await rotator.status == RotatorStatus())
    }

    @Test func stoppingForgetsTheTarget() async throws {
        let device = try await FakeDevice.start { $0 == "p" ? "10\n0\n" : "RPRT 0\n" }
        defer { device.stop() }
        let rotator = Rotator(timing: .test)
        await rotator.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await rotator.status.link == .connected })
        try await rotator.turn(to: -90)
        #expect(await rotator.status.target == 270)
        try await rotator.stop()
        #expect(await rotator.status.target == nil)
        #expect(device.received.contains("P 270.0 0") && device.received.contains("S"))
        await rotator.disconnect()
    }

    @Test func aTargetAcrossNorthIsReached() async throws {
        let device = try await FakeDevice.start { $0 == "p" ? "359.5\n0\n" : "RPRT 0\n" }
        defer { device.stop() }
        let rotator = Rotator(timing: .test)
        await rotator.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await rotator.status.link == .connected })
        try await rotator.turn(to: 0)
        #expect(try await LoggerTest.eventually { await rotator.status.target == nil })
        await rotator.disconnect()
    }

    @Test func itComesBackAfterADroppedConnection() async throws {
        let device = try await controller()
        defer { device.stop() }
        let rotator = Rotator(timing: .test)
        await rotator.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await rotator.status.link == .connected })
        device.dropConnections()
        #expect(try await LoggerTest.eventually { device.connectionCount >= 2 })
        #expect(try await LoggerTest.eventually { await rotator.status.link == .connected })
        try await rotator.turn(to: 40)
        #expect(try await LoggerTest.eventually { await rotator.status.heading == 40 })
        await rotator.disconnect()
    }

    @Test func aSilentControllerIsConnectedToAfresh() async throws {
        let device = try await controller()
        defer { device.stop() }
        var timing = DeviceTiming.test
        timing.reply = .milliseconds(20)
        let rotator = Rotator(timing: timing)
        await rotator.apply(settings(device.port))
        #expect(try await LoggerTest.eventually { await rotator.status.link == .connected })
        device.mute(true)
        #expect(try await LoggerTest.eventually { device.connectionCount >= 2 })
        device.mute(false)
        #expect(try await LoggerTest.eventually { await rotator.status.link == .connected })
        await rotator.disconnect()
    }

    @Test func arcoWorksOverTheSameConnection() async throws {
        let device = try await FakeDevice.start { $0 == "C2" ? "+0123+0000\r\n" : nil }
        defer { device.stop() }
        let rotator = Rotator(timing: .test)
        await rotator.apply(settings(device.port, "arco_tcp"))
        #expect(try await LoggerTest.eventually { await rotator.status.heading == 123 })
        try await rotator.turn(to: 45.9)
        try await rotator.stop()
        #expect(try await LoggerTest.eventually { device.received.contains("M045") && device.received.contains("S") })
        await rotator.disconnect()
    }

    @Test func nothingIsSentWhenNotConnectedOrForABadHeading() async throws {
        let rotator = Rotator(timing: .test)
        await #expect(throws: DeviceError.notConnected) { try await rotator.turn(to: 90) }
        await #expect(throws: DeviceError.notAHeading) { try await rotator.turn(to: .nan) }
        #expect(await rotator.status.target == nil)
    }

    @Test func editingAPresetKeepsTheConnection() async throws {
        let device = try await controller()
        defer { device.stop() }
        let rotator = Rotator(timing: .test)
        var s = settings(device.port)
        await rotator.apply(s)
        #expect(try await LoggerTest.eventually { await rotator.status.link == .connected })
        s.presets = []
        await rotator.apply(s)
        #expect(await rotator.status.link == .connected)
        s.enabled = false
        await rotator.apply(s)
        #expect(try await LoggerTest.eventually { await rotator.status.link == .off })
        #expect(device.connectionCount == 1)
    }

    @Test func retriesWaitLongerEachTime() {
        let t = DeviceTiming()
        #expect(t.retry(after: nil) == .seconds(1) && t.retry(after: .seconds(1)) == .seconds(2))
        #expect(t.retry(after: .seconds(20)) == .seconds(30))
    }
}
