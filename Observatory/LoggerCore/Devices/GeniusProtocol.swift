import Foundation

/// The language 4O3A's boxes share: "C5|command" is answered by "R5|0|text", the zero being
/// "all well", and "S0|text" reports a change nobody asked for.
enum GeniusLine: Equatable, Sendable {
    /// The greeting: "V4.0.22 AG".
    case version(String)
    case reply(to: Int, code: String, text: String)
    case news(String)

    init?(_ line: String) {
        let parts = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let head = parts[0].dropFirst()
        switch line.first {
        case "V" where parts.count == 1:
            self = .version(String(head.prefix { $0 != " " }))
        case "R" where parts.count >= 2:
            guard let n = Int(head) else { return nil }
            self = .reply(to: n, code: parts[1], text: parts.count > 2 ? parts[2].trimmed : "")
        case "S" where parts.count >= 2:
            guard head.allSatisfy(\.isASCIIDigit) else { return nil }
            self = .news(parts.dropFirst().joined(separator: "|").trimmed)
        default: return nil
        }
    }

    /// The "key=value" words of a message, keys in lower case.
    static func values(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for word in text.split(whereSeparator: \.isWhitespace) {
            let pair = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2, !pair[0].isEmpty { values[pair[0].lowercased()] = String(pair[1]) }
        }
        return values
    }

    /// Names travel with underscores for spaces.
    static func name(_ text: String) -> String { text.replacingOccurrences(of: "_", with: " ") }

    static func watts(dBm: Double) -> Double { pow(10, (dBm - 30) / 10) }

    /// SWR from a return loss in dB of either sign, at most 99.9.
    static func swr(returnLoss: Double) -> Double {
        let gamma = pow(10, -abs(returnLoss) / 20)
        return gamma < 1 ? min((1 + gamma) / (1 - gamma), 99.9) : 99.9
    }

    /// "40" is 40m; 0 is no band.
    static func band(_ text: String) -> String? { text.isEmpty || text == "0" ? nil : "\(text)m" }
}

/// What a box says about itself on the network. An address in the packet is left out on purpose:
/// anyone on the network could name another machine there, so only the packet's sender counts.
struct GeniusAnnouncement: Equatable, Sendable {
    var serial: String
    var name = ""
    /// Nil when it did not say, or when what it says is not the control port.
    var port: Int?
}

/// One kind of box: its habits, and what it last reported.
protocol GeniusStatus: Equatable, Sendable {
    static var lineEnd: String { get }
    static var discoveryPort: Int { get }
    static var replyTimeout: Duration { get }
    /// Asked once after connecting.
    static var startup: [String] { get }
    /// Asked for as long as it is connected.
    static var poll: (command: String, every: Duration) { get }
    static func announcement(_ packet: String) -> GeniusAnnouncement?
    /// Whether this part of a reply is its last.
    static func endsReply(_ text: String) -> Bool

    init()
    mutating func take(reply: [String], to command: String)
    /// Returns a command to send when the news calls for one.
    mutating func take(news: String) -> String?
}

extension GeniusStatus {
    static func endsReply(_ text: String) -> Bool { true }
}

// MARK: - Antenna Genius

struct AntennaGeniusStatus: GeniusStatus {
    struct Antenna: Equatable, Sendable, Identifiable {
        var id: Int
        var name: String
    }
    /// One of the two radio ports.
    struct Port: Equatable, Sendable {
        /// The band's number in the box's own list.
        var band = 0
        var rxAntenna = 0
        var txAntenna = 0
        var isTransmitting = false
        var isInhibited = false
    }

    var antennas: [Antenna] = []
    var bands: [Int: String] = [:]
    /// By port number: 1 is radio A, 2 radio B.
    var ports: [Int: Port] = [:]

    func bandName(port: Int) -> String? {
        ports[port].flatMap { $0.band == 0 ? nil : bands[$0.band] }
    }

    static let lineEnd = "\r\n"
    static let discoveryPort = 9007
    static let replyTimeout = Duration.seconds(5)
    static let startup = ["antenna list", "band list", "port get 1", "port get 2", "sub port all", "sub relay"]
    static let poll = (command: "ping", every: Duration.seconds(30))

