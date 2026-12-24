import Foundation
import Observation

/// The contest entry form: a call, the exchange, and one key to log it.
@Observable @MainActor
final class ContestEntryModel: ContestForm {
    /// Type through `type(call:)`, which starts the checks.
    private(set) var call = ""
    /// The received exchange as typed, by field key.
    private(set) var received: [String: String] = [:]
    /// Calling CQ on one frequency, or else tuning for stations.
    var isRunning = true
    /// Used when no radio says otherwise.
    var chosenBand = ""
    var chosenMode = ""

    private(set) var check: ContestService.Check?
    private(set) var suggestions: [CallSuggester.Suggestion] = []
    private(set) var problem: String?
    /// Why the last message key sent nothing, when it was for want of something typed, another still going out or
    /// a keyer that never began.
    var sendProblem: String? { isSending ? (pressedAgain ? "Still sending. Stop or wait." : nil) : missing ?? keyer?.problem }
    private var missing: String?
    /// A message key was pressed while a message was going out.
    private var pressedAgain = false
    /// "DL1ABC: 3 points, 2 new multipliers"
    private(set) var lastResult: String?
    /// The logged contact being corrected.
    private(set) var correcting: Qso?
    private(set) var isLogging = false

    let service: ContestService
    let radio: any RadioLink
    /// Nil sends nothing.
    var keyer: (any ContestKeyer)?
    private let pause: Duration
    @ObservationIgnored private var suggester = CallSuggester(worked: [], known: [])
    @ObservationIgnored private var search: Task<Void, Never>?
    /// What was filled in for the operator. A field still holding it goes with the call.
    @ObservationIgnored private var filled: [String: String] = [:]

    @ObservationIgnored private var missingAccepted = false

    init(service: ContestService, radio: any RadioLink, keyer: (any ContestKeyer)? = nil, pause: Duration = .milliseconds(200)) {
        self.service = service
        self.radio = radio
        self.keyer = keyer
        self.pause = pause
        service.form = self
    }

    // MARK: The session

    var isTyping: Bool { !call.isEmpty }
    var isSending: Bool { keyer?.isSending ?? false }

    /// The two answers when the session is stale. Either changes what the call in the form is worth, so it
    /// is checked again.
    func goOn() {
        service.resume()
        radioChanged()
    }

    func endContest() async throws {
        defer { radioChanged() }
        try await service.stop()
    }

    // MARK: Band and mode

    private var bands: [String] { service.definition?.bands.map { $0.lowercased() } ?? [] }

    /// The radio's band. One the contest does not use, such as 30 m, is nil: nothing can be logged there.
    var band: String? {
        if radio.reading.connected { return radio.reading.band.flatMap { bands.contains($0) ? $0 : nil } }
        return bands.contains(chosenBand) ? chosenBand : bands.first
    }

    var mode: RadioModeMap.LogMode {
        let modes = service.definition?.modes ?? []
        if radio.reading.connected {
            // A digital rig mode does not say which; the contest usually leaves one choice.
            let digital = modes.first { !["CW", "SSB", "FM", "AM"].contains($0) }
            return RadioModeMap.logMode(rig: radio.reading.mode, digital: digital)
        }
        return .init(mode: modes.contains(chosenMode) ? chosenMode : modes.first ?? "CW")
    }

    /// Why the radio is not somewhere this contest is held; nil when it is.
    var radioWarning: String? {
        guard let d = service.definition, radio.reading.connected else { return nil }
        if band == nil { return "The radio is not on a \(d.name) band." }
        return d.modes.contains(mode.mode) ? nil : "\(d.name) is not a \(mode.mode) contest."
    }

    /// Call when the band or mode changes.
    func radioChanged() {
        if radio.reading.connected, let band {
            // If the radio drops out, the contest goes on where it was.
            (chosenBand, chosenMode) = (band, mode.mode)
        }
        fillReport()
        recheck()
    }

    // MARK: Typing

    /// The exchange boxes: those the worked station sends. Until the call says otherwise it is
    /// taken for a home station.
    var fields: [ContestField] {
        guard let d = service.definition else { return [] }
        let role = check?.role ?? (d.homeArea == nil ? .all : .inArea)
        return d.rcvdExchange.filter { $0.applies(to: role) }
    }

