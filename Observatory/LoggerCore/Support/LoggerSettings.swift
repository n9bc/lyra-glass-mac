import Foundation

/// Everything the operator sets for the logger. Passwords and keys are not here: see
/// `LoggerSecret`.
///
/// Reading is forgiving: a key that is missing or damaged takes its default, so an older or
/// hand-edited file still opens. Inside a list (a rotator preset, an alert rule) that does not hold,
/// so a field added to one of those types later must be optional.
struct LoggerSettings: Codable, Equatable, Sendable {
    var station = Station()
    var entry = Entry()
    var lookup = Lookup()
    var adif = Adif()
    var spots = Spots()
    var hotList = HotList()
    var wsjtx = Wsjtx()
    var decodeAlerts = DecodeAlerts()
    var qrz = Qrz()
    var lotw = Lotw()
    var eqsl = Eqsl()
    var clubLog = ClubLog()
    var hrdLog = HrdLog()
    var confirmationSync = ConfirmationSync()
    var contest = Contest()
    var backup = Backup()
    var rotator = Rotator()
    var antennaGenius = Device(port: 9007)
    var tunerGenius = Device(port: 9010)
    var powerGenius = Device(port: 9008)
    var sat = Sat()
    var ai = Ai()
    var rbn = Rbn()
    var dxCoach = DxCoach()
    var voice = Voice()
    var awards = Awards()
    var knownCalls = KnownCalls()

