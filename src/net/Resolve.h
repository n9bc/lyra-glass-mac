// Lyra — asynchronous IPv4 name lookup, without Qt Network (qt-free-engine
// ticket 03).  Replaces QHostInfo::lookupHost for the engine's one use (the
// NTP drift check).
//
//   lyra::net::resolveIpv4("time.cloudflare.com", this,
//                          [this](std::optional<lyra::net::Ipv4> a) { ... });
//
// getaddrinfo runs on a GCD background queue; the callback runs on the main
// queue (the app's main thread), and is dropped if `guard` has been destroyed
// by then.  `guard` must live on the main thread.

#pragma once

#include "net/Ipv4.h"

#include <functional>
#include <optional>
#include <string>

class QObject;

namespace lyra::net {

// The first IPv4 address for `host`, or nullopt when it has none.  A dotted
// quad resolves to itself without a lookup on the network.
void resolveIpv4(std::string host, QObject *guard,
                 std::function<void(std::optional<Ipv4>)> callback);

} // namespace lyra::net
