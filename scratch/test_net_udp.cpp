// lyra::net IPv4 helpers and UdpSocket, on loopback.
//   ctest --test-dir build -R net_udp

#include "net/Ipv4.h"
#include "net/Resolve.h"
#include "net/UdpSocket.h"

#include <QCoreApplication>
#include <QElapsedTimer>

#include <CoreFoundation/CoreFoundation.h>

#include <cstdio>
#include <cstring>

using namespace lyra::net;

static int failures = 0;
#define CHECK(cond)                                                          \
    do {                                                                     \
        if (!(cond)) {                                                       \
            std::fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__,     \
                         #cond);                                             \
            ++failures;                                                      \
        }                                                                    \
    } while (0)

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);

    // parse / format
    CHECK(parseIpv4("192.168.1.40") == 0xC0A80128u);
    CHECK(parseIpv4(" 10.0.0.1 ") == 0x0A000001u);
    CHECK(parseIpv4("::ffff:127.0.0.1") == kLoopbackIpv4);
    CHECK(parseIpv4("::FFFF:1.2.3.4") == 0x01020304u);
    CHECK(!parseIpv4("256.1.1.1"));
    CHECK(!parseIpv4("1.2.3"));
    CHECK(!parseIpv4("1.2.3.4.5"));
    CHECK(!parseIpv4("1.2.3.x"));
    CHECK(!parseIpv4(""));
    CHECK(!parseIpv4("::1"));
    CHECK(formatIpv4(0xC0A80128u) == "192.168.1.40");
    CHECK(formatIpv4(0) == "0.0.0.0");

    // subnets
    const auto lan = parseIpv4Subnet("192.168.1.0/24");
    CHECK(lan && lan->prefix == 24 && lan->network == 0xC0A80100u);
    CHECK(lan && lan->contains(0xC0A80128u) && !lan->contains(0xC0A80201u));
    const auto host = parseIpv4Subnet("10.1.2.3");
    CHECK(host && host->prefix == 32 && host->contains(0x0A010203u) && !host->contains(0x0A010204u));
    const auto norm = parseIpv4Subnet("10.1.2.3/8");
    CHECK(norm && norm->network == 0x0A000000u);
    CHECK(parseIpv4Subnet("0.0.0.0/0")->contains(0xDEADBEEFu));
    CHECK(!parseIpv4Subnet("10.0.0.0/33"));
    CHECK(!parseIpv4Subnet("10.0.0.0/"));
    // QHostAddress::parseSubnet's other IPv4 forms
    const auto dotted = parseIpv4Subnet("192.168.1.7/255.255.255.0");
    CHECK(dotted && dotted->prefix == 24 && dotted->network == 0xC0A80100u);
    CHECK(!parseIpv4Subnet("10.0.0.0/255.0.255.0"));   // not contiguous
    const auto three = parseIpv4Subnet("192.168.1");
    CHECK(three && three->prefix == 24 && three->network == 0xC0A80100u);
    const auto two = parseIpv4Subnet("10.1.");
    CHECK(two && two->prefix == 16 && two->network == 0x0A010000u);
    const auto partialPrefix = parseIpv4Subnet("10/8");
    CHECK(partialPrefix && partialPrefix->prefix == 8 && partialPrefix->network == 0x0A000000u);
    CHECK(!parseIpv4Subnet("fe80::1/64"));
    CHECK(!parseIpv4Subnet("10..1"));
    CHECK(!parseIpv4Subnet("nonsense"));
    CHECK(prefixMask(24) == 0xFFFFFF00u && prefixMask(0) == 0 && prefixMask(32) == 0xFFFFFFFFu);

    // interfaces: loopback is listed, up and flagged
    bool sawLo = false;
    for (const auto &i : ipv4Interfaces())
        if (i.ip == kLoopbackIpv4) sawLo = i.up && i.loopback && i.netmask == 0xFF000000u;
    CHECK(sawLo);

    // UDP round trip on loopback, delivered through readyRead
    UdpSocket rx, tx;
    CHECK(rx.bind(kLoopbackIpv4, 0));
    const std::uint16_t port = rx.localPort();
    CHECK(port != 0 && rx.localAddress() == kLoopbackIpv4);
    int got = 0;
    std::string payload;
    Ipv4 from = 0;
    QObject::connect(&rx, &UdpSocket::readyRead, [&] {
        char buf[2048];
        Ipv4 f = 0;
        std::int64_t n;
        while ((n = rx.readDatagram(buf, sizeof buf, &f)) >= 0) {
            ++got;
            payload.assign(buf, static_cast<size_t>(n));
            from = f;
        }
    });
    const char msg[] = "hello hl2";
    CHECK(tx.writeDatagram(msg, std::strlen(msg), kLoopbackIpv4, port) == std::int64_t(std::strlen(msg)));
    CHECK(tx.writeDatagram("second", 6, kLoopbackIpv4, port) == 6);
    QElapsedTimer t;
    t.start();
    while (got < 2 && t.elapsed() < 2000)
        app.processEvents(QEventLoop::AllEvents, 20);
    CHECK(got == 2);
    CHECK(payload == "second");
    CHECK(from == kLoopbackIpv4);

    // Nothing waiting: -1, no error string
    char buf[16];
    CHECK(rx.readDatagram(buf, sizeof buf) == -1);

    // Truncation to cap
    tx.writeDatagram("0123456789", 10, kLoopbackIpv4, port);
    std::int64_t n = -1;
    t.restart();
    rx.disconnect();
    while (n < 0 && t.elapsed() < 2000) {
        app.processEvents(QEventLoop::AllEvents, 20);
        n = rx.readDatagram(buf, 4);
    }
    CHECK(n == 4 && std::memcmp(buf, "0123", 4) == 0);

    // Binding a port in use fails without shareAddress, works with it on both
    UdpSocket a, b;
    CHECK(a.bind(kLoopbackIpv4, 0));
    CHECK(!b.bind(kLoopbackIpv4, a.localPort()));
    CHECK(!b.errorString().empty() && !b.isOpen());
    UdpSocket c, d;
    CHECK(c.bind(kLoopbackIpv4, 0, true));
    CHECK(d.bind(kLoopbackIpv4, c.localPort(), true));

    CHECK(rx.setReceiveBufferSize(1 << 20));

    // close() inside readyRead: no crash, no further signal
    {
        UdpSocket r2;
        CHECK(r2.bind(kLoopbackIpv4, 0));
        int fired = 0;
        QObject::connect(&r2, &UdpSocket::readyRead, [&] { ++fired; r2.close(); });
        tx.writeDatagram("x", 1, kLoopbackIpv4, r2.localPort());
        t.restart();
        while (t.elapsed() < 300) app.processEvents(QEventLoop::AllEvents, 20);
        CHECK(fired == 1 && !r2.isOpen());
    }

    // Async resolve: a literal and localhost; callback dropped once the
    // guard is gone.
    {
        std::optional<Ipv4> lit, local;
        bool litDone = false, localDone = false, droppedRan = false;
        QObject guard;
        resolveIpv4("10.1.2.3", &guard, [&](std::optional<Ipv4> a) { lit = a; litDone = true; });
        resolveIpv4("localhost", &guard, [&](std::optional<Ipv4> a) { local = a; localDone = true; });
        {
            QObject gone;
            resolveIpv4("127.0.0.1", &gone, [&](std::optional<Ipv4>) { droppedRan = true; });
        }
        t.restart();
        // The callbacks come on GCD's main queue.  The app's Cocoa event
        // dispatcher drains it; a bare QCoreApplication's does not, so pump
        // the CFRunLoop here as test_http_client does.
        while (!(litDone && localDone) && t.elapsed() < 5000)
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
        CHECK(litDone && lit == 0x0A010203u);
        CHECK(localDone && local == kLoopbackIpv4);
        CHECK(!droppedRan);
    }

    if (failures) {
        std::fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    std::printf("net_udp: ok\n");
    return 0;
}
