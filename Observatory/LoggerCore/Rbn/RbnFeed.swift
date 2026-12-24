import Foundation

/// The Reverse Beacon Network's telnet feed: one session, logged in with the station's call, that
/// both "who hears me" and band-opening alerts listen to. One session rather than one each keeps
/// the network's load and the operator's logins down.
actor RbnFeed {
    enum Status: Equatable, Sendable {
        case off(String)
        case connecting
        case connected
        case retrying(at: Date, why: String)
    }

    nonisolated let spots = Broadcaster<RbnSpot>()
    nonisolated let statuses = Broadcaster<Status>()
    private(set) var status = Status.off("Off")

    /// Waits between attempts double from the first to the last, and start again from the first
    /// after a session that brought spots.
    static let firstRetry: Duration = .seconds(15)
    static let lastRetry: Duration = .seconds(300)
    /// The network sends spots all the time; this long with nothing means the link died quietly.
    static let idleLimit: TimeInterval = 300
    static let idleCheck: Duration = .seconds(45)
    /// A new call logs in once it has stood this long: one being typed changes at each key.
    static let callSettle: Duration = .seconds(1)
    /// What is kept while waiting for the login prompt.
    static let maxPrompt = 2048

    private let settings: LoggerSettingsStore
    private let station: OperatorStation
    private let now: @Sendable () -> Date
    private let pause: @Sendable (Duration) async throws -> Void
    private let connect: @Sendable (String, Int) async throws -> TcpConnection

    private var runner: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var callWatcher: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var connection: TcpConnection?
    private var running: Target?
    private var lastHeard = Date.distantPast

    /// What a session depends on; a change starts a new one.
    private struct Target: Equatable {
        var enabled: Bool
        var host: String
        var port: Int
        var call: String
    }

    init(settings: LoggerSettingsStore, station: OperatorStation,
         now: @escaping @Sendable () -> Date = { Date() },
         pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         connect: @escaping @Sendable (String, Int) async throws -> TcpConnection = {
             try await TcpConnection.connect(host: $0, port: $1, timeout: 15)
         }) {
        self.settings = settings
        self.station = station
        self.now = now
        self.pause = pause
        self.connect = connect
    }

    /// Follows the settings and the station's call from now on: connects while the feed is switched on.
    func start() async {
        guard watcher == nil else { return }
        let changes = settings.changes.stream(), stationChanges = station.changes.stream()
        watcher = Task { [weak self] in
            for await _ in changes { await self?.settingsChanged() }
        }
        callWatcher = Task { [weak self] in
            for await _ in stationChanges { await self?.stationChanged() }
        }
        restartIfChanged()
    }

    /// A changed call alone waits for `stationChanged`.
    private func settingsChanged() {
        var t = target()
        if let running { t.call = running.call }
        if t != running { restartIfChanged() }
    }

    private func stationChanged() {
        settling?.cancel()
        settling = Task { [weak self, pause] in
            do { try await pause(Self.callSettle) } catch { return }
            await self?.restartIfChanged()
        }
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        callWatcher?.cancel()
        callWatcher = nil
        settling?.cancel()
        settling = nil
        runner?.cancel()
        runner = nil
        connection?.close()
        running = nil
        set(.off("Off"))
    }

    private func target() -> Target {
        let s = settings.current.rbn
        return Target(enabled: s.enabled, host: s.host.trimmed, port: s.port, call: station.current.callsign)
    }

    private func restartIfChanged() {
        let t = target()
        guard t != running else { return }
        running = t
        runner?.cancel()
        connection?.close()
        runner = Task { [weak self] in await self?.run(t) }
    }

    private func set(_ s: Status) {
        guard s != status else { return }
        status = s
        statuses.send(s)
    }

    private func run(_ t: Target) async {
        guard t.enabled else { return set(.off("Off")) }
        // The call is typed into the telnet session, so it may hold nothing but a call's letters.
        guard !t.call.isEmpty, t.call.count <= 20, t.call.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "/") }) else {
            return set(.off("Set your callsign in \(SettingsCatalog.log("station")) first"))
        }
        guard !t.host.isEmpty else { return set(.off("No RBN server set")) }
        var wait = Self.firstRetry
        while !Task.isCancelled {
            set(.connecting)
            var why = "The network closed the connection"
            do {
                if try await session(t) { wait = Self.firstRetry }
            } catch {
                why = error.localizedDescription
            }
            if Task.isCancelled { return }
            set(.retrying(at: now().addingTimeInterval(Double(wait.components.seconds)), why: why))
            do { try await pause(wait) } catch { return }
            wait = min(wait * 2, Self.lastRetry)
        }
    }

    /// One connection, until it ends. True when it brought at least one spot.
    private func session(_ t: Target) async throws -> Bool {
        let c = try await connect(t.host, t.port)
        if Task.isCancelled {
            c.close()
            return false
        }
        connection = c
        lastHeard = now()
        let watchdog = Task { [weak self, pause] in
            while !Task.isCancelled {
                do { try await pause(Self.idleCheck) } catch { return }
                await self?.closeIfIdle(c)
            }
        }
        defer {
            watchdog.cancel()
            c.close()
            if connection === c { connection = nil }
        }
        set(.connected)
        var prompt: [UInt8] = [], loggedIn = false, heard = false
        var lines = BoundedLineSplitter()
        for try await chunk in c.received {
            lastHeard = now()
            guard loggedIn else {
                prompt.append(contentsOf: chunk)
                if prompt.count > Self.maxPrompt { prompt.removeFirst(prompt.count - Self.maxPrompt) }
                let text = String(decoding: prompt, as: UTF8.self).lowercased()
                if text.contains("call") || text.contains("login") {
                    try await c.send(t.call + "\r\n")
                    loggedIn = true
                }
                continue
            }
            for line in lines.add(chunk) {
                guard let spot = RbnSpot.parse(line, now: now()) else { continue }
                heard = true
                spots.send(spot)
            }
        }
        return heard
    }

    private func closeIfIdle(_ c: TcpConnection) {
        if now().timeIntervalSince(lastHeard) > Self.idleLimit { c.close() }
    }
}
