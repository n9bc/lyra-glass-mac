import Foundation
@testable import Observatory

/// Pieces the logger's tests share.
enum LoggerTest {
    static func store(now: @escaping @Sendable () -> Date = { Date() }) throws -> QsoStore {
        try QsoStore(path: ":memory:", now: now)
    }

    /// A station with this call and no settings of the logbook's own.
    static func station(_ call: String) -> OperatorStation {
        OperatorStation(settings: LoggerSettingsStore(url: nil), lyra: StationIdentity(callsign: call))
    }

    static func temporaryFolder() -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "lyra-logger-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func qso(
        _ call: String = "W1AW", band: String = "20m", mode: String = "SSB",
        date: Date = UtcTime.startOfDay(Date()), timeOn: String = "1200", _ setup: (inout Qso) -> Void = { _ in }
    ) -> Qso {
        var q = Qso(callsign: call, qsoDate: date, timeOn: timeOn, band: band, mode: mode)
        setup(&q)
        return q
    }

    /// Waits for something that happens on another task. It returns as soon as the condition holds; the
    /// long limit is for a full parallel run, where the big-log tests can hold the main actor for seconds.
    static func eventually(
        within seconds: Double = 30, isolation: isolated (any Actor)? = #isolation, _ condition: () async throws -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return try await condition()
    }
}

/// A clock the test moves.
final class TestClock: Sendable {
    private let value: Locked<Date>
    init(_ date: Date = UtcTime.make(2026, 6, 1, 12)) { value = Locked(date) }
    var now: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
    var read: @Sendable () -> Date { { [self] in now } }
}

/// Repeatable random numbers (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
