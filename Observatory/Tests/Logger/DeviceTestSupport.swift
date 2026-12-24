import Foundation
@testable import Observatory

extension DeviceTiming {
    /// Short enough for a test, long enough for a Mac busy with the 25k-contact tests (2 s missed a reply there).
    static let test = DeviceTiming(connect: 10, reply: .seconds(10), trailing: .milliseconds(20), poll: .milliseconds(5),
                                   firstRetry: .milliseconds(5), longestRetry: .milliseconds(40))
}

/// A stand-in device on loopback: greets, then answers each line it is sent.
final class FakeDevice: Sendable {
    typealias Answer = @Sendable (String) -> String?

    let server: TcpServer
    private let clients = Locked<[TcpConnection]>([])
    private let heard = Locked<[String]>([])
    private let answer: Locked<Answer>
    private let muted = Locked(false)

    var port: Int { server.port }
    var received: [String] { heard.withLock { $0 } }
    var connectionCount: Int { clients.withLock { $0.count } }

    static func start(greeting: String = "", _ answer: @escaping Answer) async throws -> FakeDevice {
        FakeDevice(try await TcpServer.start(), greeting, answer)
    }

    private init(_ server: TcpServer, _ greeting: String, _ answer: @escaping Answer) {
        self.server = server
        self.answer = Locked(answer)
        Task { [weak self] in
            for await client in server.connections {
                self?.clients.withLock { $0.append(client) }
                Task { [weak self] in
                    if !greeting.isEmpty { try? await client.send(greeting) }
                    var splitter = LineSplitter()
                    for try await data in client.received {
                        for line in splitter.add(data) {
                            guard let self else { return }
                            heard.withLock { $0.append(line) }
                            if !muted.withLock({ $0 }), let reply = self.answer.withLock({ $0 })(line) { try await client.send(reply) }
                        }
                    }
                }
            }
        }
    }

    /// Keeps connections open but stops answering.
    func mute(_ on: Bool) { muted.withLock { $0 = on } }
    func dropConnections() { for c in clients.withLock({ $0 }) { c.close() } }
    func say(_ text: String) async throws { try await clients.withLock { $0.last }?.send(text) }
    func stop() {
        dropConnections()
        server.stop()
    }
}
