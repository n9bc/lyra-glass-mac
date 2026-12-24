import Foundation

/// Where a station device's connection stands.
enum DeviceLink: Equatable, Sendable {
    case off
    /// Listening for the device to announce itself on the network.
    case searching
    case connecting
    case connected
    /// Not connected; another try follows by itself.
    case retrying(reason: String)
}

enum DeviceError: Error, LocalizedError, Equatable {
    case notConnected
    case noAnswer
    case refused(String)
    case notAHeading

    var errorDescription: String? {
        switch self {
        case .notConnected: "It is not connected, so nothing was sent."
        case .noAnswer: "It did not answer."
        case .refused(let answer): "It refused the command (\(answer))."
        case .notAHeading: "That is not a heading."
        }
    }
}

/// How long the devices are given. Tests shorten these.
struct DeviceTiming: Sendable {
    var connect: TimeInterval = 5
    /// For an answer. Nil takes the device's own.
    var reply: Duration?
    /// For a line that some controllers send after the answer and others do not.
    var trailing = Duration.milliseconds(250)
    /// Between polls. Nil takes the device's own.
    var poll: Duration?
    /// Before the first retry; each one after that waits twice as long, up to `longestRetry`.
    var firstRetry = Duration.seconds(1)
    var longestRetry = Duration.seconds(30)

    /// Polls in a row without an answer before the connection is rebuilt. A fresh connection is
    /// the one state known to be in step.
    static let silentPolls = 3

    func retry(after previous: Duration?) -> Duration {
        previous.map { min($0 * 2, longestRetry) } ?? firstRetry
    }
}

/// Lets one caller at a time through, in the order they came. An actor alone does not do that: it
/// takes the next caller whenever the current one waits.
actor OneAtATime {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
        return try await body()
    }
}
