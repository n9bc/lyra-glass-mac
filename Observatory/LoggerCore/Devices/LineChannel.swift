import Foundation

/// A controller's lines, apart from the socket they come from.
///
/// Counting on a controller to send exactly the lines its protocol promises goes wrong: with one
/// line too many every later answer is one behind, and with one too few the reader waits for ever.
/// So a request first drains whatever is waiting, then sends, then waits a limited time.
protocol LineChannel: Sendable {
    /// Discards the lines received and not yet read, and returns how many there were.
    @discardableResult func drain() async -> Int
    /// Sends text as it is; the caller adds the line end.
    func send(_ text: String) async throws
    /// The next line, or nil when none comes in time or the connection has ended.
    func nextLine(within time: Duration) async -> String?
}

/// A `LineChannel` over TCP.
actor TcpLineChannel: LineChannel {
    private let connection: TcpConnection
    private var lines: [String] = []
    private var waiting: [(id: Int, line: CheckedContinuation<String?, Never>)] = []
    private var nextId = 0
    private(set) var isClosed = false

    static func connect(host: String, port: Int, timeout: TimeInterval) async throws -> TcpLineChannel {
        let channel = TcpLineChannel(try await TcpConnection.connect(host: host, port: port, timeout: timeout))
        await channel.startReading()
        return channel
    }

    private init(_ connection: TcpConnection) { self.connection = connection }

    private func startReading() {
        Task { [weak self, connection] in
            // A device that never ends a line must not fill memory.
            var splitter = BoundedLineSplitter(maxLine: 8192)
            do {
                for try await data in connection.received { await self?.take(splitter.add(data)) }
            } catch {}
            await self?.ended()
        }
    }

    private func take(_ new: [String]) {
        for line in new {
            if waiting.isEmpty { lines.append(line) } else { waiting.removeFirst().line.resume(returning: line) }
        }
    }

    private func ended() {
        isClosed = true
        for w in waiting { w.line.resume(returning: nil) }
        waiting = []
    }

    @discardableResult func drain() -> Int {
        defer { lines = [] }
        return lines.count
    }

    func send(_ text: String) async throws { try await connection.send(text) }

    func nextLine(within time: Duration) async -> String? {
        if !lines.isEmpty { return lines.removeFirst() }
        if isClosed { return nil }
        nextId += 1
        let id = nextId
        let timer = Task {
            try await Task.sleep(for: time)
            giveUp(id)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { waiting.append((id, $0)) }
    }

    private func giveUp(_ id: Int) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).line.resume(returning: nil)
    }

    nonisolated func close() { connection.close() }
}
