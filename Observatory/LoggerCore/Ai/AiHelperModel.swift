import Foundation
import Observation

/// Talk points and questions about the station in Log Entry, answered by the operator's chosen AI
/// provider. Nothing leaves the Mac until the operator has read what is sent and then presses a
/// button, or has switched on automatic talk points.
@Observable @MainActor
final class AiHelperModel {
    struct Turn: Identifiable, Equatable {
        let id = UUID()
        var role: AiMessage.Role
        var text: String
    }

    private(set) var callsign = ""
    private(set) var band: String?
    private(set) var mode: String?
    /// When the station was last worked, from the log; nil until it is read, or without a full call.
    private(set) var lastTime: LastTime?
    private(set) var talkPoints: [String] = []
    /// What was sent with the last request, shown beside the answer.
    private(set) var brief: AiStationBrief?
    private(set) var chat: [Turn] = []
    /// The question being typed. It is emptied only once answered, so a failed one can be sent again.
    var question = ""
    private(set) var isWorking = false
    private(set) var problem: String?
    private(set) var ai: LoggerSettings.Ai

    private let settings: LoggerSettingsStore
    private let secrets: any SecretStore
    private let http: any HttpTransport
    private let past: @Sendable (String) async -> PastContacts?
    private let lookup: any CallsignLookup
    private let biography: @Sendable (CallsignInfo) async -> StationBiography
    /// How long a call must stay as it is before talk points are asked for by themselves.
    private let pause: Duration
    private let now: () -> Date
    @ObservationIgnored var myCall: @MainActor () -> String = { "" }
    /// The comments on the radio's spots of a call; read only when the setting allows it.
    @ObservationIgnored var spotComments: @MainActor (String) -> [String] = { _ in [] }
    /// Counts calls followed, so an answer about a station no longer in Log Entry is dropped.
    @ObservationIgnored private var generation = 0
    /// The request being answered. A new call stops it: a model on this Mac would work through the
    /// old ones first.
    @ObservationIgnored private var request: Task<String, any Error>?
    /// The log's contacts with the call, and whether the call is taken to be typed to its end.
    @ObservationIgnored private var found: PastContacts?
    @ObservationIgnored private var isWhole = false
    @ObservationIgnored private var settledGeneration = -1
    /// The chat was made with the operator's private notes, so it stays on this Mac as they do.
    @ObservationIgnored private var chatIsPrivate = false
    @ObservationIgnored private var follow: Task<Void, Never>?

    init(settings: LoggerSettingsStore, secrets: any SecretStore, http: any HttpTransport,
         past: @escaping @Sendable (String) async -> PastContacts?, lookup: any CallsignLookup, biography: @escaping @Sendable (CallsignInfo) async -> StationBiography, pause: Duration = .seconds(1),
         now: @escaping () -> Date = { Date() }) {
        self.settings = settings
        self.secrets = secrets
        self.http = http
        self.past = past
        self.now = now
        self.lookup = lookup
        self.biography = biography
        self.pause = pause
        ai = settings.current.ai
        let changes = settings.changes.stream()
        follow = Task { [weak self] in
            for await s in changes { self?.ai = s.ai }
        }
    }

    deinit {
        follow?.cancel()
        request?.cancel()
    }

    var config: AiConfig { AiConfig(ai, secrets: secrets) }
    /// Whether the provider's key is stored, as last checked. Views read this rather than the
    /// Keychain on every redraw.
    private(set) var keyStored = false

    func checkKey() { keyStored = secrets.read(provider.secret) != nil }

    /// Why nothing can be asked yet; nil when ready.
    var notReady: String? {
        if provider.needsKey && !keyStored { return "AI API key not configured. Add it in \(SettingsCatalog.log("ai", was: "AI"))." }
        if ai.model.trimmed.isEmpty { return "No AI model chosen. Choose one in \(SettingsCatalog.log("ai", was: "AI"))." }
        return nil
    }
    var provider: AiProvider { AiProvider(setting: ai.provider) }

