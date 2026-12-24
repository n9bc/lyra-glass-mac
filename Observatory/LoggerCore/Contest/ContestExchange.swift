import Foundation

/// Puts a received exchange on a contact, and checks what was typed.
enum ContestExchange {
    /// Sets the country from the call and the exchange from the typed fields, by field key. A field
    /// the worked station does not send is dropped: a state typed before a call turned out to be DX
    /// would claim a multiplier it has no right to.
    static func apply(_ typed: [String: String], to q: inout Qso, definition: ContestDefinition, entity: DxccEntity?) {
        var station = q.station ?? StationInfo()
        (q.country, q.continent, q.dxcc) = (entity?.name, entity?.continent, entity?.dxcc)
        (station.country, station.continent, station.dxcc) = (q.country, q.continent, q.dxcc)
        (station.cqZone, station.ituZone) = (entity?.cqZone, entity?.ituZone)
        (station.latitude, station.longitude) = (entity?.latitude, entity?.longitude)
        q.station = station

        var contest = q.contest ?? ContestInfo()
        // Which side a QSO party station is on shows only in the place it sends.
        contest.rcvdState = typed["state"]?.nonBlank?.uppercased()
        q.contest = contest
        let role = ContestTally.role(in: definition, worked: q)

        var received: [String: String] = [:], inOrder: [String] = []
        for f in definition.rcvdExchange where f.applies(to: role) {
            guard var value = typed[f.key]?.nonBlank else { continue }
            if [.state, .section, .grid].contains(f.type) { value = value.uppercased() }
            received[f.key] = value
            inOrder.append(value)
        }
        contest.rcvdFields = received.isEmpty ? nil : received
        contest.exchange = inOrder.isEmpty ? nil : inOrder.joined(separator: " ")
        contest.serialRcvd = received["serial"]
        contest.rcvdZone = received["zone"]
        contest.rcvdState = received["state"]
        contest.rcvdSection = received["section"]
        contest.rcvdName = received["name"]
        contest.rcvdPower = received["power"]
        contest.rcvdGrid = received["grid"]
        q.contest = contest

        q.rstRcvd = received["rst"] ?? q.rstRcvd
        // The rest of the log reads these. The zone they sent beats the country file's guess.
        if let zone = received["zone"].flatMap(Int.init) { q.station!.cqZone = zone }
        if definition.rcvdExchange.contains(where: { $0.type == .state }) {
            // Scoring falls back to this, so a state corrected away must not linger here.
            q.station!.state = received["state"].flatMap { ContestPlaces.stateNames.contains($0) ? $0 : nil }
        }
        if let grid = received["grid"] { (q.grid, q.station!.grid) = (grid, grid) }
        if let name = received["name"] { (q.name, q.station!.name) = (name, name) }
    }

    /// Why a contact should not be logged as typed; nil when nothing is wrong. Two letters must be
    /// a real state, province or "DX"; a longer place is a county, which is not checked.
    static func problem(_ typed: [String: String], fields: [ContestField]) -> String? {
        for f in fields where f.type == .state {
            if let place = typed[f.key]?.nonBlank?.uppercased(), !isPlace(place) { return "\(place) is not a state or province" }
        }
        return nil
    }

    static func isPlace(_ text: String) -> Bool {
        text.count > 2 || text == "DX" || ContestPlaces.stateNames.contains(text)
    }

    /// Advice only: the ARRL changes its sections now and then, and a real one must stay loggable.
    static func isKnownSection(_ text: String) -> Bool { ContestPlaces.sections.contains(text.trimmed.uppercased()) }
}

/// The places contests count, each list in the order it is shown.
enum ContestPlaces {
    /// The states with DC, then the provinces and territories.
    static let statesAndProvinces = """
        AK AL AR AZ CA CO CT DC DE FL GA HI IA ID IL IN KS KY LA MA MD ME MI MN MO MS MT NC ND NE NH NJ NM NV NY OH OK OR \
        PA RI SC SD TN TX UT VA VT WA WI WV WY AB BC MB NB NL NS NT NU ON PE QC SK YT
        """.split(separator: " ").map(String.init)
    static let stateNames = Set(statesAndProvinces)

    /// ARRL and RAC sections.
    static let sections = """
        CT EMA ME NH RI VT WMA ENY NLI NNJ NNY SNJ WNY DE EPA MDC WPA AL GA KY NC NFL SC SFL TN VA WCF PR VI \
        AR LA MS NM NTX OK STX WTX EB LAX ORG SB SCV SDG SF SJV SV PAC AZ EWA ID MT NV OR UT WWA WY AK MI OH WV \
        IL IN WI CO IA KS MN MO ND NE SD MAR NL QC ONE ONN ONS GTA MB SK AB BC NT
        """.split(separator: " ").map(String.init).sorted()
}
