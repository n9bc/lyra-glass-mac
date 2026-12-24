import Foundation
import Testing
@testable import Observatory

@Suite("Log History") @MainActor
struct LogHistoryModelTests {
    let clock = TestClock()
    let store: QsoStore
    let book: LogBook
    let settings = LoggerSettingsStore(url: nil)
    let model: LogHistoryModel

    init() throws {
        store = try LoggerTest.store(now: clock.read)
        book = LogBook(store: store, now: clock.read)
        model = LogHistoryModel(book: book, settings: settings)
    }

    /// Shows the window on a log of these calls, the first one newest.
    @discardableResult private func open(_ calls: String...) async throws -> [Qso] {
        let added = try await store.createBulk(calls.enumerated().map {
            LoggerTest.qso($1, mode: "CW", date: UtcTime.make(2026, 7, 22, 12) - Double($0) * 3600)
        })
        model.setShown(true)
        await model.settled()
        return added
    }

    // MARK: The list

    @Test func nothingLoadsUntilTheWindowOpens() async throws {
        try await store.create(LoggerTest.qso())
        model.refresh()
        await model.settled()
        #expect(!model.hasLoaded && model.rows.isEmpty)
        model.setShown(true)
        await model.settled()
        #expect(model.rows.count == 1)
    }

    /// Ported from QsoLoggedEventRowTests: a logged contact brings its own row to an open list.
    @Test func aLoggedContactAppearsAsStored() async throws {
        try await open("K1ABC")
        let logged = try await book.log(QsoDraft(callsign: "w1aw", date: UtcTime.make(2026, 8, 1), band: "20m", mode: "CW"))
        #expect(try await LoggerTest.eventually { model.rows.first == logged })
        #expect(logged.callsign == "W1AW" && !logged.id.isEmpty)
        #expect(model.total == 2 && model.statistics.totalQsos == 2)
    }

    @Test func aNewFilterDropsTheSelection() async throws {
        let q = try await open("W1AW", "K2XY")
        model.selection = [q[0].id]
        model.filter.callsign = "k2"
        #expect(model.selection.isEmpty)
        await model.settled()
        #expect(model.rows.map(\.callsign) == ["K2XY"])
        #expect(model.total == 2)
        model.clearFilter()
        await model.settled()
        #expect(model.rows.count == 2)
    }

    @Test func aContactDeletedElsewhereLeavesTheSelection() async throws {
        let q = try await open("W1AW", "K2XY")
        model.selection = Set(q.map(\.id))
        try await store.delete(q[0].id)
        #expect(try await LoggerTest.eventually { model.selection == [q[1].id] })
    }

    @Test func theCallFilterFollowsLogEntryWhenAsked() async throws {
        try await open("W1AW", "K2XY")
        model.entryCallChanged(to: "W1")
        #expect(model.filter.callsign == "W1")
        model.entryCallChanged(to: "")
        #expect(model.filter.isEmpty)
        model.followsEntry = false
        #expect(!settings.current.entry.filterHistory)
        model.entryCallChanged(to: "W1")
        #expect(model.filter.isEmpty)
    }

    @Test func onlyANewOrderOrFilterRedrawsTheList() async throws {
        let q = try await open("W1AW", "K2XY")
        let first = model.arrangement
        #expect(await model.commit("Hiram", to: .name, of: q[0]))
        #expect(model.arrangement == first)
        model.sort = [LogSort(column: .call)]
        await model.settled()
        #expect(model.arrangement == first + 1)
        #expect(model.rows.map(\.callsign) == ["K2XY", "W1AW"])
    }

    @Test func pickingARowOffersItsCall() async throws {
        let q = try await open("W1AW")
        var picked: [String] = []
        model.onPick = { picked.append($0) }
        model.pick(q[0].id)
        #expect(picked == ["W1AW"])
    }

    @Test func anExportTakesTheSelectionOrElseEveryMatch() async throws {
        let q = try await open("W1AW", "K2XY", "W1ZZ")
        model.filter.callsign = "W1"
        await model.settled()
        #expect(model.exportIds == [q[0].id, q[2].id])
        model.selection = [q[2].id]
        #expect(model.exportIds == [q[2].id])
    }

    // MARK: Editing

    @Test func aCellEditIsStoredAndQueuesTheContactForQrzAgain() async throws {
        let q = try await open("W1AW")[0]
        try await store.markQrzSynced(q.id, logId: "1")
        #expect(await model.commit("Hiram", to: .name, of: q))
        let stored = try #require(try await store.get(q.id))
        #expect(stored.name == "Hiram" && stored.station?.name == "Hiram" && stored.qrzSyncStatus == .modified)
        #expect(model.rows == [stored])
    }

    @Test func anUnchangedCellWritesNothing() async throws {
        let q = try await open("W1AW")[0]
        clock.advance(60)
        #expect(await model.commit("W1AW", to: .call, of: q))
        #expect(try await store.get(q.id) == q)
    }

    @Test func theCardKeepsAConfirmationThatArrivedWhileItWasOpen() async throws {
        let q = try await open("W1AW")[0]
        await model.beginEdit(q.id)
        try await store.applyConfirmations(.lotw, [QsoConfirmation(id: q.id, rcvdDate: nil)])
        model.form?.comment = "Nice signal"
        #expect(await model.saveEdit())
        let stored = try #require(try await store.get(q.id))
        #expect(stored.comment == "Nice signal" && ConfirmationPolicy.lotw(stored))
        #expect(model.form == nil)
        // Opening it again shows what was saved.
        await model.beginEdit(q.id)
        #expect(model.form?.comment == "Nice signal" && model.form?.lotwRcvd == true)
    }

