import Foundation
import SwiftUI
import Testing
@testable import Observatory

/// The contest rate a minute and the bars of its graph.
struct ContestRateTests {
    private static let start = UtcTime.make(2026, 12, 23, 13)

    /// Contacts so many minutes after the start; the `dupes` are places in that list.
    private func log(_ minutes: [Double], dupes: Set<Int> = [], start: Date = start) -> ContestRateLog {
        ContestRateLog(minutes.enumerated().map { i, m in
            var q = Qso(callsign: "K\(i)ABC", qsoDate: start + m * 60, timeOn: UtcTime.hhmmss(start + m * 60), band: "20m", mode: "CW")
            q.contest = ContestInfo(contestId: "cwt", sessionId: "s")
            q.contest!.isDupe = dupes.contains(i)
            return q
        }, startedAt: start)
    }
    private func counts(_ log: ContestRateLog, _ step: ContestRateStep = .five, _ count: Int = 12, at minute: Double) -> [Int] {
        log.bars(step, count: count, now: log.startedAt + minute * 60).map(\.count)
    }

    // MARK: The rate

    @Test func aSteadyRunShowsItsRate() {
        // One every half minute for an hour.
        let r = log((0..<120).map { Double($0) / 2 })
        #expect(r.perMinute(now: Self.start + 3599) == 2)
    }

    @Test func eachContactIsATenthAndItFallsToNothing() {
        let r = log([0, 40, 42, 44, 46, 48])
        let falling = [48.0, 51, 53, 55, 57, 59].map { r.perMinute(now: Self.start + $0 * 60) }
        #expect(falling == [0.5, 0.4, 0.3, 0.2, 0.1, 0])
    }

    @Test func aSessionJustStartedIsMeasuredFromItsStart() {
        let r = log([1, 2, 3, 4])
        #expect(r.perMinute(now: Self.start + 240) == 1)
        #expect(r.perMinute(now: Self.start + 480) == 0.5)
        // Six seconds in, one contact is one a minute, not ten.
        #expect(log([0.05]).perMinute(now: Self.start + 6) == 1)
        #expect(log([]).perMinute(now: Self.start) == 0)
    }

    @Test func aTimeRoundedToJustAfterNowCounts() {
        #expect(log([20.00001]).perMinute(now: Self.start + 1200) == 0.1)
    }

    // MARK: The bars

    @Test func stepsStartOnTheClock() {
        let r = ContestRateLog([], startedAt: Self.start)
        let five = r.bars(.five, count: 12, now: Self.start + 43 * 60 + 12)
        #expect(five.count == 12 && UtcTime.hhmm(five[0].start) == "1245" && UtcTime.hhmm(five[11].start) == "1340")
        #expect(five.map(\.isRunning) == Array(repeating: false, count: 11) + [true])
        let ten = r.bars(.ten, count: 12, now: Self.start + 43 * 60 + 12)
        #expect(UtcTime.hhmm(ten[0].start) == "1150" && UtcTime.hhmm(ten[11].start) == "1340")
        // On the minute itself a new step begins.
        #expect(UtcTime.hhmm(r.bars(.five, count: 1, now: Self.start + 300)[0].start) == "1305")
    }

    @Test func eachContactFallsInOneStepAndEmptyOnesStay() {
        let r = log([0, 1, 4.99, 5, 21, 22])
        #expect(counts(r, .five, 5, at: 23) == [3, 1, 0, 0, 2])
        #expect(counts(r, .ten, 3, at: 23) == [4, 0, 2])
    }

    @Test func duplicatesDoNotCount() {
        let r = log([1, 2, 3], dupes: [1])
        #expect(counts(r, .five, 1, at: 4) == [2])
        #expect(r.perMinute(now: Self.start + 240) == 0.5)
    }

    /// The hour and the last ten go by the same contacts as the bars.
    @Test func theOtherRatesLeaveDuplicatesOutToo() {
        let r = log((0..<12).map { Double($0) * 5 }, dupes: [3, 4, 11]).rates(qsos: 9, now: Self.start + 3600)
        #expect(r.lastHour == 9 && r.lastTen == 9 && r.average == 9 && r.elapsed == "1:00:00")
    }

    @Test func theLastHourIsExactlyThat() {
        func hour(_ minutes: [Double], at minute: Double) -> Int { log(minutes).rates(qsos: 0, now: Self.start + minute * 60).lastHour }
        #expect(hour([0, 1, 2, 61], at: 60) == 3)
        #expect(hour([0, 1, 2, 61], at: 61) == 3)
        #expect(hour([0, 1, 2, 61], at: 62.5) == 1)
        #expect(hour([], at: 5) == 0 && hour([20.00001], at: 20) == 1)
    }

