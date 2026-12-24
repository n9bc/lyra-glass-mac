import Foundation
import Testing
@testable import Observatory

@MainActor
struct PanelObjectStoreTests {
    private func backend() -> MockPanelObjectBackend {
        MockPanelObjectBackend(values: ["speech": [
            "gateEnabled": .bool(false), "gateThreshDb": .double(-45), "agcTargetDb": .double(-16),
        ]])
    }

    @Test func watchesItsObjectUnlessTold() {
        let b = backend()
        _ = PanelObjectStore(object: "speech", backend: b)
        _ = PanelObjectStore(object: "engine", backend: b, watch: false)
        #expect(b.watched == ["speech"])
    }

    @Test func readsAndWritesThroughTheBackend() {
        let b = backend()
        let store = PanelObjectStore(object: "speech", backend: b)
        #expect(!store.bool("gateEnabled"))
        #expect(store.double("gateThreshDb") == -45)
        store.boolBinding("gateEnabled").wrappedValue = true
        store.doubleBinding("agcTargetDb").wrappedValue = -20
        #expect(b.values["speech"]?["gateEnabled"] == .bool(true))
        #expect(store.double("agcTargetDb") == -20)
        // Unknown properties read as nothing and are not created by a write.
        #expect(store.value("nope") == nil)
        store.set("nope", .int(1))
        #expect(b.values["speech"]?["nope"] == nil)
    }

    @Test func aChangeReportBumpsTheRevision() {
        let store = PanelObjectStore(object: "speech", backend: backend())
        let before = store.revision
        store.changed()
        #expect(store.revision == before &+ 1)
    }

    @Test func callsReachTheBackendWithTheirArguments() {
        let b = backend()
        b.methods["speech.bandGain"] = { args in .double(Double(args.first?.intValue ?? 0) * 2) }
        let store = PanelObjectStore(object: "speech", backend: b)
        #expect(store.read("bandGain", .int(3)) == .double(6))
        let before = store.revision
        store.call("reset")
        #expect(store.revision != before)
        #expect(b.calls.map(\.method) == ["bandGain", "reset"])
    }

    @Test func combinatorMetersFillToEighteenDb() {
        #expect(CombinatorPanelView.meterFill(reductionDb: 0) == 0)
        #expect(CombinatorPanelView.meterFill(reductionDb: 9) == 0.5)
        #expect(CombinatorPanelView.meterFill(reductionDb: 40) == 1)
        #expect(CombinatorPanelView.meterFill(reductionDb: -3) == 0)
    }

    @Test func rackNoteShowsOnlyWhereTheRackIsBypassed() {
        #expect(txRackBypassNote(mode: "digu") == "Bypassed in DIGU")
        #expect(txRackBypassNote(mode: "CWL") == "Bypassed in CWL")
        #expect(txRackBypassNote(mode: "USB") == nil)
    }
}
