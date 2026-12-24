import Foundation
import Testing
@testable import Observatory

/// Ported from decodeAlertEngine.test.ts.
@Suite struct DecodeAlertsTests {
    typealias Rule = LoggerSettings.DecodeAlerts.Rule
    let now = UtcTime.make(2026, 7, 15, 20)

    private func heard(_ call: String = "W1ABC", _ change: (inout WsjtxHeard) -> Void = { _ in }) -> WsjtxHeard {
        var h = WsjtxHeard(callsign: call, cq: "CQ", mode: "FT8", frequencyHz: 14_075_500, band: "20m", heardAt: now,
                           decode: WsjtxDecode(id: "MSHV", isNew: true, msSinceMidnight: 0, snr: -10, deltaTime: 0, deltaHz: 1500))
        change(&h)
        return h
    }
    private func newGrid(_ call: String = "W1ABC", _ change: (inout WsjtxHeard) -> Void = { _ in }) -> WsjtxHeard {
        heard(call) { $0.verdict.grid = .new; change(&$0) }
    }
    private func rule(_ change: (inout Rule) -> Void = { _ in }) -> Rule {
        var r = Rule()
        change(&r)
        return r
    }
    private func gridRule(_ change: (inout Rule) -> Void = { _ in }) -> Rule { rule { $0.newGrid = true; change(&$0) } }

    @Test(arguments: [("W6ABC", 6), ("K1ABC", 1), ("N0XYZ", 0), ("AA1AA", 1), ("W1ABC/6", 6), ("VE3ABC", nil), ("DL1XYZ", nil),
                      // Not in the original: Pakistan and Bahrain begin with an A, and a German can be portable 6.
                      ("AP2ABC", nil), ("A92AA", nil), ("DL1XYZ/6", nil)] as [(String, Int?)])
    func callArea(_ call: String, area: Int?) { #expect(UsCallArea.of(call) == area) }

    @Test func aRuleNeedsANeedItAsksFor() {
        #expect(gridRule().need(for: newGrid()) == "New grid")
        #expect(gridRule().need(for: heard { $0.verdict.grid = .newOnBand }) == "New grid")
        #expect(rule().need(for: newGrid()) == nil)
        #expect(gridRule().need(for: heard { $0.verdict.entity = .worked }) == nil)
        #expect(rule { $0.newDxcc = true }.need(for: heard { $0.verdict.entity = .newDxcc }) == "New DXCC")
        #expect(rule { $0.newBand = true }.need(for: heard { $0.verdict.entity = .newBand }) == "New band")
        #expect(rule { $0.newZone = true }.need(for: heard { $0.verdict.zone = .newOnBand }) == "New zone")
        #expect(gridRule { $0.enabled = false }.need(for: newGrid()) == nil)
    }

    @Test func everyListThatIsSetMustMatch() {
        func match(_ h: WsjtxHeard, _ change: (inout Rule) -> Void) -> Bool { gridRule(change).need(for: h) != nil }
        #expect(match(newGrid { $0.continent = "NA" }) { $0.continents = ["NA"] })
        #expect(!match(newGrid { $0.continent = "EU" }) { $0.continents = ["NA"] })
        #expect(!match(newGrid()) { $0.continents = ["NA"] }, "an unknown continent is not a match")
        #expect(match(newGrid { $0.country = "Japan" }) { $0.dxccEntities = ["japan"] })
        #expect(match(newGrid("W6ABC")) { $0.callAreas = [6] } && !match(newGrid("W1ABC")) { $0.callAreas = [6] })
        #expect(match(newGrid("W1ABC")) { $0.prefixes = ["w"] } && !match(newGrid("K1ABC")) { $0.prefixes = ["W"] })
        #expect(match(newGrid("VE3/W1ABC")) { $0.prefixes = ["W"] }, "by the home call")
        #expect(match(newGrid { $0.grid = "EM79" }) { $0.gridFields = ["EM"] } && !match(newGrid { $0.grid = "FN42" }) { $0.gridFields = ["EM"] })
        #expect(match(newGrid()) { $0.bands = ["20m"] } && !match(newGrid { $0.band = "40m" }) { $0.bands = ["20m"] })
        #expect(!match(newGrid { $0.mode = "FT4" }) { $0.modes = ["FT8"] })
        let both: (inout Rule) -> Void = { $0.continents = ["NA"]; $0.bands = ["20m"] }
        #expect(match(newGrid { $0.continent = "NA" }, both) && !match(newGrid { ($0.continent, $0.band) = ("NA", "40m") }, both))
    }

    @Test func aRepeatWaitsForTheCooldown() throws {
        var alerts = DecodeAlerts()
        var s = LoggerSettings.DecodeAlerts()
        let first = gridRule { $0.cooldownMinutes = 10 }, second = gridRule { $0.cooldownMinutes = 0 }
        s.rules = [rule { $0.newDxcc = true }, first, second]
        func fire(_ h: WsjtxHeard, after seconds: Double) -> (alert: DecodeAlert, rule: Rule)? { alerts.alert(for: h, settings: s, now: now + seconds) }
        #expect(fire(newGrid(), after: 0) == nil, "alerts are off")
        s.enabled = true
        let hit = try #require(fire(newGrid { ($0.grid, $0.country) = ("FN42", "United States") }, after: 0))
        #expect(hit.rule.id == first.id && hit.alert.text == "New grid: W1ABC · FN42 · United States · 20m")
        #expect(hit.alert.speech == "New grid. W 1 A B C.")
        #expect(fire(newGrid(), after: 599) == nil, "cooling down, and the next rule does not step in")
        #expect(fire(newGrid("K1ABC"), after: 599) != nil)
        #expect(fire(newGrid(), after: 600) != nil)
    }

    @Test func whatIsRememberedHasALimit() {
        var alerts = DecodeAlerts()
        let s = LoggerSettings.DecodeAlerts(enabled: true, rules: [gridRule { $0.cooldownMinutes = 240 }])
        func fire(_ call: String, after seconds: Int) -> Bool { alerts.alert(for: newGrid(call), settings: s, now: now + Double(seconds)) != nil }
        // All inside the cooldown, so none is dropped for its age.
        for n in 0..<DecodeAlerts.limit + 50 { #expect(fire("K1A\(n)", after: n)) }
        #expect(alerts.fired.count == DecodeAlerts.limit)
        #expect(!fire("K1A\(DecodeAlerts.limit + 49)", after: 3000), "the newest are still held back")
        #expect(!fire("K1A50", after: 3000) && fire("K1A0", after: 3000), "the oldest went first")
        #expect(fire("K2ABC", after: 20_000) && alerts.fired.count == 1, "and the old go together once their time is up")
    }
}
