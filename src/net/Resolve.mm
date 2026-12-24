// Lyra — asynchronous IPv4 name lookup.  See Resolve.h.

#include "net/Resolve.h"

#include <QObject>
#include <QPointer>

#include <dispatch/dispatch.h>
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>

#include <memory>

namespace lyra::net {

namespace {

std::optional<Ipv4> lookup(const std::string &host)
{
    addrinfo hints{};
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_DGRAM;
    addrinfo *res = nullptr;
    if (::getaddrinfo(host.c_str(), nullptr, &hints, &res) != 0 || !res) return std::nullopt;
    std::optional<Ipv4> out;
    for (addrinfo *i = res; i; i = i->ai_next) {
        if (i->ai_family == AF_INET && i->ai_addr) {
            out = ntohl(reinterpret_cast<const sockaddr_in *>(i->ai_addr)->sin_addr.s_addr);
            break;
        }
    }
    ::freeaddrinfo(res);
    return out;
}

} // namespace

void resolveIpv4(std::string host, QObject *guard,
                 std::function<void(std::optional<Ipv4>)> callback)
{
    // Shared state the blocks copy by pointer: the guard is only read on the
    // main queue, where it was made.
    struct Job {
        std::string host;
        QPointer<QObject> guard;
        std::function<void(std::optional<Ipv4>)> callback;
        std::optional<Ipv4> result;
    };
    auto job = std::make_shared<Job>(Job{std::move(host), guard, std::move(callback), {}});

    if (const auto literal = parseIpv4(job->host)) {
        job->result = literal;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (job->guard) job->callback(job->result);
        });
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        job->result = lookup(job->host);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (job->guard) job->callback(job->result);
        });
    });
}

} // namespace lyra::net
