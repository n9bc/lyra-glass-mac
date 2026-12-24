import Foundation
import Network

/// Numeric addresses of the machines on the network, written one way so they can be compared.
enum HostAddress {
    /// The address a packet came from. An IPv4 address inside an IPv6 one is given as IPv4.
    static func text(_ endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        return text(host)
    }

    static func text(_ host: NWEndpoint.Host) -> String? {
        // An IPv4 address may carry the interface it came in on ("10.0.0.5%en0").
        func plain(_ a: IPv4Address) -> String { withoutInterface("\(a)") }
        switch host {
        case .ipv4(let a): return plain(a)
        case .ipv6(let a): return a.asIPv4.map(plain) ?? "\(a)"
        default: return nil
        }
    }

    static func withoutInterface(_ address: String) -> String { String(address.prefix { $0 != "%" }) }

    /// Every address of a host name, or the address itself, without interfaces. Empty when unknown.
    static func resolve(_ host: String) async -> Set<String> {
        await withCheckedContinuation { done in
            // The lookup blocks, for seconds when the name is unknown.
            DispatchQueue.global().async { done.resume(returning: lookUp(host)) }
        }
    }

    private static func lookUp(_ host: String) -> Set<String> {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_DGRAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &first) == 0 else { return [] }
        defer { freeaddrinfo(first) }
        var found: Set<String> = []
        var next = first
        while let info = next?.pointee {
            next = info.ai_next
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let numeric = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            if let address = text(NWEndpoint.Host(numeric)) { found.insert(withoutInterface(address)) }
        }
        return found
    }
}

/// Lets through only the packets of one host.
struct SenderFilter: Sendable {
    private let host: String
    private var addresses: Set<String> = []
    private var lookedUp: ContinuousClock.Instant?

    init(host: String) { self.host = host }

    /// The name is looked up again when a stranger calls, as the host may have a new address, but
    /// at most twice a minute, so strangers cannot keep it busy.
    mutating func accepts(_ sender: NWEndpoint) async -> Bool {
        guard let address = HostAddress.text(sender).map(HostAddress.withoutInterface) else { return false }
        if addresses.contains(address) { return true }
        if let lookedUp, ContinuousClock.now - lookedUp < .seconds(30) { return false }
        lookedUp = .now
        addresses = await HostAddress.resolve(host)
        return addresses.contains(address)
    }
}