    /// Dated by a clock that is ahead, or corrected: it shows once its time has come.
    @Test func aContactDatedAheadWaits() {
        #expect(log([1, 2, 300]).rates(qsos: 3, now: Self.start + 11 * 60).lastTen == 12)
        let r = log([1, 4])
        #expect(counts(r, .five, 1, at: 3) == [1])
        #expect(counts(r, .five, 1, at: 4) == [2])
        // The graph is drawn again only when it would differ.
        func graph(_ minute: Double) -> ContestRateGraph { ContestRateGraph(log: r, step: .five, now: Self.start + minute * 60) }
        #expect(graph(2) == graph(3) && graph(3) != graph(4) && graph(4) == graph(4.9) && graph(4.9) != graph(5))
        #expect(graph(3).bars(1).map(\.count) == [1] && graph(4).bars(2).map(\.count) == [0, 2] && graph(6).bars(2).map(\.count) == [2, 0])
    }

    @Test func aContactBeforeTheStartOrOutOfOrderIsCountedWhereItWasMade() {
        let r = log([8, -3, 2])
        #expect(counts(r, .five, 3, at: 9) == [1, 1, 1])
        // Measured from the early contact while it is in the ten minutes, then from the start.
        #expect(r.perMinute(now: Self.start + 6 * 60) == 2 / 9.0)
        #expect(r.perMinute(now: Self.start + 8 * 60) == 2 / 8.0)
    }

    @Test func aSessionOverMidnight() {
        let start = UtcTime.make(2026, 12, 23, 23, 45)
        let r = log([1, 14, 16, 17, 22], start: start)
        let bars = r.bars(.five, count: 5, now: start + 23 * 60)
        #expect(bars.map { UtcTime.hhmm($0.start) } == ["2345", "2350", "2355", "0000", "0005"])
        #expect(bars.map(\.count) == [1, 0, 1, 2, 1])
        #expect(bars[2].time == "2355 to 0000 UTC")
    }

    @Test func aOneHourSessionFitsTheGraph() {
        let r = log((0..<90).map { Double($0) / 1.5 })
        let bars = counts(r, at: 59.9)
        #expect(bars.reduce(0, +) == 90 && bars.count == 12 && bars.allSatisfy { (7...8).contains($0) })
    }

    @Test func aBarSaysItsTimeAndCount() {
        let bars = log([1, 6, 7]).bars(.five, count: 2, now: Self.start + 8 * 60)
        #expect(bars.map(\.time) == ["1300 to 1305 UTC", "1305 to 1310 UTC"])
        #expect(bars.map(\.text) == ["1 contact", "2 contacts so far"])
    }

    @Test(arguments: [(0, 4), (4, 4), (5, 6), (9, 10), (13, 16), (21, 30), (31, 40), (95, 100)])
    func theScaleHasAWholeMiddle(most: Int, top: Int) {
        let bar = ContestRateBar(start: Self.start, end: Self.start + 300, count: most, isRunning: false)
        #expect(ContestRateBar.top([bar]) == top)
    }

    // MARK: The log and the setting

    /// The bars follow the log, so a deleted or corrected contact changes them.
    @MainActor @Test func aDeletedContactLeavesItsBar() async throws {
        let b = try ContestBench()
        try await b.service.start("cwops-cwt")
        func bars() -> Int {
            ContestRateLog(b.service.contacts, startedAt: b.service.session!.startedAt).bars(.five, count: 12, now: b.service.now).map(\.count).reduce(0, +)
        }
        #expect(bars() == 0)
        let first = try await b.log("K1ABC", ["name": "JOHN", "exch1": "1"])
        try await b.log("K2ABC", ["name": "JOHN", "exch1": "2"])
        try await b.log("K2ABC", ["name": "JOHN", "exch1": "2"])
        #expect(bars() == 2 && b.service.totals.qsos == 2)
        try await b.service.remove(first.id)
        #expect(bars() == 1)
    }

    @MainActor @Test func theStepIsRemembered() throws {
        let name = "ContestRateTests", store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        #expect(AppStorage(wrappedValue: ContestRateStep.five, ContestRateStep.key, store: store).wrappedValue == .five)
        AppStorage(wrappedValue: ContestRateStep.five, ContestRateStep.key, store: store).wrappedValue = .ten
        #expect(AppStorage(wrappedValue: ContestRateStep.five, ContestRateStep.key, store: store).wrappedValue == .ten)
        // A step that no longer exists falls back.
        store.set(7, forKey: ContestRateStep.key)
        #expect(AppStorage(wrappedValue: ContestRateStep.five, ContestRateStep.key, store: store).wrappedValue == .five)
    }

    // MARK: Its place on the card

    @Test func theGraphWaitsForRoom() {
        // Under what is there: a gap, its title's row and bars tall enough to read.
        #expect(ContestRateGraph.height(visible: 400, used: 300, hosted: true) == 62)
        #expect(ContestRateGraph.height(visible: 399, used: 300, hosted: true) == nil)
        #expect(ContestRateGraph.height(visible: 900, used: 300, hosted: true) == 130)
        #expect(ContestRateGraph.height(visible: 400, used: 300, hosted: false) == nil)
        #expect(ContestRateGraph.height(visible: 0, used: 0, hosted: true) == nil)
    }

