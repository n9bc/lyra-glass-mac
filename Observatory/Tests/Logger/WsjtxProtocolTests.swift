import Foundation
import Testing
@testable import Observatory

/// Ported from WsjtxMessageReaderTests, with the malformed input it leaves out.
@Suite struct WsjtxReaderTests {
    let off = UtcTime.make(2026, 6, 10, 14, 30, 15), on = UtcTime.make(2026, 6, 10, 14, 28)

    private func logged(_ data: Data) throws -> WsjtxLoggedQso {
        guard case .qsoLogged(let q)? = WsjtxMessage(datagram: data) else { throw SocketError(message: "not a logged contact") }
        return q
    }
    private func decoded(_ data: Data) throws -> WsjtxDecode {
        guard case .decode(let d)? = WsjtxMessage(datagram: data) else { throw SocketError(message: "not a decode") }
        return d
    }

    @Test func heartbeatCloseAndAdif() {
        #expect(WsjtxMessage(datagram: WsjtxDatagram.heartbeat(id: "WSJT-X", version: "2.6.1")) == .heartbeat(id: "WSJT-X", version: "2.6.1"))
        #expect(WsjtxMessage(datagram: WsjtxDatagram(0).u32(3).text(nil).text(nil).data) == .heartbeat(id: "WSJT-X", version: nil))
        #expect(WsjtxMessage(datagram: WsjtxDatagram(6).data) == .close(id: "WSJT-X"))
        let adif = "<call:6>JA1ABC <band:3>20m <mode:3>FT8 <eor>"
        #expect(WsjtxMessage(datagram: WsjtxDatagram(12).text(adif).data) == .loggedAdif(id: "WSJT-X", adif: adif))
    }

    @Test func aLoggedContactHasEveryField() throws {
        let q = try logged(WsjtxDatagram.qso("JA1ABC", off: off, on: on, comments: "tnx 73", name: "Hiro").text("").text("").data)
        #expect(q.dxCall == "JA1ABC" && q.dxGrid == "PM95" && q.txHz == 14_074_000 && q.mode == "FT8")
        #expect(q.reportSent == "-10" && q.reportReceived == "-08" && q.txPower == "50" && q.comments == "tnx 73" && q.name == "Hiro")
        #expect(q.timeOff == off && q.timeOn == on && q.myCall == "W8XYZ" && q.myGrid == "EN82")
    }

    @Test func schema3AddsThePropagationMode() throws {
        #expect(try logged(WsjtxDatagram.qso("JA1ABC", off: off, schema: 3).text("").text("").text("ES").data).propagationMode == "ES")
    }

    @Test func jtdxLeavesOutTheLastFields() throws {
        let q = try logged(WsjtxDatagram.qso("YO8RFS", off: off, on: on, grid: "KN27", name: "Tic").data)
        #expect(q.dxCall == "YO8RFS" && q.dxGrid == "KN27" && q.myCall == "W8XYZ" && q.exchangeSent == nil && q.propagationMode == nil)
    }

    @Test func aTimeWithAnOffsetIsBroughtToUtc() throws {
        let local = WsjtxDatagram(5).date(off, spec: 2).i32(7200).text("JA1ABC").text("").u64(14_074_000).text("FT8")
            .text("").text("").text("").text("").text("").date(on, spec: 2).i32(-3600).text("").text("").text("").data
        let q = try logged(local)
        #expect(q.timeOff == off.addingTimeInterval(-7200) && q.timeOn == on.addingTimeInterval(3600))
    }

