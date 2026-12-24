import AppKit
import Foundation
import Observation

/// The logger inside Lyra: owns its services and hands them to the panels. One per app.
@MainActor
final class LoggerApp {
    /// The services, or why the log could not be opened. The panels then say so instead of
    /// taking contacts that would not be saved.
    let services: Result<LoggerServices, any Error>

    /// Pass nil for `paths` to keep everything in memory.
    /// `lyraStation` is the call and grid in Lyra's own settings; a change goes to
    /// `LoggerServices.operatorStation`. `spotBoard` is Lyra's own spot list, which the logger marks.
    init(radio: any RadioLink, paths: LoggerPaths?, secrets: any SecretStore, http: any HttpTransport,
         spotBoard: (any SpotBoard)? = nil,
         lyraStation: StationIdentity = StationIdentity()) {
        services = Result {
            if let paths { try LogLock.take(paths.root) }
            return try LoggerServices(radio: radio, paths: paths, secrets: secrets, http: http, spotBoard: spotBoard, lyraStation: lyraStation)
        }
    }

    /// In memory, for tests and sample data.
    convenience init(radio: any RadioLink) {
        self.init(radio: radio, paths: nil, secrets: MemorySecretStore(), http: FakeHttpTransport(status: 503, ""))
    }
}

/// Everything the logger's panels use, made once and wired together here.
@Observable @MainActor
final class LoggerServices {
    let radio: any RadioLink
    let settings: LoggerSettingsStore
    /// The operator's call and place, from the logger's settings or else Lyra's.
    let operatorStation: OperatorStation
    let secrets: any SecretStore
    let http: any HttpTransport
    let store: QsoStore
    let book: LogBook
    let reference: ReferenceData
    let callbook: Callbook
    let logEntry: LogEntryModel
    let settingsModel: LoggerSettingsModel
    let adif: AdifModel
    let history: LogHistoryModel
    let wsjtx: WsjtxModel
    let announcer: SystemAnnouncer
    let worked: WorkedLog
    let hotList: HotListModel
    let spots: SpotsModel
    let dxInfo: DxInfoModel
    let awardBook: AwardBook
    let awards: AwardsModel
    let statistics: StatisticsModel
    let gridTracker: GridTrackerModel
    let profile: ProfileModel
    let worldMap: WorldMapModel
    /// The maps' photo, close up.
    let earth: EarthTileStore
    let contest: ContestService
    let contestEntry: ContestEntryModel
    let knownCalls: KnownCallsModel
    let devices: DevicesModel
    let backups: BackupService?
    let qslCenter: QslCenter
    let qsl: QslPanelModel
    let rbn: RbnFeed
    let rbnSpots: RbnSpots
    let heardMe: HeardMeModel
    let openings: OpeningsModel
    let coach: DxCoachModel
    let ai: AiHelperModel
    let logCare: LogCareModel?
    /// The log set aside at this launch because it would not open, if it was.
    let rescuedLog: DamagedLog?
    /// Opens a logger window by its tool name; the console sets it.
    @ObservationIgnored var openPanel: @MainActor (String) -> Void = { _ in }

    @ObservationIgnored private var watchers: [Task<Void, Never>] = []

