import Foundation
import Observation

/// The Log Entry form: what is typed, what the radio and the callbook fill in, and logging it.
@Observable @MainActor
final class LogEntryModel {
    enum Kind: String, CaseIterable, Sendable { case general, pota, sat }

    /// A station picked elsewhere in Lyra, such as a spot or a decoded call.
    struct Pick: Equatable, Sendable {
        var callsign: String
        var frequencyHz: Int64?
        var mode: String?
        /// A POTA reference.
        var park: String?
    }

    /// The typed fields that empty after each contact.
    struct Fields: Equatable, Codable, Sendable {
        var name = "", qth = "", state = "", county = "", grid = "", country = ""
        var contest = "", remarks = "", park = ""
    }

    /// What was typed for a contact that is not logged yet, to put back after a restart.
    struct Unfinished: Equatable, Codable, Sendable {
        var call: String
        var fields: Fields
        /// The part of `fields` that came from the callbook.
        var filled: Fields
        var rstSent: String, rstRcvd: String
        var reportIsMine: Bool
        /// A time set by hand. Nil still logs the moment of logging.
        var date: Date?
    }

    // MARK: What the form shows

    /// Type through `type(call:)`, which starts the lookup.
    private(set) var call = ""
    var fields = Fields()
    private(set) var rstSent = "59"
    private(set) var rstRcvd = "59"
    var kind: Kind { didSet { if kind != oldValue { remember { [kind] in $0.kind = kind.rawValue } } } }
    /// The park being activated: kept from contact to contact and across launches.
    var activatingPark: String { didSet { if activatingPark != oldValue { remember { [activatingPark] in $0.activatingPark = activatingPark } } } }
    var satellite = QsoDraft.Satellite()
    /// What to log while the radio is in a digital mode, which does not say which one.
    var digitalMode: String { didSet { if digitalMode != oldValue { remember { [digitalMode] in $0.digitalMode = digitalMode } } } }

    /// Frequency, band and mode come from the radio. Off, or with no radio, they are typed.
    var followsRadio = true
    var typedMhz = ""
    var typedMode = "SSB"
    /// Nil logs the moment of logging.
    var manualDate: Date?

    private(set) var info: CallsignInfo?
    /// Where the operator is, for distance and heading.
    @ObservationIgnored var home: @MainActor () -> StationIdentity = { StationIdentity() }
    private(set) var isLookingUp = false
    private(set) var duplicate: Qso?
    private(set) var suggestions: [CallSuggester.Suggestion] = []
    /// The suggestion chosen with the arrow keys; Return takes it instead of logging.
    private(set) var chosenSuggestion: Int?
    private(set) var problem: String?
    private(set) var lastLogged: Qso?
    private(set) var isLogging = false

    let radio: any RadioLink
    private let book: LogBook
    private let settings: LoggerSettingsStore
    private let lookup: (any CallsignLookup)?
    /// Typing settles for this long before anything is looked up.
    private let pause: Duration
    /// Replaced when the log or the known-call list changes.
    var suggester = CallSuggester(worked: [], known: [])

    @ObservationIgnored private var search: Task<Void, Never>?
    /// What the callbook put in the form. A field still holding it may be replaced; one the
    /// operator changed may not.
    @ObservationIgnored private var filled = Fields()
    @ObservationIgnored private var signal = SignalReport.Tracker()
    /// The operator set the received report for this contact, so the meter leaves it alone.
    @ObservationIgnored private var reportIsMine = false

    init(book: LogBook, radio: any RadioLink, settings: LoggerSettingsStore, lookup: (any CallsignLookup)? = nil,
         pause: Duration = .milliseconds(400)) {
        self.book = book
        self.radio = radio
        self.settings = settings
        self.lookup = lookup
        self.pause = pause
        let entry = settings.current.entry
        kind = Kind(rawValue: entry.kind) ?? .general
        activatingPark = entry.activatingPark
        digitalMode = entry.digitalMode
        resetReports()
    }

    // MARK: Frequency, band and mode

    /// Whether the radio supplies them. A satellite contact logs the transponder's instead.
    var usesRadio: Bool { followsRadio && kind != .sat && radio.reading.connected && radio.reading.frequencyHz > 0 }

    /// Read from the radio each time, never copied: a copy goes stale the moment the dial moves.
    var frequencyKhz: Double? {
        if usesRadio { return LogFrequency.khz(hz: radio.reading.frequencyHz) }
        if kind == .sat { return satellite.uplinkMhz.map(LogFrequency.khz(mhz:)) }
        return LogFrequency.parseMhz(typedMhz).map(LogFrequency.khz(mhz:))
    }

