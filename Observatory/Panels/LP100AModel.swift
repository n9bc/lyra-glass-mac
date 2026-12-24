import Foundation
import Observation

// The LP-100A panel's state: where the meter is, the link to it, the latest reading. The link
// stays up while the panel window is closed, so the Tuner can keep reading the meter's SWR. While
// the operator wants it connected, a dropped link (adapter unplugged, device server rebooted, or a
// meter silent for three seconds) is retried with a backoff of 1, 2, 4 … 30 seconds.
//
// Settings are Swift-side (UserDefaults, "lp100a.*"): the Qt app never had this meter.

@MainActor @Observable
final class LP100AModel {
    enum LinkState: Equatable {
        case off
        case connecting
        /// Replies are coming in.
        case live
        /// Connected, but the last poll went unanswered.
        case silent
        /// The link dropped; the next try is due.
        case retrying(reason: String, inSeconds: Int)
    }

    struct Settings: Equatable {
        var transport: LP100ATransportKind = .serial
        var serialPath = ""
        var baud = LP100AProtocol.defaultBaud
        var host = ""
        var port = 10001
        var pollMs = LP100AProtocol.defaultPollMs
        var connectAtLaunch = false
        var style = LP100ADisplayStyle.dashboard
        /// The power scale's full scale in watts; 0 follows the power (auto).
        var scaleW = 0
        /// The meter shows at the bottom of the console's right column.
        var docked = false
    }

    private(set) var state = LinkState.off
    private(set) var reading: LP100AReading?
    /// When `reading` arrived (the sweep checks it is fresh).
    @ObservationIgnored private(set) var readingAt: Date?
    private(set) var lastError: String?
    private(set) var ports: [String] = []
    /// Forward power over the last minute, oldest first.
    private(set) var history: [LP100APowerSample] = []
    /// The radio's transmit frequency, for the dashboard. Set by the host; nil in the mock.
    @ObservationIgnored var radioFrequencyHz: (@MainActor () -> Double?)?
    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            save()
            if settings.pollMs != oldValue.pollMs { client?.setPollMs(settings.pollMs) }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let scheduler: any LP100AScheduler
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let makeLink: (Settings) -> any LP100ALink
    @ObservationIgnored private let listPorts: () -> [String]
    @ObservationIgnored private var link: (any LP100ALink)?
    @ObservationIgnored private var client: LP100AClient?
    @ObservationIgnored private var retry: (any LP100ATimer)?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var lastReplyAt: Date?
    /// The operator asked for the link (Connect, or connect at launch) and has not disconnected.
    private(set) var wanted = false

    /// A connected meter that has said nothing this long is treated as gone and reconnected.
    static let silenceBeforeReconnect: TimeInterval = 3
    static let backoffBase: TimeInterval = 1
    static let backoffMax: TimeInterval = 30
    /// Below this forward power the meter's SWR is noise (receive, or a key-up's first moment).
    nonisolated static let minimumSwrPowerW = 0.5

    init(defaults: UserDefaults = .standard,
         scheduler: any LP100AScheduler = LP100AMainScheduler(),
         now: @escaping () -> Date = Date.init,
         listPorts: @escaping () -> [String] = { LP100ASerialPorts.available() },
         makeLink: ((Settings) -> any LP100ALink)? = nil) {
        self.defaults = defaults
        self.scheduler = scheduler
        self.now = now
        self.listPorts = listPorts
        self.makeLink = makeLink ?? { s in
            switch s.transport {
            case .serial: LP100ASerialLink(path: s.serialPath, baud: s.baud)
            case .tcp: LP100ATcpLink(host: s.host, port: UInt16(clamping: s.port))
            }
        }
        settings = Self.load(defaults)
    }

    // MARK: Operator actions

    /// Connects now if the operator set "connect at launch". Called once at startup.
    func launch() {
        if settings.connectAtLaunch && canConnect { connect() }
    }

    var canConnect: Bool {
        switch settings.transport {
        case .serial: !settings.serialPath.isEmpty
        case .tcp: !settings.host.trimmingCharacters(in: .whitespaces).isEmpty && (1...65535).contains(settings.port)
        }
    }

    func connect() {
        guard canConnect else { return }
        wanted = true
        failures = 0
        lastError = nil
        openLink()
    }

    func disconnect() {
        wanted = false
        retry?.cancel()
        retry = nil
        teardown()
        state = .off
    }

    /// Re-reads the serial ports (the panel opening, or the refresh button). A saved port that
    /// is not plugged in stays selected, so plugging the adapter back in needs no re-pick.
    func refreshPorts() {
        ports = listPorts()
        if settings.serialPath.isEmpty, let first = ports.first { settings.serialPath = first }
    }

    func stepAlarm() { client?.send(.stepAlarm) }
    func stepPeakMode() { client?.send(.stepPeakMode) }
    func stepMode() { client?.send(.stepMode) }

    /// Steps the meter's Average / Peak hold / Tune to `target` (F cycles through the three).
    func selectPeakMode(_ target: Int) {
        guard let current = reading?.mode, (0...2).contains(current), (0...2).contains(target) else { return }
        for _ in 0..<((target - current + 3) % 3) { client?.send(.stepPeakMode) }
    }

    // MARK: Display

    /// How long the power history and its peak and average reach back.
    nonisolated static let historySeconds: TimeInterval = 60

    private func record(_ w: Double) {
        let t = now()
        history.append(LP100APowerSample(time: t, watts: w))
        if let first = history.first, t.timeIntervalSince(first.time) > Self.historySeconds {
            history.removeAll { t.timeIntervalSince($0.time) > Self.historySeconds }
        }
    }

