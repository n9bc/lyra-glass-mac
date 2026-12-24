import Foundation

/// The XML messages N1MM Logger+ sends, which scoreboards and station programs understand.
enum ContestN1mm {
    /// One contact. `prefix` is the worked country's main prefix, "DL".
    static func contactInfo(_ definition: ContestDefinition, _ q: Qso, myCall: String, operatorCall: String?, prefix: String?) -> String {
        let c = q.contest
        let hz10 = q.frequency.flatMap(SafeFrequency.khz(_:)).map { String(Int64(($0 * 100).rounded())) } ?? "0"
        let time = q.timeOn.filter(\.isASCIIDigit).padding(toLength: 6, withPad: "0", startingAt: 0)
        return message("contactinfo", [
            ("app", "Lyra"),
            ("contestname", definition.cabrilloName),
            ("contestnr", "1"),
            ("timestamp", "\(UtcTime.isoDay(q.qsoDate)) \(time.prefix(2)):\(time.dropFirst(2).prefix(2)):\(time.suffix(2))"),
            ("mycall", myCall.uppercased()),
            ("band", megahertz[q.band.lowercased()] ?? ""),
            // N1MM counts frequency in tens of hertz.
            ("rxfreq", hz10),
            ("txfreq", hz10),
            ("operator", (operatorCall?.nonBlank ?? myCall).uppercased()),
            ("mode", mode(q)),
            ("call", q.callsign.uppercased()),
            ("countryprefix", prefix ?? ""),
            ("wpxprefix", WpxPrefix.extract(q.callsign) ?? ""),
            ("continent", q.continent ?? ""),
            ("snt", q.rstSent ?? ""),
            ("sntnr", c?.serialSent ?? ""),
            ("rcv", q.rstRcvd ?? ""),
            ("rcvnr", c?.serialRcvd ?? ""),
            ("gridsquare", c?.rcvdGrid ?? q.grid ?? ""),
            ("section", c?.rcvdSection ?? ""),
            ("name", c?.rcvdName ?? ""),
            ("power", c?.rcvdPower ?? ""),
            ("zone", c?.rcvdZone ?? q.station?.cqZone.map(String.init) ?? ""),
            ("points", String(c?.qsoPoints ?? 0)),
            ("ismultiplier1", c?.mults?.isEmpty == false ? "1" : "0"),
            ("radionr", "1"),
            ("isoriginal", "True"),
            ("isclaimedqso", c?.isDupe == true ? "0" : "1"),
        ])
    }

    /// The running score.
    static func dynamicResults(_ definition: ContestDefinition, _ t: ContestTotals, myCall: String, operatorCall: String?, now: Date) -> String {
        let time = UtcTime.hhmmss(now)
        return message("dynamicresults", [
            ("contest", definition.cabrilloName),
            ("call", myCall.uppercased()),
            ("ops", (operatorCall?.nonBlank ?? myCall).uppercased()),
            ("qsos", String(t.qsos)),
            ("points", String(t.points)),
            ("mults", String(t.multipliers)),
            ("score", String(t.score)),
            ("timestamp", "\(UtcTime.isoDay(now)) \(time.prefix(2)):\(time.dropFirst(2).prefix(2)):\(time.suffix(2))"),
        ])
    }

    /// N1MM's names for the bands.
    private static let megahertz = [
        "160m": "1.8", "80m": "3.5", "40m": "7", "30m": "10", "20m": "14", "17m": "18", "15m": "21", "12m": "24", "10m": "28",
        "6m": "50", "2m": "144", "1.25m": "222", "70cm": "420",
    ]

    private static func mode(_ q: Qso) -> String {
        q.mode == "SSB" ? q.adifExtra.trimmed("SUBMODE") ?? "USB" : q.mode.uppercased()
    }

    private static func message(_ name: String, _ fields: [(String, String)]) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?><\(name)>"
            + fields.map { "<\($0.0)>\(escaped($0.1))</\($0.0)>" }.joined() + "</\(name)>"
    }

    private static func escaped(_ s: String) -> String {
        // XML has no way to write a control character, and one would make the whole message invalid.
        s.filter { !($0.unicodeScalars.contains { $0.value < 0x20 }) }
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Sends contest messages to other programs and score sites. Each send returns what went wrong, or
/// nil. Nothing here can hold up logging.
struct ContestBroadcast: Sendable {
    let http: any HttpTransport

    func udp(_ messages: [String], host: String, port: Int) async -> String? {
        do {
            let sender = try UdpSender(host: host, port: port)
            // A host name that never resolves leaves the send waiting; closing ends it.
            let limit = Task {
                try await Task.sleep(for: .seconds(5))
                sender.close()
            }
            defer {
                limit.cancel()
                sender.close()
            }
            for m in messages { try await sender.send(Data(m.utf8)) }
            return nil
        } catch {
            return "N1MM broadcast to \(host):\(port) failed: \(error.localizedDescription)"
        }
    }

    func post(_ message: String, to address: String) async -> String? {
        guard let url = URL(string: address.trimmed), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
            return "The online score address is not a web address."
        }
        var r = URLRequest(url: url, timeoutInterval: 10)
        r.httpMethod = "POST"
        r.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(message.utf8)
        do {
            let answer = try await http.send(r)
            return answer.isSuccess ? nil : "The score site answered with error \(answer.status)."
        } catch {
            return "The score could not be posted: \(error.localizedDescription)"
        }
    }
}
