import Foundation

/// Where a program's datagrams come from, and so where commands to it go.
struct WsjtxPeer: Hashable, Sendable {
    /// IPv4, in network byte order.
    var address: UInt32
    var port: UInt16

    static let loopback = INADDR_LOOPBACK.bigEndian

    fileprivate init(_ a: sockaddr_in) { (address, port) = (a.sin_addr.s_addr, UInt16(bigEndian: a.sin_port)) }
    init(address: UInt32 = loopback, port: UInt16) { (self.address, self.port) = (address, port) }

    fileprivate var socketAddress: sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = address
        return a
    }
}

/// Listens for WSJT-X datagrams on a port, or on a multicast group.
///
/// A BSD socket rather than Network.framework, because it can bind to exactly the loopback address
/// or the group, choose the interfaces it joins the group on, and answer any sender from the
/// listening port.
final class WsjtxSocket: Sendable {
    struct Packet: Sendable {
        var message: WsjtxMessage
        var from: WsjtxPeer
    }

    /// Only messages that parsed. Ends when the socket does.
    let packets: AsyncStream<Packet>
    let port: Int
    private let descriptor: Int32
    /// A socket bound to a group cannot send, since the group's address is no sender's.
    private let sender: Int32
    private let group: UInt32?
    private let allowOthers: Bool
    private let source: any DispatchSourceRead
    private let closed = DispatchSemaphore(value: 0)
    private let stopped = Locked(false)

    /// Unless `allowOthers`, nothing from another computer gets in: a unicast port is bound to the
    /// loopback address, and a group is joined on the loopback interface only.
    ///
    /// Checking who sent a group's datagram instead would not do. A sender's address can be forged,
    /// and macOS marks what a program here sends out of en0 as having arrived on en0, just like a
    /// datagram from the network.
    init(port: Int, group: String = "", allowOthers: Bool = false) throws {
        guard let number = UInt16(exactly: port) else { throw SocketError(message: "\(port) is not a port") }
        let groupAddress = try group.nonBlank.map(Self.multicastAddress)
        self.group = groupAddress
        self.allowOthers = allowOthers

        let fd = try Self.udp()
        var opened = [fd]
        do {
            if groupAddress != nil {
                // Other programs may listen to the group as well. A unicast port is not shared: the
                // system would give each datagram to only one of the two, and contacts would go missing.
                try Self.set(fd, SOL_SOCKET, SO_REUSEADDR, Int32(1))
                try Self.set(fd, SOL_SOCKET, SO_REUSEPORT, Int32(1))
            }
            var a = WsjtxPeer(address: groupAddress ?? (allowOthers ? INADDR_ANY : WsjtxPeer.loopback), port: number).socketAddress
            let size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
            if bound != 0 {
                throw errno == EADDRINUSE ? SocketError(message: "Port \(port) is in use by another program") : Self.error("Port \(port)")
            }
            var actual = sockaddr_in(), length = size
            _ = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
            self.port = Int(UInt16(bigEndian: actual.sin_port))
            if groupAddress != nil { opened.append(try Self.udp()) }
        } catch {
            opened.forEach { close($0) }
            throw error
        }
        let descriptors = opened
        (descriptor, sender) = (fd, descriptors.last!)

        // Bounded, so a flood costs datagrams and not memory.
        let (stream, feed) = AsyncStream.makeStream(of: Packet.self, bufferingPolicy: .bufferingOldest(4096))
        packets = stream
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "lyra.logger.wsjtx"))
        source.setEventHandler { [source] in
            if !Self.read(fd, into: feed) { source.cancel() }
        }
        source.setCancelHandler { [closed] in
            descriptors.forEach { close($0) }
            feed.finish()
            closed.signal()
        }
        joinGroup()
        source.activate()
    }

    deinit { if !stopped.withLock({ $0 }) { source.cancel() } }

    /// Returns when the port is free again.
    func stop() {
        let first = stopped.withLock { done in
            defer { done = true }
            return !done
        }
        guard first else { return }
        source.cancel()
        closed.wait()
    }

    /// Joins the group, on every interface when other computers are allowed. Call again now and then:
    /// Wi-Fi and VPN interfaces come and go, and joining twice does no harm.
    func joinGroup() {
        guard let group, !stopped.withLock({ $0 }), !source.isCancelled else { return }
        for address in [WsjtxPeer.loopback] + (allowOthers ? Self.multicastInterfaces() : []) {
            try? Self.set(descriptor, IPPROTO_IP, IP_ADD_MEMBERSHIP,
                          ip_mreq(imr_multiaddr: in_addr(s_addr: group), imr_interface: in_addr(s_addr: address)))
        }
    }

    func send(_ data: Data, to peer: WsjtxPeer) throws {
        try stopped.withLock { stopped in
            guard !stopped, !source.isCancelled else { throw SocketError.closed }
            var a = peer.socketAddress
            let sent = data.withUnsafeBytes { bytes in
                withUnsafePointer(to: &a) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(sender, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if sent != data.count { throw Self.error("Sending") }
        }
    }

    /// Takes what has arrived. False when the socket is broken.
    private static func read(_ fd: Int32, into feed: AsyncStream<Packet>.Continuation) -> Bool {
        withUnsafeTemporaryAllocation(byteCount: 65_536, alignment: 1) { buffer in
            for _ in 0..<256 {
                var from = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, buffer.baseAddress, buffer.count, 0, $0, &length) }
                }
                if count < 0 { return errno == EAGAIN || errno == EINTR }
                guard count > 0, let message = WsjtxMessage(datagram: Data(buffer[..<count])) else { continue }
                feed.yield(Packet(message: message, from: WsjtxPeer(from)))
            }
            return true
        }
    }

    // MARK: Socket calls

    private static func udp() throws -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw error("Opening a socket") }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    private static func set<T>(_ fd: Int32, _ level: Int32, _ option: Int32, _ value: T) throws {
        let rc = withUnsafePointer(to: value) { setsockopt(fd, level, option, $0, socklen_t(MemoryLayout<T>.size)) }
        if rc != 0 { throw error("Setting up the socket") }
    }

    private static func error(_ doing: String) -> SocketError { SocketError(message: "\(doing): \(String(cString: strerror(errno)))") }

    private static func multicastAddress(_ text: String) throws -> UInt32 {
        var a = in_addr()
        guard inet_pton(AF_INET, text, &a) == 1, (224...239).contains(UInt32(bigEndian: a.s_addr) >> 24) else {
            throw SocketError(message: "\(text) is not a multicast group (224.0.0.0 to 239.255.255.255)")
        }
        return a.s_addr
    }

    /// The addresses of the interfaces that carry multicast.
    static func multicastInterfaces() -> [UInt32] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { entry in
            guard let i = entry?.pointee, let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET),
                  i.ifa_flags & UInt32(IFF_UP) != 0, i.ifa_flags & UInt32(IFF_MULTICAST) != 0 else { return nil }
            return a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
        }
    }
}
