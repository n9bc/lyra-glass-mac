import Foundation

/// What WSJT-X, JTDX and MSHV send over UDP. Only the messages and fields the logger uses.
enum WsjtxMessage: Equatable, Sendable {
    case heartbeat(id: String, version: String?)
    case status(id: String, dialHz: Int64?, mode: String?, dxCall: String?)
    case decode(WsjtxDecode)
    case qsoLogged(WsjtxLoggedQso)
    case close(id: String)
    /// The same contact as `qsoLogged`, as ADIF text.
    case loggedAdif(id: String, adif: String?)

    /// The sending program's name for itself, "WSJT-X" unless the operator runs several.
    var id: String {
        switch self {
        case .heartbeat(let id, _), .status(let id, _, _, _), .close(let id), .loggedAdif(let id, _): id
        case .decode(let d): d.id
        case .qsoLogged(let q): q.id
        }
    }
}

/// One decoded transmission. A reply sends these values back exactly as they came, which is how the
/// program finds the line that is meant.
struct WsjtxDecode: Equatable, Sendable {
    var id: String
    /// False when the program repeats old lines on request.
    var isNew: Bool
    var msSinceMidnight: UInt32
    var snr: Int32
    var deltaTime: Double
    /// Audio offset; add the dial frequency for the real one.
    var deltaHz: UInt32
    /// WSJT-X sends a one-character code here ("~" is FT8); other programs send the name.
    var mode: String?
    var message: String?
    var lowConfidence = false
    /// Decoded from a recording, not from the air.
    var offAir = false
}

struct WsjtxLoggedQso: Equatable, Sendable {
    var id: String
    var timeOff: Date?
    var dxCall: String?
    var dxGrid: String?
    var txHz: Int64?
    var mode: String?
    var reportSent: String?
    var reportReceived: String?
    var txPower: String?
    var comments: String?
    var name: String?
    var timeOn: Date?
    var operatorCall: String?
    var myCall: String?
    var myGrid: String?
    var exchangeSent: String?
    var exchangeReceived: String?
    var propagationMode: String?
}

// MARK: - Reading

/// The framing: big-endian numbers, text as a 32-bit length and UTF-8 bytes (all ones for "none").
private let wsjtxMagic: UInt32 = 0xADBC_CBDA

extension WsjtxMessage {
    /// Nil for anything that is not a complete message the logger uses. Datagrams can come from any
    /// program, so every length is checked against what is there before it is used.
    init?(datagram: Data) {
        guard let message = try? Self.parse(datagram) else { return nil }
        self = message
    }

    private static func parse(_ datagram: Data) throws -> WsjtxMessage? {
        var r = Reader(datagram)
        guard try r.u32() == wsjtxMagic else { return nil }
        let schema = try r.u32()
        guard schema >= 2 else { return nil }
        let type = try r.u32()
        let id = try r.text(limit: 64) ?? ""
        switch type {
        case 0:
            _ = try r.u32()
            return .heartbeat(id: id, version: try r.text())
        case 1:
            let dial = try r.hertz()
            let mode = try r.text()
            return .status(id: id, dialHz: dial, mode: mode, dxCall: r.isAtEnd ? nil : try r.text())
        case 2:
            var d = WsjtxDecode(id: id, isNew: try r.flag(), msSinceMidnight: try r.u32(), snr: Int32(bitPattern: try r.u32()),
                                deltaTime: Double(bitPattern: try r.u64()), deltaHz: try r.u32(), mode: try r.text(), message: try r.text())
            guard d.deltaTime.isFinite else { return nil }
            // Some programs leave out the last two.
            if !r.isAtEnd { d.lowConfidence = try r.flag() }
            if !r.isAtEnd { d.offAir = try r.flag() }
            return .decode(d)
        case 5:
            var q = WsjtxLoggedQso(id: id)
            q.timeOff = try r.dateTime()
            q.dxCall = try r.text()
            q.dxGrid = try r.text()
            q.txHz = try r.hertz()
            q.mode = try r.text()
            q.reportSent = try r.text()
            q.reportReceived = try r.text()
            q.txPower = try r.text()
            q.comments = try r.text()
            q.name = try r.text()
            q.timeOn = try r.dateTime()
            q.operatorCall = try r.text()
            q.myCall = try r.text()
            q.myGrid = try r.text()
            // JTDX ends here.
            if !r.isAtEnd { q.exchangeSent = try r.text() }
            if !r.isAtEnd { q.exchangeReceived = try r.text() }
            if schema >= 3, !r.isAtEnd { q.propagationMode = try r.text() }
            return .qsoLogged(q)
        case 6: return .close(id: id)
        case 12: return .loggedAdif(id: id, adif: try r.text(limit: 16_384))
        default: return nil
        }
    }

    private struct Malformed: Error {}

    private struct Reader {
        private var bytes: Data.SubSequence
        init(_ data: Data) { bytes = data[...] }