    /// What a request sends, in plain words, for the panel to show before the first use.
    var disclosure: String {
        var parts = ["your callsign", "the callsign you are working", "the band and mode"]
        if ai.includeQrzProfile { parts.append("their name, town and grid from the callbook, and their QRZ biography") }
        if ai.includeQsoHistory {
            parts.append("the dates, bands, modes and comments of up to 10 earlier contacts with them"
                + (destination.staysOnThisMac ? ", with your private notes on them" : ""))
        }
        if ai.includeSpotComments { parts.append("the spot comments other operators wrote about them") }
        let what = parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        let to = destination
        let keeps = to.staysOnThisMac
            ? "Nothing leaves this Mac" + (ai.includeQrzProfile ? ", except the callsign you are working, to look it up in your callbook." : ".")
            : "Their own terms decide what they keep."
        let when = ai.autoTalkPoints
            ? "Automatic talk points are on: once you have chosen Use AI, this happens by itself for each new call in Log Entry."
            : "Nothing is sent until you press a button."
        return "Each request sends \(what) to \(to.destination), together with any question you type. \(keeps) \(when)"
    }

    /// Where requests go, without reading the key.
    var destination: AiConfig { AiConfig(provider: provider, model: ai.model, key: nil, baseUrl: ai.baseUrl) }

    func acceptDisclosure() {
        try? settings.update { $0.ai.disclosureAccepted = true }
        ai = settings.current.ai
    }

    /// Call when Log Entry's call, band or mode changes.
    func follow(call: String, band: String?, mode: String?) {
        let call = call.trimmed.uppercased()
        self.band = band
        self.mode = mode
        guard call != callsign else { return }
        generation += 1
        request?.cancel()
        request = nil
        // What was typed about one station must not be sent about the next.
        if !callsign.isEmpty { question = "" }
        callsign = call
        (lastTime, found, isWhole) = (nil, nil, false)
        talkPoints = []
        chat = []
        chatIsPrivate = false
        brief = nil
        problem = nil
        isWorking = false
        guard call.count >= 3, CallsignHelper.baseCall(call) != CallsignHelper.baseCall(myCall()) else { return }
        // From the log alone, so it needs no AI and leaves nothing to agree to.
        Task { [weak self, past, generation, wait = min(pause, .milliseconds(300))] in
            try? await Task.sleep(for: wait)
            guard generation == self?.generation, let found = await past(call), let self, generation == self.generation else { return }
            self.found = found
            showLastTime()
        }
    }

    /// Follows Log Entry: each letter typed, and its callbook lookup.
    func follow(_ entry: LogEntryModel) {
        follow(call: entry.call, band: entry.band.nonBlank, mode: entry.mode.mode)
        if !entry.isLookingUp { settled(call: entry.call, isListed: entry.info?.isListed == true) }
    }

    /// Log Entry's lookup of the call is done. A call no callbook lists may be half typed ("W1AB" for
    /// W1ABC), so that one must stay as it is for longer.
    func settled(call: String, isListed: Bool) {
        guard call.trimmed.uppercased() == callsign, callsign.count >= 3, settledGeneration != generation,
              isListed || CallsignHelper.looksWhole(callsign) else { return }
        settledGeneration = generation
        Task { [weak self, generation, wait = isListed ? pause : pause * 3] in
            try? await Task.sleep(for: wait)
            guard let self, generation == self.generation else { return }
            isWhole = true
            showLastTime()
            guard ai.autoTalkPoints, ai.disclosureAccepted, brief == nil else { return }
            checkKey()
            if notReady == nil { await suggestTalkPoints() }
        }
    }

    /// "You haven't worked them" waits until the call is whole.
    private func showLastTime() {
        guard let found, isWhole || !found.contacts.isEmpty else { return }
        lastTime = LastTime(call: callsign, found, now: now())
    }

    private func reply(to messages: [AiMessage], from config: AiConfig) async throws -> String {
        let client = AiClient(http: http, config: config)
        let task = Task { try await client.complete(messages) }
        request = task
        return try await task.value
    }

    func suggestTalkPoints() async {
        guard let (b, config, ticket) = await begin() else { return }
        defer { if ticket == generation { isWorking = false } }
        do {
            let reply = try await reply(to: AiPrompt.talkPoints(b), from: config)
            guard ticket == generation else { return }
            talkPoints = AiPrompt.parseTalkPoints(reply)
        } catch {
            if ticket == generation { problem = error.localizedDescription }
        }
    }

