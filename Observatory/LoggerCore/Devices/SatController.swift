import Foundation

/// What the satellite section of the panel shows.
struct SatState: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case idle, tracking, inPass, passOver }
    struct Contact: Equatable, Sendable {
        var satellite, callsign, grid, mode: String
    }
    struct Event: Equatable, Sendable {
        var time: Date
        var text: String
    }

    /// Whether the controller is being followed.
    var isActive = false
    var phase = Phase.idle
    var serial: String?
    var firmware: String?
    var satellite: String?
    var catalogNumber: String?
    var transponder: String?
    /// The published frequencies in hertz, and the ones in use now, Doppler and offset included.
    var uplinkHz: Double?
    var downlinkHz: Double?
    var liveUplinkHz: Double?
    var liveDownlinkHz: Double?
    var uplinkMode: String?
    var downlinkMode: String?
    var aosAzimuth: Double?
    var losAzimuth: Double?
    var passBegan: Date?
    var lastHeard: Date?
    /// The highest the satellite gets, or has been seen, this pass.
    var maxElevation: Double?
    /// The latest /track answer while active.
    var track: SatTrack?
    /// The point under the satellite, and the radius it is seen in.
    var subpoint: SatGeometry.Point?
    var footprintRadiusKm: Double?
    var contacts: [Contact] = []
    var events: [Event] = []
    /// What went wrong, by what it went wrong with.
    var problems: [String: String] = [:]

    mutating func note(_ text: String, at now: Date) {
        events.append(Event(time: now, text: text))
        if events.count > 50 { events.removeFirst() }
    }

    mutating func take(_ message: SatMessage, at now: Date) {
        lastHeard = now
        switch message {
        case .boot(let serial, let firmware):
            self.serial = serial
            self.firmware = firmware
            phase = .idle
            note("S.A.T. v\(firmware) (SN \(serial)) started", at: now)
        case .startTrack(let satellite, let number):
            phase = .tracking
            self.satellite = satellite
            catalogNumber = number
            contacts = []
            (transponder, uplinkHz, uplinkMode, downlinkHz, downlinkMode) = (nil, nil, nil, nil, nil)
            (aosAzimuth, losAzimuth, passBegan, maxElevation) = (nil, nil, nil, nil)
            note("Tracking \(satellite) (\(number))", at: now)
        case .aos(let azimuth):
            phase = .inPass
            aosAzimuth = Double(azimuth)
            passBegan = now
            note("AOS at \(azimuth)°", at: now)
        case .los(let azimuth):
            phase = .passOver
            losAzimuth = Double(azimuth)
            passBegan = nil
            note("LOS at \(azimuth)°", at: now)
        case .transponder(let name, let up, let upMode, let down, let downMode):
            transponder = name
            (uplinkHz, uplinkMode, downlinkHz, downlinkMode) = (Double(up), upMode, Double(down), downMode)
            note("Transponder \(name)", at: now)
        case .qso(let q):
            contacts.append(Contact(satellite: q.satellite, callsign: q.callsign, grid: q.grid, mode: q.mode))
            note("Contact with \(q.callsign) on \(q.satellite)", at: now)
        case .stop:
            phase = .idle
            passBegan = nil
            note("Tracking stopped", at: now)
        }
    }

    mutating func take(_ t: SatTrack, at now: Date, station: (latitude: Double, longitude: Double)?) {
        lastHeard = now
        track = t
        if let s = t.satellite {
            if s != satellite { maxElevation = nil }
            satellite = s
            catalogNumber = t.catalogNumber ?? catalogNumber
        }
        firmware = t.firmware ?? firmware
        aosAzimuth = t.aosAzimuth ?? aosAzimuth
        losAzimuth = t.losAzimuth ?? losAzimuth

        if t.satellite == nil {
            phase = .idle
        } else if t.secondsToAos == 0, (t.secondsToLos ?? 0) > 0 {
            phase = .inPass
            passBegan = passBegan ?? now
        } else {
            phase = .tracking
            if (t.secondsToAos ?? 0) > 0 { passBegan = nil }
        }

        maxElevation = t.maxElevation ?? maxElevation
        if let e = t.elevation, e > 0 { maxElevation = max(maxElevation ?? e, e) }

        (liveUplinkHz, liveDownlinkHz) = (nil, nil)
        if let a = t.active(named: transponder) {
            // Every poll carries these, so they survive a restart in the middle of a pass.
            transponder = a.name ?? transponder
            if a.uplinkHz > 0 { uplinkHz = a.uplinkHz }
            if a.downlinkHz > 0 { downlinkHz = a.downlinkHz }
            uplinkMode = a.uplinkMode ?? uplinkMode
            downlinkMode = a.downlinkMode ?? downlinkMode
            if a.liveUplinkHz > 0 { liveUplinkHz = a.liveUplinkHz }
            if a.liveDownlinkHz > 0 { liveDownlinkHz = a.liveDownlinkHz }
        }

        if let station, let az = t.azimuth, let el = t.elevation, let range = t.rangeKm,
           let point = SatGeometry.subpoint(stationLatitude: station.latitude, stationLongitude: station.longitude,
                                            azimuth: az, elevation: el, rangeKm: range) {
            subpoint = point
            // From the altitude: the controller's own footprint is a diameter.
            footprintRadiusKm = SatGeometry.footprintRadiusKm(altitudeKm: point.altitudeKm)
        }
    }

    /// Leaves the satellite and the contacts, and drops everything that was live.
    mutating func deactivate() {
        isActive = false
        phase = .idle
        (passBegan, maxElevation, track, subpoint, footprintRadiusKm) = (nil, nil, nil, nil, nil)
        (liveUplinkHz, liveDownlinkHz) = (nil, nil)
        problems = [:]
    }
}

