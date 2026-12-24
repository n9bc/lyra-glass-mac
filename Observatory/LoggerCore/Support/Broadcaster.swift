import Foundation

/// A value behind a lock, for the small shared states that are not worth an actor.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    @discardableResult func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

/// Sends each value to every current subscriber. A subscriber that stops iterating is dropped.
final class Broadcaster<Element: Sendable>: Sendable {
    private let subscribers = Locked<[UUID: AsyncStream<Element>.Continuation]>([:])

    /// A stream of the values sent from now on.
    func stream() -> AsyncStream<Element> {
        AsyncStream { continuation in
            let id = UUID()
            subscribers.withLock { $0[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.subscribers.withLock { _ = $0.removeValue(forKey: id) }
            }
        }
    }

    func send(_ element: Element) {
        let all = subscribers.withLock { Array($0.values) }
        for s in all { s.yield(element) }
    }
}