    /// Contest Entry at the sizes the owner's saved layouts give it, in its own points: "Contest CW Wide",
    /// "Contesting" and "Run". Whatever the graph draws must be under everything else in the right column.
    @MainActor @Test(arguments: [(884, 614), (982, 564), (1030, 537)], ["cwops-cwt", "cq-ww-cw"])
    func theGraphMovesAndCoversNothing(size: (width: Int, height: Int), contest: String) async throws {
        let b = try ContestBench()
        try await b.service.start(contest, exchange: ContestMyExchange(cqZone: 4, name: "BRENT"))
        for c in ContestServiceTests.recorded { try await b.log(c.call, band: c.band, ["name": "JOHN", "exch1": "WI", "rst": "599", "zone": c.zone]) }
        let radio = FakeRadio()
        radio.reading = RadioReading(connected: true, frequencyHz: 14_025_300, mode: "CWU", transmitting: false)
        let model = ContestEntryModel(service: b.service, radio: radio, pause: .zero)
        // As in Lyra Glass, whose color scheme makes the cards plain sections.
        LoggerLook.shared.scheme = .init(accent: .cyan, glassTop: .gray, glassBottom: .black)
        defer { LoggerLook.shared.scheme = nil }
        /// The panel offered `height`, with whatever goes past that drawn too.
        func panel(offered height: Int) -> some View {
            ContestPanelView(model: model).scrollClipDisabled().scrollIndicators(.never).environment(\.loggerHostTitle, "Contest Entry")
                .frame(width: CGFloat(size.width), height: CGFloat(height))
                .frame(width: CGFloat(size.width), height: CGFloat(size.height), alignment: .top).background(.black)
        }
        // One panel, resized, as in the app.
        let host = NSHostingView(rootView: panel(offered: 200))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let window = SharpestScreenWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        func draw(offered height: Int) throws -> NSBitmapImageRep {
            host.rootView = panel(offered: height)
            // Laid out until it settles, and not by running the main loop: another test could change the colors then.
            for _ in 0..<10 { host.layoutSubtreeIfNeeded() }
            // A blinking cursor could differ between the two.
            window.makeFirstResponder(nil)
            for _ in 0..<10 { host.layoutSubtreeIfNeeded() }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return rep
        }
        // Offered this little there is no room for the graph.
        let without = try draw(offered: 200), with = try draw(offered: size.height), again = try draw(offered: 200)
        func pixels(_ rep: NSBitmapImageRep) -> [UInt8] { Array(UnsafeBufferPointer(start: rep.bitmapData, count: rep.bytesPerRow * rep.pixelsHigh)) }
        let old = pixels(without), new = pixels(with), row = with.bytesPerRow, pixel = with.bitsPerPixel / 8
        try #require(!old.isEmpty && old.count == new.count && with.bitsPerSample == 8 && pixel == 4)
        #expect(pixels(again) == old, "the graph left its mark")
        let scale = with.pixelsWide / size.width, column = (size.width - 330) * scale
        // Red, green and blue; the alpha is before or after them.
        let colors = with.bitmapFormat.contains(.alphaFirst) ? 1..<4 : 0..<3
        // More than the black behind it all.
        let lastLit: Int? = (0..<with.pixelsHigh).last { (y: Int) -> Bool in
            (column..<with.pixelsWide).contains { (x: Int) -> Bool in colors.contains { old[y * row + x * pixel + $0] > 12 } }
        }
        let lastBefore: Int = lastLit ?? 0
        var changed = CGRect.null
        for y in 0..<with.pixelsHigh where old[y * row..<(y + 1) * row] != new[y * row..<(y + 1) * row] {
            for x in 0..<with.pixelsWide {
                let at = y * row + x * pixel
                if old[at..<at + pixel] != new[at..<at + pixel] { changed = changed.union(CGRect(x: x, y: y, width: 1, height: 1)) }
            }
        }
        #expect(lastBefore > 0)
        // The CWT leaves room for it at each of these sizes; the zones and countries of CQ WW do not.
        #expect(changed.isNull == (contest == "cq-ww-cw"), "changed \(changed), the others end at \(lastBefore)")
        guard !changed.isNull else { return }
        #expect(Int(changed.minX) >= column && Int(changed.minY) > lastBefore)
        #expect(Int(changed.maxY) < with.pixelsHigh)
    }
}

/// A window that is never shown counts as one on a plain screen. The system measures its own controls, such as Run and
/// Search, for the sharpest screen there is until they are in a window, and once more for that window's screen some time
/// later. With a sharp screen connected they would then grow by a point between two pictures.
private final class SharpestScreenWindow: NSWindow {
    override var backingScaleFactor: CGFloat { NSScreen.screens.map(\.backingScaleFactor).max() ?? super.backingScaleFactor }
}