/// The rest of the logger, as the satellite controller needs it.
struct SatLogbook: Sendable {
    /// Stores a contact.
    var log: @Sendable (Qso) async throws -> Void
    var parseAdif: @Sendable (String) -> [Qso]
    /// The entity a call belongs to.
    var entity: @Sendable (String) -> (country: String?, continent: String?)
    /// Where this station is.
    var position: @Sendable () -> (latitude: Double, longitude: Double)?
}

extension SatLogbook {
    /// Logs into the operator's log. The controller's datagrams could come from anyone on the LAN,
    /// so its contacts arrive with every QSL and upload claim dropped, as other programs' do, and
    /// none is uploaded as it is logged.
    static func unconfirmed(into book: LogBook, entity: @escaping AdifEntityLookup,
                            place: @escaping @Sendable (String) -> (country: String?, continent: String?),
                            position: @escaping @Sendable () -> (latitude: Double, longitude: Double)?) -> SatLogbook {
        var quiet = book
        quiet.uploads = nil
        return SatLogbook(
            log: { [quiet] in _ = try await quiet.logIfNew($0) },
            parseAdif: { text in
                var issues: [AdifFieldIssue] = []
                return AdifParser(text).compactMap {
                    guard var q = try? AdifMapper.qso(from: $0, entity: entity, issues: &issues) else { return nil }
                    AdifImporter.forgetQsl(&q)
                    return q
                }
            },
            entity: place, position: position)
    }
}