    /// The highest forward power of the last minute.
    var peakW: Double? { recentWatts.max() }

    /// The history's readings still inside the last minute (the meter may have gone quiet).
    private var recentWatts: [Double] {
        let t = now()
        return history.filter { t.timeIntervalSince($0.time) <= Self.historySeconds }.map(\.watts)
    }

    /// The mean forward power of the last minute while transmitting (readings ≥ 0.5 W).
    var averageW: Double? { LP100AMeterMath.keyedAverage(recentWatts) }

    /// The full scale every style draws power against.
    var fullScaleW: Double {
        settings.scaleW > 0 ? Double(settings.scaleW) : LP100AMeterMath.autoScale(peak: peakW ?? 0)
    }

    // MARK: What the rest of Lyra reads

    /// The meter's SWR while it is live and seeing power; nil otherwise.
    var liveSWR: Double? {
        guard state == .live, let r = reading, r.forwardW >= Self.minimumSwrPowerW,
              let swr = r.swr, swr >= 1 else { return nil }
        return swr
    }

    /// The SWR a display should show: the external meter's while it reads, else the radio's.
    static func preferredSWR(radio: Double?, meter: Double?) -> Double? { meter ?? radio }

    // MARK: Link supervision

    private func openLink() {
        teardown()
        state = .connecting
        let l = makeLink(settings)
        let c = LP100AClient(link: l, scheduler: scheduler, pollMs: settings.pollMs)
        link = l
        client = c
        l.onOpen = { [weak self, weak l] in
            guard let self, let l, self.link === l else { return }
            self.lastReplyAt = self.now()
            self.client?.start()
        }
        l.onClosed = { [weak self, weak l] reason in
            guard let self, let l, self.link === l else { return }
            self.linkLost(reason ?? "The link closed")
        }
        c.onReading = { [weak self] r in
            guard let self else { return }
            self.reading = r
            self.lastReplyAt = self.now()
            self.readingAt = self.lastReplyAt
            self.record(r.forwardW)
            self.failures = 0
            self.lastError = nil
            self.state = .live
        }
        c.onSilence = { [weak self] in self?.replyMissed() }
        c.onParseError = { [weak self] e in self?.lastError = Self.describe(e) }
        l.open()
    }

    private func replyMissed() {
        guard wanted else { return }
        let quiet = lastReplyAt.map { now().timeIntervalSince($0) } ?? .infinity
        if quiet >= Self.silenceBeforeReconnect {
            linkLost("No reply for \(Int(Self.silenceBeforeReconnect)) s. Is the meter on?")
        } else if state == .live {
            state = .silent
        }
    }

    private func linkLost(_ reason: String) {
        teardown()
        lastError = reason
        guard wanted else {
            state = .off
            return
        }
        let delay = min(Self.backoffBase * pow(2, Double(failures)), Self.backoffMax)
        failures += 1
        state = .retrying(reason: reason, inSeconds: Int(delay.rounded()))
        retry?.cancel()
        retry = scheduler.after(delay) { [weak self] in
            guard let self, self.wanted else { return }
            self.openLink()
        }
    }

    private func teardown() {
        client?.stop()
        client = nil
        link?.close()
        link = nil
    }

    static func describe(_ e: LP100AProtocol.ParseError) -> String {
        switch e {
        case .noLeadingSemicolon: "The meter sent something that isn't a reading. Check the baud rate."
        case .fieldCount(let n): "A reading had \(n) fields instead of 9. Check the firmware's baud rate."
        case .badField(let name): "A reading's \(name) didn't parse."
        }
    }

    // MARK: Persistence

    private static let key = "lp100a."

    private static func load(_ d: UserDefaults) -> Settings {
        var s = Settings()
        if let t = d.string(forKey: key + "transport").flatMap(LP100ATransportKind.init(rawValue:)) { s.transport = t }
        s.serialPath = d.string(forKey: key + "serialPath") ?? s.serialPath
        if LP100AProtocol.baudRates.contains(d.integer(forKey: key + "baud")) { s.baud = d.integer(forKey: key + "baud") }
        s.host = d.string(forKey: key + "host") ?? s.host
        if (1...65535).contains(d.integer(forKey: key + "port")) { s.port = d.integer(forKey: key + "port") }
        if LP100AProtocol.pollRangeMs.contains(d.integer(forKey: key + "pollMs")) { s.pollMs = d.integer(forKey: key + "pollMs") }
        s.connectAtLaunch = d.bool(forKey: key + "connectAtLaunch")
        if let st = d.string(forKey: key + "style").flatMap(LP100ADisplayStyle.init(rawValue:)) { s.style = st }
        if LP100AMeterMath.scaleChoices.contains(d.integer(forKey: key + "scaleW")) { s.scaleW = d.integer(forKey: key + "scaleW") }
        s.docked = d.bool(forKey: key + "docked")
        return s
    }

    private func save() {
        let k = Self.key
        defaults.set(settings.transport.rawValue, forKey: k + "transport")
        defaults.set(settings.serialPath, forKey: k + "serialPath")
        defaults.set(settings.baud, forKey: k + "baud")
        defaults.set(settings.host, forKey: k + "host")
        defaults.set(settings.port, forKey: k + "port")
        defaults.set(settings.pollMs, forKey: k + "pollMs")
        defaults.set(settings.connectAtLaunch, forKey: k + "connectAtLaunch")
        defaults.set(settings.style.rawValue, forKey: k + "style")
        defaults.set(settings.scaleW, forKey: k + "scaleW")
        defaults.set(settings.docked, forKey: k + "docked")
    }
}
