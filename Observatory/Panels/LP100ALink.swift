import Darwin
import Foundation
import Network

// The byte links to an LP-100A: its RS-232 port through a USB-serial adapter (/dev/cu.*), or a
// serial device server (Lantronix, Digi) on the network. Everything runs on the main queue: the
// meter sends about a hundred bytes per poll, a dozen polls a second.

/// A byte link to the meter. `open()` reports through `onOpen` or `onClosed`.
@MainActor
protocol LP100ALink: AnyObject {
    var onOpen: (() -> Void)? { get set }
    var onBytes: (([UInt8]) -> Void)? { get set }
    /// The link closed by itself (unplugged, refused, dropped); the reason when there is one.
    var onClosed: ((String?) -> Void)? { get set }
    func open()
    /// Closes without calling `onClosed`.
    func close()
    func write(_ bytes: [UInt8])
}

/// How to reach the meter.
enum LP100ATransportKind: String, CaseIterable, Sendable {
    case serial, tcp

    var title: String { self == .serial ? "USB serial" : "Network" }
}

enum LP100ASerialPorts {
    /// The serial ports macOS offers, USB adapters first. Call-out devices only (cu.*): the
    /// tty.* twins wait for carrier detect, which the LP-100A never raises.
    static func available(in dir: String = "/dev") -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return sorted(names.filter { $0.hasPrefix("cu.") }.map { "\(dir)/\($0)" })
    }

    /// USB adapters (FTDI, Prolific, CH340, Apple's own "usbserial"/"usbmodem") ahead of the
    /// Bluetooth and debug ports every Mac has.
    static func sorted(_ paths: [String]) -> [String] {
        func usb(_ p: String) -> Bool {
            let n = p.lowercased()
            return ["usbserial", "usbmodem", "serial", "uart", "ftdi", "pl2303", "wch"].contains { n.contains($0) }
        }
        return paths.sorted { a, b in usb(a) != usb(b) ? usb(a) : a < b }
    }
}

/// The meter's RS-232 port: raw 8N1, no flow control, read on a dispatch source.
@MainActor
final class LP100ASerialLink: LP100ALink {
    var onOpen: (() -> Void)?
    var onBytes: (([UInt8]) -> Void)?
    var onClosed: ((String?) -> Void)?

    let path: String
    let baud: Int
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    init(path: String, baud: Int) {
        self.path = path
        self.baud = baud
    }

    func open() {
        close()
        let fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return fail("Can't open \(path): \(String(cString: strerror(errno)))") }
        var t = termios()
        guard tcgetattr(fd, &t) == 0 else {
            Darwin.close(fd)
            return fail("Can't read \(path)'s settings")
        }
        cfmakeraw(&t)
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        t.c_cflag &= ~tcflag_t(CSTOPB | PARENB | CRTSCTS)
        t.c_cflag = (t.c_cflag & ~tcflag_t(CSIZE)) | tcflag_t(CS8)
        // Darwin's speed_t is the baud rate itself.
        guard cfsetspeed(&t, speed_t(baud)) == 0, tcsetattr(fd, TCSANOW, &t) == 0 else {
            Darwin.close(fd)
            return fail("\(path) doesn't take \(baud) baud")
        }
        tcflush(fd, TCIOFLUSH)
        self.fd = fd

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readAvailable() }
        }
        src.setCancelHandler { Darwin.close(fd) }
        source = src
        src.resume()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { if self?.fd == fd { self?.onOpen?() } }
        }
    }

    func close() {
        guard fd >= 0 else { return }
        fd = -1
        source?.cancel()  // closes the descriptor
        source = nil
    }

    func write(_ bytes: [UInt8]) {
        guard fd >= 0, !bytes.isEmpty else { return }
        let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if n < 0 && errno != EAGAIN { drop("Write failed: \(String(cString: strerror(errno)))") }
    }

    private func readAvailable() {
        guard fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 1024)
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if n > 0 {
            onBytes?(Array(buf[0..<n]))
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
            // A readable descriptor with nothing to read: the adapter went away.
            drop("\(path) went away")
        }
    }

    private func drop(_ reason: String) {
        close()
        onClosed?(reason)
    }

    private func fail(_ reason: String) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onClosed?(reason) }
        }
    }
}

/// A serial device server's raw TCP port. Keepalive drops a half-open socket in about 11 s; the
/// model's silence check reconnects sooner.
@MainActor
final class LP100ATcpLink: LP100ALink {
    var onOpen: (() -> Void)?
    var onBytes: (([UInt8]) -> Void)?
    var onClosed: ((String?) -> Void)?

    let host: String
    let port: UInt16
    private var connection: NWConnection?

    init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    func open() {
        close()
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else {
            return report(nil, "Set the device server's address and port")
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let c = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: NWParameters(tls: nil, tcp: tcp))
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            MainActor.assumeIsolated {
                guard let self, let c, self.connection === c else { return }
                switch state {
                case .ready:
                    self.onOpen?()
                    self.receive(on: c)
                case .waiting(let e), .failed(let e):
                    self.report(c, "\(self.host):\(self.port): \(e.localizedDescription)")
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }
        c.start(queue: .main)
    }

    func close() {
        let c = connection
        connection = nil
        c?.cancel()
    }

    func write(_ bytes: [UInt8]) {
        connection?.send(content: Data(bytes), completion: .contentProcessed { _ in })
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak c] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self, let c, self.connection === c else { return }
                if let data, !data.isEmpty { self.onBytes?([UInt8](data)) }
                if let error {
                    self.report(c, error.localizedDescription)
                } else if done {
                    self.report(c, "The device server closed the connection")
                } else {
                    self.receive(on: c)
                }
            }
        }
    }

    private func report(_ c: NWConnection?, _ reason: String) {
        if c != nil { close() }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onClosed?(reason) }
        }
    }
}
