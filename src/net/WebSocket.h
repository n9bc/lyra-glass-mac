// Lyra — a WebSocket server (RFC 6455, server side only, no TLS) on
// lyra::net::TcpServer, without Qt WebSockets (qt-free-engine ticket 03).
// Serves the TCI protocol.  The signal names match the QWebSocket /
// QWebSocketServer ones TciServer was written against.
//
//   WebSocketServer srv;
//   srv.listen(kLoopbackIpv4, 40001);
//   connect(&srv, &WebSocketServer::newConnection, ...);   // nextPendingConnection()
//
// A connection is handed out once its opening handshake has succeeded.
// Messages may arrive fragmented; each signal carries a whole message.

#pragma once

#include "net/Ipv4.h"

#include <QByteArray>
#include <QObject>
#include <QString>

#include <cstdint>
#include <deque>
#include <string>
#include <string_view>

class QTimer;

namespace lyra::net {

class TcpServer;
class TcpSocket;
class WebSocketServer;

// Sec-WebSocket-Accept for a client's Sec-WebSocket-Key:
// base64(SHA-1(key + the RFC 6455 GUID)).
std::string webSocketAccept(std::string_view key);

class WebSocket : public QObject {
    Q_OBJECT
public:
    enum class State { Handshaking, Connected, Closing, Unconnected };

    ~WebSocket() override;

    State state() const { return state_; }
    bool isConnected() const { return state_ == State::Connected; }
    Ipv4 peerAddress() const;
    bool peerIsLoopback() const;
    // "192.168.1.5", or "::1" for the IPv6 loopback.
    QString peerText() const;
    // The handshake's Origin header: empty from a native client, set by a
    // browser.  Not checked here (QWebSocketServer did not check it either);
    // the caller decides.
    QString origin() const { return origin_; }

    // Bytes queued (frame included), or 0 when not connected.
    qint64 sendTextMessage(const QString &text);
    qint64 sendBinaryMessage(const QByteArray &data);
    void ping(const QByteArray &payload = {});

    // Sends a Close frame with `code` and `reason`, then closes the
    // connection once it has gone.  disconnected() follows.
    void close(std::uint16_t code = 1000, const QString &reason = {});
    // Drops the connection without a Close frame.  disconnected() follows
    // if it was open.
    void abort();

    static constexpr std::uint16_t kCloseNormal = 1000;
    static constexpr std::uint16_t kCloseProtocolError = 1002;
    static constexpr std::uint16_t kClosePolicyViolated = 1008;
    static constexpr std::uint16_t kCloseTooBig = 1009;

signals:
    void textMessageReceived(const QString &message);
    void binaryMessageReceived(const QByteArray &message);
    void pong(const QByteArray &payload);
    void disconnected();

private:
    friend class WebSocketServer;
    WebSocket(TcpSocket *tcp, WebSocketServer *server);

    void onReadyRead();
    void onTcpDisconnected();
    bool handshake();          // false: wait for more bytes, or it failed
    void parseFrames();
    void sendFrame(std::uint8_t opcode, const QByteArray &payload);
    void protocolError(std::uint16_t code, const char *why);

    TcpSocket *tcp_ = nullptr;
    WebSocketServer *server_ = nullptr;
    State state_ = State::Handshaking;
    QByteArray in_;
    QByteArray message_;          // fragments so far
    std::uint8_t messageOp_ = 0;  // 1 text, 2 binary, 0 none in progress
    bool emittedDisconnect_ = false;
    bool announced_ = false;      // handed to the server's pending queue
    QString origin_;
};

class WebSocketServer : public QObject {
    Q_OBJECT
public:
    explicit WebSocketServer(QObject *parent = nullptr);
    ~WebSocketServer() override;

    bool listen(Ipv4 addr, std::uint16_t port);
    void close();
    bool isListening() const;
    std::uint16_t serverPort() const;
    QString errorString() const;

    bool hasPendingConnections() const { return !ready_.empty(); }
    // The next connection whose handshake succeeded, or nullptr.  The caller
    // owns it (deleteLater() it once disconnected).
    WebSocket *nextPendingConnection();

    // Largest message accepted (frames or a fragmented whole); a bigger one
    // closes the connection with 1009.
    static constexpr qint64 kMaxMessageBytes = 16 * 1024 * 1024;
    // A connection that has not finished its handshake by then is dropped.
    static constexpr int kHandshakeTimeoutMs = 10000;

signals:
    void newConnection();

private:
    friend class WebSocket;
    void onTcpConnection();
    void handshakeDone(WebSocket *ws);

    TcpServer *tcp_ = nullptr;
    std::deque<WebSocket *> ready_;
};

} // namespace lyra::net
