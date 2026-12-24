import Foundation
import Observation

/// Where the audio terrain's samples come from: the engine's console audio tap. The facade
/// conforms (in `LyraEngineFacade+Terrain.swift`); tests use a fake. Main thread only, except
/// that the block handler runs wherever the source delivers (the facade: main), so it must be
/// thread safe.
@MainActor
protocol TerrainAudioSource: AnyObject {
    /// Turns the console's own audio tap on or off. It is a separate engine flag from the TCI
    /// server's, so this never touches a TCI client's stream.
    func setConsoleAudioStreaming(_ on: Bool)
    /// Replaces the one handler that receives each block of audio (mono float32, its sample rate,
    /// and whether it is the operator's own voice on the air); nil removes it. The samples are valid only during the call.
    func onConsoleAudio(_ handler: (@Sendable (UnsafeBufferPointer<Float>, Int, _ voice: Bool) -> Void)?)
}

/// How fast the terrain rolls back, and how many looks at the audio make up each of its rows.
struct TerrainPace: Equatable, Sendable {
    let looksPerRow: Int
    let lookSeconds: TimeInterval
    var rowSeconds: TimeInterval { lookSeconds * Double(looksPerRow) }

    /// One look a row: 30 rows cover 4 s.
    static let standard = TerrainPace(looksPerRow: 1, lookSeconds: 0.133)
    /// Half as fast. One look at noise scatters by several dB, so each row is the average of four, close enough
    /// together that no audio falls between them.
    static let calm = TerrainPace(looksPerRow: 4, lookSeconds: 0.067)
}

/// Averages looks at the audio, as power, into one row.
struct TerrainRowMean {
    private var power: [Float] = []
    private(set) var looks = 0

    /// Takes a look in dB; gives the row in dB once `count` of them are in, and starts afresh.
    mutating func add(_ look: [Float], of count: Int) -> [Float]? {
        guard count > 1 else { return look }
        if power.count != look.count { power = [Float](repeating: 0, count: look.count); looks = 0 }
        for i in look.indices { power[i] += powf(10, look[i] / 10) }
        looks += 1
        guard looks >= count else { return nil }
        let row = power.map { max(10 * log10f($0 / Float(looks)), TerrainSTFT.floorDb) }
        reset()
        return row
    }

    mutating func reset() { (power, looks) = ([], 0) }
}

/// The live audio terrain: received audio from the engine into an `AudioRing`, one row at the feed's
/// `pace` (every 133 ms as standard) on a background task, published as `grid` (newest row first) on the main thread.
///
/// The engine tap runs only while the terrain is expanded, the console window is visible and the
/// radio is streaming, as `SpectrumPump` does for the spectrum; otherwise it is off.
@Observable @MainActor
final class TerrainFeed {
    /// A block must have arrived this recently for the terrain to count as live.
    nonisolated static let liveWindow: TimeInterval = 0.5
    nonisolated static let sampleRate = 48_000

    /// Newest row first, at most `TerrainHistory.rows`. Each row is `TerrainSTFT` dBFS values over
    /// `axis`.
    private(set) var grid: [[Float]] = []
    /// The audio range every row in `grid` spans (the Main receiver's, from the console:
    /// `TerrainAxis.forReceiver`). A change moves the rows already drawn onto the new range rather
    /// than dropping them (`TerrainHistory.setAxis`); rows are made for the new range from the
    /// next tick.
    var axis: TerrainAxis = .fallback {
        didSet {
            guard axis != oldValue else { return }
            arrivals.setAxis(axis)
            history.setAxis(axis)
            grid = history.grid
        }
    }
    /// True only after an audio block arrived within `liveWindow`. Refreshed on every row tick.
    private(set) var isLive = false
    /// How many rows have ever been pushed into `grid`; it only grows (a fresh run empties the
    /// grid but keeps counting). The renderer counts arrivals from it, never from row contents:
    /// silent or squelch-closed audio makes identical rows that must still scroll the terrain.
    private(set) var rowsPushed = 0