    var band: String {
        let b = frequencyKhz.map(BandHelper.band(khz:)) ?? ""
        return b == BandHelper.unknown ? "" : b
    }

    var mode: RadioModeMap.LogMode {
        if usesRadio { return RadioModeMap.logMode(rig: radio.reading.mode, digital: digitalMode) }
        if kind == .sat { return RadioModeMap.logMode(rig: satellite.upMode ?? "USB") }
        return RadioModeMap.logMode(rig: typedMode)
    }

    /// Advice only: logging is never blocked.
    var outOfBand: BandPlan.OutOfBand? {
        guard kind != .sat, let hz = frequencyKhz.flatMap(SafeFrequency.hz(khz:)) else { return nil }
        return BandPlan.outOfBand(hz: hz, region: settings.current.station.ituRegion)
    }

    /// Stops or starts following. The typed values begin where the radio was.
    func setFollowsRadio(_ on: Bool) {
        if !on, usesRadio {
            typedMhz = LogFrequency.text(khz: frequencyKhz)
            typedMode = mode.submode ?? mode.mode
        }
        followsRadio = on
    }

    /// Call when the radio's reading changes: measures the received report.
    func radioChanged() {
        updateStandardReports()
        guard settings.current.entry.autoReport, kind != .sat, followsRadio, !reportIsMine, call.nonBlank != nil,
              let report = signal.hear(radio.reading, mode: mode.mode) else { return }
        rstRcvd = report
    }

    // MARK: Entering a call

    func type(call text: String) {
        let new = text.uppercased().filter { !$0.isWhitespace }
        guard new != call else { return }
        begin(new)
        suggestions = suggester.matches(new)
    }

    /// Takes a station from a spot or a decoder.
    func take(_ pick: Pick) {
        begin(pick.callsign.trimmed.uppercased())
        if !usesRadio, let hz = pick.frequencyHz, hz > 0 {
            typedMhz = LogFrequency.text(khz: LogFrequency.khz(hz: hz))
            if let mode = RadioModeMap.withSideband(pick.mode, hz: hz)?.nonBlank { typedMode = mode.uppercased() }
        }
        if let park = pick.park?.nonBlank {
            if kind == .pota { fields.park = park } else { fields.remarks = "POTA \(park)" }
        }
    }

    func chooseSuggestion(step: Int) {
        guard !suggestions.isEmpty else { return }
        let from = chosenSuggestion ?? (step > 0 ? -1 : 0)
        chosenSuggestion = min(max(from + step, 0), suggestions.count - 1)
    }

    func accept(_ s: CallSuggester.Suggestion) { begin(s.call) }

    func closeSuggestions() {
        suggestions = []
        chosenSuggestion = nil
    }

    /// Return in the call field: takes the suggestion the arrows chose, or else logs.
    func submit() async {
        if let i = chosenSuggestion, suggestions.indices.contains(i) { accept(suggestions[i]) } else { await log() }
    }

    func setReport(sent: String) { rstSent = sent }
    func setReport(received: String) {
        guard received != rstRcvd else { return }
        rstRcvd = received
        reportIsMine = true
    }

    /// Starts work on a call: the last one's callbook details go, and the new one's are fetched.
    private func begin(_ new: String) {
        call = new
        closeSuggestions()
        clearFilled()
        info = nil
        duplicate = nil
        problem = nil
        signal = .init()
        reportIsMine = false
        rstRcvd = SignalReport.standard(mode: mode.mode)
        refresh()
    }

    /// Looks up the call and checks for a duplicate once typing settles. Only the newest search
    /// may fill the form.
    func refresh() {
        search?.cancel()
        let call = call
        isLookingUp = false
        guard call.count >= 3 else { return }
        isLookingUp = lookup != nil
        search = Task { [book, lookup, pause, band, mode] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            // Advice only: a log that cannot be read shows its problem when the contact is saved.
            let duplicate = try? await book.recentDuplicate(callsign: call, band: band, mode: mode.mode)
            guard !Task.isCancelled else { return }
            self.duplicate = duplicate
            guard let lookup else { return }
            let info = await lookup.lookup(call)
            guard !Task.isCancelled else { return }
            isLookingUp = false
            if let info { fill(from: info) }
        }
    }

    var path: PathTo? {
        guard let here = home().position, let there = info?.position else { return nil }
        return PathTo(from: here, to: there)
    }