    @Test func aDecodeHasEveryField() throws {
        let data = WsjtxDatagram(2).bool(true).u32(52_215_000).i32(-11).f64(0.2).u32(1523).text("FT8").text("CQ K1ABC FN42").bool(false).bool(false).data
        #expect(try decoded(data) == WsjtxDecode(id: "WSJT-X", isNew: true, msSinceMidnight: 52_215_000, snr: -11, deltaTime: 0.2,
                                                 deltaHz: 1523, mode: "FT8", message: "CQ K1ABC FN42"))
        let short = try decoded(WsjtxDatagram(2).bool(false).u32(1000).i32(3).f64(-0.1).u32(800).text("FT4").text("W9XYZ K1ABC -07").data)
        #expect(short.message == "W9XYZ K1ABC -07" && !short.lowConfidence && !short.offAir)
    }

    @Test func whatIsNotOursIsIgnored() {
        for data in [Data(), Data([1, 2, 3]), WsjtxDatagram(0, magic: 0xDEAD_BEEF).u32(3).text("x").data, WsjtxDatagram(99).data,
                     WsjtxDatagram(0, schema: 1).u32(3).text("x").data, WsjtxDatagram(5).date(off).text("JA1ABC").data] {
            #expect(WsjtxMessage(datagram: data) == nil)
        }
    }

    @Test func impossibleLengthsDatesAndNumbersDoNotTrap() throws {
        #expect(WsjtxMessage(datagram: WsjtxDatagram(12).u32(0xFFFF_FFFE).data) == nil)
        #expect(WsjtxMessage(datagram: WsjtxDatagram(12).u32(0x7FFF_FFFF).u8(1).data) == nil)
        #expect(WsjtxMessage(datagram: WsjtxDatagram(0).u32(3).text(String(repeating: "x", count: 5000)).data) == nil, "far too long a version")
        #expect(WsjtxMessage(datagram: WsjtxDatagram.status(dial: .max)) == .status(id: "WSJT-X", dialHz: nil, mode: "FT8", dxCall: nil))
        #expect(WsjtxMessage(datagram: WsjtxDatagram(2).bool(true).u32(0).i32(0).f64(.nan).u32(0).text("~").text("CQ K1ABC").data) == nil)
        // An unset QDateTime.
        let q = try logged(WsjtxDatagram(5).u64(1 << 63).u32(.max).u8(0).text("K1ABC").text("").u64(0).text("").text("").text("").text("").text("")
            .text("").u64(.max).u32(0).u8(1).text("").text("").text("").data)
        #expect(q.timeOff == nil && q.timeOn == nil && q.txHz == nil)
    }

    @Test func everyCutAndRandomDamageIsSurvived() {
        let good = [WsjtxDatagram.logged("JA1ABC", off: off), WsjtxDatagram.decode("CQ K1ABC FN42"), WsjtxDatagram.status(dial: 14_074_000, dxCall: "K1ABC"),
                    WsjtxDatagram.heartbeat()]
        var random = SeededRandom(8)
        for data in good {
            for n in 0..<data.count { _ = WsjtxMessage(datagram: data.prefix(n)) }
            // A slice does not start at index 0.
            #expect(WsjtxMessage(datagram: (Data([0, 0]) + data).dropFirst(2)) == WsjtxMessage(datagram: data))
            for _ in 0..<5000 {
                var bad = data
                for _ in 0..<Int.random(in: 1...6, using: &random) {
                    bad[Int.random(in: 12..<bad.count, using: &random)] = [0, 0x7F, 0x80, 0xFF].randomElement(using: &random)!
                }
                _ = WsjtxMessage(datagram: bad)
            }
        }
    }
}

/// Ported from WsjtxMessageWriterTests.
@Suite struct WsjtxCommandTests {
    private func frame(_ type: UInt32) -> WsjtxDatagram { WsjtxDatagram(type, schema: 3) }

    @Test func replyEchoesTheDecode() {
        let d = WsjtxDecode(id: "WSJT-X", isNew: true, msSinceMidnight: 52_215_000, snr: -11, deltaTime: 0.2, deltaHz: 1500, mode: "~",
                            message: "CQ K1ABC FN42", lowConfidence: true)
        #expect(WsjtxCommand.reply(to: d).datagram(id: "WSJT-X")
            == frame(4).u32(52_215_000).i32(-11).f64(0.2).u32(1500).text("~").text("CQ K1ABC FN42").u8(1).u8(0).data)
    }

    @Test func haltAndFreeText() {
        #expect(WsjtxCommand.haltTx(auto: false).datagram(id: "WSJT-X") == frame(8).u8(0).data)
        #expect(WsjtxCommand.freeText("TNX 73", send: true).datagram(id: "WSJT-X") == frame(9).text("TNX 73").u8(1).data)
    }

    @Test func highlightSetsAndClearsAColour() {
        func words(_ d: WsjtxDatagram, _ w: [UInt32]) -> WsjtxDatagram {
            w.reduce(d) { $0.u8(UInt8($1 >> 8)).u8(UInt8($1 & 0xFF)) }
        }
        let set = words(words(frame(13).text("K1ABC").u8(1), [0xFFFF, 0xFFFF, 0x3A3A, 0x0909, 0]).u8(1), [0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0]).u8(0)
        #expect(WsjtxCommand.highlight(callsign: "K1ABC", background: 0xFF3A09).datagram(id: "WSJT-X") == set.data)
        let clear = words(words(frame(13).text("K1ABC").u8(0), [0, 0, 0, 0, 0]).u8(0), [0, 0, 0, 0, 0]).u8(0)
        #expect(WsjtxCommand.highlight(callsign: "K1ABC", background: nil).datagram(id: "WSJT-X") == clear.data)
    }
}