    /// Audio blocks taken into the ring since the feed was made. Tests only.
    var blocksTaken: Int { arrivals.taken }

    /// The terrain is expanded. Defaults true, as the display store does.
    var isExpanded = true { didSet { apply() } }
    /// The window is covered or minimised.
    var isOccluded = false { didSet { apply() } }
    /// The connection phase is streaming.
    var isStreaming = false { didSet { apply() } }
    /// What the terrain draws. Blocks of any other kind are discarded.
    enum Hearing: Equatable, Sendable {
        /// The radio's confirmed transmit state is plain RX: received audio.
        case receiver
        /// The operator's own voice on the air, after the EQ and compression.
        case voice
        /// Keyed without a voice (Tune, 2-Tone, CW): no rows are made and the view says so.
        case nothing

        nonisolated static func now(_ t: TransmitState, mode: RadioMode, tone: Bool) -> Hearing {
            if TerrainFeed.receives(t) { return .receiver }
            return tone || mode == .cwu || mode == .cwl ? .nothing : .voice
        }
    }
    var hearing = Hearing.receiver {
        didSet {
            guard hearing != oldValue else { return }
            arrivals.setHearing(hearing)
            // Nothing from either side of the change may pass for current audio.
            ring.reset()
            arrivals.reset()
            isLive = false
            // The receiver and the voice are at unrelated levels, so one never scrolls behind the
            // other on a shared scale. Tune draws nothing, so the receiver picks up where it was.
            guard hearing != .nothing, hearing != drawn else { return }
            drawn = hearing
            history.reset()
            grid = []
            sourceChanges += 1
        }
    }
    /// Whose audio the rows in `grid` are; never `.nothing`.
    @ObservationIgnored private var drawn = Hearing.receiver
    /// How many times `grid` went from the receiver to the voice or back. The renderer starts its
    /// scale afresh on each.
    private(set) var sourceChanges = 0

    /// Only `.idle` is plain RX. `.blocked` is TX inhibit while not keyed, so the radio is still
    /// receiving; keying, on-air and releasing are not.
    nonisolated static func receives(_ state: TransmitState) -> Bool {
        switch state {
        case .idle, .blocked: true
        case .requested, .onAir, .releasing: false
        }
    }

    @ObservationIgnored private let source: any TerrainAudioSource
    @ObservationIgnored private let clock: @Sendable () -> TimeInterval
    @ObservationIgnored private let ring = AudioRing()
    @ObservationIgnored private let arrivals = Arrivals()
    @ObservationIgnored private var history = TerrainHistory()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tapOn = false
    @ObservationIgnored private var task: Task<Void, Never>?

    let pace: TerrainPace

    init(source: any TerrainAudioSource, pace: TerrainPace = .standard,
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.source = source
        self.pace = pace
        self.clock = clock
    }

    /// Whether the engine tap should be on right now.
    var wantsAudio: Bool { started && isExpanded && !isOccluded && isStreaming }

    func start() {
        guard !started else { return }
        started = true
        let ring = ring, arrivals = arrivals, clock = clock
        source.onConsoleAudio { samples, rate, voice in
            // Dropped at once while the tap is off (a TCI client can keep the engine emitting)
            // or when it is not what the terrain draws now.
            guard arrivals.accepts(voice: voice) else { return }
            ring.append(samples)
            arrivals.record(at: clock(), rate: rate)
        }
        apply()
    }

    /// Detaches from the engine and sets the console flag false.
    func stop() {
        guard started else { return }
        let wasOn = tapOn
        started = false
        apply()
        // A feed that never turned the tap on still leaves the engine flag false.
        if !wasOn { source.setConsoleAudioStreaming(false) }
        source.onConsoleAudio(nil)
    }

    private func apply() {
        let want = wantsAudio
        if want != tapOn {
            tapOn = want
            arrivals.setTapOn(want)
            source.setConsoleAudioStreaming(want)
            if want {
                // A fresh run: nothing from before the gap may pass for current audio.
                ring.reset()
                arrivals.reset()
                history.reset()
                grid = []
                isLive = false
                runRows()
            } else {
                task?.cancel()
                task = nil
                isLive = false
            }
        }
    }