    /// "4,212 mi  ·  47°", with "about" when only the country is known.
    var pathText: String? {
        path.map { p in
            (info?.isApproximate == true ? "about " : "") + p.distanceText(miles: settings.current.station.useMiles)
                + "  ·  \(Int(p.bearing.rounded()) % 360)°"
        }
    }

    var duplicateWarning: String? { duplicate.map { LogBook.duplicateWarning($0, now: book.now()) } }

    private func fill(from info: CallsignInfo) {
        self.info = info
        put(info.name, in: \.name)
        put(info.qth, in: \.qth)
        put(info.state, in: \.state)
        put(info.county, in: \.county)
        put(info.grid, in: \.grid)
        put(info.country, in: \.country)
    }

    private func put(_ value: String?, in field: WritableKeyPath<Fields, String>) {
        guard let value = value?.nonBlank, fields[keyPath: field].isEmpty || fields[keyPath: field] == filled[keyPath: field] else { return }
        fields[keyPath: field] = value
        filled[keyPath: field] = value
    }

    private func clearFilled() {
        for field in [\Fields.name, \.qth, \.state, \.county, \.grid, \.country] where fields[keyPath: field] == filled[keyPath: field] {
            fields[keyPath: field] = ""
        }
        filled = Fields()
    }

    // MARK: Logging

    /// Logs the contact, then empties the form for the next one, keeping frequency, band, mode,
    /// satellite and the activated park. On an error the form stays as it is.
    @discardableResult func log() async -> Bool {
        guard call.count >= 3, !isLogging else {
            if !isLogging { problem = "Enter a callsign" }
            return false
        }
        isLogging = true
        defer { isLogging = false }
        do {
            lastLogged = try await book.log(draft())
            clear()
            return true
        } catch {
            problem = "QSO NOT saved: \(error.localizedDescription)"
            return false
        }
    }

    /// Nil when nothing is typed.
    var unfinished: Unfinished? {
        guard !call.isEmpty || fields != Fields() else { return nil }
        return Unfinished(call: call, fields: fields, filled: filled, rstSent: rstSent, rstRcvd: rstRcvd,
                          reportIsMine: reportIsMine, date: manualDate)
    }

    /// Puts back what was typed before a restart. It never logs, and never replaces what is being typed.
    func putBack(_ u: Unfinished) {
        guard unfinished == nil else { return }
        (call, fields, filled, manualDate) = (u.call, u.fields, u.filled, u.date)
        (rstSent, rstRcvd, reportIsMine) = (u.rstSent, u.rstRcvd, u.reportIsMine)
        refresh()
    }

    func clear() {
        call = ""
        search?.cancel()
        isLookingUp = false
        closeSuggestions()
        fields = Fields()
        filled = Fields()
        info = nil
        duplicate = nil
        problem = nil
        manualDate = nil
        signal = .init()
        reportIsMine = false
        resetReports()
    }

    func draft() -> QsoDraft {
        let mode = mode
        var d = QsoDraft(callsign: call, date: manualDate ?? book.now(), band: band, mode: mode.mode)
        d.submode = mode.submode
        d.frequencyKhz = frequencyKhz
        (d.rstSent, d.rstRcvd) = (rstSent, rstRcvd)
        (d.name, d.qth, d.state, d.county) = (fields.name, fields.qth, fields.state, fields.county)
        (d.grid, d.country) = (fields.grid, fields.country)
        (d.contest, d.comment) = (fields.contest, fields.remarks)
        if let info {
            (d.dxcc, d.continent, d.cqZone, d.ituZone) = (info.dxcc, info.continent, info.cqZone, info.ituZone)
            (d.latitude, d.longitude) = (info.latitude, info.longitude)
        }
        switch kind {
        case .general: break
        case .pota: (d.myPark, d.park) = (activatingPark, fields.park)
        case .sat: d.satellite = satellite
        }
        return d
    }

    @ObservationIgnored private var standardMode = ""

    private func resetReports() {
        standardMode = mode.mode
        rstSent = SignalReport.standard(mode: standardMode)
        rstRcvd = rstSent
    }

    /// CW and phone reports differ in length, so an untouched one follows the mode.
    private func updateStandardReports() {
        guard mode.mode != standardMode else { return }
        let old = SignalReport.standard(mode: standardMode)
        standardMode = mode.mode
        let new = SignalReport.standard(mode: standardMode)
        if rstSent == old { rstSent = new }
        if rstRcvd == old, !reportIsMine { rstRcvd = new }
    }

    private func remember(_ change: (inout LoggerSettings.Entry) -> Void) {
        do { try settings.update { change(&$0.entry) } } catch { problem = "Settings not saved: \(error.localizedDescription)" }
    }
}