        var isAtEnd: Bool { bytes.isEmpty }

        private mutating func take(_ count: Int) throws -> Data.SubSequence {
            guard count <= bytes.count else { throw Malformed() }
            defer { bytes = bytes.dropFirst(count) }
            return bytes.prefix(count)
        }
        private mutating func number(_ size: Int) throws -> UInt64 { try take(size).reduce(0) { $0 << 8 | UInt64($1) } }

        mutating func flag() throws -> Bool { try number(1) != 0 }
        mutating func u32() throws -> UInt32 { UInt32(try number(4)) }
        mutating func u64() throws -> UInt64 { try number(8) }

        /// Nil for zero and for anything no radio could be on.
        mutating func hertz() throws -> Int64? {
            let hz = try u64()
            return (1...300_000_000_000).contains(hz) ? Int64(hz) : nil
        }

        mutating func text(limit: UInt32 = 1024) throws -> String? {
            let length = try u32()
            if length == .max { return nil }
            guard length <= limit else { throw Malformed() }
            return String(decoding: try take(Int(length)), as: UTF8.self)
        }

        /// Julian day, milliseconds since midnight, and which clock: the programs send UTC. Nil when
        /// the program has no time to give.
        mutating func dateTime() throws -> Date? {
            let julianDay = Int64(bitPattern: try u64()), ms = try u32()
            var offset: Int32 = 0
            switch try number(1) {
            case 0, 1: break
            case 2: offset = Int32(bitPattern: try u32())
            default: throw Malformed()
            }
            // Julian day 2440588 is 1970-01-01. The range is the years 1970 to 2106.
            guard (2_440_588...2_490_000).contains(julianDay), ms < 86_400_000, (-86_400...86_400).contains(offset) else { return nil }
            return UtcTime.date(milliseconds: (julianDay - 2_440_588) * 86_400_000 + Int64(ms) - Int64(offset) * 1000)
        }
    }
}

// MARK: - Writing

/// What the logger asks of the program.
enum WsjtxCommand: Equatable, Sendable {
    /// Answer this CQ, as a double-click on the line does.
    case reply(to: WsjtxDecode)
    /// Stop transmitting: at once, or after this transmission when `auto` is true.
    case haltTx(auto: Bool)
    /// Set the free-text message; `send` also selects it for the next transmission.
    case freeText(String, send: Bool)
    /// Colour a callsign in the program's own decode list; nil takes the colour away.
    case highlight(callsign: String, background: UInt32?)

    /// The datagram for the program that calls itself `id`.
    func datagram(id: String) -> Data {
        var w = Writer()
        w.u32(wsjtxMagic)
        w.u32(3)
        switch self {
        case .reply(let d):
            w.u32(4)
            w.text(id)
            w.u32(d.msSinceMidnight)
            w.u32(UInt32(bitPattern: d.snr))
            w.number(d.deltaTime.bitPattern)
            w.u32(d.deltaHz)
            w.text(d.mode)
            w.text(d.message)
            w.number(d.lowConfidence ? 1 : 0 as UInt8)
            // Keys held during the click: none.
            w.number(0 as UInt8)
        case .haltTx(let auto):
            w.u32(8)
            w.text(id)
            w.number(auto ? 1 : 0 as UInt8)
        case .freeText(let text, let send):
            w.u32(9)
            w.text(id)
            w.text(text)
            w.number(send ? 1 : 0 as UInt8)
        case .highlight(let callsign, let background):
            w.u32(13)
            w.text(id)
            w.text(callsign)
            w.color(background)
            w.color(background.map(Self.readableInk))
            // Every line with the call, not only the newest.
            w.number(0 as UInt8)
        }
        return w.data
    }

    /// Black or white, whichever reads better on the colour.
    static func readableInk(on rgb: UInt32) -> UInt32 {
        let (r, g, b) = (Double(rgb >> 16 & 0xFF), Double(rgb >> 8 & 0xFF), Double(rgb & 0xFF))
        return 0.299 * r + 0.587 * g + 0.114 * b > 140 ? 0x000000 : 0xFFFFFF
    }

    private struct Writer {
        var data = Data()

        mutating func number(_ v: some FixedWidthInteger) { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
        mutating func u32(_ v: UInt32) { number(v) }
        mutating func text(_ s: String?) {
            guard let s else { return u32(.max) }
            let utf8 = Data(s.utf8)
            u32(UInt32(utf8.count))
            data.append(utf8)
        }
        /// A Qt colour: its kind (0 for none), then alpha, red, green, blue and padding in 16 bits each.
        mutating func color(_ rgb: UInt32?) {
            number(rgb == nil ? 0 : 1 as UInt8)
            let c = rgb ?? 0
            let parts: [UInt32] = [rgb == nil ? 0 : 0xFF, c >> 16 & 0xFF, c >> 8 & 0xFF, c & 0xFF, 0]
            for p in parts { number(UInt16(p * 0x101)) }
        }
    }
}
