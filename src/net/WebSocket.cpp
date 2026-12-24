// Lyra — WebSocket server.  See WebSocket.h.

#include "net/WebSocket.h"

#include "net/TcpSocket.h"

#include <QPointer>
#include <QTimer>

#include <array>
#include <cstring>

namespace lyra::net {

namespace {

// SHA-1 (FIPS 180-4), for the handshake's accept key only: RFC 6455 fixes
// the hash, and it guards nothing here.
std::array<std::uint8_t, 20> sha1(std::string_view msg)
{
    std::uint32_t h[5] = {0x67452301u, 0xEFCDAB89u, 0x98BADCFEu, 0x10325476u, 0xC3D2E1F0u};
    std::string data(msg);
    const std::uint64_t bits = std::uint64_t(msg.size()) * 8;
    data.push_back(char(0x80));
    while (data.size() % 64 != 56) data.push_back('\0');
    for (int i = 7; i >= 0; --i) data.push_back(char((bits >> (8 * i)) & 0xFF));

    auto rol = [](std::uint32_t v, int n) { return (v << n) | (v >> (32 - n)); };
    for (size_t block = 0; block < data.size(); block += 64) {
        std::uint32_t w[80];
        for (int i = 0; i < 16; ++i) {
            const auto *p = reinterpret_cast<const unsigned char *>(data.data() + block + 4 * i);
            w[i] = (std::uint32_t(p[0]) << 24) | (std::uint32_t(p[1]) << 16)
                 | (std::uint32_t(p[2]) << 8) | std::uint32_t(p[3]);
        }
        for (int i = 16; i < 80; ++i) w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
        std::uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
        for (int i = 0; i < 80; ++i) {
            std::uint32_t f, k;
            if (i < 20)      { f = (b & c) | (~b & d);           k = 0x5A827999u; }
            else if (i < 40) { f = b ^ c ^ d;                    k = 0x6ED9EBA1u; }
            else if (i < 60) { f = (b & c) | (b & d) | (c & d);  k = 0x8F1BBCDCu; }
            else             { f = b ^ c ^ d;                    k = 0xCA62C1D6u; }
            const std::uint32_t t = rol(a, 5) + f + e + k + w[i];
            e = d; d = c; c = rol(b, 30); b = a; a = t;
        }
        h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
    }
    std::array<std::uint8_t, 20> out{};
    for (int i = 0; i < 5; ++i)
        for (int j = 0; j < 4; ++j) out[size_t(4 * i + j)] = std::uint8_t(h[i] >> (24 - 8 * j));
    return out;
}

std::string base64(const std::uint8_t *p, size_t n)
{
    static const char tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    for (size_t i = 0; i < n; i += 3) {
        const std::uint32_t v = (std::uint32_t(p[i]) << 16)
                              | (i + 1 < n ? std::uint32_t(p[i + 1]) << 8 : 0)
                              | (i + 2 < n ? std::uint32_t(p[i + 2]) : 0);
        out.push_back(tbl[(v >> 18) & 63]);
        out.push_back(tbl[(v >> 12) & 63]);
        out.push_back(i + 1 < n ? tbl[(v >> 6) & 63] : '=');
        out.push_back(i + 2 < n ? tbl[v & 63] : '=');
    }
    return out;
}

QByteArray lower(QByteArray s) { return s.toLower(); }

// Header lookup in a raw request head, case-insensitive name.
QByteArray header(const QList<QByteArray> &lines, const QByteArray &name)
{
    for (const QByteArray &line : lines) {
        const int colon = line.indexOf(':');
        if (colon <= 0) continue;
        if (lower(line.left(colon).trimmed()) == name) return line.mid(colon + 1).trimmed();
    }
    return {};
}

bool hasToken(const QByteArray &value, const QByteArray &token)
{
    for (const QByteArray &t : value.split(','))
        if (lower(t.trimmed()) == token) return true;
    return false;
}

constexpr qsizetype kMaxHandshakeBytes = 8192;

} // namespace

std::string webSocketAccept(std::string_view key)
{
    std::string s(key);
    s += "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
    const auto d = sha1(s);
    return base64(d.data(), d.size());
}

// ---- WebSocket ------------------------------------------------------------

WebSocket::WebSocket(TcpSocket *tcp, WebSocketServer *server)
    : QObject(server), tcp_(tcp), server_(server)
{
    tcp_->setParent(this);
    connect(tcp_, &TcpSocket::readyRead, this, &WebSocket::onReadyRead);
    connect(tcp_, &TcpSocket::disconnected, this, &WebSocket::onTcpDisconnected);
    QTimer::singleShot(WebSocketServer::kHandshakeTimeoutMs, this, [this] {
        if (state_ == State::Handshaking) {
            tcp_->abort();
            state_ = State::Unconnected;
            deleteLater();
        }
    });
}

WebSocket::~WebSocket() = default;

Ipv4 WebSocket::peerAddress() const { return tcp_->peerAddress(); }

bool WebSocket::peerIsLoopback() const { return tcp_->peerIsLoopback(); }

QString WebSocket::peerText() const
{
    if (tcp_->peerAddress() == 0 && tcp_->peerIsLoopback()) return QStringLiteral("::1");
    return QString::fromStdString(formatIpv4(tcp_->peerAddress()));
}

void WebSocket::onReadyRead()
{
    in_ += tcp_->readAll();
    if (state_ == State::Handshaking) {
        if (!handshake()) return;
    }
    if (state_ == State::Connected) parseFrames();
    else if (state_ != State::Handshaking) in_.clear();   // closing: unread
}

bool WebSocket::handshake()
{
    const qsizetype end = in_.indexOf("\r\n\r\n");
    if (end < 0) {
        if (in_.size() > kMaxHandshakeBytes) {
            tcp_->write("HTTP/1.1 431 Request Header Fields Too Large\r\n"
                        "Connection: close\r\nContent-Length: 0\r\n\r\n");
            tcp_->disconnectFromHost();
            state_ = State::Unconnected;
        }
        return false;
    }
    const QList<QByteArray> lines = in_.left(end).split('\n');
    in_.remove(0, end + 4);
    const QList<QByteArray> request = lines.value(0).trimmed().split(' ');
    const bool isGet = request.size() == 3 && request[0] == "GET"
                       && request[2].startsWith("HTTP/1.1");
    const QByteArray key = header(lines, "sec-websocket-key");
    const bool upgrade = hasToken(header(lines, "upgrade"), "websocket")
                         && hasToken(header(lines, "connection"), "upgrade");
    const QByteArray version = header(lines, "sec-websocket-version");
    origin_ = QString::fromUtf8(header(lines, "origin").left(256));

    auto refuse = [this](const char *response) {
        tcp_->write(response);
        tcp_->disconnectFromHost();
        state_ = State::Unconnected;
        return false;
    };
    if (!isGet || !upgrade || key.isEmpty())
        return refuse("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n");
    if (version != "13")
        return refuse("HTTP/1.1 426 Upgrade Required\r\nSec-WebSocket-Version: 13\r\n"
                      "Connection: close\r\nContent-Length: 0\r\n\r\n");

    const std::string accept = webSocketAccept(std::string_view(key.constData(), size_t(key.size())));
    tcp_->write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                "Connection: Upgrade\r\nSec-WebSocket-Accept: "
                + QByteArray::fromStdString(accept) + "\r\n\r\n");
    state_ = State::Connected;
    QPointer<WebSocket> self(this);
    server_->handshakeDone(this);
    return self && state_ == State::Connected;
}

