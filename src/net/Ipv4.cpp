// Lyra — IPv4 helpers.  See Ipv4.h.

#include "net/Ipv4.h"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>

#include <charconv>
#include <cstdio>
#include <utility>

namespace lyra::net {

namespace {

std::string_view trim(std::string_view s)
{
    while (!s.empty() && (s.front() == ' ' || s.front() == '\t')) s.remove_prefix(1);
    while (!s.empty() && (s.back() == ' ' || s.back() == '\t')) s.remove_suffix(1);
    return s;
}

bool startsWithCaseless(std::string_view s, std::string_view prefix)
{
    if (s.size() < prefix.size()) return false;
    for (size_t i = 0; i < prefix.size(); ++i) {
        char c = s[i];
        if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
        if (c != prefix[i]) return false;
    }
    return true;
}

} // namespace

std::optional<Ipv4> parseIpv4(std::string_view text)
{
    std::string_view s = trim(text);
    if (startsWithCaseless(s, "::ffff:")) s.remove_prefix(7);
    Ipv4 out = 0;
    for (int part = 0; part < 4; ++part) {
        if (part > 0) {
            if (s.empty() || s.front() != '.') return std::nullopt;
            s.remove_prefix(1);
        }
        size_t digits = 0;
        while (digits < s.size() && s[digits] >= '0' && s[digits] <= '9') ++digits;
        if (digits == 0 || digits > 3) return std::nullopt;
        unsigned v = 0;
        std::from_chars(s.data(), s.data() + digits, v);
        if (v > 255) return std::nullopt;
        out = (out << 8) | v;
        s.remove_prefix(digits);
    }
    if (!s.empty()) return std::nullopt;
    return out;
}

std::string formatIpv4(Ipv4 a)
{
    char buf[16];
    std::snprintf(buf, sizeof buf, "%u.%u.%u.%u", (a >> 24) & 0xFFu, (a >> 16) & 0xFFu,
                  (a >> 8) & 0xFFu, a & 0xFFu);
    return buf;
}

Ipv4 prefixMask(int prefix)
{
    if (prefix <= 0) return 0;
    if (prefix >= 32) return 0xFFFFFFFFu;
    return ~((1u << (32 - prefix)) - 1u);
}

bool Ipv4Subnet::contains(Ipv4 a) const
{
    return (a & prefixMask(prefix)) == network;
}

namespace {

// "a", "a.b", "a.b.c" with an optional trailing dot: the octets, left-aligned,
// and how many were given.  A full "a.b.c.d" is left to parseIpv4.
std::optional<std::pair<Ipv4, int>> parsePartialIpv4(std::string_view s)
{
    if (!s.empty() && s.back() == '.') s.remove_suffix(1);
    Ipv4 out = 0;
    int parts = 0;
    while (!s.empty()) {
        if (parts == 3) return std::nullopt;
        if (parts > 0) {
            if (s.front() != '.') return std::nullopt;
            s.remove_prefix(1);
        }
        size_t digits = 0;
        while (digits < s.size() && s[digits] >= '0' && s[digits] <= '9') ++digits;
        if (digits == 0 || digits > 3) return std::nullopt;
        unsigned v = 0;
        std::from_chars(s.data(), s.data() + digits, v);
        if (v > 255) return std::nullopt;
        out |= Ipv4(v) << (24 - 8 * parts);
        ++parts;
        s.remove_prefix(digits);
    }
    if (parts == 0) return std::nullopt;
    return std::pair{out, parts};
}

// "/n" or "/a.b.c.d" (contiguous ones).  -1 when it is neither.
int parsePrefix(std::string_view p)
{
    if (p.empty()) return -1;
    if (p.find('.') != std::string_view::npos) {
        const auto mask = parseIpv4(p);
        if (!mask) return -1;
        int ones = 0;
        while (ones < 32 && (*mask & (0x80000000u >> ones))) ++ones;
        return prefixMask(ones) == *mask ? ones : -1;
    }
    if (p.size() > 2) return -1;
    for (char c : p)
        if (c < '0' || c > '9') return -1;
    int prefix = 0;
    std::from_chars(p.data(), p.data() + p.size(), prefix);
    return prefix <= 32 ? prefix : -1;
}

} // namespace

std::optional<Ipv4Subnet> parseIpv4Subnet(std::string_view text)
{
    std::string_view s = trim(text);
    int prefix = -1;
    const size_t slash = s.find('/');
    if (slash != std::string_view::npos) {
        prefix = parsePrefix(s.substr(slash + 1));
        if (prefix < 0) return std::nullopt;
        s = s.substr(0, slash);
    }
    if (const auto ip = parseIpv4(s)) {
        if (prefix < 0) prefix = 32;
        return Ipv4Subnet{*ip & prefixMask(prefix), prefix};
    }
    const auto partial = parsePartialIpv4(s);
    if (!partial) return std::nullopt;
    if (prefix < 0) prefix = 8 * partial->second;
    return Ipv4Subnet{partial->first & prefixMask(prefix), prefix};
}

std::vector<Ipv4Interface> ipv4Interfaces()
{
    std::vector<Ipv4Interface> out;
    ifaddrs *list = nullptr;
    if (getifaddrs(&list) != 0) return out;
    for (ifaddrs *i = list; i; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET) continue;
        Ipv4Interface f;
        f.name = i->ifa_name ? i->ifa_name : "";
        f.ip = ntohl(reinterpret_cast<const sockaddr_in *>(i->ifa_addr)->sin_addr.s_addr);
        if (i->ifa_netmask)
            f.netmask = ntohl(reinterpret_cast<const sockaddr_in *>(i->ifa_netmask)->sin_addr.s_addr);
        if ((i->ifa_flags & IFF_BROADCAST) && i->ifa_broadaddr
            && i->ifa_broadaddr->sa_family == AF_INET)
            f.broadcast = ntohl(reinterpret_cast<const sockaddr_in *>(i->ifa_broadaddr)->sin_addr.s_addr);
        f.up = (i->ifa_flags & IFF_UP) != 0;
        f.running = (i->ifa_flags & IFF_RUNNING) != 0;
        f.loopback = (i->ifa_flags & IFF_LOOPBACK) != 0;
        out.push_back(std::move(f));
    }
    freeifaddrs(list);
    return out;
}

} // namespace lyra::net
