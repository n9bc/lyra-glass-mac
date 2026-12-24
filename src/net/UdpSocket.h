// Lyra — an IPv4 UDP socket for a Qt thread, without Qt Network
// (qt-free-engine ticket 03).  A BSD socket watched by a QSocketNotifier, so
// readyRead() fires on the thread the socket lives on, as QUdpSocket's did.
//
//   lyra::net::UdpSocket s;
//   s.bind(lyra::net::kAnyIpv4, 0);
//   connect(&s, &UdpSocket::readyRead, ...);        // then readDatagram() until -1
//   s.writeDatagram(data, len, lyra::net::kBroadcastIpv4, 1024);
//
// Non-blocking.  Broadcast sends are always allowed (SO_BROADCAST).

#pragma once

#include "net/Ipv4.h"

#include <QObject>

#include <cstdint>
#include <string>

class QSocketNotifier;

namespace lyra::net {

class UdpSocket : public QObject {
    Q_OBJECT
public:
    explicit UdpSocket(QObject *parent = nullptr);
    ~UdpSocket() override;

    // Opens and binds; port 0 picks one.  `shareAddress` sets SO_REUSEADDR and
    // SO_REUSEPORT (QUdpSocket::ShareAddress | ReuseAddressHint).  False with
    // errorString() set on failure; a bound socket is closed first.
    bool bind(Ipv4 addr, std::uint16_t port, bool shareAddress = false);
    void close();          // safe inside a readyRead() slot
    bool isOpen() const { return fd_ >= 0; }

    Ipv4 localAddress() const;
    std::uint16_t localPort() const;

    // Bytes sent, or -1 (errorString() set).  Opens an unbound socket first,
    // as QUdpSocket does, so a send-only socket needs no bind().
    std::int64_t writeDatagram(const void *data, std::size_t len, Ipv4 to,
                               std::uint16_t port);

    // One datagram into `buf`, truncated to `cap`.  Returns its size, or -1
    // when none is waiting (or on error).  `from` / `fromPort` may be null.
    std::int64_t readDatagram(void *buf, std::size_t cap, Ipv4 *from = nullptr,
                              std::uint16_t *fromPort = nullptr);

    bool setReceiveBufferSize(int bytes);
    std::string errorString() const { return error_; }
    int socketDescriptor() const { return fd_; }

signals:
    // Datagrams are waiting.  Read them all, or it fires again.
    void readyRead();

private:
    bool open();
    void fail(const char *what);

    int fd_ = -1;
    QSocketNotifier *notifier_ = nullptr;
    std::string error_;
};

} // namespace lyra::net