    @Test func aRefusedEditKeepsTheCardOpen() async throws {
        let q = try await open("W1AW")[0]
        await model.beginEdit(q.id)
        model.form?.mhz = "7.030"
        #expect(await !model.saveEdit())
        #expect(model.form?.mhz == "7.030" && model.problem != nil)
        model.form?.mhz = "14.030"
        try await store.delete(q.id)
        #expect(await !model.saveEdit())
        #expect(model.form != nil && model.problem != nil)
    }

    // MARK: Deleting (ported from QsoBulkDeleteTests)

    @Test func nothingIsDeletedByAsking() async throws {
        let q = try await open("W1AW", "K2XY")
        model.askToDelete([])
        #expect(model.deleteRequest == nil)
        model.askToDelete(Set(q.map(\.id)))
        #expect(model.deleteRequest?.count == 2)
        #expect(try await store.count() == 2)
        #expect(LogHistoryModel.deleteQuestion(1) == "Delete 1 contact?")
        #expect(LogHistoryModel.deleteQuestion(3) == "Delete 3 contacts?")
    }

    @Test func onlyTheChosenContactsGoInOneChange() async throws {
        let q = try await open("W1AW", "K2XY", "N0CALL")
        var changes = store.changes.stream().makeAsyncIterator()
        #expect(await model.delete([q[0].id, q[1].id]) == 2)
        #expect(model.rows == [q[2]])
        guard case .deleted(let gone)? = await changes.next() else { Issue.record("expected one deletion"); return }
        #expect(Set(gone) == [q[0].id, q[1].id])
    }

    @Test func missingAndRepeatedIdsAreNotCounted() async throws {
        let q = try await open("W1AW", "K2XY")
        #expect(await model.delete([]) == 0)
        #expect(await model.delete([q[0].id, q[0].id, "gone"]) == 1)
        #expect(try await store.count() == 1)
    }

    @Test func undoPutsContactsBackAsTheyWere() async throws {
        var q = try await open("W1AW", "K2XY", "N0CALL")
        try await store.mutate(q[0].id) { @Sendable in
            $0.qslSync = QslSyncLedger(clubLog: .init(status: .synced))
            $0.adifExtra["IOTA"] = "NA-001"
            $0.qrzSyncStatus = .synced
            return true
        }
        q = try await store.all()
        clock.advance(3600)
        await model.delete([q[0].id, q[1].id])
        await model.delete([q[2].id])
        #expect(model.rows.isEmpty)
        await model.undoDelete()
        #expect(model.rows == [q[2]])
        await model.undoDelete()
        #expect(model.rows == q)
        #expect(model.deleted.isEmpty)
        // An hour old, so not "just logged" again.
        #expect(try await book.recentDuplicate(callsign: "W1AW", band: "20m", mode: "CW") == nil)
    }

    @Test func deletingTheContactInTheCardClosesTheCard() async throws {
        let q = try await open("W1AW")
        await model.beginEdit(q[0].id)
        await model.delete([q[0].id])
        #expect(model.form == nil)
    }
}

/// Ported from WholeLogNoTruncationTests: whole-log work never stops at a page or a cap.
@Suite @MainActor struct WholeLogTests {
    @Test func aLogOf25000IsSortedFilteredDeletedAndRestoredWhole() async throws {
        #expect(QsoSearch.everything.limit == nil)
        let store = try LoggerTest.store(), bands = ["40m", "40M", "20m", "6m", "2m"], start = UtcTime.make(2015, 1, 1)
        try await store.createBulk((0..<25_000).map { i in
            LoggerTest.qso("K\(i % 10)A\(i)", band: bands[i % 5], mode: i % 3 == 0 ? "CW" : "FT8", date: start + Double(i) * 600) {
                if i % 4 == 0 { $0.qsl = QslStatus(lotw: .init(rcvd: "Y")) }
                $0.country = i % 7 == 0 ? "Fiji" : "United States"
            }
        })
        #expect(try await store.search(.everything).items.count == 25_000)

        let model = LogHistoryModel(book: LogBook(store: store), settings: LoggerSettingsStore(url: nil))
        model.setShown(true)
        await model.settled()
        #expect(model.rows.count == 25_000 && model.total == 25_000)

        let clock = ContinuousClock()
        for column in LogColumn.allCases {
            let took = await clock.measure {
                model.sort = [LogSort(column: column)]
                await model.settled()
            }
            #expect(Set(model.rows.map(\.id)).count == 25_000, "\(column)")
            #expect(took < .seconds(2), "\(column) took \(took)")
        }
        model.sort = [LogSort(column: .call)]
        model.filter = LogFilter(band: "40m", confirmation: .confirmed, columns: [.country: "fiji"])
        await model.settled()
        let expected = (0..<25_000).filter { $0 % 5 < 2 && $0 % 4 == 0 && $0 % 7 == 0 }.map { "K\($0 % 10)A\($0)" }.sorted()
        #expect(model.rows.map(\.callsign) == expected)

        model.clearFilter()
        await model.settled()
        #expect(model.exportIds.count == 25_000)
        #expect(await model.delete(model.exportIds) == 25_000)
        #expect(model.rows.isEmpty)
        await model.undoDelete()
        #expect(model.rows.count == 25_000)
    }
}