    /// Your station. Lyra's own station settings fill the call and grid when these are blank.
    struct Station: Codable, Equatable, Sendable {
        var callsign = ""
        var operatorName = ""
        var grid = ""
        /// 1 Europe and Africa, 2 the Americas, 3 Asia and the Pacific.
        var ituRegion = 2
        var latitude: Double?
        var longitude: Double?
        var city = ""
        var country = ""
        /// Distances in miles rather than kilometres.
        var useMiles = true
    }
    /// What Log Entry remembers between contacts and launches.
    struct Entry: Codable, Equatable, Sendable {
        /// "general", "pota" or "sat".
        var kind = "general"
        var activatingPark = ""
        /// Fill the received report from the S-meter.
        var autoReport = true
        /// Log History follows the call being entered.
        var filterHistory = true
        /// What to log while the radio is in a digital mode.
        var digitalMode = "DATA"
    }
    struct Lookup: Codable, Equatable, Sendable {
        var qrzEnabled = false
        var qrzUsername = ""
        var hamqthEnabled = false
        var hamqthUsername = ""
    }
    struct Adif: Codable, Equatable, Sendable {
        var monitorEnabled = false
        var monitorFile1 = ""
        var monitorFile2 = ""
        var udpEnabled = false
        var udpPort = 52001
        /// Off takes contacts only from programs on this Mac. A datagram proves nothing about its sender.
        var udpFromNetwork = false
    }
    struct Spots: Codable, Equatable, Sendable {
        var statusEnabled = true
        var showNewDxcc = true
        var showNewBand = true
        var showWorked = true
        var dimWorked = true
        var potaFollowBand = false
        var potaFollowMode = false
        /// What takes an entity, zone or grid off the needed list: "worked", or a confirmation rule
        /// ("any", "awardRules"), when a contact counts only once it is confirmed.
        var needUntil = "worked"
    }
    struct HotList: Codable, Equatable, Sendable {
        var enabled = false
        var speak = false
        var callsigns: [String] = []
        /// DXCC entities, by name: any station from one of them is hot.
        var entities: [String] = []
        var cooldownMinutes = 15
    }
    struct Wsjtx: Codable, Equatable, Sendable {
        var source1 = Source()
        var source2 = Source(port: 2333)
        struct Source: Codable, Equatable, Sendable {
            var enabled = false
            var port = 2237
            /// Blank for ordinary unicast; a 224–239 address joins that multicast group.
            var multicastGroup = ""
            var autoLog = true
            /// Colour the program's own decode list by worked status.
            var highlight = false
            /// Take contacts and decodes from other computers too. The protocol has no password, so
            /// off means only programs on this Mac, and for a group only the loopback interface.
            var allowOtherComputers = false
            init(port: Int = 2237) { self.port = port }
        }
    }
    struct DecodeAlerts: Codable, Equatable, Sendable {
        var enabled = false
        var rules: [Rule] = []
        struct Rule: Codable, Equatable, Sendable, Identifiable {
            var id = UUID().uuidString
            var enabled = true
            var name = ""
            var newDxcc = false
            var newBand = false
            var newZone = false
            var newGrid = false
            // Each list that is not empty must match the decode.
            var continents: [String] = []
            var dxccEntities: [String] = []
            var callAreas: [Int] = []
            var prefixes: [String] = []
            var gridFields: [String] = []
            var bands: [String] = []
            var modes: [String] = []
            var sound = true
            var voice = false
            var popup = true
            var cooldownMinutes = 10
        }
    }
    struct Qrz: Codable, Equatable, Sendable {
        var autoUpload = false
    }
    struct Lotw: Codable, Equatable, Sendable {
        var enabled = false
        var tqslPath = "/Applications/TrustedQSL/tqsl.app/Contents/MacOS/tqsl"
        var stationLocation = ""
        var username = ""
        var lastUploadAt: Date?
        var lastConfirmationSync: Date?
    }
    struct Eqsl: Codable, Equatable, Sendable {
        var enabled = false
        var username = ""
        var qthNickname = ""
        var lastConfirmationSync: Date?
    }
    struct ClubLog: Codable, Equatable, Sendable {
        var enabled = false
        /// Blank uses the station call.
        var callsign = ""
    }
    struct HrdLog: Codable, Equatable, Sendable {
        var enabled = false
        var callsign = ""
    }
    struct ConfirmationSync: Codable, Equatable, Sendable {
        var auto = false
        var intervalHours = 6
        var onStartup = true
        var lotw = true
        var eqsl = true
        var qrz = true
    }
    struct Contest: Codable, Equatable, Sendable {
        var n1mmUdpEnabled = false
        var n1mmUdpHost = "127.0.0.1"
        var n1mmUdpPort = 12060
        var onlineScoreEnabled = false
        var onlineScoreUrl = "https://contestonlinescore.com/post/"
        var hiddenContestIds: [String] = []
    }
    struct Backup: Codable, Equatable, Sendable {
        var enabled = false
        /// "daily", "weekly" or "onExit".
        var interval = "daily"
        var retention = 10
        /// The first backup folder; blank keeps backups beside the log.
        var destination = ""
        /// More folders each backup is also written to, such as a USB drive. A file from before
        /// these existed has only `destination`, which stays the first folder.
        var extraDestinations: [String] = []
        var liveMirror = ""
    }
    struct Rotator: Codable, Equatable, Sendable {
        var enabled = false
        /// "rotctld" or "arco_tcp" (GS-232A over TCP).
        var `protocol` = "rotctld"
        var host = "127.0.0.1"
        var port = 4533
        var pollingMs = 500
        var presets = [Preset(name: "N", azimuth: 0), Preset(name: "E", azimuth: 90),
                       Preset(name: "S", azimuth: 180), Preset(name: "W", azimuth: 270)]
        struct Preset: Codable, Equatable, Sendable {
            var name: String
            var azimuth: Int
        }
    }
    struct Device: Codable, Equatable, Sendable {
        var enabled = false
        /// Blank finds the device on the local network.
        var host = ""
        var port: Int
    }
    struct Sat: Codable, Equatable, Sendable {
        var enabled = false
        var controllerIp = ""
        var udpPort = 9932
        var adifPort = 1100
        var autoActivate = false
        var autoActivateLeadSeconds = 90
    }
    struct Ai: Codable, Equatable, Sendable {
        /// "anthropic" speaks Claude's own API; every other provider the OpenAI chat format.
        var provider = "anthropic"
        var model = ""
        var baseUrl = ""
        var autoTalkPoints = true
        var includeQrzProfile = true
        var includeQsoHistory = true
        var includeSpotComments = false
        /// The operator has read what the AI helper sends to the provider. Nothing is sent before.
        var disclosureAccepted = false
    }
    struct Rbn: Codable, Equatable, Sendable {
        var enabled = false
        var host = "telnet.reversebeacon.net"
        var port = 7000
        /// Bands watched for an opening.
        var bands = ["6m", "2m", "70cm"]
        var distance = 500.0
        var distanceInMiles = true
        var cooldownMinutes = 15
        var voice = true
        /// "Who hears me" also asks PSK Reporter (digital modes), once every five minutes.
        var pskReporter = false
    }
    struct DxCoach: Codable, Equatable, Sendable {
        var hideUnlikely = false
        var voice = false
        var showDxcc = true
        var showWaz = true
        var showLowBand = true
        var showHf = true
        var show6m = true
        var showVhf = true
        var showUhf = true
    }
    struct Awards: Codable, Equatable, Sendable {
        /// "awardRules" counts LoTW and cards, "any" also eQSL and QRZ.
        var confirmations = "awardRules"
    }
    /// The Super Check Partial list.
    struct KnownCalls: Codable, Equatable, Sendable {
        /// Look for a new list about once a month.
        var updates = true
    }
    struct Voice: Codable, Equatable, Sendable {
        /// Blank uses the system voice.
        var identifier = ""
        var rate = 0.95
        var volume = 0.8
    }
}

