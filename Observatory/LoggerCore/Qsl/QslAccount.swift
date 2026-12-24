import Foundation

/// What every QSL service reads on each use, so a change in settings applies to the next upload.
struct QslAccount: Sendable {
    var settingsStore: LoggerSettingsStore
    var secrets: any SecretStore
    var http: any HttpTransport
    /// The operator's own call: the logger's setting, else Lyra's.
    var stationCall: @Sendable () -> String
    var now: @Sendable () -> Date = { Date() }

    func settings() -> LoggerSettings { settingsStore.current }

    /// A service's own call when one is set, else the station's, in capitals.
    func call(override: String) -> String {
        (override.nonBlank ?? stationCall()).trimmed.uppercased()
    }

    /// Whether a contact may go to the operator's own accounts.
    func isPersonal(_ q: Qso) -> Bool { QsoOwnership.isPersonal(q, myCall: stationCall()) }
}

/// One service that takes contacts one at a time.
protocol QslUploader: Sendable {
    var service: QslService { get }
    /// Why an upload would send nothing (off, or no login), or nil when it would go ahead. Asked
    /// before a pending mark is written, so a service that is off never gets one.
    func notConfiguredReason() async -> String?
    func upload(_ q: Qso) async -> QslUploadResult
}

/// The single-record ADIF each service is sent, all made by one writer, so date, time and FREQ
/// (in MHz) cannot differ between them.
enum QslAdif {
    /// Club Log, eQSL and HRDLog take these.
    static let basic = ["CALL", "QSO_DATE", "TIME_ON", "BAND", "MODE", "SUBMODE", "FREQ", "RST_SENT", "RST_RCVD",
                        "GRIDSQUARE", "PROP_MODE", "SAT_NAME", "FREQ_RX", "BAND_RX"]
    /// QRZ keeps a fuller copy of the contact.
    static let qrz = basic + ["TIME_OFF", "NAME", "COUNTRY", "DXCC", "CONT", "COMMENT", "NOTES", "CQZ", "ITUZ", "STATE",
                              "CONTEST_ID", "STX", "SRX", "SRX_STRING"]
    /// What TQSL signs. Satellite credit needs PROP_MODE and SAT_NAME, with FREQ and BAND the
    /// uplink (what was sent) and FREQ_RX and BAND_RX the downlink.
    static let lotw = ["CALL", "QSO_DATE", "TIME_ON", "BAND", "MODE", "SUBMODE", "FREQ", "BAND_RX", "FREQ_RX",
                       "PROP_MODE", "SAT_NAME", "STATION_CALLSIGN"]

    static func record(_ q: Qso, fields: [String], stationCallsign: String, extra: KeyValuePairs<String, String> = [:]) -> String {
        var q = q
        // A downlink with no band named gets one, so LoTW can tell which band was heard.
        if q.adifExtra.trimmed("BAND_RX") == nil, let rx = q.adifExtra.trimmed("FREQ_RX").flatMap(Double.init), SafeFrequency.khz(mhz: rx) != nil {
            let band = BandHelper.band(mhz: rx)
            if band != "Unknown" { q.adifExtra["BAND_RX"] = band.uppercased() }
        }
        let record = AdifWriter.record(for: q, fields: fields + ["STATION_CALLSIGN"], setting: ["STATION_CALLSIGN": stationCallsign])
        guard extra.contains(where: { !$0.value.isEmpty }) else { return record }
        return String(record.dropLast("<EOR>".count)) + extra.filter { !$0.value.isEmpty }.map { AdifRecord.text($0.key, $0.value) }.joined() + "<EOR>"
    }
}

extension HttpResponse {
    /// The body, without a secret it may quote, cut short for a message.
    func safeText(hiding secrets: String?..., limit: Int = 200) -> String {
        var t = text.trimmed
        for s in secrets { t = t.redacting(s) }
        return t.count > limit ? String(t.prefix(limit)) + "…" : t
    }
}

extension Error {
    /// For a message: the error's words with secrets taken out.
    func safeDescription(hiding secrets: String?...) -> String {
        var t = localizedDescription
        for s in secrets { t = t.redacting(s) }
        return t
    }
}
