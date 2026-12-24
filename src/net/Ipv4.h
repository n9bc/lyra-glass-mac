// Lyra — IPv4 addresses and the host's interfaces, without Qt Network
// (qt-free-engine ticket 03).  Replaces QHostAddress / QNetworkInterface for
// the IPv4-only uses the engine has (the HL2 and the radio LAN are IPv4).
//
// An address is a host-order uint32 (192.168.1.2 == 0xC0A80102).

#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace lyra::net {

using Ipv4 = std::uint32_t;

constexpr Ipv4 kAnyIpv4       = 0x00000000u;   // 0.0.0.0
constexpr Ipv4 kLoopbackIpv4  = 0x7F000001u;   // 127.0.0.1
constexpr Ipv4 kBroadcastIpv4 = 0xFFFFFFFFu;   // 255.255.255.255

// "a.b.c.d" (no leading zeros or spaces needed; surrounding spaces are
// trimmed).  Also takes the IPv4-mapped IPv6 form "::ffff:a.b.c.d", which is
// how a dual-stack listener reports an IPv4 peer.  nullopt for anything else.
std::optional<Ipv4> parseIpv4(std::string_view text);

std::string formatIpv4(Ipv4 addr);

// The forms QHostAddress::parseSubnet took for IPv4, so saved address lists
// still read the same:
//   "a.b.c.d/n" (n 0..32), "a.b.c.d/255.255.255.0" (a contiguous netmask),
//   a bare "a.b.c.d" meaning /32, and a partial "a.b.c" or "a.b." meaning the
//   octets given (/24, /16), with or without a /n.
// Returns the network address (host bits cleared) and the prefix length.
struct Ipv4Subnet {
    Ipv4 network = 0;
    int prefix = 32;
    bool contains(Ipv4 a) const;
};
std::optional<Ipv4Subnet> parseIpv4Subnet(std::string_view text);

Ipv4 prefixMask(int prefix);   // 24 -> 255.255.255.0

struct Ipv4Interface {
    std::string name;      // "en0"
    Ipv4 ip = 0;
    Ipv4 netmask = 0;
    std::optional<Ipv4> broadcast;   // the subnet broadcast, when the OS gives one
    bool up = false;
    bool running = false;
    bool loopback = false;
};

// Every IPv4 address on every interface (getifaddrs), in the OS's order.
std::vector<Ipv4Interface> ipv4Interfaces();

} // namespace lyra::net
