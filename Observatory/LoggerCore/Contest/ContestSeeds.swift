/// The contests that ship with the logger. Exchange, dupe rule, serials and Cabrillo name are right
/// for each. Points and multipliers are exact for the CQ and ARRL DX contests, WPX, NAQP, the
/// sprints, Sweepstakes and the CWops CWT, and close for the rest: a contest's sponsor rescores
/// every log anyway.
enum ContestSeeds {
    static let all: [ContestDefinition] = cq + arrl + others

    private static let hf = ["160M", "80M", "40M", "20M", "15M", "10M"]
    private static let hfNo160 = ["80M", "40M", "20M", "15M", "10M"]
    private static let hfAnd6 = hf + ["6M"]

    // MARK: CQ

    private static var cq: [ContestDefinition] {
        var list: [ContestDefinition] = []
        for m in ["CW", "SSB"] {
            list.append(make("cq-ww-\(m.lowercased())", "CQ WW DX \(m)", "CQ-WW-\(m)", hf, [m],
                             both: [rst, zone],
                             ContestPoints(default: 1, sameCountry: 0, sameContinent: 1, sameContinentNa: 2, otherContinent: 3),
                             [mult(.dxcc, perBand: true, wae: true), mult(.cqZone, perBand: true)]))
        }
        for m in ["CW", "SSB"] {
            list.append(make("cq-wpx-\(m.lowercased())", "CQ WPX \(m)", "CQ-WPX-\(m)", hf, [m],
                             both: [rst, serial],
                             ContestPoints(default: 1, sameCountry: 1, sameContinent: 1, sameContinentNa: 2, otherContinent: 3,
                                           lowBandFactor: 2),
                             [mult(.wpxPrefix)], serial: .allBand))
        }
        // A DX station's zone is for information only; its multiplier is the country.
        for m in ["CW", "SSB"] {
            var d = make("cq-160-\(m.lowercased())", "CQ 160 \(m)", "CQ-160-\(m)", ["160M"], [m],
                         both: [rst, state("S/P/C").only(.inArea), zone.only(.dx)],
                         ContestPoints(default: 5, sameCountry: 2, otherContinent: 10),
                         [mult(.state), mult(.dxccExceptHome, wae: true)])
            d.homeArea = wve
            list.append(d)
        }
        list.append(make("cq-vhf", "CQ VHF", "CQ-VHF", ["6M", "2M"], ["CW", "SSB", "FM", "FT8"], both: [grid],
                         ContestPoints(byBand: ["6M": 1, "2M": 2]), [mult(.grid, perBand: true)]))
        // Only US and Canadian stations send a state or province.
        var rtty = make("cq-ww-rtty", "CQ WW RTTY", "CQ-WW-RTTY", hfNo160, ["RTTY"], both: [rst, zone, state()],
                        ContestPoints(default: 1, sameCountry: 1, sameContinent: 2, otherContinent: 3),
                        [mult(.dxcc, perBand: true, wae: true), mult(.cqZone, perBand: true), mult(.state, perBand: true)])
        rtty.rcvdExchange = [rst, zone, state().only(.inArea)]
        rtty.homeArea = wve
        list.append(rtty)
        return list
    }

    // MARK: ARRL

