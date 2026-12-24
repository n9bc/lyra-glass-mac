import Foundation

extension WsjtxLoggedQso {
    /// The contact to log; nil without a usable callsign. The country file names the entity, as it
    /// does for a contact typed by hand.
    func contact(cty: CtyDatabase, now: Date) -> QsoDraft? {
        guard let call = dxCall?.nonBlank?.uppercased(), (3...20).contains(call.count),
              call.allSatisfy({ $0.isASCIIDigit || $0.isASCIILetter || $0 == "/" }) else { return nil }
        var d = QsoDraft(callsign: call, date: timeOn ?? timeOff ?? now, mode: mode?.nonBlank?.uppercased() ?? "FT8")
        if let txHz {
            d.frequencyKhz = LogFrequency.khz(hz: txHz)
            let band = BandHelper.band(hz: txHz)
            if band != BandHelper.unknown { d.band = band }
        }
        (d.rstSent, d.rstRcvd) = (Self.line(reportSent), Self.line(reportReceived))
        (d.name, d.grid, d.comment) = (Self.line(name), Self.line(dxGrid), Self.line(comments))
        if let e = cty.lookup(call) {
            (d.country, d.dxcc, d.continent, d.cqZone, d.ituZone) = (e.name, e.dxcc, e.continent, e.cqZone, e.ituZone)
        }
        return d
    }

    /// What has no box in the form but a field in ADIF.
    func addDetails(to q: inout Qso) {
        q.radioSource = Self.line(id) ?? "WSJT-X"
        q.adifExtra["PROP_MODE"] = Self.line(propagationMode)?.uppercased()
        q.adifExtra["STX_STRING"] = Self.line(exchangeSent)
        q.adifExtra["SRX_STRING"] = Self.line(exchangeReceived)
        // ADIF wants a bare number of watts here; the program's box takes any text.
        q.adifExtra["TX_PWR"] = Self.line(txPower).flatMap { Double($0) == nil ? nil : $0 }
    }

    /// Text from the network as one ordinary line.
    private static func line(_ s: String?) -> String? {
        s.map { String(String.UnicodeScalarView($0.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })) }?.nonBlank
    }
}
