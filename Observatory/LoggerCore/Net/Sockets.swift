import Foundation
import Network

struct SocketError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
    static let closed = SocketError(message: "the connection closed")
    static let timedOut = SocketError(message: "timed out")
}

extension NWEndpoint.Port {
    init(number: Int) throws {
        guard let n = UInt16(exactly: number), n > 0, let port = NWEndpoint.Port(rawValue: n) else {
            throw SocketError(message: "\(number) is not a port")
        }
        self = port
    }
}

/// A TCP connection as a stream of byte chunks. Iterating `received` ends when the far end
/// closes, and throws when the connection fails.
final class TcpConnection: Sendable {
    let received: AsyncThrowingStream<Data, any Error>
    private let connection: NWConnection
    private let feed: AsyncThrowingStream<Data, any Error>.Continuation

    /// Connects, or throws after `timeout` seconds.
    static func connect(host: String, port: Int, timeout: TimeInterval = 5) async throws -> TcpConnection {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.connectionTimeout = max(1, Int(timeout.rounded(.up)))
        let c = TcpConnection(NWConnection(host: NWEndpoint.Host(host), port: try .init(number: port),
                                           using: NWParameters(tls: nil, tcp: options)))
        try await c.start(timeout: timeout)
        return c
    }

    init(_ connection: NWConnection) {
        self.connection = connection
        (received, feed) = AsyncThrowingStream.makeStream()
    }

    func start(timeout: TimeInterval = 5) async throws {
        let once = Locked(false)
        let queue = DispatchQueue(label: "lyra.logger.tcp")
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
                @Sendable func finish(_ result: Result<Void, any Error>) {
                    let first = once.withLock { done in
                        defer { done = true }
                        return !done
                    }
                    if first { ready.resume(with: result) }
                }
                connection.stateUpdateHandler = { [feed, connection] state in
                    switch state {
                    case .ready: finish(.success(()))
                    case .failed(let e):
                        finish(.failure(e))
                        feed.finish(throwing: e)
                        connection.cancel()
                    case .waiting(let e):
                        // Refused or unreachable: report it, and let the caller decide on a retry.
                        finish(.failure(e))
                        feed.finish(throwing: e)
                        connection.cancel()
                    case .cancelled:
                        finish(.failure(SocketError.closed))
                        feed.finish()
                    default: break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout) { [connection] in
                    if !once.withLock({ $0 }) { connection.cancel() }
                    finish(.failure(SocketError.timedOut))
                }
            }
        } onCancel: { connection.cancel() }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty { feed.yield(data) }
            if let error {
                feed.finish(throwing: error)
                close()
            } else if complete {
                feed.finish()
                close()
            } else {
                receive()
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    func send(_ text: String) async throws { try await send(Data(text.utf8)) }

    func close() { connection.cancel() }

    deinit { connection.cancel() }
}

/// Splits a byte stream into lines, ending at LF or CR. Empty lines are dropped.
struct LineSplitter: Sendable {
    private var pending = Data()

    mutating func add(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let end = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = pending[pending.startIndex..<end]
            if !line.isEmpty { lines.append(Self.text(line)) }
            pending = Data(pending[pending.index(after: end)...])
        }
        return lines
    }

    /// What has arrived since the last line end, such as a login prompt.
    var remainder: String { Self.text(pending) }

    // Old cluster nodes send Latin-1.
    private static func text(_ d: Data) -> String {
        String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
    }
}

struct Datagram: Sendable {
    var data: Data
    var from: NWEndpoint
}

/// Listens on a UDP port for datagrams from any number of senders, and can answer each of them.
/// The port is shared, so another program may listen on it too. Anyone can send to it, so what it
/// holds is capped: the newest 1024 datagrams not yet read, and the senders heard in the last
/// minute, at most `maxPeers`.
final class UdpListener: Sendable {
    let datagrams: AsyncStream<Datagram>
    private let feed: AsyncStream<Datagram>.Continuation
    private let listener: NWListener
    private let queue = DispatchQueue(label: "lyra.logger.udp")
    private let peers = Locked(UdpPeerTable<NWEndpoint, NWConnection>(limit: maxPeers, idle: peerIdle))