void WebSocket::protocolError(std::uint16_t code, const char *why)
{
    in_.clear();
    message_.clear();
    messageOp_ = 0;
    close(code, QString::fromLatin1(why));
}

void WebSocket::parseFrames()
{
    QPointer<WebSocket> self(this);
    qsizetype pos = 0;
    while (state_ == State::Connected) {
        const auto *u = reinterpret_cast<const std::uint8_t *>(in_.constData()) + pos;
        const qsizetype avail = in_.size() - pos;
        if (avail < 2) break;
        const bool fin = u[0] & 0x80;
        const std::uint8_t op = u[0] & 0x0F;
        if (u[0] & 0x70) return protocolError(kCloseProtocolError, "reserved bits set");
        if (!(u[1] & 0x80)) return protocolError(kCloseProtocolError, "client frame not masked");
        std::uint64_t len = u[1] & 0x7F;
        qsizetype head = 2;
        if (len == 126) {
            if (avail < 4) break;
            len = (std::uint64_t(u[2]) << 8) | u[3];
            head = 4;
        } else if (len == 127) {
            if (avail < 10) break;
            len = 0;
            for (int i = 0; i < 8; ++i) len = (len << 8) | u[2 + i];
            head = 10;
        }
        // RFC 6455: a 64-bit length has its top bit clear.  Bound len on its
        // own before any sum below, so a huge length cannot wrap them.
        if (len >> 63) return protocolError(kCloseProtocolError, "bad frame length");
        const bool control = op & 0x08;
        if (control && (!fin || len > 125))
            return protocolError(kCloseProtocolError, "bad control frame");
        constexpr auto kMax = std::uint64_t(WebSocketServer::kMaxMessageBytes);
        if (len > kMax || std::uint64_t(message_.size()) > kMax - len)
            return protocolError(kCloseTooBig, "message too big");
        if (std::uint64_t(avail) < std::uint64_t(head) + 4 + len) break;

        const std::uint8_t *mask = u + head;
        QByteArray payload(reinterpret_cast<const char *>(u + head + 4), qsizetype(len));
        for (qsizetype i = 0; i < payload.size(); ++i) payload[i] = char(payload[i] ^ mask[i & 3]);
        pos += head + 4 + qsizetype(len);

        switch (op) {
        case 0x0:   // continuation
            if (messageOp_ == 0) return protocolError(kCloseProtocolError, "stray continuation");
            message_ += payload;
            break;
        case 0x1:
        case 0x2:
            if (messageOp_ != 0) return protocolError(kCloseProtocolError, "interleaved message");
            messageOp_ = op;
            message_ = payload;
            break;
        case 0x8: {   // close: answer with the same code, then hang up
            std::uint16_t code = kCloseNormal;
            if (payload.size() >= 2)
                code = std::uint16_t((std::uint8_t(payload[0]) << 8) | std::uint8_t(payload[1]));
            in_.clear();
            close(code);
            return;
        }
        case 0x9:
            sendFrame(0xA, payload);
            continue;
        case 0xA:
            emit pong(payload);
            if (!self) return;
            continue;
        default:
            return protocolError(kCloseProtocolError, "unknown opcode");
        }
        if (!fin) continue;
        const std::uint8_t done = messageOp_;
        QByteArray whole;
        whole.swap(message_);
        messageOp_ = 0;
        if (done == 0x1) emit textMessageReceived(QString::fromUtf8(whole));
        else emit binaryMessageReceived(whole);
        if (!self) return;
    }
    if (self && pos > 0) in_.remove(0, pos);
}

