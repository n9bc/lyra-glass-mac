import Testing
@testable import Observatory

@MainActor
struct QrvPanelTests {
    private static let lyraRow = QrvRow(call: "N9BC", band: "20m", mode: "USB", hz: 14_250_000,
                                        app: "Lyra", note: "", spottable: true)
    private static let loggerRow = QrvRow(call: "K1ABC", band: "40m", mode: "CW", hz: nil,
                                          app: "Logger", note: "cq", spottable: false)

    @Test func statusFollowsTheQtWording() {
        #expect(QrvMath.status(QrvState()) == "QRV is off in Settings.")
        #expect(QrvMath.status(QrvState(optIn: true)) == "Not publishing. Click QRV when the radio is running.")
        #expect(QrvMath.status(QrvState(optIn: true, publishing: true, callsign: "N9BC"))
                == "QRV as N9BC — heartbeat ~30 s")
    }

    @Test func ownLyraRowIsMarkedCaseInsensitively() {
        #expect(QrvMath.isMine(Self.lyraRow, callsign: "n9bc"))
        #expect(!QrvMath.isMine(Self.lyraRow, callsign: ""))
        var other = Self.lyraRow
        other.app = "Logger"
        #expect(!QrvMath.isMine(other, callsign: "N9BC"))
    }

    @Test func onlySpottableRowsTune() {
        let mock = MockQrvBackend(QrvState(optIn: true, rows: [Self.lyraRow, Self.loggerRow]))
        let model = QrvPanelModel(backend: mock)
        model.tune(Self.loggerRow)
        #expect(mock.tuned.isEmpty)
        model.tune(Self.lyraRow)
        #expect(mock.tuned.count == 1)
        #expect(mock.tuned.first?.hz == 14_250_000)
        #expect(mock.tuned.first?.mode == "USB")
        #expect(QrvMath.hzText(Self.loggerRow) == "—")
        #expect(QrvMath.rowHelp(Self.loggerRow) == "Tune is only a Lyra row that shared frequency.")
    }

    @Test func publishNeedsOptIn() {
        let mock = MockQrvBackend(QrvState())
        let model = QrvPanelModel(backend: mock)
        model.toggle()
        #expect(model.state.publishing == false)
        mock.state?.optIn = true
        model.reload()
        model.toggle()
        #expect(model.state.publishing)
        model.toggle()
        #expect(model.state.publishing == false)
    }

    @Test func watchingFollowsVisibility() {
        let mock = MockQrvBackend(QrvState(optIn: true))
        let model = QrvPanelModel(backend: mock)
        model.watch(true)
        #expect(mock.watching)
        model.watch(false)
        #expect(!mock.watching)
    }

    @Test func missingClientReadsAsUnavailable() {
        let model = QrvPanelModel(backend: MockQrvBackend(nil))
        #expect(!model.available)
    }
}
