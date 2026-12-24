import Foundation
import Testing
@testable import Observatory

/// A manual clock: timers fire only when `advance` passes their time, in time order.
@MainActor
final class FakeLP100AScheduler: LP100AScheduler {
    final class Timer: LP100ATimer {
        let at: TimeInterval
        let action: @MainActor () -> Void
        var cancelled = false
        init(at: TimeInterval, action: @escaping @MainActor () -> Void) {
            self.at = at
            self.action = action
        }
        func cancel() { cancelled = true }
    }

    private(set) var time: TimeInterval = 0
    private var timers: [Timer] = []

    var date: Date { Date(timeIntervalSince1970: 1_000_000 + time) }

    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any LP100ATimer {
        let t = Timer(at: time + seconds, action: action)
        timers.append(t)
        return t
    }

    func advance(by seconds: TimeInterval) {
        let end = time + seconds
        while let next = timers.filter({ !$0.cancelled && $0.at <= end + 1e-9 }).min(by: { $0.at < $1.at }) {
            timers.removeAll { $0 === next }
            time = next.at
            next.action()
        }
        time = end
    }
}

@MainActor
final class FakeLP100ALink: LP100ALink {
    var onOpen: (() -> Void)?
    var onBytes: (([UInt8]) -> Void)?
    var onClosed: ((String?) -> Void)?
    private(set) var written: [String] = []
    private(set) var opens = 0
    private(set) var closes = 0
    /// Open succeeds at once unless set.
    var failOpen: String?

    func open() {
        opens += 1
        if let failOpen { onClosed?(failOpen) } else { onOpen?() }
    }

    func close() { closes += 1 }
    func write(_ bytes: [UInt8]) { written.append(String(decoding: bytes, as: UTF8.self)) }

    func reply(_ s: String) { onBytes?(Array(s.utf8)) }
}

private let sample = ";1457.00,49.3,005.0,2,N8LP  ,0,2,61.6,1.02\r\n"

@MainActor
struct LP100AProtocolTests {
    @Test func parsesTheManualsExample() throws {
        let r = try LP100AProtocol.parse(sample).get()
        #expect(r.forwardW == 1457)
        #expect(r.impedanceOhm == 49.3)
        #expect(r.phaseDeg == 5)
        #expect(r.alarmText == "2.0")
        #expect(r.callsign == "N8LP")
        #expect(r.rangeText == "High")
        #expect(r.rangeFullScaleW == 2500)
        #expect(r.modeText == "Tune")
        #expect(r.dBm == 61.6)
        #expect(r.swr == 1.02)
    }

    @Test func derivedValues() throws {
        let r = try LP100AProtocol.parse(";100,50,-30,0,X,1,0,50,2.0").get()
        #expect(abs(r.resistanceOhm - 43.301) < 0.001)
        #expect(abs(r.reactanceOhm + 25) < 0.001)
        #expect(abs(r.gamma! - 1.0 / 3) < 1e-9)
        #expect(abs(r.reflectedW! - 100.0 / 9) < 1e-9)
        #expect(abs(r.returnLossDb! - 9.542) < 0.001)
        #expect(LP100AFormat.rx(r) == "43.3 − j25.0 Ω")
        #expect(LP100AFormat.z(r) == "50.0 Ω ∠ −30.0°")
    }

    @Test func perfectMatchHasNoReturnLoss() throws {
        let r = try LP100AProtocol.parse(";10,50,0,0,X,2,0,40,1.00").get()
        #expect(r.reflectedW == 0)
        #expect(r.returnLossDb == nil)
    }

    @Test func oldFirmwareSendsSevenFields() throws {
        let r = try LP100AProtocol.parse(";12.5,50.1,1.0,0,AB1CD ,2,0").get()
        #expect(r.forwardW == 12.5)
        #expect(r.dBm == nil)
        #expect(r.swr == nil)
        #expect(r.reflectedW == nil)
    }

    @Test func rejectsBadRecords() {
        #expect(LP100AProtocol.parse("1457,49").failureValue == .noLeadingSemicolon)
        #expect(LP100AProtocol.parse(";1,2,3").failureValue == .fieldCount(3))
        #expect(LP100AProtocol.parse(";x,49.3,5,2,N8LP,0,2,61.6,1.02").failureValue == .badField("power"))
        #expect(LP100AProtocol.parse(";1,49.3,5,9,N8LP,0,2,61.6,1.02").failureValue == .badField("alarm"))
        #expect(LP100AProtocol.parse(";1,49.3,5,2,N8LP,3,2,61.6,1.02").failureValue == .badField("range"))
    }