    private static var arrl: [ContestDefinition] {
        var list: [ContestDefinition] = []
        // W/VE stations work only DX and count countries; DX stations work only W/VE and count
        // states and provinces. The top-level fields hold both sides, for the entry form.
        for m in ["CW", "SSB"] {
            var d = make("arrl-dx-\(m.lowercased())", "ARRL DX \(m)", "ARRL-DX-\(m)", hf, [m],
                         both: [rst, state().only(.inArea), power.only(.dx)],
                         ContestPoints(default: 3), [mult(.dxcc, perBand: true)])
            d.rcvdExchange = [rst, power.only(.dx), state().only(.inArea)]
            d.homeArea = wve
            d.roles = [
                .inArea: ContestRoleRules(sentExchange: [rst, state()], rcvdExchange: [rst, power],
                                          multiplierRules: [mult(.dxcc, perBand: true)], worksForPoints: .outAreaOnly),
                .dx: ContestRoleRules(sentExchange: [rst, power], rcvdExchange: [rst, state()],
                                      multiplierRules: [mult(.state, perBand: true)], worksForPoints: .inAreaOnly),
            ]
            list.append(d)
        }
        // A multiplier counts once on CW and once on phone. Mexican states count as states.
        var ten = make("arrl-10m", "ARRL 10 Meter", "ARRL-10", ["10M"], ["CW", "SSB"],
                       both: [rst, state("S/P/C").only(.inArea), serial.only(.dx)],
                       byMode(phone: 2, cw: 4), [mult(.state, perMode: true), mult(.dxcc, perMode: true)], serial: .allBand)
        ten.homeArea = wve
        list.append(ten)

        var topBand = make("arrl-160m", "ARRL 160 Meter", "ARRL-160", ["160M"], ["CW"],
                           both: [rst, section.only(.inArea)],
                           ContestPoints(default: 2, dxPoints: 5), [mult(.section), mult(.dxcc)], dupe: .perContest)
        topBand.homeArea = wve
        list.append(topBand)

        var roundup = make("arrl-rtty-roundup", "ARRL RTTY Roundup", "ARRL-RTTY", hfNo160, ["RTTY"],
                           both: [rst, state("S/P/#").only(.inArea), serial.only(.dx)],
                           ContestPoints(), [mult(.state), mult(.dxcc)], dupe: .perBand, serial: .allBand)
        roundup.rcvdExchange = [rst, state().only(.inArea), serial.only(.dx)]
        roundup.homeArea = wve
        list.append(roundup)

        var fieldDay = make("arrl-field-day", "ARRL Field Day", "ARRL-FD", hfAnd6, ["CW", "SSB", "RTTY", "FT8"],
                            both: [text("class", "Cls", 4), section], byMode(phone: 1, cw: 2, digital: 2), [])
        fieldDay.powerMultipliers = ["HIGH": 1, "LOW": 2, "QRP": 5]
        list.append(fieldDay)

        // The objectives change every year, so the operator enters their total.
        var winter = make("winter-field-day", "Winter Field Day", "WFD", hfAnd6, ["CW", "SSB", "RTTY", "FT8"],
                          both: [text("class", "Cat", 4), text("section", "Sec", 5)],
                          byMode(phone: 1, cw: 2, digital: 2), [mult(.bandMode, perBand: true)])
        winter.powerMultipliers = ["HIGH": 1, "LOW": 2, "QRP": 4]
        winter.bonusPointsHint = "WFD objective bonuses (see current WFDA rules)"
        list.append(winter)

        list.append(make("arrl-vhf", "ARRL VHF", "ARRL-VHF", ["6M", "2M", "1.25M", "70CM"], ["CW", "SSB", "FT8"], both: [grid],
                         ContestPoints(byBand: ["6M": 1, "2M": 1, "1.25M": 2, "70CM": 2]), [mult(.grid, perBand: true)]))
        list.append(make("arrl-digital", "ARRL International Digital", "ARRL-DIGITAL", hfAnd6, ["FT8", "FT4"], both: [grid],
                         ContestPoints(distanceKmPerPoint: 500), [mult(.grid, perBand: true)]))
        for m in ["CW", "SSB"] {
            list.append(make("arrl-ss-\(m.lowercased())", "ARRL Sweepstakes \(m)", "ARRL-SS-\(m)", hf, [m],
                             both: [serial, text("prec", "Prec", 2), text("check", "Ck", 3), section],
                             ContestPoints(default: 2), [mult(.section)], dupe: .perContest, serial: .allBand))
        }
        list.append(make("arrl-rookie-roundup", "ARRL Rookie Roundup", "ROOKIE-ROUNDUP", hfNo160, ["CW", "SSB", "RTTY"],
                         both: [name, text("check", "Yr", 4), state("S/P/DX")], ContestPoints(), [mult(.state)]))
        list.append(make("kids-day", "Kids Day", "KIDS-DAY", hfNo160, ["SSB"],
                         both: [name, text("age", "Age", 3, required: false), text("qth", "QTH", 8, required: false)],
                         ContestPoints(), []))
        list.append(make("hpm", "Hiram Percy Maxim Birthday", "HPM", hf, ["CW", "SSB"], both: [rst, section],
                         ContestPoints(), [mult(.section)]))
        return list
    }

    // MARK: Others