/// The settings on disk, and a stream of each change.
final class LoggerSettingsStore: Sendable {
    let changes = Broadcaster<LoggerSettings>()
    private let url: URL?
    private let value: Locked<LoggerSettings>
    /// Set when the file could not be read and the defaults are in use. The unreadable file is
    /// kept beside the new one.
    let loadProblem: String?

    /// Pass nil to keep the settings in memory only.
    init(url: URL?) {
        self.url = url
        var problem: String?
        var settings = LoggerSettings()
        if let url, let data = try? Data(contentsOf: url) {
            do {
                settings = try Self.decode(data)
            } catch {
                problem = "settings.json could not be read, so the defaults are in use: \(error.localizedDescription)"
                try? data.write(to: url.deletingPathExtension().appendingPathExtension("unreadable.json"))
            }
        }
        value = Locked(settings)
        loadProblem = problem
    }

    var current: LoggerSettings { value.withLock { $0 } }

    /// Changes the settings, saves them, then tells the subscribers. On an error the settings in
    /// use stay as they were.
    func update(_ change: (inout LoggerSettings) -> Void) throws {
        let new: LoggerSettings? = try value.withLock { stored in
            var next = stored
            change(&next)
            guard next != stored else { return nil }
            if let url {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.encode(next).write(to: url, options: .atomic)
            }
            stored = next
            return next
        }
        if let new { changes.send(new) }
    }

    static func encode(_ s: LoggerSettings) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(s)
    }

    /// Lays the file over the defaults, key by key. A value of the wrong kind keeps its default.
    static func decode(_ data: Data) throws -> LoggerSettings {
        guard let file = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var merged = try JSONSerialization.jsonObject(with: encode(LoggerSettings())) as? [String: Any] ?? [:]
        for (key, fileValue) in file {
            guard let known = merged[key] else { continue }
            var attempt = merged
            attempt[key] = overlay(fileValue, on: known)
            if decodes(attempt, with: decoder) {
                merged = attempt
            } else if let group = fileValue as? [String: Any], var base = known as? [String: Any] {
                // One bad value must not take its whole group down with it.
                for (k, v) in group {
                    var one = base
                    one[k] = base[k].map { overlay(v, on: $0) } ?? v
                    var attempt = merged
                    attempt[key] = one
                    if decodes(attempt, with: decoder) { base = one }
                }
                merged[key] = base
            }
        }
        return try decoder.decode(LoggerSettings.self, from: JSONSerialization.data(withJSONObject: merged))
    }

    private static func decodes(_ object: [String: Any], with decoder: JSONDecoder) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return (try? decoder.decode(LoggerSettings.self, from: data)) != nil
    }

    private static func overlay(_ new: Any, on old: Any) -> Any {
        guard let new = new as? [String: Any], let old = old as? [String: Any] else { return new }
        return old.merging(new) { overlay($1, on: $0) }
    }
}