    @Test func unknownModeStillParses() throws {
        let r = try LP100AProtocol.parse(";1,49.3,5,2,N8LP,0,7,61.6,1.02").get()
        #expect(r.modeText == "?")
    }
}

@MainActor
struct LP100AFramerTests {
    @Test func reassemblesSplitReads() {
        var f = LP100AFramer()
        #expect(f.append(Array(";1457.00,49.3,".utf8)).isEmpty)
        #expect(f.append(Array("005.0,2,N8LP  ,0,2,61.6,1.02".utf8)).isEmpty)
        #expect(f.append(Array("\r\n".utf8)) == [";1457.00,49.3,005.0,2,N8LP  ,0,2,61.6,1.02"])
        #expect(!f.hasPending)
    }

    @Test func dropsJunkAndSplitsBackToBackRecords() {
        var f = LP100AFramer()
        let lines = f.append(Array("garbage;1,2,3,0,X,0,0,4,1.1;5,6,7,0,Y,1,0,8,1.2\n".utf8))
        #expect(lines == [";1,2,3,0,X,0,0,4,1.1", ";5,6,7,0,Y,1,0,8,1.2"])
        var g = LP100AFramer()
        #expect(g.append(Array("no semicolon here".utf8)).isEmpty)
        #expect(!g.hasPending)
    }

    @Test func flushTakesAnUnterminatedCompleteRecord() {
        var f = LP100AFramer()
        #expect(f.append(Array(";1,2,3,0,X,0".utf8)).isEmpty)
        #expect(f.flush() == nil)  // not every field yet
        #expect(f.append(Array(",0,4,1.1".utf8)).isEmpty)
        #expect(f.flush() == ";1,2,3,0,X,0,0,4,1.1")
        #expect(!f.hasPending)
    }
}

@MainActor
struct LP100AClientTests {
    private func make() -> (LP100AClient, FakeLP100ALink, FakeLP100AScheduler) {
        let link = FakeLP100ALink()
        let clock = FakeLP100AScheduler()
        return (LP100AClient(link: link, scheduler: clock, pollMs: 80), link, clock)
    }

    @Test func pollsAtOnceThenEveryInterval() {
        let (c, link, clock) = make()
        var readings = 0
        c.onReading = { _ in readings += 1 }
        c.start()
        #expect(link.written == ["P"])
        link.reply(sample)
        clock.advance(by: 0.08)
        #expect(link.written == ["P", "P"])
        link.reply(sample)
        #expect(readings == 2)
    }

    @Test func neverStacksAPollWhileAReplyIsDue() {
        let (c, link, clock) = make()
        c.start()
        clock.advance(by: 0.17)  // two ticks, no reply yet
        #expect(link.written == ["P"])
    }

    @Test func watchdogFreesTheLineAndReportsSilence() {
        let (c, link, clock) = make()
        var silences = 0
        c.onSilence = { silences += 1 }
        c.start()
        clock.advance(by: 0.28)  // interval + 200 ms grace
        #expect(silences == 1)
        clock.advance(by: 0.04)  // next tick finds the line idle
        #expect(link.written == ["P", "P"])
    }

    @Test func commandsWaitForAnIdleLineThenPollAfterSettling() {
        let (c, link, clock) = make()
        c.start()
        c.send(.stepAlarm)
        #expect(link.written == ["P"])  // a reply is due: A waits
        link.reply(sample)
        #expect(link.written == ["P", "A"])
        clock.advance(by: 0.08)  // tick during the settle: skipped
        #expect(link.written == ["P", "A"])
        clock.advance(by: 0.07)  // 150 ms settle
        #expect(link.written == ["P", "A", "P"])
    }

    @Test func queuedCommandsGoOneAtATime() {
        let (c, link, clock) = make()
        c.start()
        c.send(.stepAlarm)
        c.send(.stepPeakMode)
        link.reply(sample)
        clock.advance(by: 0.15)
        link.reply(sample)
        #expect(link.written == ["P", "A", "P", "F"])
    }

    @Test func unterminatedReplyIsTakenAfterAQuietMoment() {
        let (c, link, clock) = make()
        var got: LP100AReading?
        c.onReading = { got = $0 }
        c.start()
        link.reply(";10,50,0,0,X,2,0,40,1.50")
        #expect(got == nil)
        clock.advance(by: LP100AClient.flushQuiet)
        #expect(got?.swr == 1.5)
        clock.advance(by: 0.05)
        #expect(link.written == ["P", "P"])  // the line was freed for the next tick
    }