    func ask(_ text: String) async {
        guard let q = text.nonBlank?.trimmed else { return }
        guard let (b, config, ticket) = await begin() else { return }
        defer { if ticket == generation { isWorking = false } }
        let history = chatIsPrivate && !config.staysOnThisMac ? [] : chat.map { AiMessage(role: $0.role, content: $0.text) }
        do {
            let reply = try await reply(to: AiPrompt.chat(b, question: q, history: history), from: config)
            guard ticket == generation else { return }
            chat += [Turn(role: .user, text: q), Turn(role: .assistant, text: reply)]
            if config.staysOnThisMac { chatIsPrivate = true }
            if question.trimmed == q { question = "" }
        } catch {
            if ticket == generation { problem = error.localizedDescription }
        }
    }

    // MARK: Setup, for the settings page. Each is a button press, which sends the key to the provider.

    private(set) var models: [AiModelInfo] = []
    private(set) var setupResult: (text: String, good: Bool)?
    private(set) var isCheckingSetup = false

    func loadModels() async {
        isCheckingSetup = true
        defer { isCheckingSetup = false }
        switch await AiClient(http: http, config: config).models() {
        case .success(let list):
            models = list
            setupResult = ("\(list.count) models", true)
        case .failure(let e):
            models = []
            setupResult = (e.message, false)
        }
    }

    func testSetup() async {
        isCheckingSetup = true
        defer { isCheckingSetup = false }
        let problem = await AiClient(http: http, config: config).test()
        setupResult = (problem ?? "The provider answered", problem == nil)
    }

    /// Call when the provider changes: its models and results no longer apply.
    func forgetSetup() {
        models = []
        setupResult = nil
    }

    static let maxSpotComments = 5, maxSpotCommentLength = 200

    /// Spot comments come off the network, so only a few short ones go with a request.
    static func capped(_ comments: [String]) -> [String] {
        comments.compactMap { $0.nonBlank?.trimmed }.prefix(maxSpotComments).map { String($0.prefix(maxSpotCommentLength)) }
    }

    /// Checks the request may be made and gathers what goes with it.
    private func begin() async -> (AiStationBrief, AiConfig, Int)? {
        guard !callsign.isEmpty, !isWorking else { return nil }
        guard ai.disclosureAccepted else {
            problem = "Read what is sent to the AI provider and choose Use AI first."
            return nil
        }
        checkKey()
        if let missing = notReady {
            problem = missing
            return nil
        }
        // The settings may change while the brief is gathered: what was gathered for this provider goes to no other.
        let ticket = generation, config = config
        isWorking = true
        problem = nil
        let b = await gather(withPrivateNotes: config.staysOnThisMac)
        guard ticket == generation else { return nil }
        brief = b
        return (b, config, ticket)
    }

    private func gather(withPrivateNotes: Bool) async -> AiStationBrief {
        var b = AiStationBrief(myCall: myCall(), theirCall: callsign, band: band, mode: mode)
        let (call, settings) = (callsign, ai)
        if settings.includeQsoHistory {
            let earlier = Array((await past(call))?.contacts.prefix(10) ?? [])
            b.notes = LastTime.notes(earlier, withPrivate: withPrivateNotes)
            b.contacts = earlier.map { q in
                // One among the notes is not sent twice.
                let isNote = b.notes.contains { $0.text == q.comment?.trimmed }
                return .init(date: UtcTime.isoDay(q.qsoDate), band: q.band, mode: q.mode, comment: isNote ? nil : q.comment)
            }
        }
        if settings.includeSpotComments { b.spotComments = Self.capped(spotComments(call)) }
        if settings.includeQrzProfile {
            // The callbook's record comes first: it says whether there is a biography to ask for.
            let i = await lookup.lookup(call)
            let bio = await biography(i ?? CallsignInfo(callsign: call))
            b.biographyNote = bio.note(for: call)
            if i != nil || bio.text != nil {
                let place = [i?.city, i?.state, i?.country].compactMap { $0?.nonBlank }.joined(separator: ", ")
                b.profile = .init(name: i?.name, location: place.nonBlank, grid: i?.grid, biography: bio.text)
            }
        }
        return b
    }
}