    func type(call text: String) {
        let new = text.uppercased().filter { !$0.isWhitespace }
        guard new != call else { return }
        call = new
        problem = nil
        missing = nil
        missingAccepted = false
        suggestions = correcting == nil ? suggester.matches(new, limit: 10) : []
        for (key, value) in filled where received[key] == value { received[key] = nil }
        filled = [:]
        fillReport()
        recheck()
        search?.cancel()
        guard new.count >= 3, correcting == nil else { return }
        search = Task { [service, pause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let expected = await service.expected(from: new)
            guard !Task.isCancelled else { return }
            for (key, value) in expected where received[key].isBlank {
                received[key] = value
                filled[key] = value
            }
            recheck()
        }
    }

    func type(_ value: String, in field: ContestField) {
        received[field.key] = value.uppercased()
        filled[field.key] = nil
        problem = nil
        missingAccepted = false
        recheck()
    }

    /// Takes a station from the band map: its call here, and the radio to its frequency. A message going out
    /// ends first, or the rest of it would go out there.
    func take(_ spot: ContestSpot) {
        endMessage()
        clear()
        isRunning = false
        radio.tune(hz: spot.frequencyHz, mode: RadioModeMap.rigMode(log: spot.mode, hz: spot.frequencyHz))
        type(call: spot.callsign)
    }

    func clear() {
        search?.cancel()
        (call, received, filled, check) = ("", [:], [:], nil)
        (suggestions, problem, correcting, missingAccepted) = ([], nil, nil, false)
        missing = nil
        fillReport()
    }

    /// Advice about what is typed. Nothing here stops the contact from being logged.
    var sectionWarning: String? {
        guard let f = fields.first(where: { $0.type == .section }), let typed = received[f.key]?.nonBlank,
              !ContestExchange.isKnownSection(typed) else { return nil }
        return "\(typed.uppercased()) is not on the section list. Check it before logging."
    }

    private func fillReport() {
        guard let f = service.definition?.rcvdExchange.first(where: { $0.type == .rst }) else { return }
        let standard = SignalReport.standard(mode: mode.mode)
        guard received[f.key].isBlank || received[f.key] == filled[f.key] else { return }
        received[f.key] = standard
        filled[f.key] = standard
    }

    private func recheck() {
        check = correcting == nil && call.count >= 3 ? service.check(entry) : nil
    }

    private var entry: ContestService.Entry {
        let r = radio.reading
        return .init(callsign: call, band: band ?? "", mode: mode.mode, submode: mode.submode,
                     frequencyKhz: r.connected ? LogFrequency.khz(hz: r.frequencyHz) : nil,
                     rstSent: SignalReport.standard(mode: mode.mode), received: received)
    }

    // MARK: Logging

    /// Return: logs the contact, or saves the correction. The form empties only once it is saved.
    @discardableResult func submit() async -> Bool {
        guard !isLogging else { return false }
        guard call.count >= 3 else { return fail("Enter a callsign") }
        if let p = ContestExchange.problem(received, fields: fields) { return fail(p) }
        isLogging = true
        defer { isLogging = false }
        do {
            if let q = correcting {
                try await service.correct(q.id, callsign: call, received: received)
                lastResult = "Corrected \(call)"
            } else {
                guard band != nil else { return fail(radioWarning ?? "Choose a band") }
                let missing = fields.filter { $0.required && received[$0.key].isBlank }
                if !missing.isEmpty, !missingAccepted {
                    // Some stations never send it all, so a second Return takes the contact as it is.
                    missingAccepted = true
                    return fail("Missing \(missing.map(\.label).joined(separator: ", ")). Press Return again to log without it.")
                }
                lastResult = Self.result(try await service.log(entry))
            }
            clear()
            return true
        } catch {
            return fail("NOT saved: \(error.localizedDescription)")
        }
    }

    private func fail(_ message: String) -> Bool {
        problem = message
        return false
    }

    private static func result(_ q: Qso) -> String {
        guard let c = q.contest, !c.isDupe else { return "\(q.callsign): duplicate, no points" }
        let points = c.qsoPoints ?? 0, mults = c.mults?.count ?? 0
        return "\(q.callsign): \(points) point\(points == 1 ? "" : "s")"
            + (mults == 0 ? "" : ", \(mults) new multiplier\(mults == 1 ? "" : "s")")
    }

    /// Puts a logged contact back in the form.
    func correct(_ q: Qso) {
        clear()
        correcting = q
        call = q.callsign
        received = q.contest?.rcvdFields ?? [:]
    }

    func remove(_ q: Qso) async {
        do {
            try await service.remove(q.id)
            if correcting?.id == q.id { clear() }
            lastResult = "Deleted \(q.callsign)"
        } catch {
            problem = "NOT deleted: \(error.localizedDescription)"
        }
        recheck()
    }

    // MARK: Known calls

    /// Whether a contact with `call` here and now would count for nothing.
    func isDupe(_ call: String) -> Bool {
        guard let band else { return false }
        return service.check(.init(callsign: call, band: band, mode: mode.mode))?.evaluation.isDupe == true
    }

    /// Whether a station spotted on `band` in `spotted` mode would count for nothing; nil when no contest is
    /// running. Many cluster spots name no mode: those are taken to be in the operator's, as on the band map.
    /// In an idle weekly session none is: neither its contacts nor the log say anything of the next one.
    func isDupe(_ call: String, band: String, spotted: String?) -> Bool? {
        if service.isIdle { return false }
        return service.check(.init(callsign: call, band: band, mode: contestMode(spotted: spotted)))?.evaluation.isDupe
    }

    func contestMode(spotted: String?) -> String { RadioModeMap.logMode(rig: spotted?.nonBlank ?? mode.mode).mode }

    func refreshSuggestions() async {
        let worked = await service.workedCalls(), reference = service.reference
        suggester = await Task.detached { CallSuggester(worked: worked, known: reference.masterCalls) }.value
    }

    // MARK: Messages

    var messages: [ContestMessage] { isRunning ? ContestMessage.running(cqWord: service.definition?.cqWord) : ContestMessage.searching }

    /// What a message key would send now.
    func text(of message: ContestMessage) -> String {
        guard let s = service.session else { return "" }
        return message.filled(["MYCALL": s.callsign, "CALL": call, "NR": number, "EXCH": sentExchange.map(\.value).joined(separator: " ")])
    }

    /// The serial number the next contact gets; "" in a contest without them.
    private var number: String {
        guard let s = service.session, let d = service.definition, d.serial != .none else { return "" }
        return ContestSession.serialText(s.peekSerial(d.serial, band: band ?? ""))
    }

    private var sentExchange: [(field: ContestField, value: String)] {
        guard let s = service.session, let d = service.definition else { return [] }
        let isCw = mode.mode == "CW"
        return d.sentFields(as: s.role).map { f in
            let value = switch f.type {
            case .rst: isCw ? "5NN" : "59"
            case .serial: number
            case .power: ContestCabrillo.sentPower(s.myExchange.power)
            default: s.myExchange[f]
            }
            return (f, value)
        }
    }

    /// Why this message cannot be sent whole; nil when it can. Half a message is worse than none.
    func gap(in message: ContestMessage) -> String? {
        guard let s = service.session else { return "No contest is running." }
        func uses(_ name: String) -> Bool { message.text.contains("{\(name)}") }
        if uses("MYCALL"), s.callsign.nonBlank == nil { return "This contest has no callsign of yours." }
        if uses("CALL"), call.isEmpty { return "Enter a callsign first." }
        if uses("NR"), number.isEmpty { return "This contest has no serial numbers." }
        if uses("EXCH") {
            let sent = sentExchange
            // Only an extra, such as a 10-10 number, may be left out. A name is not marked required, as some never send theirs.
            if let empty = sent.first(where: { ($0.field.required || $0.field.type != .text) && $0.value.nonBlank == nil })?.field {
                return "Your exchange has no \(empty.label). Fill it in under Setup."
            }
            if sent.allSatisfy({ $0.value.nonBlank == nil }) { return "Your exchange is empty. Fill it in under Setup." }
        }
        let text = text(of: message)
        if text.isEmpty { return "This message is empty." }
        return CwText.unsendable(in: text).map { "The keyer cannot send \u{201C}\($0)\u{201D}." }
    }

    /// Sends a function key's message; false when it was not sent. This is the only place that sends,
    /// and only a message button or `press(functionKey:)` calls it.
    @discardableResult func send(key: Int) -> Bool {
        guard let keyer, let m = messages.first(where: { $0.key == key }) else { return false }
        pressedAgain = isSending
        guard !isSending else { return false }
        missing = gap(in: m)
        guard missing == nil, refusal == nil else { return false }
        // Asked for as long as it goes out: on another band, however the radio got there, the rest is not sent.
        keyer.send(text: text(of: m), refusedBy: { [weak self, band] in
            guard let self else { return "The contest is closed." }
            return placeProblem ?? (self.band == band ? nil : "The band has changed.")
        })
        return true
    }

    /// Why no message can be sent now, whichever it is.
    var refusal: String? { keyer?.refusal ?? placeProblem }

    /// Why nothing is sent where the radio is.
    private var placeProblem: String? {
        if service.isChanging { return "The contest is changing." }
        if service.session == nil { return "No contest is running." }
        return band == nil ? radioWarning ?? "Choose a band." : nil
    }

    /// A function key in the entry card; true when it is the card's, whether or not it could send. With the
    /// cursor in no box of the card the key is the keyer strip's, which leaves it alone while text is typed.
    func press(functionKey key: Int, isRepeat: Bool, inBox: Bool) -> Bool {
        guard keyer != nil, inBox, messages.contains(where: { $0.key == key }) else { return false }
        if !isRepeat { send(key: key) }
        return true
    }

    /// Ends the message going out; false when there was none.
    @discardableResult func stopSending() -> Bool { keyer?.stop() ?? false }

    /// For when the entry card, and with it the Stop button and Escape, leaves the screen, or the radio leaves
    /// the frequency. Another's keying is let be.
    func endMessage() { if isSending { stopSending() } }
}