    @Test func pollIntervalIsClamped() {
        #expect(LP100AClient.interval(10) == 0.05)
        #expect(LP100AClient.interval(80) == 0.08)
        #expect(LP100AClient.interval(99_999) == 5)
    }

    @Test func stopSilencesEverything() {
        let (c, link, clock) = make()
        c.start()
        c.stop()
        clock.advance(by: 1)
        #expect(link.written == ["P"])
        c.send(.stepAlarm)
        #expect(link.written == ["P"])
    }
}

@MainActor
struct LP100AModelTests {
    private func defaults() -> UserDefaults {
        let name = "lp100a.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func make(_ d: UserDefaults? = nil, ports: [String] = ["/dev/cu.usbserial-A1"])
        -> (LP100AModel, FakeLP100AScheduler, () -> FakeLP100ALink?) {
        let clock = FakeLP100AScheduler()
        var last: FakeLP100ALink?
        let m = LP100AModel(defaults: d ?? defaults(), scheduler: clock, now: { clock.date },
                            listPorts: { ports },
                            makeLink: { _ in let l = FakeLP100ALink(); last = l; return l })
        return (m, clock, { last })
    }

    @Test func connectsAndGoesLiveOnTheFirstReading() {
        let (m, _, link) = make()
        m.refreshPorts()
        #expect(m.settings.serialPath == "/dev/cu.usbserial-A1")
        m.connect()
        #expect(m.state == .connecting)
        link()?.reply(sample)
        #expect(m.state == .live)
        #expect(m.reading?.forwardW == 1457)
    }

    @Test func noPortMeansNoConnect() {
        let (m, _, link) = make(ports: [])
        m.refreshPorts()
        #expect(!m.canConnect)
        m.connect()
        #expect(link() == nil)
        #expect(m.state == .off)
    }

    @Test func missedReplyShowsSilentThenReconnectsAfterThreeSeconds() {
        let (m, clock, link) = make()
        m.refreshPorts()
        m.connect()
        let first = link()
        first?.reply(sample)
        clock.advance(by: 0.4)  // next poll at 80 ms, its reply due by 360 ms
        #expect(m.state == .silent)
        clock.advance(by: 3)
        guard case .retrying(_, let secs) = m.state else {
            Issue.record("expected retrying, got \(m.state)")
            return
        }
        #expect(secs == 1)
        #expect(first?.closes ?? 0 >= 1)
        clock.advance(by: 1)
        #expect(link() !== first)
        #expect(m.state == .connecting)
    }

    @Test func backoffDoublesAndCaps() {
        let clock = FakeLP100AScheduler()
        // Every link fails at open.
        let m = LP100AModel(defaults: defaults(), scheduler: clock, now: { clock.date }, listPorts: { [] },
                            makeLink: { _ in let l = FakeLP100ALink(); l.failOpen = "refused"; return l })
        m.settings.transport = .tcp
        m.settings.host = "10.0.0.5"
        m.connect()
        var delays: [Int] = []
        for _ in 0..<7 {
            guard case .retrying(_, let s) = m.state else { break }
            delays.append(s)
            clock.advance(by: Double(s))
        }
        #expect(delays == [1, 2, 4, 8, 16, 30, 30])
        #expect(m.lastError == "refused")
    }

    @Test func disconnectStopsRetrying() {
        let clock = FakeLP100AScheduler()
        var opens = 0
        let m = LP100AModel(defaults: defaults(), scheduler: clock, now: { clock.date }, listPorts: { ["/dev/cu.x"] },
                            makeLink: { _ in opens += 1; let l = FakeLP100ALink(); l.failOpen = "gone"; return l })
        m.refreshPorts()
        m.connect()
        m.disconnect()
        clock.advance(by: 60)
        #expect(opens == 1)
        #expect(m.state == .off)
    }

    @Test func liveSWRNeedsPowerAndALiveLink() {
        let (m, clock, link) = make()
        m.refreshPorts()
        m.connect()
        link()?.reply(";0.10,50,0,0,X,2,0,10,1.30\r")
        #expect(m.liveSWR == nil)  // receive: no power
        link()?.reply(";25,50,0,0,X,2,0,44,1.30\r")
        #expect(m.liveSWR == 1.3)
        clock.advance(by: 0.4)  // the next poll goes unanswered
        #expect(m.liveSWR == nil)
    }

    @Test func meterSWRWinsOverTheRadios() {
        #expect(LP100AModel.preferredSWR(radio: 1.8, meter: 1.2) == 1.2)
        #expect(LP100AModel.preferredSWR(radio: 1.8, meter: nil) == 1.8)
        #expect(LP100AModel.preferredSWR(radio: nil, meter: nil) == nil)
    }

    @Test func meterButtonsSendAAndF() {
        let (m, clock, link) = make()
        m.refreshPorts()
        m.connect()
        link()?.reply(sample)
        m.stepAlarm()
        clock.advance(by: 0.15)
        link()?.reply(sample)
        m.stepPeakMode()
        #expect(link()?.written == ["P", "A", "P", "F"])
    }

    @Test func settingsPersistAndConnectAtLaunch() {
        let d = defaults()
        let (m, _, _) = make(d)
        m.settings.transport = .tcp
        m.settings.host = "192.168.1.50"
        m.settings.port = 10002
        m.settings.pollMs = 120
        m.settings.baud = 38_400
        m.settings.connectAtLaunch = true
        let (again, _, link) = make(d)
        #expect(again.settings == m.settings)
        again.launch()
        #expect(link() != nil)
        #expect(again.wanted)
    }

    @Test func launchDoesNothingByDefault() {
        let (m, _, link) = make()
        m.refreshPorts()
        m.launch()
        #expect(link() == nil)
    }

    @Test func usbPortsSortFirst() {
        #expect(LP100ASerialPorts.sorted(["/dev/cu.Bluetooth-Incoming-Port", "/dev/cu.usbserial-FT1",
                                          "/dev/cu.debug-console"])
                == ["/dev/cu.usbserial-FT1", "/dev/cu.Bluetooth-Incoming-Port", "/dev/cu.debug-console"])
    }

    @Test func theToolTogglesTheDockedMeterNotAWindow() {
        let d = defaults()
        let (m, _, link) = make(d)
        let panels = NativePanels(lp100a: m)
        var changes = 0
        panels.onVisibilityChange = { changes += 1 }
        #expect(panels.handles("LP-100A"))
        #expect(!panels.openNames.contains("LP-100A"))
        #expect(panels.toggle("LP-100A"))
        #expect(m.settings.docked && changes == 1)
        #expect(panels.openNames.contains("LP-100A"))
        // Showing the meter looks for ports but connects nothing.
        #expect(m.ports == ["/dev/cu.usbserial-A1"] && link() == nil)
        // Remembered across launches.
        #expect(LP100AModel(defaults: d).settings.docked)
        panels.toggle("LP-100A")
        #expect(!m.settings.docked && changes == 2 && !panels.openNames.contains("LP-100A"))
    }

    @Test func consoleListsTheMeterOnce() {
        #expect(NativePanels.mergeTools(["Tuner"]) == ["Tuner", "LP-100A", "CW Skim"] + LoggerPanels.names)
        #expect(NativePanels.mergeTools(["LP-100A", "Tuner"]) == ["LP-100A", "Tuner", "CW Skim"] + LoggerPanels.names)
        #expect(NativePanels.nativeNames.contains("LP-100A"))
    }
}

