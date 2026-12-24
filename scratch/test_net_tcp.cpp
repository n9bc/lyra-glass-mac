// lyra::net TcpSocket / TcpServer, on loopback.
//   ctest --test-dir build -R net_tcp

#include "net/TcpSocket.h"

#include <QCoreApplication>
#include <QElapsedTimer>

#include <CoreFoundation/CoreFoundation.h>

#include <cstdio>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#include <functional>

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

// Runs both Qt's event loop and the CFRunLoop (which drains GCD's main queue,
// where name lookups report back) until `done` or the time runs out.
static bool spin(QCoreApplication &app, const std::function<bool()> &done, int ms = 3000)
{
    QElapsedTimer t;
    t.start();
    while (!done() && t.elapsed() < ms) {
        app.processEvents(QEventLoop::AllEvents, 5);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
    }
    return done();
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);

    TcpServer server;
    CHECK(server.listen(kLoopbackIpv4, 0));
    const std::uint16_t port = server.serverPort();
    CHECK(port != 0 && server.isListening());

    // A second listen on the same port fails with a reason.
    {
        TcpServer clash;
        CHECK(!clash.listen(kLoopbackIpv4, port));
        CHECK(!clash.errorString().empty());
    }

    TcpSocket *peer = nullptr;
    QObject::connect(&server, &TcpServer::newConnection, [&] {
        while (TcpSocket *s = server.nextPendingConnection()) peer = s;
    });

    // Connect by name; echo a line both ways.
    TcpSocket client;
    bool connected = false;
    QObject::connect(&client, &TcpSocket::connected, [&] { connected = true; });
    client.write("queued before connect\n");
    client.connectToHost("localhost", port);
    CHECK(spin(app, [&] { return connected && peer; }));
    CHECK(client.state() == TcpSocket::State::Connected);
    CHECK(peer && peer->peerAddress() == kLoopbackIpv4);
    CHECK(client.peerAddress() == kLoopbackIpv4 && client.peerPort() == port);

    // The write made before connectToHost was dropped, as QTcpSocket drops
    // a write on an unconnected socket.
    QByteArray atPeer;
    QObject::connect(peer, &TcpSocket::readyRead, [&] { atPeer += peer->readAll(); });
    client.write("hello\n");
    CHECK(spin(app, [&] { return atPeer.endsWith("hello\n"); }));
    CHECK(!atPeer.contains("queued before connect"));

    // write() only queues: bytesWritten comes later, never inside write().
    qint64 written = 0;
    bool inWrite = false, reentered = false;
    QObject::connect(&client, &TcpSocket::bytesWritten, [&](qint64 n) {
        if (inWrite) reentered = true;
        written += n;
    });
    const QByteArray big(4 * 1024 * 1024, 'x');
    inWrite = true;
    client.write(big);
    inWrite = false;
    CHECK(client.bytesToWrite() == big.size());
    atPeer.clear();
    CHECK(spin(app, [&] { return atPeer.size() == big.size(); }, 10000));
    CHECK(written == big.size() && !reentered && client.bytesToWrite() == 0);

    // Read limit: the peer holds no more than the limit until it reads.
    peer->disconnect();
    peer->setReadBufferSize(1000);
    client.write(QByteArray(50000, 'y'));
    spin(app, [&] { return false; }, 300);
    CHECK(peer->bytesAvailable() == 1000);
    CHECK(peer->read(400).size() == 400 && peer->bytesAvailable() == 600);
    qint64 total = 400;
    peer->setReadBufferSize(0);
    QObject::connect(peer, &TcpSocket::readyRead, [&] { total += peer->readAll().size(); });
    total += peer->readAll().size();
    CHECK(spin(app, [&] { return total == 50000; }));

    // disconnectFromHost sends what is queued, then both ends see the close.
    bool clientGone = false, peerGone = false;
    QByteArray tail;
    QObject::connect(&client, &TcpSocket::disconnected, [&] { clientGone = true; });
    QObject::connect(peer, &TcpSocket::disconnected, [&] { peerGone = true; });
    peer->disconnect(peer, &TcpSocket::readyRead, nullptr, nullptr);
    QObject::connect(peer, &TcpSocket::readyRead, [&] { tail += peer->readAll(); });
    client.write("last words");
    client.disconnectFromHost();
    CHECK(spin(app, [&] { return clientGone && peerGone; }));
    CHECK(tail == "last words");
    CHECK(client.state() == TcpSocket::State::Unconnected);

    // The IPv6 loopback listener: a ::1 client is accepted and is loopback.
    {
        TcpServer six;
        if (six.listenIpv6Loopback(0)) {
            TcpSocket *in6 = nullptr;
            QObject::connect(&six, &TcpServer::newConnection,
                             [&] { in6 = six.nextPendingConnection(); });
            const int fd = ::socket(AF_INET6, SOCK_STREAM, 0);
            sockaddr_in6 a{};
            a.sin6_len = sizeof a;
            a.sin6_family = AF_INET6;
            a.sin6_port = htons(six.serverPort());
            a.sin6_addr = in6addr_loopback;
            CHECK(::connect(fd, reinterpret_cast<sockaddr *>(&a), sizeof a) == 0);
            CHECK(spin(app, [&] { return in6 != nullptr; }));
            CHECK(in6 && in6->peerIsLoopback() && in6->peerAddress() == 0);
            ::close(fd);
        } else {
            std::fprintf(stderr, "note: no IPv6 loopback here (%s)\n", six.errorString().c_str());
        }
    }
    CHECK(client.peerIsLoopback());

    // Refused: errorOccurred, no disconnected.
    {
        TcpServer gone;
        CHECK(gone.listen(kLoopbackIpv4, 0));
        const std::uint16_t deadPort = gone.serverPort();
        gone.close();
        TcpSocket c;
        bool err = false, disc = false;
        QObject::connect(&c, &TcpSocket::errorOccurred, [&] { err = true; });
        QObject::connect(&c, &TcpSocket::disconnected, [&] { disc = true; });
        c.connectToHost("127.0.0.1", deadPort);
        CHECK(spin(app, [&] { return err; }));
        CHECK(!disc && !c.errorString().empty());
    }

    // Unknown host.
    {
        TcpSocket c;
        bool err = false;
        QObject::connect(&c, &TcpSocket::errorOccurred, [&] { err = true; });
        c.connectToHost("no-such-host.invalid", 7300);
        CHECK(spin(app, [&] { return err; }, 10000));
    }

    // abort() mid-resolve: nothing fires afterwards.
    {
        TcpSocket c;
        bool any = false;
        QObject::connect(&c, &TcpSocket::connected, [&] { any = true; });
        QObject::connect(&c, &TcpSocket::errorOccurred, [&] { any = true; });
        c.connectToHost("localhost", port);
        c.abort();
        spin(app, [&] { return false; }, 300);
        CHECK(!any);
    }

    // Deleting a socket from its own readyRead (deleteLater) is safe, and a
    // peer that closes is seen as disconnected.
    {
        TcpSocket *c = new TcpSocket;
        bool up = false;
        QObject::connect(c, &TcpSocket::connected, [&] { up = true; });
        peer = nullptr;
        c->connectToHost("127.0.0.1", port);
        CHECK(spin(app, [&] { return up && peer; }));
        bool deleted = false;
        QObject::connect(c, &QObject::destroyed, [&] { deleted = true; });
        QObject::connect(c, &TcpSocket::readyRead, [&] { c->abort(); c->deleteLater(); });
        peer->write("bye");
        bool peerSaw = false;
        QObject::connect(peer, &TcpSocket::disconnected, [&] { peerSaw = true; });
        CHECK(spin(app, [&] { return deleted && peerSaw; }));
    }

    if (failures) {
        std::fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    std::printf("net_tcp: ok\n");
    return 0;
}