/// The CSN S.A.T. satellite controller. While active it listens for the controller's broadcasts and
/// logs the contacts it reports, and only those that come from the controller's own address; while not, it holds no ports, so other programs may use them.
actor SatController {
    struct Timing: Sendable {
        var track = Duration.seconds(2)
        var watch = Duration.seconds(10)
        /// Before a port that could not be opened is tried again.
        var reopen = Duration.seconds(5)
    }

    nonisolated let changes = Broadcaster<SatState>()
    private(set) var state = SatState() {
        didSet { if state != oldValue { changes.send(state) } }
    }

    private let http: any HttpTransport
    private let logbook: SatLogbook
    private let timing: Timing
    private let now: @Sendable () -> Date
    private var settings = LoggerSettings.Sat()
    private var task: Task<Void, Never>?
    /// Set when the coming pass switched it on, so that only then its end switches it off.
    private var isAutomatic = false
    /// Set when the operator switched it off: it stays off until that pass is over.
    private var isHeldOff = false
    private var logged: [String: Date] = [:]

    init(http: any HttpTransport, logbook: SatLogbook, timing: Timing = .init(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.http = http
        self.logbook = logbook
        self.timing = timing
        self.now = now
    }

    func apply(_ settings: LoggerSettings.Sat) {
        guard settings != self.settings else { return }
        self.settings = settings
        if !settings.enabled { state.deactivate() }
        restart()
    }

    /// The operator's switch.
    func set(active: Bool) {
        guard settings.enabled || !active else { return }
        isAutomatic = false
        isHeldOff = !active
        if active { state.isActive = true } else { state.deactivate() }
        restart()
    }

    func disconnect() async {
        settings.enabled = false
        state.deactivate()
        restart()
        await task?.value
    }

    private func restart() {
        let old = task
        old?.cancel()
        task = Task {
            await old?.value
            while !Task.isCancelled, settings.enabled {
                if state.isActive { await follow() } else { await watch() }
            }
        }
    }

    // MARK: Following

    private func follow() async {
        let host = trackPage?.host()
        // Anyone on the network can send to these ports, so without knowing the controller nothing
        // is taken from them.
        state.problems["address"] = host == nil
            ? "The controller's address is not set, so no contacts are logged from the network. Enter it in the logger's settings." : nil
        await withTaskGroup(of: Void.self) { group in
            if let host {
                group.addTask { await self.listen(self.settings.udpPort, "broadcasts", from: host) { await self.take($0) } }
                group.addTask { await self.listen(self.settings.adifPort, "contacts", from: host) { await self.takeAdif($0) } }
            }
            group.addTask { await self.pollTrack() }
            // The poll ends when the pass does, or on cancelling; the listeners only on cancelling.
            await group.next()
            group.cancelAll()
        }
    }

    private func listen(_ port: Int, _ what: String, from host: String, _ take: @Sendable (String) async -> Void) async {
        var controller = SenderFilter(host: host)
        while !Task.isCancelled {
            do {
                let listener = try await UdpListener.start(port: port)
                defer { listener.stop() }
                state.problems[what] = nil
                for await packet in listener.datagrams where await controller.accepts(packet.from) {
                    await take(String(decoding: packet.data, as: UTF8.self))
                }
            } catch {
                state.problems[what] = "UDP port \(port): \(error.localizedDescription)"
            }
            try? await Task.sleep(for: timing.reopen)
        }
    }

    private func pollTrack() async {
        while !Task.isCancelled {
            // Judged only on an answer: hearing nothing does not mean the pass is over.
            if let track = await fetchTrack(), !Task.isCancelled {
                if isAutomatic, settings.autoActivate, !track.isPassInPlay(lead: settings.autoActivateLeadSeconds) {
                    isAutomatic = false
                    state.deactivate()
                    return
                }
                state.take(track, at: now(), station: logbook.position())
            }
            try? await Task.sleep(for: timing.track)
        }
    }

    /// Off, with automatic start on: looks for a pass now and then, over HTTP only.
    private func watch() async {
        if settings.autoActivate, let track = await fetchTrack(), !Task.isCancelled {
            let inPlay = track.isPassInPlay(lead: settings.autoActivateLeadSeconds)
            if !inPlay {
                isHeldOff = false
            } else if !isHeldOff {
                isAutomatic = true
                state.isActive = true
                return
            }
        }
        try? await Task.sleep(for: timing.watch)
    }

    /// Nil without a usable address in the settings.
    private var trackPage: URL? { settings.controllerIp.nonBlank.flatMap { URL(string: "http://\($0)/track") } }

    private func fetchTrack() async -> SatTrack? {
        guard let url = trackPage else { return nil }
        let answer = try? await http.send(URLRequest(url: url, timeoutInterval: 3))
        guard let answer, answer.isSuccess else { return nil }
        return SatTrack(answer.body)
    }

    // MARK: Contacts

    func take(_ text: String) async {
        guard let message = SatMessage(text) else { return }
        let time = now()
        guard case .qso(let q) = message else { return state.take(message, at: time) }
        await log(callsign: q.callsign, satellite: q.satellite) {
            state.take(message, at: time)
            let (country, continent) = logbook.entity(q.callsign)
            return q.logged(at: time, country: country, continent: continent)
        }
    }

    func takeAdif(_ text: String) async {
        for var q in logbook.parseAdif(text) where !q.callsign.trimmed.isEmpty {
            let satellite = q.adifExtra["SAT_NAME"] ?? ""
            await log(callsign: q.callsign, satellite: satellite) {
                if q.adifExtra["PROP_MODE"] == nil { q.adifExtra["PROP_MODE"] = "SAT" }
                let time = now()
                state.lastHeard = time
                state.contacts.append(.init(satellite: satellite, callsign: q.callsign, grid: q.displayGrid ?? "", mode: q.mode))
                state.note("Contact with \(q.callsign)", at: time)
                return q
            }
        }
    }

    /// The controller reports one contact both ways, so the same call on the same satellite within
    /// a minute is logged once.
    private func log(callsign: String, satellite: String, _ make: () -> Qso) async {
        let time = now(), key = "\(callsign.uppercased())|\(satellite)"
        logged = logged.filter { time.timeIntervalSince($0.value) < 60 }
        guard logged[key] == nil else { return }
        logged[key] = time
        let qso = make()
        do {
            try await logbook.log(qso)
            state.problems["log"] = nil
        } catch {
            logged[key] = nil
            state.problems["log"] = "\(callsign) was not logged: \(error.localizedDescription)"
        }
    }
}
