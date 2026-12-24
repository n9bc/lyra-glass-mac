import Foundation
import Network

/// What a box's section of the panel shows.
struct GeniusReading<Status: GeniusStatus>: Equatable, Sendable {
    var link = DeviceLink.off
    /// Blank when the box did not say.
    var name = ""
    var host = ""
    var version = ""
    var status = Status()
}

typealias AntennaGenius = GeniusDevice<AntennaGeniusStatus>
typealias TunerGenius = GeniusDevice<TunerGeniusStatus>
typealias PowerGenius = GeniusDevice<PowerGeniusStatus>

/// One 4O3A box: finds it, keeps the connection, follows its status and sends its commands.
/// Left alone it only ever reads.
actor GeniusDevice<Status: GeniusStatus> {
    nonisolated let changes = Broadcaster<GeniusReading<Status>>()
    private(set) var reading = GeniusReading<Status>() {
        didSet { if reading != oldValue { changes.send(reading) } }
    }

    private struct Pending {
        var number: Int
        var command: String?
        var lines: [String] = []
        var timer: Task<Void, Never>
        var done: CheckedContinuation<[String], any Error>
    }

    private let timing: DeviceTiming
    private let discoveryPort: Int
    private var applied: LoggerSettings.Device?
    private var task: Task<Void, Never>?
    private var connection: TcpConnection?
    private let exchange = OneAtATime()
    private var number = 0
    private var pending: Pending?
    /// Polls without an answer since the last one that had one.
    private var silent = 0

    init(timing: DeviceTiming = .init(), discoveryPort: Int = Status.discoveryPort) {
        self.timing = timing
        self.discoveryPort = discoveryPort
    }

    /// Follows the settings: connects, reconnects when they change, and lets go when switched off.
    func apply(_ settings: LoggerSettings.Device) {
        guard settings != applied else { return }
        applied = settings
        restart(settings.enabled ? settings : nil)
    }

    /// Ends the connection. The box is left as it is.
    func disconnect() async {
        applied = nil
        restart(nil)
        await task?.value
    }

    private func restart(_ settings: LoggerSettings.Device?) {
        let old = task
        old?.cancel()
        connection?.close()
        task = Task {
            await old?.value
            reading = GeniusReading()
            if let settings { await run(settings) }
        }
    }

    private func run(_ s: LoggerSettings.Device) async {
        var wait: Duration?
        // The box found first. Switching the device off and on, or giving its address, looks afresh.
        var serial: String?
        while !Task.isCancelled {
            var reason = "The connection was lost."
            do {
                var host = s.host.trimmed, port = s.port
                if host.isEmpty {
                    reading.link = .searching
                    let found = try await find(serial: serial)
                    serial = found.box.serial
                    host = found.host
                    port = found.box.port ?? s.port
                    reading.name = found.box.name
                }
                reading.link = .connecting
                reading.host = host
                reading.version = ""
                let connection = try await TcpConnection.connect(host: host, port: port, timeout: timing.connect)
                self.connection = connection
                defer { connection.close() }
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await self.read(connection) }
                    group.addTask { try await self.follow() }
                    defer { group.cancelAll() }
                    try await group.next()
                }
            } catch {
                reason = error.localizedDescription
            }
            connection = nil
            if Task.isCancelled { return }
            if reading.link == .connected { wait = nil }
            // What it last said may no longer be true.
            reading.status = Status()
            reading.link = .retrying(reason: reason)
            wait = timing.retry(after: wait)
            try? await Task.sleep(for: wait!)
        }
    }

    /// Waits for a box to announce itself, and gives the address its packet came from. With a
    /// serial number, only for that box: another one may not step in when the first drops out.
    private func find(serial: String?) async throws -> (box: GeniusAnnouncement, host: String) {
        let listener = try await UdpListener.start(port: discoveryPort)
        defer { listener.stop() }
        for await packet in listener.datagrams {
            guard let box = Status.announcement(String(decoding: packet.data, as: UTF8.self)),
                  serial == nil || box.serial == serial, let host = HostAddress.text(packet.from) else { continue }
            return (box, host)
        }
        throw SocketError.closed
    }

    // MARK: Lines in

    private func read(_ connection: TcpConnection) async throws {
        defer { finish(.failure(SocketError.closed)) }
        // A device that never ends a line must not fill memory.
        var splitter = BoundedLineSplitter(maxLine: 8192)
        for try await data in connection.received {
            for line in splitter.add(data) { take(line) }
        }
        throw SocketError.closed
    }

    private func take(_ text: String) {
        switch GeniusLine(text) {
        case .version(let version):
            reading.version = version
            if pending?.number == 0 { finish(.success([])) }
        case .reply(let n, let code, let text):
            guard pending?.number == n else { return }
            if !text.isEmpty { pending?.lines.append(text) }
            if Int(code, radix: 16).map({ $0 != 0 }) ?? false {
                finish(.failure(DeviceError.refused(text.isEmpty ? "error \(code)" : text)))
            } else if Status.endsReply(text) {
                finish(.success(pending?.lines ?? []))
            }
        case .news(let text):
            // The tuner answers a status request this way, whatever number it puts on it.
            if text.hasPrefix("status"), pending?.command == "status" {
                finish(.success([text]))
            } else if let command = reading.status.take(news: text) {
                Task { try? await ask(command) }
            }
        case nil: break
        }
    }

    // MARK: Requests

    /// Waits for the greeting, asks what it needs to know, then keeps asking.
    private func follow() async throws {
        if reading.version.isEmpty { _ = try await answer(to: nil) }
        silent = 0
        for command in Status.startup { try await poll(command) }
        while true {
            if silent == 0 { reading.link = .connected }
            try await Task.sleep(for: timing.poll ?? Status.poll.every)
            try await poll(Status.poll.command)
        }
    }

    private func poll(_ command: String) async throws {
        do {
            try await ask(command)
            silent = 0
        } catch DeviceError.noAnswer {
            silent += 1
            if silent >= DeviceTiming.silentPolls { throw DeviceError.noAnswer }
        } catch DeviceError.refused {
            silent = 0
        }
    }

    /// Sends an operator's command.
    func send(_ command: String) async throws {
        guard connection != nil, reading.link == .connected else { throw DeviceError.notConnected }
        try await ask(command)
    }

    private func ask(_ command: String) async throws {
        try await exchange.run {
            let lines = try await self.answer(to: command)
            await self.took(lines, command)
        }
    }

    private func took(_ lines: [String], _ command: String) { reading.status.take(reply: lines, to: command) }

    /// Sends a command, or with nil only waits for the greeting, and returns the whole reply.
    private func answer(to command: String?) async throws -> [String] {
        guard let connection else { throw DeviceError.notConnected }
        if command != nil { number = number % 255 + 1 }
        let n = command == nil ? 0 : number
        return try await withCheckedThrowingContinuation { done in
            let timer = Task {
                guard (try? await Task.sleep(for: timing.reply ?? Status.replyTimeout)) != nil else { return }
                finish(.failure(DeviceError.noAnswer), n)
            }
            pending = Pending(number: n, command: command, timer: timer, done: done)
            guard let command else { return }
            Task {
                do { try await connection.send("C\(n)|\(command)\(Status.lineEnd)") } catch { finish(.failure(error), n) }
            }
        }
    }

    /// Ends the open request; with a number, only if it is still that one.
    private func finish(_ result: Result<[String], any Error>, _ n: Int? = nil) {
        guard let p = pending, n == nil || n == p.number else { return }
        pending = nil
        p.timer.cancel()
        p.done.resume(with: result)
    }
}

// MARK: - Commands

extension GeniusDevice where Status == AntennaGeniusStatus {
    /// Puts one antenna on a radio port, for receive and transmit. Port 1 is radio A, 2 radio B.
    func select(antenna: Int, port: Int) async throws {
        try await send("port set \(port) rxant=\(antenna) txant=\(antenna)")
    }
}

extension GeniusDevice where Status == TunerGeniusStatus {
    /// Starts a tuning cycle, which may key the radio.
    func autotune() async throws { try await send("autotune") }
    func set(bypassed: Bool) async throws { try await send("bypass set=\(bypassed ? 1 : 0)") }
    func set(operating: Bool) async throws { try await send("operate set=\(operating ? 1 : 0)") }
    func activate(radio: Int) async throws { try await send("activate ch=\(radio)") }
}

extension GeniusDevice where Status == PowerGeniusStatus {
    /// Operate puts the amplifier in line: the next transmission is amplified.
    func set(operating: Bool) async throws { try await send("operate=\(operating ? 1 : 0)") }
}