    static func announcement(_ packet: String) -> GeniusAnnouncement? {
        let v = GeniusLine.values(packet)
        guard packet.hasPrefix("AG "), let serial = v["serial"]?.nonBlank else { return nil }
        return GeniusAnnouncement(serial: serial, name: GeniusLine.name(v["name"] ?? ""), port: v["port"].flatMap(Int.init))
    }

    /// A list ends with an empty part; "port get" sends its one line and no end.
    static func endsReply(_ text: String) -> Bool { text.isEmpty || text.hasPrefix("port ") }

    mutating func take(reply: [String], to command: String) {
        switch command {
        case "antenna list":
            antennas = reply.compactMap { line in
                Self.numbered("antenna", line).map { Antenna(id: $0, name: GeniusLine.name($1["name"] ?? "")) }
            }
        case "band list":
            bands = [:]
            for line in reply {
                if let (id, v) = Self.numbered("band", line) { bands[id] = GeniusLine.name(v["name"] ?? "") }
            }
        default:
            for line in reply { takePort(line) }
        }
    }

    mutating func take(news: String) -> String? {
        takePort(news)
        return news.hasPrefix("antenna reload") ? "antenna list" : nil
    }

    private mutating func takePort(_ line: String) {
        guard let (id, v) = Self.numbered("port", line), let band = v["band"].flatMap(Int.init),
              let rx = v["rxant"].flatMap(Int.init), let tx = v["txant"].flatMap(Int.init) else { return }
        ports[id] = Port(band: band, rxAntenna: rx, txAntenna: tx,
                         isTransmitting: v["tx"] == "1", isInhibited: v["inhibit"] == "1")
    }

    /// "antenna 3 name=Yagi ..." as 3 and its values.
    private static func numbered(_ word: String, _ line: String) -> (Int, [String: String])? {
        let words = line.split(separator: " ")
        guard words.count > 2, words[0] == word, let id = Int(words[1]) else { return nil }
        return (id, GeniusLine.values(line))
    }
}

// MARK: - Tuner Genius XL

struct TunerGeniusStatus: GeniusStatus {
    struct Radio: Equatable, Sendable {
        /// Zero when the radio does not say.
        var mhz = 0.0
        /// The band the box reports, which it may know without a frequency.
        var reportedBand: String?
        var isTransmitting = false

        var band: String? {
            let b = BandHelper.band(mhz: mhz)
            return b == BandHelper.unknown ? reportedBand : b
        }
        /// Whether a radio is there at all.
        var isPresent: Bool { mhz > 0 || reportedBand != nil }
    }

    var isOperating = false
    var isBypassed = false
    var isTuning = false
    /// 1 is radio A, 2 radio B.
    var activeRadio = 1
    var forwardWatts = 0.0
    var swr = 1.0
    var radioA = Radio()
    var radioB = Radio()
    // The matching network's positions, 0...255.
    var inductor = 0
    var inputCapacitor = 0
    var outputCapacitor = 0

    static let lineEnd = "\n"
    static let discoveryPort = 9010
    static let replyTimeout = Duration.seconds(2)
    static let startup = ["status"]
    // It reports nothing by itself, so its meters move only as fast as it is asked.
    static let poll = (command: "status", every: Duration.milliseconds(100))

    static func announcement(_ packet: String) -> GeniusAnnouncement? {
        let v = GeniusLine.values(packet)
        guard packet.hasPrefix("TunerGenius "), let serial = v["serial"]?.nonBlank else { return nil }
        return GeniusAnnouncement(serial: serial, name: GeniusLine.name(v["nickname"] ?? ""), port: v["port"].flatMap(Int.init))
    }

    mutating func take(reply: [String], to command: String) {
        for line in reply { takeStatus(line) }
    }

    mutating func take(news: String) -> String? {
        takeStatus(news)
        return nil
    }