    private static var others: [ContestDefinition] {
        var list: [ContestDefinition] = []
        // The worked station's own power also counts, but only the sponsor knows it.
        var stew = make("stew-perry", "Stew Perry Topband", "STEW-PERRY", ["160M"], ["CW"], both: [grid],
                        ContestPoints(distanceKmPerPoint: 500), [])
        stew.powerMultipliers = ["HIGH": 1, "LOW": 1.5, "QRP": 3]
        list.append(stew)
        for m in ["CW", "SSB", "RTTY"] {
            list.append(make("naqp-\(m.lowercased())", "NAQP \(m)", "NAQP-\(m)", m == "RTTY" ? hfNo160 : hf, [m],
                             both: [name, state()], ContestPoints(),
                             [mult(.state, perBand: true), mult(.naCountryExceptHome, perBand: true)], dupe: .perBand))
        }
        for m in ["CW", "SSB", "RTTY"] {
            list.append(make("na-sprint-\(m.lowercased())", "NA Sprint \(m)", "NA-SPRINT-\(m)", ["80M", "40M", "20M"], [m],
                             both: [serial, name, state()], ContestPoints(),
                             [mult(.state), mult(.naCountryExceptHome)], dupe: .perBand, serial: .allBand))
        }
        list.append(make("ten-ten", "10-10 QSO Party", "TEN-TEN", ["10M"], ["CW", "SSB"],
                         both: [name, text("nr", "10-10#", 6, required: false), state("S/P/C")],
                         ContestPoints(default: 1, memberField: "nr", memberPoints: 2), [], dupe: .perContest))
        // Members send their number, others a state, province or country prefix, so the field is
        // plain text. Its key is the column N1MM's call history files keep it in, and not the 10-10
        // number's. The sponsor takes scores, not logs; the Cabrillo name is ADIF's for this contest.
        var cwt = make("cwops-cwt", "CWops CWT", "CWOPS-CWT", hf, ["CW"], both: [requiredName, text("exch1", "Nr/SPC", 6)],
                       ContestPoints(), [mult(.callsign)], dupe: .perBand)
        (cwt.cqWord, cwt.assumesReport, cwt.sessionHours) = ("CWT", true, 1)
        list.append(cwt)
        return list
    }

    // MARK: Pieces

    private static let rst = ContestField(key: "rst", label: "RST", type: .rst, width: 3, required: true)
    private static let serial = ContestField(key: "serial", label: "Nr", type: .serial, width: 5, required: true)
    private static let zone = ContestField(key: "zone", label: "Zone", type: .zone, width: 3, required: true)
    private static let section = ContestField(key: "section", label: "Sec", type: .section, width: 4, required: true)
    private static let grid = ContestField(key: "grid", label: "Grid", type: .grid, width: 6, required: true)
    private static let name = ContestField(key: "name", label: "Name", type: .name, width: 10)
    private static let requiredName = ContestField(key: "name", label: "Name", type: .name, width: 10, required: true)
    private static let power = ContestField(key: "power", label: "Pwr", type: .power, width: 4)
    private static func state(_ label: String = "St") -> ContestField {
        ContestField(key: "state", label: label, type: .state, width: 4, required: true)
    }
    private static func text(_ key: String, _ label: String, _ width: Int, required: Bool = true) -> ContestField {
        ContestField(key: key, label: label, type: .text, width: width, required: required)
    }

    private static let wve = ContestHomeArea(kind: .wve)

    private static func mult(_ source: ContestMultRule.Source, perBand: Bool = false, perMode: Bool = false,
                             wae: Bool? = nil) -> ContestMultRule {
        ContestMultRule(source: source, perBand: perBand, perMode: perMode, wae: wae)
    }

    private static func byMode(phone: Int, cw: Int, digital: Int? = nil) -> ContestPoints {
        var by = ["PH": phone, "CW": cw]
        if let digital { (by["RTTY"], by["DIGI"]) = (digital, digital) }
        return ContestPoints(default: phone, byMode: by)
    }

    private static func make(
        _ id: String, _ name: String, _ cabrillo: String, _ bands: [String], _ modes: [String], both exchange: [ContestField],
        _ points: ContestPoints, _ mults: [ContestMultRule], dupe: ContestDupeRule = .perBandMode,
        serial: ContestSerialMode = .none
    ) -> ContestDefinition {
        ContestDefinition(id: id, name: name, cabrilloName: cabrillo, builtin: true, bands: bands, modes: modes,
                          sentExchange: exchange, rcvdExchange: exchange, qsoPoints: points, multiplierRules: mults,
                          dupeRule: dupe, serial: serial)
    }
}

private extension ContestField {
    func only(_ role: ContestRole) -> ContestField {
        var f = self
        f.appliesTo = role
        return f
    }
}