extension Result {
    fileprivate var failureValue: Failure? {
        if case .failure(let e) = self { return e }
        return nil
    }
}

@MainActor
struct LP100ADisplayTests {
    @Test func autoScaleLeavesHeadroom() {
        #expect(LP100AMeterMath.autoScale(peak: 0) == 5)
        #expect(LP100AMeterMath.autoScale(peak: 5) == 10)
        #expect(LP100AMeterMath.autoScale(peak: 87) == 100)
        #expect(LP100AMeterMath.autoScale(peak: 1457) == 2500)
        #expect(LP100AMeterMath.autoScale(peak: 9999) == 2500)
        #expect(LP100AMeterMath.scaleTitle(0) == "Auto")
        #expect(LP100AMeterMath.scaleTitle(1000) == "1 kW")
        #expect(LP100AMeterMath.scaleTitle(250) == "250 W")
    }

    @Test func swrScaleIsLogarithmic() {
        #expect(LP100AMeterMath.swrFraction(nil) == 0)
        #expect(LP100AMeterMath.swrFraction(1) == 0)
        #expect(abs(LP100AMeterMath.swrFraction(2) - 0.30103) < 1e-4)
        #expect(LP100AMeterMath.swrFraction(10) == 1)
        #expect(LP100AMeterMath.swrFraction(50) == 1)
    }

    @Test func barColoursRunBlueToRed() {
        #expect(LP100AMeterMath.hue(0) == 0.62)
        #expect(LP100AMeterMath.hue(1) == 0)
        #expect(LP100AMeterMath.hue(2) == 0)
    }

