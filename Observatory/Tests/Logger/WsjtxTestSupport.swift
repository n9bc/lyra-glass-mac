import Foundation
@testable import Observatory

/// Builds datagrams the way WSJT-X does.
struct WsjtxDatagram {
    var data = Data()

    init(_ type: UInt32, schema: UInt32 = 2, id: String? = "WSJT-X", magic: UInt32 = 0xADBC_CBDA) {
        data = Data()
        self = u32(magic).u32(schema).u32(type).text(id)
    }

    private func adding(_ v: some FixedWidthInteger) -> Self {
        var d = self
        withUnsafeBytes(of: v.bigEndian) { d.data.append(contentsOf: $0) }
        return d
    }
    func u8(_ v: UInt8) -> Self { adding(v) }
    func u32(_ v: UInt32) -> Self { adding(v) }
    func i32(_ v: Int32) -> Self { adding(v) }
    func u64(_ v: UInt64) -> Self { adding(v) }
    func f64(_ v: Double) -> Self { adding(v.bitPattern) }
    func bool(_ v: Bool) -> Self { u8(v ? 1 : 0) }
    func text(_ s: String?) -> Self {
        guard let s else { return u32(.max) }
        var d = u32(UInt32(s.utf8.count))
        d.data.append(contentsOf: s.utf8)
        return d
    }
    func date(_ t: Date, spec: UInt8 = 1) -> Self {
        let ms = UtcTime.milliseconds(t)
        return u64(UInt64(ms / 86_400_000 + 2_440_588)).u32(UInt32(ms % 86_400_000)).u8(spec)
    }

    static func heartbeat(id: String = "JTDX", version: String = "2.2.160") -> Data {
        WsjtxDatagram(0, id: id).u32(3).text(version).text("rev").data
    }
    static func status(dial: UInt64, mode: String = "FT8", dxCall: String? = nil, id: String = "WSJT-X") -> Data {
        let d = WsjtxDatagram(1, id: id).u64(dial).text(mode)
        return dxCall.map { d.text($0).data } ?? d.data
    }
    static func decode(_ message: String, audio: UInt32 = 1500, snr: Int32 = -10, mode: String = "FT8", ms: UInt32 = 52_000_000,
                       isNew: Bool = true, offAir: Bool = false, id: String = "WSJT-X") -> Data {
        WsjtxDatagram(2, id: id).bool(isNew).u32(ms).i32(snr).f64(0.2).u32(audio).text(mode).text(message).bool(false).bool(offAir).data
    }
    /// Everything up to and including the operator's own grid, where JTDX stops.
    static func qso(_ call: String?, off: Date, on: Date? = nil, hz: UInt64 = 14_074_000, mode: String = "FT8", grid: String = "PM95",
                    comments: String = "", name: String = "", schema: UInt32 = 2, id: String = "WSJT-X") -> WsjtxDatagram {
        WsjtxDatagram(5, schema: schema, id: id).date(off).text(call).text(grid).u64(hz).text(mode).text("-10").text("-08").text("50")
            .text(comments).text(name).date(on ?? off.addingTimeInterval(-120)).text("").text("W8XYZ").text("EN82")
    }
    static func logged(_ call: String?, off: Date, on: Date? = nil, hz: UInt64 = 14_074_000, id: String = "WSJT-X") -> Data {
        qso(call, off: off, on: on, hz: hz, id: id).text("").text("").data
    }
}

/// Answers from a table by call; everything else has no verdict.
final class FakeWorkedStatus: WorkedStatus {
    struct Question: Equatable, Sendable { var callsign: String, country: String?, frequencyHz: Int64?, mode: String?, grid: String? }
    let answers: Locked<[String: WorkedVerdict]>
    let asked = Locked<[Question]>([])
    init(_ answers: [String: WorkedVerdict] = [:]) { self.answers = Locked(answers) }
    func verdict(callsign: String, country: String?, frequencyHz: Int64?, mode: String?, grid: String?) -> WorkedVerdict {
        asked.withLock { $0.append(.init(callsign: callsign, country: country, frequencyHz: frequencyHz, mode: mode, grid: grid)) }
        return answers.withLock { $0[callsign] } ?? WorkedVerdict()
    }
}

@MainActor final class FakeAnnouncer: LoggerAnnouncer {
    private(set) var said: [String] = []
    private(set) var chimes = 0
    func say(_ text: String) { said.append(text) }
    func chime() { chimes += 1 }
}

/// Plays the part of WSJT-X on the network: a plain socket of the test's own.
final class WsjtxStandIn {
    private let fd = socket(AF_INET, SOCK_DGRAM, 0)
    private var to = sockaddr_in()

    /// `interface` is the address of the one a group is sent out of.
    init(host: String = "127.0.0.1", port: Int, interface: UInt32 = INADDR_LOOPBACK.bigEndian) {
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = in_port_t(port).bigEndian
        inet_pton(AF_INET, host, &to.sin_addr)
        var out = in_addr(s_addr: interface)
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &out, socklen_t(MemoryLayout<in_addr>.size))
        // Heard on this Mac, but never put on the network.
        var hops: UInt8 = 0
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &hops, 1)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    }
    deinit { close(fd) }

    @discardableResult func send(_ data: Data) -> Bool {
        var a = to
        return data.withUnsafeBytes { b in
            withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, b.baseAddress, b.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        } == data.count
    }

    /// The next datagram sent back, if one has come.
    func received() -> Data? {
        var buffer = [UInt8](repeating: 0, count: 2048)
        let n = recv(fd, &buffer, buffer.count, 0)
        return n > 0 ? Data(buffer[..<n]) : nil
    }
}