    private mutating func takeStatus(_ line: String) {
        guard line.lowercased().hasPrefix("status") else { return }
        let v = GeniusLine.values(line)
        func number(_ key: String) -> Double? { v[key].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
        func rounded(_ x: Double, _ places: Double) -> Double { (x * places).rounded() / places }

        if let dBm = number("fwd") {
            let watts = GeniusLine.watts(dBm: dBm)
            // Below a watt it is noise.
            forwardWatts = watts >= 1 ? rounded(watts, 10) : 0
        }
        if let loss = number("swr") { swr = rounded(GeniusLine.swr(returnLoss: loss), 100) }
        if let khz = number("freqa") { radioA.mhz = rounded(khz / 1000, 1000) }
        if let khz = number("freqb") { radioB.mhz = rounded(khz / 1000, 1000) }
        if let band = v["banda"] { radioA.reportedBand = GeniusLine.band(band) }
        if let band = v["bandb"] { radioB.reportedBand = GeniusLine.band(band) }
        if let ptt = v["ptta"] { radioA.isTransmitting = ptt == "1" }
        if let ptt = v["pttb"] { radioB.isTransmitting = ptt == "1" }
        if let state = v["state"] { isOperating = state == "1" }
        if let radio = v["active"].flatMap(Int.init) { activeRadio = radio }
        if let tuning = v["tuning"] { isTuning = tuning == "1" }
        if let bypass = v["bypass"] { isBypassed = bypass == "1" }
        if let l = v["relayl"].flatMap(Int.init) { inductor = l }
        if let c = v["relayc1"].flatMap(Int.init) { inputCapacitor = c }
        if let c = v["relayc2"].flatMap(Int.init) { outputCapacitor = c }
    }
}

// MARK: - Power Genius XL

struct PowerGeniusStatus: GeniusStatus {
    /// STANDBY, IDLE (ready to transmit), TRANSMIT_A, TRANSMIT_B or FAULT; empty until it says.
    var state = ""
    var nickname = ""
    var band: String?
    /// The bias class of each side ("AB", "AAB").
    var biasA = ""
    var biasB = ""
    var forwardWatts = 0.0
    private var returnLoss = 0.0
    var drainAmps = 0.0
    var temperature = 0.0
    /// The box's own fault words.
    private var faults = ""

    var isOperating: Bool { !state.isEmpty && state != "STANDBY" && !isFaulted }
    var isTransmitting: Bool { state.hasPrefix("TRANSMIT") }
    var isFaulted: Bool { state == "FAULT" }
    /// Nil unless it is transmitting: there is nothing to measure otherwise.
    var swr: Double? { isTransmitting ? GeniusLine.swr(returnLoss: returnLoss) : nil }
    var highSwr: Bool { faults.contains("SWR") }
    var overTemperature: Bool { faults.contains("TEMP") }
    var overCurrent: Bool { faults.contains("CURRENT") }

    static let lineEnd = "\r\n"
    static let discoveryPort = 9008
    static let replyTimeout = Duration.seconds(5)
    static let startup = ["ping", "setup read", "status"]
    static let poll = (command: "status", every: Duration.milliseconds(500))

    static func announcement(_ packet: String) -> GeniusAnnouncement? {
        let v = GeniusLine.values(packet)
        guard packet.hasPrefix("PGXL ") || packet.contains("PowerGenius"),
              let serial = (v["serial_num"] ?? v["serial"])?.nonBlank else { return nil }
        // The port it announces is not the control port, so it is left out.
        return GeniusAnnouncement(serial: serial, name: GeniusLine.name(v["name"] ?? ""))
    }

    mutating func take(reply: [String], to command: String) {
        let text = reply.joined(separator: " "), v = GeniusLine.values(text)
        if command == "setup read" {
            if let name = v["nickname"] { nickname = GeniusLine.name(name) }
            return
        }
        guard command == "status" else { return }
        func number(_ key: String) -> Double? { v[key].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
        if let s = v["state"] { state = s.uppercased() }
        if let b = v["banda"] { band = GeniusLine.band(b) }
        if let b = v["biasa"] { biasA = Self.biasClass(b) }
        if let b = v["biasb"] { biasB = Self.biasClass(b) }
        if let dBm = number("fwd") { forwardWatts = dBm > 0 ? GeniusLine.watts(dBm: dBm) : 0 }
        // Named "swr", but it is the return loss in dB.
        if let loss = number("swr") { returnLoss = loss }
        if let amps = number("id") { drainAmps = amps }
        if let t = number("temp") { temperature = t }
        if let words = v["meffa"] { faults = words.uppercased() }
    }

    mutating func take(news: String) -> String? {
        if let s = GeniusLine.values(news)["state"] { state = s.uppercased() }
        return nil
    }

    /// "RADIO_AB" is class AB, chosen by the radio.
    private static func biasClass(_ text: String) -> String {
        text.split(separator: "_").last.map(String.init) ?? text
    }
}
