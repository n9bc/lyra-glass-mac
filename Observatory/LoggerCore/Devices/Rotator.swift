import Foundation

struct RotatorStatus: Equatable, Sendable {
    var link = DeviceLink.off
    /// 0..<360; nil until the controller has answered.
    var heading: Double?
    /// Where it was told to go, until it gets there.
    var target: Double?
    var isMoving = false
}

/// The antenna rotator: keeps the connection, follows the heading, and turns it.
actor Rotator {
    nonisolated let changes = Broadcaster<RotatorStatus>()
    private(set) var status = RotatorStatus() {
        didSet { if status != oldValue { changes.send(status) } }
    }

    private let timing: DeviceTiming
    private var applied: LoggerSettings.Rotator?
    private var task: Task<Void, Never>?
    private var channel: TcpLineChannel?
    /// One exchange at a time, or a poll and a command would read each other's answers.
    private let exchange = OneAtATime()

    init(timing: DeviceTiming = .init()) { self.timing = timing }

    /// Follows the settings: connects, reconnects when they change, and lets go when switched off.
    func apply(_ settings: LoggerSettings.Rotator) {
        var s = settings
        s.presets = []  // The presets are the panel's; editing one must not drop the connection.
        guard s != applied else { return }
        applied = s
        restart(s.enabled ? s : nil)
    }

    /// Ends the connection. The antenna is left as it is.
    func disconnect() async {
        applied = nil
        restart(nil)
        await task?.value
    }

    private func restart(_ settings: LoggerSettings.Rotator?) {
        let old = task
        old?.cancel()
        channel?.close()
        task = Task {
            await old?.value
            status = RotatorStatus()
            if let settings { await run(settings) }
        }
    }

    private var wire: RotatorProtocol { applied.flatMap { RotatorProtocol(rawValue: $0.protocol) } ?? .rotctld }

    private func run(_ s: LoggerSettings.Rotator) async {
        let every = timing.poll ?? .milliseconds(max(s.pollingMs, 100))
        var wait: Duration?
        while !Task.isCancelled {
            status.link = .connecting
            var reason = "The connection was lost."
            do {
                let channel = try await TcpLineChannel.connect(host: s.host.trimmed, port: s.port, timeout: timing.connect)
                defer { channel.close() }
                self.channel = channel
                var silent = 0
                while !Task.isCancelled, silent < DeviceTiming.silentPolls, await !channel.isClosed {
                    let wire = wire, timing = timing
                    if let heading = try await exchange.run({ try await wire.heading(from: channel, timing) }) {
                        silent = 0
                        wait = nil
                        took(Heading.normalized(heading))
                    } else {
                        silent += 1
                        reason = "The controller does not answer."
                    }
                    try await Task.sleep(for: every)
                }
            } catch {
                reason = error.localizedDescription
            }
            channel = nil
            if Task.isCancelled { return }
            status.link = .retrying(reason: reason)
            status.isMoving = false
            wait = timing.retry(after: wait)
            try? await Task.sleep(for: wait!)
        }
    }

    private func took(_ heading: Double) {
        guard !Task.isCancelled else { return }
        var next = status
        next.link = .connected
        next.isMoving = status.heading.map { Heading.difference($0, heading) > 0.5 } ?? false
        next.heading = heading
        if let target = status.target, Heading.difference(heading, target) < 2 {
            next.target = nil
            next.isMoving = false
        }
        status = next
    }

    /// Turns the antenna to a heading; any number of degrees is brought into 0..<360.
    func turn(to bearing: Double) async throws {
        guard bearing.isFinite else { throw DeviceError.notAHeading }
        let heading = Heading.normalized(bearing)
        try await command { try await $0.turn(to: heading, over: $1, $2) }
        status.target = heading
        status.isMoving = true
    }

    /// Stops the antenna where it is.
    func stop() async throws {
        try await command { try await $0.stop(over: $1, $2) }
        status.target = nil
        status.isMoving = false
    }

    private func command(_ body: @escaping @Sendable (RotatorProtocol, TcpLineChannel, DeviceTiming) async throws -> Void) async throws {
        guard let channel, status.link == .connected else { throw DeviceError.notConnected }
        let wire = wire, timing = timing
        try await exchange.run { try await body(wire, channel, timing) }
    }
}