void WebSocket::sendFrame(std::uint8_t opcode, const QByteArray &payload)
{
    QByteArray frame;
    frame.reserve(payload.size() + 10);
    frame.append(char(0x80 | opcode));
    const qsizetype n = payload.size();
    if (n < 126) {
        frame.append(char(n));
    } else if (n <= 0xFFFF) {
        frame.append(char(126));
        frame.append(char((n >> 8) & 0xFF));
        frame.append(char(n & 0xFF));
    } else {
        frame.append(char(127));
        for (int i = 7; i >= 0; --i) frame.append(char((std::uint64_t(n) >> (8 * i)) & 0xFF));
    }
    frame += payload;
    tcp_->write(frame);
}

qint64 WebSocket::sendTextMessage(const QString &text)
{
    if (state_ != State::Connected) return 0;
    const QByteArray utf8 = text.toUtf8();
    sendFrame(0x1, utf8);
    return utf8.size();
}

qint64 WebSocket::sendBinaryMessage(const QByteArray &data)
{
    if (state_ != State::Connected) return 0;
    sendFrame(0x2, data);
    return data.size();
}

void WebSocket::ping(const QByteArray &payload)
{
    if (state_ != State::Connected) return;
    sendFrame(0x9, payload.left(125));
}

void WebSocket::close(std::uint16_t code, const QString &reason)
{
    if (state_ == State::Handshaking) {
        abort();
        return;
    }
    if (state_ != State::Connected) return;
    QByteArray payload;
    payload.append(char(code >> 8));
    payload.append(char(code & 0xFF));
    payload += reason.toUtf8().left(123);
    sendFrame(0x8, payload);
    state_ = State::Closing;
    tcp_->disconnectFromHost();   // disconnected() once the frame has gone
}

void WebSocket::abort()
{
    const bool wasOpen = state_ == State::Connected || state_ == State::Closing;
    tcp_->abort();
    state_ = State::Unconnected;
    if (wasOpen && !emittedDisconnect_) {
        emittedDisconnect_ = true;
        emit disconnected();
    }
}

void WebSocket::onTcpDisconnected()
{
    state_ = State::Unconnected;
    if (!announced_) {
        // Its handshake never finished, so nobody else holds it.
        deleteLater();
        return;
    }
    if (!emittedDisconnect_) {
        emittedDisconnect_ = true;
        emit disconnected();
    }
}

// ---- WebSocketServer ------------------------------------------------------

WebSocketServer::WebSocketServer(QObject *parent)
    : QObject(parent), tcp_(new TcpServer(this))
{
    connect(tcp_, &TcpServer::newConnection, this, &WebSocketServer::onTcpConnection);
}

WebSocketServer::~WebSocketServer() = default;

bool WebSocketServer::listen(Ipv4 addr, std::uint16_t port) { return tcp_->listen(addr, port); }

void WebSocketServer::close()
{
    tcp_->close();
    for (WebSocket *ws : ready_) ws->deleteLater();
    ready_.clear();
}

bool WebSocketServer::isListening() const { return tcp_->isListening(); }

std::uint16_t WebSocketServer::serverPort() const { return tcp_->serverPort(); }

QString WebSocketServer::errorString() const { return QString::fromStdString(tcp_->errorString()); }

WebSocket *WebSocketServer::nextPendingConnection()
{
    if (ready_.empty()) return nullptr;
    WebSocket *ws = ready_.front();
    ready_.pop_front();
    return ws;
}

void WebSocketServer::onTcpConnection()
{
    while (TcpSocket *s = tcp_->nextPendingConnection()) new WebSocket(s, this);
}

void WebSocketServer::handshakeDone(WebSocket *ws)
{
    ws->announced_ = true;
    ready_.push_back(ws);
    emit newConnection();
}

} // namespace lyra::net