    /// Port 0 picks a free port; read it from `port`.
    static func start(port: Int, localOnly: Bool = false) async throws -> UdpListener {
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        let number: NWEndpoint.Port = port == 0 ? .any : try .init(number: port)
        if localOnly {
            // Bound to the loopback address itself: this Mac's own network address also arrives
            // over the loopback interface, so the interface alone does not keep the network out.
            parameters.requiredInterfaceType = .loopback
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: number)
        }
        let u = UdpListener(try localOnly ? NWListener(using: parameters) : NWListener(using: parameters, on: number))
        try await u.start()
        return u
    }

    var port: Int { Int(listener.port?.rawValue ?? 0) }

    static let maxPeers = 256
    /// A sender quiet this long is let go, and is taken back if it sends again.
    static let peerIdle = Duration.seconds(60)
    var peerCount: Int { peers.withLock { $0.count } }

    private init(_ listener: NWListener) {
        self.listener = listener
        (datagrams, feed) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1024))
    }

    private func start() async throws {
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        let once = Locked(false)
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            @Sendable func finish(_ result: Result<Void, any Error>) {
                let first = once.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { ready.resume(with: result) }
            }
            listener.stateUpdateHandler = { [feed, listener] state in
                switch state {
                case .ready: finish(.success(()))
                case .failed(let e), .waiting(let e):
                    finish(.failure(e))
                    feed.finish()
                    listener.cancel()
                case .cancelled:
                    finish(.failure(SocketError.closed))
                    feed.finish()
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func accept(_ c: NWConnection) {
        let peer = c.endpoint
        for old in peers.withLock({ $0.add(c, for: peer, at: .now) }) { old.cancel() }
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.peers.withLock { $0.remove(c, for: peer) }
            default: break
            }
        }
        c.start(queue: queue)
        receive(c)
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                peers.withLock { $0.heard(c, for: c.endpoint, at: .now) }
                feed.yield(Datagram(data: data, from: c.endpoint))
            }
            if error == nil { receive(c) } else { c.cancel() }
        }
    }

    /// Answers a sender from this port.
    func reply(_ data: Data, to peer: NWEndpoint) async throws {
        guard let c = peers.withLock({ $0.connection(for: peer) }) else { throw SocketError(message: "that program is no longer there") }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            c.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    func stop() {
        listener.cancel()
        for c in peers.withLock({ $0.removeAll() }) { c.cancel() }
        feed.finish()
    }

    deinit { stop() }
}

/// The senders a listener holds a connection for, most recently heard kept. Every connection it
/// lets go of is handed back to be cancelled, so none outlives its place here.
struct UdpPeerTable<Key: Hashable, Connection: AnyObject> {
    private struct Entry {
        var connection: Connection
        var lastHeard: ContinuousClock.Instant
    }
    private var entries: [Key: Entry] = [:]
    let limit: Int
    let idle: Duration

    init(limit: Int, idle: Duration) { (self.limit, self.idle) = (limit, idle) }

    var count: Int { entries.count }
    func connection(for key: Key) -> Connection? { entries[key]?.connection }

    /// Adds a sender, and returns the connections to cancel: one it replaces, those quiet too long,
    /// and the least recently heard when there is no room.
    mutating func add(_ connection: Connection, for key: Key, at now: ContinuousClock.Instant) -> [Connection] {
        var gone = entries.removeValue(forKey: key).map { [$0.connection] } ?? []
        for (k, e) in entries where now - e.lastHeard > idle {
            gone.append(e.connection)
            entries[k] = nil
        }
        if entries.count >= limit, let oldest = entries.min(by: { $0.value.lastHeard < $1.value.lastHeard }) {
            gone.append(oldest.value.connection)
            entries[oldest.key] = nil
        }
        entries[key] = Entry(connection: connection, lastHeard: now)
        return gone.filter { $0 !== connection }
    }

    mutating func heard(_ connection: Connection, for key: Key, at now: ContinuousClock.Instant) {
        if entries[key]?.connection === connection { entries[key]?.lastHeard = now }
    }

    /// When a connection ends; a newer one for the same sender stays.
    mutating func remove(_ connection: Connection, for key: Key) {
        if entries[key]?.connection === connection { entries[key] = nil }
    }

    mutating func removeAll() -> [Connection] {
        defer { entries = [:] }
        return entries.values.map(\.connection)
    }
}

/// Sends datagrams to one address.
final class UdpSender: Sendable {
    private let connection: NWConnection

    init(host: String, port: Int) throws {
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        connection = NWConnection(host: NWEndpoint.Host(host), port: try .init(number: port), using: parameters)
        connection.start(queue: DispatchQueue(label: "lyra.logger.udp.send"))
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    func close() { connection.cancel() }
    deinit { connection.cancel() }
}

/// A TCP server, for the tests' stand-in devices.
final class TcpServer: Sendable {
    let connections: AsyncStream<TcpConnection>
    private let feed: AsyncStream<TcpConnection>.Continuation
    private let listener: NWListener
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    /// Listens on a free loopback port.
    static func start() async throws -> TcpServer {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let s = TcpServer(try NWListener(using: parameters, on: .any))
        try await s.start()
        return s
    }

    private init(_ listener: NWListener) {
        self.listener = listener
        (connections, feed) = AsyncStream.makeStream()
    }

    private func start() async throws {
        listener.newConnectionHandler = { [feed] c in
            let connection = TcpConnection(c)
            Task {
                if (try? await connection.start()) != nil { feed.yield(connection) }
            }
        }
        let once = Locked(false)
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { [feed] state in
                let result: Result<Void, any Error>
                switch state {
                case .ready: result = .success(())
                case .failed(let e): result = .failure(e)
                case .cancelled:
                    feed.finish()
                    result = .failure(SocketError.closed)
                default: return
                }
                let first = once.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { ready.resume(with: result) }
            }
            listener.start(queue: DispatchQueue(label: "lyra.logger.tcp.server"))
        }
    }

    func stop() { listener.cancel() }
    deinit { listener.cancel() }
}