/// Ported from WsjtxDecodeParserTests.
@Suite struct WsjtxDecodeTextTests {
    @Test(arguments: [
        ("CQ K1ABC FN42", "K1ABC", nil, "FN42", nil), ("CQ DX DL1XYZ JO31", "DL1XYZ", nil, "JO31", "DX"),
        ("CQ NA VE3ABC FN25", "VE3ABC", nil, "FN25", "NA"), ("CQ POTA W1AW FN31", "W1AW", nil, "FN31", "POTA"),
        ("CQ SOTA K1ABC FN42", "K1ABC", nil, "FN42", "SOTA"), ("CQ 070 K1ABC FN42", "K1ABC", nil, "FN42", "070"),
        ("CQ DX POTA W1AW FN31", "W1AW", nil, "FN31", "DX POTA"), ("cq pota w1aw fn31", "W1AW", nil, "FN31", "POTA"),
        ("CQ K1ABC", "K1ABC", nil, nil, nil), ("CQ ZL/K1ABC RF80", "ZL/K1ABC", nil, "RF80", nil),
    ] as [(String, String, String?, String?, String?)])
    func cq(_ text: String, call: String, to: String?, grid: String?, modifier: String?) throws {
        let d = try #require(WsjtxDecodeText(text))
        #expect(d.isCq && d.callsign == call && d.dxCall == nil && d.grid == grid && d.cqModifier == modifier)
        #expect(d.badge == (modifier.map { "CQ \($0)" } ?? "CQ"))
    }

    @Test(arguments: [
        ("K1ABC W9XYZ FN42", "W9XYZ", "K1ABC", "FN42"), ("K1ABC W9XYZ -15", "W9XYZ", "K1ABC", nil), ("K1ABC W9XYZ R-07", "W9XYZ", "K1ABC", nil),
        ("K1ABC W9XYZ RR73", "W9XYZ", "K1ABC", nil), ("W9XYZ K1ABC/P R+03", "K1ABC/P", "W9XYZ", nil), ("<K1ABC> W9XYZ FN42", "W9XYZ", "K1ABC", "FN42"),
    ] as [(String, String, String, String?)])
    func exchange(_ text: String, call: String, to: String, grid: String?) throws {
        let d = try #require(WsjtxDecodeText(text))
        #expect(!d.isCq && d.callsign == call && d.dxCall == to && d.grid == grid && d.badge == nil)
    }

    @Test(arguments: ["", "   ", nil, "TNX 73 GL", "CQ CQ CQ", "CQ", "K1ABC", "RR73 K1ABC W9XYZ"] as [String?])
    func noStation(_ text: String?) { #expect(WsjtxDecodeText(text) == nil) }
}

/// Ported from WsjtxQsoMapperTests.
@Suite struct WsjtxLoggedQsoTests {
    let cty = CtyDatabase(text: "Japan: 25: 45: AS: 36.40: -138.38: -9.0: JA:\n    JA,JE,JF;\n")
    let now = UtcTime.make(2026, 6, 10, 15)

    private func contact(_ change: (inout WsjtxLoggedQso) -> Void = { _ in }) -> QsoDraft? {
        var q = WsjtxLoggedQso(id: "WSJT-X", timeOff: UtcTime.make(2026, 6, 10, 14, 30), dxCall: "JA1ABC", dxGrid: "PM95", txHz: 14_074_000,
                               mode: "FT8", reportSent: "-10", reportReceived: "-08", txPower: "50", comments: "tnx 73", name: "Hiro",
                               timeOn: UtcTime.make(2026, 6, 10, 14, 28))
        change(&q)
        return q.contact(cty: cty, now: now)
    }

    @Test func mapsTheCoreFields() throws {
        let d = try #require(contact())
        #expect(d.callsign == "JA1ABC" && d.band == "20m" && d.mode == "FT8" && d.frequencyKhz == 14074)
        #expect(UtcTime.hhmm(d.date) == "1428" && d.rstSent == "-10" && d.rstRcvd == "-08" && d.grid == "PM95" && d.name == "Hiro")
        #expect(d.country == "Japan" && d.cqZone == 25 && d.comment == "tnx 73")
    }

    @Test func aContactNeedsACallButNotAModeBandOrTime() {
        for call in [nil, "", "  ", "K1", "K1ABC'; --", "<K1ABC>", String(repeating: "K1", count: 20)] { #expect(contact { $0.dxCall = call } == nil) }
        #expect(contact { $0.mode = "" }?.mode == "FT8")
        #expect(contact { $0.txHz = 13_000_000 }?.band == "")
        #expect(contact { $0.timeOn = nil }?.date == UtcTime.make(2026, 6, 10, 14, 30))
        #expect(contact { ($0.timeOn, $0.timeOff) = (nil, nil) }?.date == now)
    }

    @Test func detailsGoInTheirAdifFields() {
        var q = LoggerTest.qso()
        var m = WsjtxLoggedQso(id: "JTDX")
        (m.txPower, m.propagationMode, m.exchangeSent, m.exchangeReceived) = ("50", "es", "1D WI", "3A\n CT")
        m.addDetails(to: &q)
        #expect(q.radioSource == "JTDX" && q.adifExtra["TX_PWR"] == "50" && q.adifExtra["PROP_MODE"] == "ES")
        #expect(q.adifExtra["STX_STRING"] == "1D WI" && q.adifExtra["SRX_STRING"] == "3A CT")
        q = LoggerTest.qso()
        WsjtxLoggedQso(id: "", txPower: "50 W", exchangeSent: "").addDetails(to: &q)
        #expect(q.radioSource == "WSJT-X" && q.adifExtra.isEmpty)
    }
}