    @Test func swrWords() {
        #expect(LP100AMeterMath.swrWord(1.1) == "Excellent")
        #expect(LP100AMeterMath.swrWord(1.5) == "Good")
        #expect(LP100AMeterMath.swrWord(2.0) == "Fair")
        #expect(LP100AMeterMath.swrWord(2.6) == "Poor")
        #expect(LP100AMeterMath.swrWord(4) == "High")
        #expect(LP100AMeterMath.swrWord(nil) == "No reading")
    }

    @Test func keyedAverageIgnoresReceive() {
        #expect(LP100AMeterMath.keyedAverage([0, 0.1, 10, 20]) == 15)
        #expect(LP100AMeterMath.keyedAverage([0, 0.2]) == nil)
        #expect(LP100AMeterMath.frequencyText(14_200_000) == "14.200 MHz")
        #expect(LP100AMeterMath.frequencyText(nil) == "—")
    }

    @Test func crossNeedlesMeetOnTheirSwrLine() {
        let g = CrossNeedleGeometry(w: 480, h: 300)
        // At SWR 2, Γ = 1/3; reflected travel = forward travel · Γ / √0.2.
        let tf = 0.7, tr = tf * (1.0 / 3) / sqrt(0.2)
        let cross = g.crossing(forward: tf, reflected: tr)!
        let line = g.swrLine(2, steps: 85)
        #expect(line.contains { abs($0.x - cross.x) < 0.5 && abs($0.y - cross.y) < 0.5 })
        // The crossing lies on both needles' lines: inside the face for a normal reading.
        #expect(cross.x > 0 && cross.x < 480 && cross.y > 0 && cross.y < 300)
        #expect(CrossNeedleGeometry.travel(25, full: 100) == 0.5)
        #expect(CrossNeedleGeometry.travel(1000, full: 100) == 1.04)
    }

    @Test func historyKeepsOneMinuteAndScalesAuto() {
        let clock = FakeLP100AScheduler()
        var link: FakeLP100ALink?
        let name = "lp100a.tests.\(UUID().uuidString)"
        let m = LP100AModel(defaults: UserDefaults(suiteName: name)!, scheduler: clock, now: { clock.date },
                            listPorts: { ["/dev/cu.x"] }, makeLink: { _ in let l = FakeLP100ALink(); link = l; return l })
        m.refreshPorts()
        m.connect()
        link?.reply(";40,50,0,0,X,2,0,46,1.10\r")
        clock.advance(by: 30)
        link?.reply(";5,50,0,0,X,2,0,37,1.10\r")
        #expect(m.peakW == 40)
        #expect(m.averageW == 22.5)
        #expect(m.fullScaleW == 50)
        clock.advance(by: 31)
        link?.reply(";5,50,0,0,X,2,0,37,1.10\r")
        #expect(m.peakW == 5)  // the 40 W reading aged out
        #expect(m.fullScaleW == 10)
        m.settings.scaleW = 250
        #expect(m.fullScaleW == 250)
        UserDefaults().removePersistentDomain(forName: name)
    }

    @Test func peakModeChipStepsTheRightNumberOfTimes() {
        let clock = FakeLP100AScheduler()
        var link: FakeLP100ALink?
        let m = LP100AModel(defaults: UserDefaults(suiteName: "lp100a.tests.\(UUID().uuidString)")!, scheduler: clock,
                            now: { clock.date }, listPorts: { ["/dev/cu.x"] },
                            makeLink: { _ in let l = FakeLP100ALink(); link = l; return l })
        m.refreshPorts()
        m.connect()
        link?.reply(";5,50,0,0,X,2,1,37,1.10\r")  // Peak hold
        m.selectPeakMode(0)  // Peak → Tune → Avg: two steps
        clock.advance(by: 0.15)
        link?.reply(";5,50,0,0,X,2,2,37,1.10\r")
        clock.advance(by: 0.15)
        #expect(link?.written == ["P", "F", "P", "F", "P"])
        m.selectPeakMode(2)  // reading says Tune already: nothing
        #expect(link?.written.count == 5)
    }

    @Test func styleAndScalePersist() {
        let name = "lp100a.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        let m = LP100AModel(defaults: d, listPorts: { [] })
        #expect(m.settings.style == .dashboard)
        m.settings.style = .crossNeedle
        m.settings.scaleW = 100
        let again = LP100AModel(defaults: d, listPorts: { [] })
        #expect(again.settings.style == .crossNeedle)
        #expect(again.settings.scaleW == 100)
        d.removePersistentDomain(forName: name)
    }
}
