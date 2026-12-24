import Foundation

/// The long jobs running on the log, such as an import, a restore or compacting it. A job that
/// rewrites the whole file runs alone: it is refused while any other job runs. Other jobs only
/// register, so the alone ones can see them.
final class LogJobs: Sendable {
    struct Busy: Error, LocalizedError, Equatable {
        var running: String
        var errorDescription: String? { "Not while \(running) is running. Try again when it has finished." }
    }

    struct Token: Sendable, Hashable {
        fileprivate let id = UUID()
    }

    private let running = Locked<[Token: String]>([:])

    /// One of the jobs running, for a message; nil when none is.
    var current: String? { running.withLock { $0.values.sorted().first } }

    /// Registers a job. With `alone`, throws instead when another job is running.
    func begin(_ what: String, alone: Bool = false) throws(Busy) -> Token {
        let token = Token()
        let other: String? = running.withLock { jobs in
            if alone, let other = jobs.values.sorted().first { return other }
            jobs[token] = what
            return nil
        }
        if let other { throw Busy(running: other) }
        return token
    }

    func end(_ token: Token) {
        running.withLock { _ = $0.removeValue(forKey: token) }
    }
}
