// lyra::net WebSocketServer, on loopback, against a hand-rolled client.
//   ctest --test-dir build -R net_websocket

#include "net/TcpSocket.h"
#include "net/WebSocket.h"

#include <QCoreApplication>
#include <QElapsedTimer>

#include <CoreFoundation/CoreFoundation.h>

#include <cstdio>
#include <functional>
#include <memory>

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

static QCoreApplication *g_app = nullptr;

static bool spin(const std::function<bool()> &done, int ms = 3000)
{
    QElapsedTimer t;
    t.start();
    while (!done() && t.elapsed() < ms) {
        g_app->processEvents(QEventLoop::AllEvents, 5);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
    }
    return done();
}

// A client frame: FIN set, masked as RFC 6455 requires of clients.
static QByteArray clientFrame(std::uint8_t op, const QByteArray &payload, bool fin = true,
                              bool masked = true)
{
    QByteArray f;
    f.append(char((fin ? 0x80 : 0) | op));
    const qsizetype n = payload.size();
    const char maskBit = masked ? char(0x80) : char(0);
    if (n < 126) {
        f.append(char(maskBit | char(n)));
    } else if (n <= 0xFFFF) {
        f.append(char(maskBit | 126));
        f.append(char(n >> 8));
        f.append(char(n & 0xFF));
    } else {
        f.append(char(maskBit | 127));
        for (int i = 7; i >= 0; --i) f.append(char((std::uint64_t(n) >> (8 * i)) & 0xFF));
    }
    const char mask[4] = {0x12, 0x34, 0x56, 0x78};
    if (masked) f.append(mask, 4);
    for (qsizetype i = 0; i < n; ++i)
        f.append(masked ? char(payload[i] ^ mask[i & 3]) : payload[i]);
    return f;
}

// One server frame off the front of `buf`: opcode and payload.
static bool takeServerFrame(QByteArray &buf, std::uint8_t *op, QByteArray *payload)
{
    if (buf.size() < 2) return false;
    const auto *u = reinterpret_cast<const std::uint8_t *>(buf.constData());
    if (u[1] & 0x80) return false;   // servers must not mask
    std::uint64_t len = u[1] & 0x7F;
    qsizetype head = 2;
    if (len == 126) {
        if (buf.size() < 4) return false;
        len = (std::uint64_t(u[2]) << 8) | u[3];
        head = 4;
    } else if (len == 127) {
        if (buf.size() < 10) return false;
        len = 0;
        for (int i = 0; i < 8; ++i) len = (len << 8) | u[2 + i];
        head = 10;
    }
    if (std::uint64_t(buf.size()) < std::uint64_t(head) + len) return false;
    *op = u[0] & 0x0F;
    *payload = buf.mid(head, qsizetype(len));
    buf.remove(0, head + qsizetype(len));
    return true;
}

