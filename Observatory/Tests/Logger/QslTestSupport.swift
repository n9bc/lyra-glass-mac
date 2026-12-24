import Foundation
@testable import Observatory

/// An account for the QSL services with settings, secrets and a clock the test controls. No test
/// reaches a real service: every request goes to the fake transport it is given.
struct QslFixture {
    let settings = LoggerSettingsStore(url: nil)
    let secrets: MemorySecretStore
    let clock = TestClock(UtcTime.make(2026, 11, 30, 12))

    init(_ secrets: [LoggerSecret: String] = [:]) {
        self.secrets = MemorySecretStore(secrets)
        try? settings.update { $0.station.callsign = "N9BC" }
    }

    func account(_ http: any HttpTransport) -> QslAccount {
        let settings = settings
        return QslAccount(settingsStore: settings, secrets: secrets, http: http,
                          stationCall: { settings.current.station.callsign }, now: clock.read)
    }

    func set(_ change: (inout LoggerSettings) -> Void) { try? settings.update(change) }

    /// Every service on, with fake logins.
    static func allOn() -> QslFixture {
        let f = QslFixture([.clubLogToken: "cl-test-000", .hrdLogUploadCode: "hrd-test-000", .eqslPassword: "eq-test-000",
                            .qrzApiKey: "qrz-test-000", .lotwPassword: "lotw-test-000"])
        f.set {
            $0.clubLog.enabled = true
            $0.hrdLog.enabled = true
            $0.eqsl.enabled = true
            $0.eqsl.username = "N9BC"
        }
        return f
    }
}

extension HttpResponse {
    static func text(_ s: String, status: Int = 200, headers: [String: String] = [:]) -> HttpResponse {
        HttpResponse(status: status, body: Data(s.utf8), headers: headers)
    }
}

extension URLRequest {
    var bodyText: String { String(decoding: httpBody ?? Data(), as: UTF8.self) }
    /// The form fields of a POST body.
    var form: [String: String] {
        var out: [String: String] = [:]
        for pair in bodyText.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }
}

/// Answers each service by its host, and counts the calls to each.
final class QslFakeServices: Sendable {
    let replies = Locked<[String: HttpResponse]>([
        "clublog.org": .text(#"{"status":"created"}"#, status: 201),
        "robot.hrdlog.net": .text("OK"),
        "www.eqsl.cc": .text("Result: 1 out of 1 records added"),
        "logbook.qrz.com": .text("RESULT=OK&LOGID=777"),
    ])
    private let counts = Locked<[String: Int]>([:])
    let transport: FakeHttpTransport

    init() {
        let (replies, counts) = (replies, counts)
        transport = FakeHttpTransport { r in
            let host = r.url?.host()?.lowercased() ?? ""
            counts.withLock { $0[host, default: 0] += 1 }
            return replies.withLock { $0[host] } ?? .text("", status: 404)
        }
    }
    func calls(_ host: String) -> Int { counts.withLock { $0[host] ?? 0 } }
    var total: Int { counts.withLock { $0.values.reduce(0, +) } }
    func reply(_ host: String, _ r: HttpResponse) { replies.withLock { $0[host] = r } }
}
