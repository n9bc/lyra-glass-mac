import Foundation

/// One PSK Reporter report: a receiver that decoded the sender's signal.
struct PskReception: Equatable, Sendable {
    var receiver: String
    var receiverLocator: String
    var sender: String
    var senderLocator: String
    var frequencyHz: Int64
    var mode: String
    var snr: Int
    var time: Date
}

/// PSK Reporter's read-only query for who heard a call, apart from any network.
enum PskReporter {
    /// PSK Reporter asks clients to send the same query no more than once every five minutes.
    static let minimumInterval: TimeInterval = 5 * 60
    /// "Who hears me" shows at most 15 minutes, so no more is asked for.
    static let windowMinutes = 15
    /// An answer this big is not a list of reports.
    static let maxBytes = 2_000_000
    static let maxReports = 500

    /// The world's newest reports on every HF band: about a minute of them, some 35 kB compressed.
    /// Which of them are near the station is worked out here, so the request says nothing about it.
    static let everywhereUrl = URL(string: "https://retrieve.pskreporter.info/query?frange=1800000-29700000&flowStartSeconds=-900&rronly=1&noactive=1")!
    static let maxEverywhereReports = 5000

    static func clampWindow(_ minutes: Int) -> Int { min(max(minutes, 5), 60) }

    /// The reports of `callsign` as the sender over the last `minutes`. rronly and noactive leave
    /// out the receivers that heard nothing of it.
    static func url(callsign: String, minutes: Int) -> URL? {
        var c = URLComponents()
        (c.scheme, c.host, c.path) = ("https", "retrieve.pskreporter.info", "/query")
        c.queryItems = [.init(name: "senderCallsign", value: callsign), .init(name: "flowStartSeconds", value: "-\(clampWindow(minutes) * 60)"),
                        .init(name: "rronly", value: "1"), .init(name: "noactive", value: "1")]
        return c.url
    }

    /// The reports whose receiver gives a usable grid. Anything that is not the expected XML (a
    /// rate-limit page, a cut-off answer) gives none; entities are never resolved.
    static func parse(_ data: Data, limit: Int = maxReports) -> [PskReception] {
        guard data.count <= maxBytes else { return [] }
        let reader = Reader(limit: limit)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { return [] }
        return Array(reader.reports.prefix(limit))
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var reports: [PskReception] = []
        let limit: Int
        init(limit: Int) { self.limit = limit }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            guard name == "receptionReport", reports.count < limit else { return }
            // Attribute names are matched without case, as their casing varies between fields.
            var a: [String: String] = [:]
            for (k, v) in attributes { a[k.lowercased()] = v.trimmed }
            guard let grid = a["receiverlocator"], Maidenhead.center(of: grid) != nil, let receiver = a["receivercallsign"]?.nonBlank
            else { return }
            reports.append(PskReception(receiver: receiver, receiverLocator: grid, sender: a["sendercallsign"] ?? "",
                                        senderLocator: a["senderlocator"] ?? "", frequencyHz: Int64(a["frequency"] ?? "") ?? 0,
                                        mode: a["mode"] ?? "", snr: Int(a["snr"] ?? "") ?? 0,
                                        time: Date(timeIntervalSince1970: TimeInterval(Int64(a["flowstartseconds"] ?? "") ?? 0))))
        }
    }
}

/// Asks PSK Reporter who heard the operator, when the setting allows, and never more often than
/// PSK Reporter asks: one query every five minutes for the whole app, a failed one included.
actor PskReporterClient {
    enum Answer: Equatable, Sendable {
        /// Switched off, or no call to ask about.
        case off
        /// Asked too recently; the last answer still stands.
        case waiting
        case reports([PskReception])
        case failed(String)
    }

    private let http: any HttpTransport
    private let settings: LoggerSettingsStore
    private let now: @Sendable () -> Date
    private var lastQuery: Date?
    private var lastEverywhere: Date?

    init(http: any HttpTransport, settings: LoggerSettingsStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.http = http
        self.settings = settings
        self.now = now
    }

    func poll(callsign: String) async -> Answer {
        let call = callsign.trimmed.uppercased()
        guard settings.current.rbn.pskReporter, !call.isEmpty, let url = PskReporter.url(callsign: call, minutes: PskReporter.windowMinutes)
        else { return .off }
        let t = now()
        if let last = lastQuery, t.timeIntervalSince(last) < PskReporter.minimumInterval { return .waiting }
        lastQuery = t
        return await ask(url, limit: PskReporter.maxReports)
    }

    /// Who is hearing whom, everywhere. It shares the one query in five minutes with `poll`, and
    /// takes only every other turn while "who hears me" is asking too.
    func pollEverywhere() async -> Answer {
        let t = now()
        if let last = lastQuery, t.timeIntervalSince(last) < PskReporter.minimumInterval { return .waiting }
        if settings.current.rbn.pskReporter, let last = lastEverywhere, t.timeIntervalSince(last) < 2 * PskReporter.minimumInterval { return .waiting }
        (lastQuery, lastEverywhere) = (t, t)
        return await ask(PskReporter.everywhereUrl, limit: PskReporter.maxEverywhereReports)
    }

    private func ask(_ url: URL, limit: Int) async -> Answer {
        do {
            // A generic program name: nothing about the operator beyond the call asked about.
            let r = try await http.get(url, headers: ["User-Agent": UrlSessionTransport.userAgent])
            guard r.isSuccess else { return .failed("PSK Reporter answered \(r.status)") }
            guard r.body.count <= PskReporter.maxBytes else { return .failed("PSK Reporter's answer was too large") }
            return .reports(PskReporter.parse(r.body, limit: limit))
        } catch {
            return .failed("PSK Reporter could not be reached")
        }
    }
}