struct Client {
    TcpSocket sock;
    QByteArray in;
    bool up = false;
    bool closed = false;
    explicit Client(std::uint16_t port)
    {
        QObject::connect(&sock, &TcpSocket::connected, [this] { up = true; });
        QObject::connect(&sock, &TcpSocket::readyRead, [this] { in += sock.readAll(); });
        QObject::connect(&sock, &TcpSocket::disconnected, [this] { closed = true; });
        sock.connectToHost("127.0.0.1", port);
        spin([this] { return up; });
    }
    bool handshake(const QByteArray &extraHeaders = {}, const QByteArray &key = "dGhlIHNhbXBsZSBub25jZQ==")
    {
        QByteArray req = "GET /tci HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\n"
                         "Connection: keep-alive, Upgrade\r\nSec-WebSocket-Version: 13\r\n";
        if (!key.isEmpty()) req += "Sec-WebSocket-Key: " + key + "\r\n";
        req += extraHeaders + "\r\n";
        sock.write(req);
        if (!spin([this] { return in.contains("\r\n\r\n") || closed; })) return false;
        const qsizetype end = in.indexOf("\r\n\r\n");
        const QByteArray head = in.left(end);
        in.remove(0, end + 4);
        return head.startsWith("HTTP/1.1 101");
    }
    bool frame(std::uint8_t *op, QByteArray *payload, int ms = 3000)
    {
        // spin() asks done() once more at the end, so latch the first frame.
        bool got = false;
        spin([&] {
            if (!got) got = takeServerFrame(in, op, payload);
            return got || closed;
        }, ms);
        return got || takeServerFrame(in, op, payload);
    }
};

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    g_app = &app;

    // RFC 6455 section 1.3's worked example.
    CHECK(webSocketAccept("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");

    WebSocketServer server;
    CHECK(server.listen(kLoopbackIpv4, 0));
    const std::uint16_t port = server.serverPort();
    CHECK(server.isListening() && port != 0);

    WebSocket *ws = nullptr;
    QStringList texts;
    QList<QByteArray> binaries;
    bool wsGone = false;
    QObject::connect(&server, &WebSocketServer::newConnection, [&] {
        while (WebSocket *w = server.nextPendingConnection()) {
            ws = w;
            QObject::connect(w, &WebSocket::textMessageReceived, [&](const QString &t) { texts << t; });
            QObject::connect(w, &WebSocket::binaryMessageReceived,
                             [&](const QByteArray &b) { binaries << b; });
            QObject::connect(w, &WebSocket::disconnected, [&] { wsGone = true; });
        }
    });

    // Handshake, with the accept key in the 101.
    {
        Client c(port);
        CHECK(c.handshake());
        CHECK(spin([&] { return ws != nullptr; }));
        CHECK(ws && ws->isConnected() && ws->peerIsLoopback() && ws->peerText() == "127.0.0.1");
        CHECK(ws && ws->origin().isEmpty());   // native client: no Origin

        // Text in, both ways.
        c.sock.write(clientFrame(0x1, "ready;"));
        CHECK(spin([&] { return texts.size() == 1; }));
        CHECK(texts.value(0) == "ready;");
        CHECK(ws->sendTextMessage(QStringLiteral("protocol:Lyra,2.0;")) > 0);
        std::uint8_t op = 0;
        QByteArray p;
        CHECK(c.frame(&op, &p) && op == 0x1 && p == "protocol:Lyra,2.0;");

        // UTF-8 survives.
        c.sock.write(clientFrame(0x1, QStringLiteral("spot:Ø7X;").toUtf8()));
        CHECK(spin([&] { return texts.size() == 2; }));
        CHECK(texts.value(1) == QStringLiteral("spot:Ø7X;"));

        // Fragmented binary arrives whole; a ping between fragments is answered.
        c.sock.write(clientFrame(0x2, "abc", false) + clientFrame(0x9, "hb")
                     + clientFrame(0x0, "def", false) + clientFrame(0x0, "g", true));
        CHECK(spin([&] { return binaries.size() == 1; }));
        CHECK(binaries.value(0) == "abcdefg");
        CHECK(c.frame(&op, &p) && op == 0xA && p == "hb");

        // 16-bit and 64-bit lengths, both directions.
        const QByteArray mid(300, 'm'), big(70000, 'b');
        c.sock.write(clientFrame(0x2, mid) + clientFrame(0x2, big));
        CHECK(spin([&] { return binaries.size() == 3; }));
        CHECK(binaries.value(1) == mid && binaries.value(2) == big);
        ws->sendBinaryMessage(big);
        CHECK(c.frame(&op, &p) && op == 0x2 && p == big);

        // Several frames in one write, all delivered in order.
        texts.clear();
        c.sock.write(clientFrame(0x1, "a;") + clientFrame(0x1, "b;") + clientFrame(0x1, "c;"));
        CHECK(spin([&] { return texts.size() == 3; }));
        CHECK(texts.join(QString()) == "a;b;c;");

        // Client close: the server answers with Close and disconnects.
        QByteArray closePayload;
        closePayload.append(char(0x03)).append(char(0xE8));   // 1000
        c.sock.write(clientFrame(0x8, closePayload));
        CHECK(c.frame(&op, &p) && op == 0x8 && p.left(2) == closePayload);
        CHECK(spin([&] { return wsGone && c.closed; }));
        CHECK(ws->state() == WebSocket::State::Unconnected);
        ws->deleteLater();
        ws = nullptr;
        wsGone = false;
    }

    // Server close(): Close frame with code and reason, then the TCP close.
    {
        Client c(port);
        CHECK(c.handshake("Origin: https://example.test\r\n"));
        CHECK(spin([&] { return ws != nullptr; }));
        CHECK(ws->origin() == "https://example.test");
        ws->close(WebSocket::kClosePolicyViolated, QStringLiteral("address refused"));
        std::uint8_t op = 0;
        QByteArray p;
        CHECK(c.frame(&op, &p) && op == 0x8);
        CHECK(p.size() >= 2 && std::uint8_t(p[0]) == 0x03 && std::uint8_t(p[1]) == 0xF0);   // 1008
        CHECK(p.mid(2) == "address refused");
        CHECK(spin([&] { return wsGone && c.closed; }));
        ws->deleteLater();
        ws = nullptr;
        wsGone = false;
    }

    // An unmasked client frame is a protocol error: Close 1002.
    {
        Client c(port);
        CHECK(c.handshake());
        CHECK(spin([&] { return ws != nullptr; }));
        c.sock.write(clientFrame(0x1, "nope", true, false));
        std::uint8_t op = 0;
        QByteArray p;
        CHECK(c.frame(&op, &p) && op == 0x8);
        CHECK(p.size() >= 2 && std::uint8_t(p[0]) == 0x03 && std::uint8_t(p[1]) == 0xEA);   // 1002
        CHECK(spin([&] { return wsGone; }));
        ws->deleteLater();
        ws = nullptr;
        wsGone = false;
    }

    // A 64-bit length that would wrap the bounds checks: Close, no read.
    for (const std::uint8_t top : {std::uint8_t(0xFF), std::uint8_t(0x7F)}) {
        Client c(port);
        CHECK(c.handshake());
        CHECK(spin([&] { return ws != nullptr; }));
        QByteArray f;
        f.append(char(0x82)).append(char(0x80 | 127)).append(char(top));
        for (int i = 0; i < 7; ++i) f.append(char(0xFF));
        f.append("\x01\x02\x03\x04", 4).append("xx");
        c.sock.write(f);
        std::uint8_t op = 0;
        QByteArray p;
        CHECK(c.frame(&op, &p) && op == 0x8);
        CHECK(p.size() >= 2 && std::uint8_t(p[1]) == (top == 0xFF ? 0xEA : 0xF1));   // 1002 / 1009
        CHECK(spin([&] { return wsGone; }));
        ws->deleteLater();
        ws = nullptr;
        wsGone = false;
    }

    // Bad handshakes: 400 without a key, 426 on a wrong version; never handed out.
    {
        Client c(port);
        CHECK(!c.handshake({}, QByteArray()));
        CHECK(spin([&] { return c.closed; }));
        CHECK(ws == nullptr && !server.hasPendingConnections());
    }
    {
        Client c(port);
        c.sock.write("GET / HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                     "Sec-WebSocket-Key: x\r\nSec-WebSocket-Version: 8\r\n\r\n");
        CHECK(spin([&] { return c.closed; }));
        CHECK(c.in.startsWith("HTTP/1.1 426") && c.in.contains("Sec-WebSocket-Version: 13"));
        CHECK(ws == nullptr);
    }

    // A client that just goes away: disconnected() fires.
    {
        auto c = std::make_unique<Client>(port);
        CHECK(c->handshake());
        CHECK(spin([&] { return ws != nullptr; }));
        c.reset();
        CHECK(spin([&] { return wsGone; }));
        ws->deleteLater();
        ws = nullptr;
    }

    server.close();
    CHECK(!server.isListening());

    if (failures) {
        std::fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    std::printf("net_websocket: ok\n");
    return 0;
}
