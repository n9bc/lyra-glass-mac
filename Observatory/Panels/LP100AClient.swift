import Foundation

// The LP-100A's poll loop. The meter answers only P and has no flow control, so the client keeps
// one exchange on the line at a time: a poll tick is skipped while a reply is due, and A/F (which
// get no reply) go out only on an idle line, followed by a poll once the meter has settled. A
// watchdog frees the line when a reply never comes, so a silent meter cannot stall the loop.

/// A cancellable one-shot timer, so the client's timing runs on a fake clock in tests.
@MainActor
protocol LP100ATimer: AnyObject {
    func cancel()
}

@MainActor
protocol LP100AScheduler {
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any LP100ATimer
}

/// Main-queue timers.
struct LP100AMainScheduler: LP100AScheduler {
    private final class Timer: LP100ATimer {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }

    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any LP100ATimer {
        let item = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        return Timer(item)
    }
}

@MainActor
final class LP100AClient {
    private enum Line: Equatable {
        case idle
        /// A P is out; its reply is due.
        case awaitingReply
        /// An A/F went out; the follow-up poll waits for the meter to settle.
        case settling
    }

    var onReading: ((LP100AReading) -> Void)?
    /// A reply did not come in time.
    var onSilence: (() -> Void)?
    var onParseError: ((LP100AProtocol.ParseError) -> Void)?

    private let link: any LP100ALink
    private let scheduler: any LP100AScheduler
    private var framer = LP100AFramer()
    private var line = Line.idle
    private var queue: [LP100AProtocol.Command] = []
    private var tick: (any LP100ATimer)?
    private var watchdog: (any LP100ATimer)?
    private var settle: (any LP100ATimer)?
    private var flush: (any LP100ATimer)?
    private(set) var pollInterval: TimeInterval
    private(set) var running = false

    /// A record with no terminator is taken once the line is quiet this long.
    static let flushQuiet: TimeInterval = 0.03

    init(link: any LP100ALink, scheduler: any LP100AScheduler = LP100AMainScheduler(),
         pollMs: Int = LP100AProtocol.defaultPollMs) {
        self.link = link
        self.scheduler = scheduler
        pollInterval = Self.interval(pollMs)
        link.onBytes = { [weak self] in self?.received($0) }
    }

    static func interval(_ ms: Int) -> TimeInterval {
        Double(min(max(ms, LP100AProtocol.pollRangeMs.lowerBound), LP100AProtocol.pollRangeMs.upperBound)) / 1000
    }

    /// Starts polling at once and then every interval. The link must be open.
    func start() {
        stop()
        running = true
        poll()
        scheduleTick()
    }

    func stop() {
        running = false
        for t in [tick, watchdog, settle, flush] { t?.cancel() }
        tick = nil; watchdog = nil; settle = nil; flush = nil
        line = .idle
        queue.removeAll()
        framer = LP100AFramer()
    }

    /// Takes effect from the next tick, without reconnecting.
    func setPollMs(_ ms: Int) {
        pollInterval = Self.interval(ms)
    }

    /// Queues an A or F; it goes out as soon as the line is idle.
    func send(_ command: LP100AProtocol.Command) {
        guard running, command != .poll else { return }
        queue.append(command)
        pump()
    }

    // MARK: Line discipline

    private func scheduleTick() {
        tick = scheduler.after(pollInterval) { [weak self] in
            guard let self, self.running else { return }
            if self.line == .idle { self.poll() }  // otherwise skip: never stack a second P
            self.scheduleTick()
        }
    }

    private func poll() {
        link.write([LP100AProtocol.Command.poll.rawValue])
        line = .awaitingReply
        watchdog?.cancel()
        watchdog = scheduler.after(pollInterval + LP100AProtocol.replyGrace) { [weak self] in
            guard let self, self.running, self.line == .awaitingReply else { return }
            self.line = .idle
            self.onSilence?()
            self.pump()
        }
    }

    private func pump() {
        guard running, line == .idle, !queue.isEmpty else { return }
        link.write([queue.removeFirst().rawValue])
        line = .settling
        settle = scheduler.after(LP100AProtocol.commandSettle) { [weak self] in
            guard let self, self.running else { return }
            self.poll()
        }
    }

    private func received(_ bytes: [UInt8]) {
        guard running else { return }
        flush?.cancel()
        flush = nil
        let lines = framer.append(bytes)
        lines.forEach(handle)
        if framer.hasPending {
            flush = scheduler.after(Self.flushQuiet) { [weak self] in
                guard let self, self.running, let line = self.framer.flush() else { return }
                self.handle(line)
            }
        }
    }

    private func handle(_ record: String) {
        switch LP100AProtocol.parse(record) {
        case .success(let r): onReading?(r)
        case .failure(let e): onParseError?(e)
        }
        // A complete record came back, good or not: the line is free.
        guard line == .awaitingReply else { return }
        line = .idle
        watchdog?.cancel()
        watchdog = nil
        pump()
    }
}