    /// Re-evaluates `isLive` against the clock (the row task does this each tick).
    func refreshLiveness() {
        let live = tapOn && hearing != .nothing && arrivals.isRecent(now: clock(), within: Self.liveWindow)
        if live != isLive { isLive = live }
    }

    private func runRows() {
        task?.cancel()
        let ring = ring, arrivals = arrivals, pace = pace
        task = Task.detached(priority: .utility) { [weak self] in
            var rate = Self.sampleRate
            var axis = arrivals.axis
            var stft = TerrainSTFT(minHz: axis.lowHz, maxHz: axis.highHz)
            var buffer = [Float](repeating: 0, count: stft.fftSize)
            var mean = TerrainRowMean()
            var heard: Int?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pace.lookSeconds))
                if Task.isCancelled { break }
                let r = arrivals.rate.flatMap { $0 > 0 ? $0 : nil } ?? rate
                let a = arrivals.axis
                if r != rate || a != axis {
                    rate = r
                    axis = a
                    stft = TerrainSTFT(sampleRate: Double(r), minHz: a.lowHz, maxHz: a.highHz)
                    mean.reset()
                }
                // A row never mixes the receiver with the voice, or what came before a pause with what came after.
                let now = await self?.currentlyLiveSource()
                if now == nil || now != heard { mean.reset() }
                heard = now
                // Only rows made from audio that is still arriving.
                let look: [Float]? = now == nil ? nil : buffer.withUnsafeMutableBufferPointer { b in
                    let n = ring.read(latest: b.count, into: b)
                    return stft.row(from: UnsafeBufferPointer(rebasing: b[0..<n]))
                }
                let row = look.flatMap { mean.add($0, of: pace.looksPerRow) }
                await self?.ingest(row, madeFor: axis)
            }
        }
    }

    /// `sourceChanges` while live, which tells one source's audio from the next; nil while not live.
    private func currentlyLiveSource() -> Int? {
        refreshLiveness()
        return isLive ? sourceChanges : nil
    }

    /// `madeFor` is the axis the row task used; the console may have moved `axis` since.
    private func ingest(_ row: [Float]?, madeFor rowAxis: TerrainAxis) {
        refreshLiveness()
        // Not live: the source changed while this row was being made.
        guard let row, tapOn, isLive, hearing != .nothing else { return }
        history.push(row, madeFor: rowAxis)
        grid = history.grid
        rowsPushed += 1
    }

    /// Thread-safe record of the newest block's arrival time and sample rate, of whether the
    /// block handler takes a block (the tap is on and it is what the terrain draws), and of the
    /// axis the row task makes rows for.
    private final class Arrivals: @unchecked Sendable {
        private let lock = NSLock()
        private var last: TimeInterval?
        private var rateHz: Int?
        private var axisValue = TerrainAxis.fallback
        private var hearing = Hearing.receiver
        private var isTapOn = false
        private var count = 0

        func accepts(voice: Bool) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return isTapOn && hearing == (voice ? .voice : .receiver)
        }
        func setHearing(_ h: Hearing) { lock.lock(); hearing = h; lock.unlock() }
        func setTapOn(_ on: Bool) { lock.lock(); isTapOn = on; lock.unlock() }
        var taken: Int { lock.lock(); defer { lock.unlock() }; return count }

        func record(at time: TimeInterval, rate: Int) {
            lock.lock(); last = time; rateHz = rate; count += 1; lock.unlock()
        }
        func reset() { lock.lock(); last = nil; lock.unlock() }
        func isRecent(now: TimeInterval, within window: TimeInterval) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard let last else { return false }
            return now - last <= window
        }
        var rate: Int? { lock.lock(); defer { lock.unlock() }; return rateHz }
        var axis: TerrainAxis { lock.lock(); defer { lock.unlock() }; return axisValue }
        func setAxis(_ a: TerrainAxis) { lock.lock(); axisValue = a; lock.unlock() }
    }
}
