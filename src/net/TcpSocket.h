// Lyra — IPv4 TCP client and server sockets for a Qt thread, without Qt
// Network (qt-free-engine ticket 03).  BSD sockets watched by
// QSocketNotifiers, with the QTcpSocket / QTcpServer signal shapes the DX
// cluster feeder, the MCP server and the TCI server were written against.
//
// Like QTcpSocket, write() only queues: the bytes go out, and bytesWritten()
// fires, from the event loop.  So a bytesWritten() slot that writes again
// never re-enters itself.

#pragma once

#include "net/Ipv4.h"

#include <QByteArray>
#include <QObject>

#include <cstdint>
#include <deque>
#include <string>

class QSocketNotifier;
struct sockaddr;

namespace lyra::net {

class TcpServer;

class TcpSocket : public QObject {
    Q_OBJECT
public:
    enum class State { Unconnected, Resolving, Connecting, Connected, Closing };

    explicit TcpSocket(QObject *parent = nullptr);
    ~TcpSocket() override;

    // Resolves `host` (a name or a dotted quad) and connects.  connected() or
    // errorOccurred() follows.  A socket already open is aborted first.
    void connectToHost(const std::string &host, std::uint16_t port);

    // Received bytes: all of them, or at most `max`.
    QByteArray readAll();
    QByteArray read(std::int64_t max);
    std::int64_t bytesAvailable() const { return in_.size(); }
    // Stop reading from the kernel once this much sits unread (0 = no
    // limit), so a peer that outruns us is held back by TCP itself.
    void setReadBufferSize(std::int64_t bytes);

    // Queues `data`; it is sent from the event loop.  Ignored unless connected.
    void write(const QByteArray &data);
    void write(const char *data) { write(QByteArray(data)); }
    std::int64_t bytesToWrite() const { return out_.size(); }

    // Closes once the queued bytes are sent, then emits disconnected().
    void disconnectFromHost();
    // Closes now, dropping queued bytes.  Emits nothing.  Safe in any slot.
    void abort();

    State state() const { return state_; }
    // The peer's IPv4 address; 0 for a peer on the IPv6 loopback.
    Ipv4 peerAddress() const { return peer_; }
    // 127.0.0.0/8 or ::1.
    bool peerIsLoopback() const { return peerLoopback6_ || (peer_ >> 24) == 127; }
    std::uint16_t peerPort() const { return peerPort_; }
    std::string errorString() const { return error_; }
    // The errno behind errorString(); 0 when the name was not found.
    int errorNumber() const { return errno_; }

signals:
    void connected();
    void readyRead();
    void bytesWritten(qint64 bytes);
    // The connection ended: the peer closed it, an error broke it, or
    // disconnectFromHost() finished.  Only after connected().
    void disconnected();
    // Resolve, connect, read or write failed; errorString() says why.  A
    // connected socket then also emits disconnected().
    void errorOccurred();

private:
    friend class TcpServer;
    void adopt(int fd, Ipv4 peer, std::uint16_t peerPort,
               bool peerLoopback6 = false);   // accepted
    void startConnect(Ipv4 addr, std::uint16_t port);
    void watch();
    void onReadable();
    void onWritable();
    void flush();
    void updateReadNotifier();
    void closeFd();
    void fail(const std::string &what, int err);
    void finishDisconnect();

    int fd_ = -1;
    State state_ = State::Unconnected;
    QSocketNotifier *readN_ = nullptr;
    QSocketNotifier *writeN_ = nullptr;
    QByteArray in_;
    QByteArray out_;
    std::int64_t readLimit_ = 0;
    Ipv4 peer_ = 0;
    std::uint16_t peerPort_ = 0;
    bool peerLoopback6_ = false;
    std::string error_;
    int errno_ = 0;
    unsigned connectSerial_ = 0;   // drops a stale resolve after abort()
};

class TcpServer : public QObject {
    Q_OBJECT
public:
    explicit TcpServer(QObject *parent = nullptr);
    ~TcpServer() override;

    // Port 0 picks one.  SO_REUSEADDR, so a restart can take the port back
    // while old connections sit in TIME_WAIT.
    bool listen(Ipv4 addr, std::uint16_t port);
    // [::1] only (IPV6_V6ONLY), for a loopback service that should also answer
    // a client that tries "localhost" over IPv6 first.
    bool listenIpv6Loopback(std::uint16_t port);
    void close();
    bool isListening() const { return fd_ >= 0; }
    std::uint16_t serverPort() const;
    std::string errorString() const { return error_; }

    bool hasPendingConnections() const { return !pending_.empty(); }
    // The next accepted socket, parented to this server (as QTcpServer's
    // are), or nullptr.
    TcpSocket *nextPendingConnection();

signals:
    void newConnection();

private:
    bool startListening(int family, const sockaddr *addr, unsigned addrLen);
    void onReadable();

    int fd_ = -1;
    QSocketNotifier *notifier_ = nullptr;
    std::deque<TcpSocket *> pending_;
    std::string error_;
};

} // namespace lyra::net