    init(radio: any RadioLink, paths: LoggerPaths?, secrets: any SecretStore, http: any HttpTransport,
         spotBoard: (any SpotBoard)?, lyraStation: StationIdentity) throws {
        self.radio = radio
        self.secrets = secrets
        self.http = http
        settings = LoggerSettingsStore(url: paths?.settings)
        operatorStation = OperatorStation(settings: settings, lyra: lyraStation)
        // A damaged log is set aside and an empty one opened; Log Care then offers the way back.
        if let paths {
            (store, rescuedLog) = try LogOpening.open(paths.log)
        } else {
            (store, rescuedLog) = (try QsoStore(path: ":memory:"), nil)
        }
        let station = operatorStation
        let stationCall: @Sendable () -> String? = { station.current.callsign.nonBlank }
        qslCenter = QslCenter(
            store: store,
            account: QslAccount(settingsStore: settings, secrets: secrets, http: http,
                                stationCall: { station.current.callsign }),
            clubLogBlockFile: paths.map { ClubLogBlockFile(url: $0.root.appending(path: "clublog-stop.json")) },
            lotwUploads: (paths?.root ?? FileManager.default.temporaryDirectory).appending(path: "LoTW", directoryHint: .isDirectory))
        book = LogBook(store: store, uploads: qslCenter)
        qsl = QslPanelModel(center: qslCenter)
        reference = try ReferenceData.load(from: ReferenceData.bundledFolder, userFolder: paths?.reference)
        callbook = Callbook(settings: settings, secrets: secrets, http: http, reference: reference)
        logEntry = LogEntryModel(book: book, radio: radio, settings: settings, lookup: callbook)
        settingsModel = LoggerSettingsModel(store: settings, secrets: secrets)
        history = LogHistoryModel(book: book, settings: settings)
        announcer = SystemAnnouncer(settings: settings)
        let cty: @Sendable () -> CtyDatabase = { [reference] in reference.cty }
        let settings = settings
        worked = WorkedLog(store: store, cty: cty, settings: settings, station: station)
        hotList = HotListModel(settings: settings, cty: cty, announcer: announcer)
        let feeds = DxFeeds(http: http, now: { Date() })
        spots = SpotsModel(board: spotBoard, radio: radio, worked: worked, hotList: hotList, settings: settings, cty: cty, feeds: feeds)
        dxInfo = DxInfoModel(feeds: feeds)
        wsjtx = WsjtxModel(settings: settings, book: book, reference: reference, lookup: callbook, worked: worked, announcer: announcer)
        awardBook = AwardBook(store: store, reference: reference, station: station)
        awards = AwardsModel(book: awardBook, settings: settings)
        statistics = StatisticsModel(book: awardBook, awards: awards)
        gridTracker = GridTrackerModel(book: awardBook, awards: awards, radio: radio, decodes: { [wsjtx] in wsjtx.decodes })
        profile = ProfileModel(biography: { [callbook] in await callbook.biography($0) })
        earth = EarthTileStore(http: http, folder: paths?.earth)
        rbn = RbnFeed(settings: settings, station: station)
        rbnSpots = RbnSpots(feed: rbn)
        worldMap = WorldMapModel(http: http, settings: settings, rbnSpots: rbnSpots)
        contest = ContestService(book: book, settings: settings, reference: reference, http: http,
                                 folder: paths?.root.appending(path: "Contests", directoryHint: .isDirectory),
                                 station: { .init(callsign: station.current.callsign, grid: station.current.grid) })
        contestEntry = ContestEntryModel(service: contest, radio: radio)
        knownCalls = KnownCallsModel(reference: reference, http: http, settings: settings)
        devices = DevicesModel(settings: settings, satellite: SatController(http: http, logbook: Self.satLogbook(book, reference, grid: { station.current.grid })))
        if let paths {
            let backups = BackupService(store: store, settings: settings, paths: paths,
                                        stationCallsign: stationCall)
            let mirror = LiveMirror(store: store, config: { [settings] in
                LiveMirror.Config(folder: settings.current.backup.liveMirror, stationCallsign: stationCall())
            })
            let health = LogbookHealth(store: store, backup: { _ = try await backups.safetyCopy(.beforeRepair) },
                                       countryName: { [reference] in reference.cty.lookup($0)?.name })
            (self.backups, logCare) = (backups, LogCareModel(health: health, backups: backups, mirror: mirror))
            watchers.append(Task { await backups.runSchedule() })
            watchers.append(Task { await mirror.run() })
        } else {
            (backups, logCare) = (nil, nil)
        }
        heardMe = HeardMeModel(feed: rbn, lookup: callbook, psk: PskReporterClient(http: http, settings: settings))
        openings = OpeningsModel(feed: rbn, settings: settings, lookup: callbook)
        coach = DxCoachModel(settings: settings, heardMe: heardMe)
        coach.follow(spots, worked: worked, cty: cty)
        coach.radio = { [radio] in radio.reading }
        ai = AiHelperModel(settings: settings, secrets: secrets, http: http,
                           past: { [awardBook] in try? await awardBook.past(with: $0) }, lookup: callbook,
                           biography: { [callbook] in await callbook.biography(of: $0) })
        adif = AdifModel(importer: AdifImporter(store: store, entity: reference.cty.adifEntity, backupFolder: paths?.backups),
                         settings: settings, feedState: paths?.adifMonitor)
        adif.stationCallsign = stationCall
        adif.feeds.start()
        history.myCall = stationCall
        history.nextAttempt = { QslRetryPolicy.nextAttempt($0) }
        history.onPick = { [weak logEntry] in logEntry?.type(call: $0) }
        wsjtx.onPick = { [weak logEntry] in logEntry?.take($0) }
        wsjtx.start()
        spots.onPick = { [weak logEntry] in logEntry?.take($0) }
        spots.contestDupe = { [weak contestEntry] in contestEntry?.isDupe($0, band: $1, spotted: $2) }
        spots.contestState = { [weak contestEntry] in contestEntry.map { .init(session: $0.service.checkingSession, isIdle: $0.service.isIdle, mode: $0.mode.mode) } }
        spots.callbookPlace = { [callbook] in callbook.known($0) }
        spots.follow(rbnSpots)
        rbnSpots.band = { [radio] in radio.reading.band }
        worked.start()
        spots.start()
        rbnSpots.start()
        devices.start()
        let home: @MainActor () -> StationIdentity = { station.current }
        let myCall: @MainActor () -> String = { station.current.callsign }
        (heardMe.home, heardMe.myCall, openings.home, coach.home, ai.myCall) = (home, myCall, home, home, myCall)
        openings.speak = { [announcer] in announcer.say($0) }
        coach.speak = { [announcer] in announcer.say($0) }
        ai.spotComments = { [weak spots] in spots?.comments(for: $0) ?? [] }
        heardMe.start()
        openings.start()
        Task { [rbn] in await rbn.start() }
        Task { [contest] in await contest.load() }
        logEntry.home = home
        settingsModel.secretChanged = { [callbook, qsl, ai] secret in
            Task { await callbook.forget() }
            qsl.secretChanged(secret)
            ai.checkKey()
        }
        Task { [qslCenter] in await qslCenter.startTimers() }
        followLog()
        knownCalls.onChange = { [weak self] in
            Task {
                await self?.refreshSuggestions()
                await self?.contestEntry.refreshSuggestions()
            }
        }
        // Without a folder to keep the list in, as in tests, the site is asked only by hand.
        if paths != nil { watchers.append(Task { [knownCalls] in await knownCalls.runSchedule() }) }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [backups] _ in
            Self.backUpOnQuit(backups)
        }
    }

    /// Quitting cannot wait for a task, so this one holds the main thread, for 20 s at most.
    nonisolated private static func backUpOnQuit(_ backups: BackupService?) {
        guard let backups else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached { _ = await backups.runOnExit(); done.signal() }
        _ = done.wait(timeout: .now() + 20)
    }

    /// What the satellite controller logs into, and where this station is for its pass times.
    private static func satLogbook(_ book: LogBook, _ reference: ReferenceData, grid: @escaping @Sendable () -> String) -> SatLogbook {
        .unconfirmed(
            into: book, entity: reference.cty.adifEntity,
            place: { call in reference.cty.lookup(call).map { ($0.name, $0.continent) } ?? (nil, nil) },
            position: { Maidenhead.center(of: grid()).map { ($0.latitude, $0.longitude) } })
    }

    /// The operator's call and place, from the logger's settings or else Lyra's.
    var station: StationIdentity { operatorStation.current }

    /// Signs in with the stored login. Nil when it worked.
    func testLogin(_ secret: LoggerSecret) async -> String? {
        let lookup = settings.current.lookup
        await callbook.forget()
        do {
            let password = try secrets.fetch(secret) ?? ""
            switch secret {
            case .qrzPassword: try await callbook.qrz.login(lookup.qrzUsername, password)
            case .hamqthPassword: try await callbook.hamqth.login(lookup.hamqthUsername, password)
            default: return "This login has no test"
            }
            return nil
        } catch { return error.localizedDescription }
    }

    /// Keeps the call suggestions in step with the log.
    private func followLog() {
        let changes = store.changes.stream()
        watchers.append(Task { [weak self] in
            await self?.refreshSuggestions()
            for await change in changes {
                if case .updated = change { continue }
                await self?.refreshSuggestions()
            }
        })
    }

    private func refreshSuggestions() async {
        let worked = (try? await store.distinctCallsigns()) ?? []
        logEntry.suggester = await Task.detached { [reference] in CallSuggester(worked: worked, known: reference.masterCalls) }.value
    }
}
