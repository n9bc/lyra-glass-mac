// Lyra — UDP socket.  See UdpSocket.h.

#include "net/UdpSocket.h"

#include <QSocketNotifier>

#include <arpa/inet.h>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

namespace lyra::net {

namespace {

sockaddr_in toSockaddr(Ipv4 a, std::uint16_t port)
{
    sockaddr_in s{};
    s.sin_len = sizeof s;
    s.sin_family = AF_INET;
    s.sin_port = htons(port);
    s.sin_addr.s_addr = htonl(a);
    return s;
}

} // namespace

UdpSocket::UdpSocket(QObject *parent) : QObject(parent) {}

UdpSocket::~UdpSocket() { close(); }

void UdpSocket::fail(const char *what)
{
    error_ = std::string(what) + ": " + std::strerror(errno);
}

bool UdpSocket::open()
{
    if (fd_ >= 0) return true;
    fd_ = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd_ < 0) { fail("socket"); return false; }
    const int one = 1;
    ::setsockopt(fd_, SOL_SOCKET, SO_BROADCAST, &one, sizeof one);
    ::setsockopt(fd_, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
    ::fcntl(fd_, F_SETFL, ::fcntl(fd_, F_GETFL) | O_NONBLOCK);
    ::fcntl(fd_, F_SETFD, FD_CLOEXEC);
    notifier_ = new QSocketNotifier(fd_, QSocketNotifier::Read, this);
    connect(notifier_, &QSocketNotifier::activated, this, &UdpSocket::readyRead);
    return true;
}

bool UdpSocket::bind(Ipv4 addr, std::uint16_t port, bool shareAddress)
{
    close();
    if (!open()) return false;
    if (shareAddress) {
        const int one = 1;
        ::setsockopt(fd_, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
        ::setsockopt(fd_, SOL_SOCKET, SO_REUSEPORT, &one, sizeof one);
    }
    const sockaddr_in s = toSockaddr(addr, port);
    if (::bind(fd_, reinterpret_cast<const sockaddr *>(&s), sizeof s) != 0) {
        fail("bind");
        const std::string keep = error_;
        close();
        error_ = keep;
        return false;
    }
    return true;
}

void UdpSocket::close()
{
    if (notifier_) {
        // Disabled before the fd closes; deleted later, because close() may
        // run inside a readyRead() slot this notifier is still emitting.
        notifier_->setEnabled(false);
        notifier_->disconnect(this);
        notifier_->deleteLater();
        notifier_ = nullptr;
    }
    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }
}

Ipv4 UdpSocket::localAddress() const
{
    sockaddr_in s{};
    socklen_t l = sizeof s;
    if (fd_ < 0 || ::getsockname(fd_, reinterpret_cast<sockaddr *>(&s), &l) != 0) return 0;
    return ntohl(s.sin_addr.s_addr);
}

std::uint16_t UdpSocket::localPort() const
{
    sockaddr_in s{};
    socklen_t l = sizeof s;
    if (fd_ < 0 || ::getsockname(fd_, reinterpret_cast<sockaddr *>(&s), &l) != 0) return 0;
    return ntohs(s.sin_port);
}

std::int64_t UdpSocket::writeDatagram(const void *data, std::size_t len, Ipv4 to,
                                      std::uint16_t port)
{
    if (!open()) return -1;
    const sockaddr_in s = toSockaddr(to, port);
    const ssize_t n = ::sendto(fd_, data, len, 0, reinterpret_cast<const sockaddr *>(&s), sizeof s);
    if (n < 0) { fail("sendto"); return -1; }
    return n;
}

std::int64_t UdpSocket::readDatagram(void *buf, std::size_t cap, Ipv4 *from,
                                     std::uint16_t *fromPort)
{
    if (fd_ < 0) return -1;
    sockaddr_in s{};
    socklen_t l = sizeof s;
    const ssize_t n = ::recvfrom(fd_, buf, cap, 0, reinterpret_cast<sockaddr *>(&s), &l);
    if (n < 0) {
        if (errno != EAGAIN && errno != EWOULDBLOCK) fail("recvfrom");
        return -1;
    }
    if (from) *from = ntohl(s.sin_addr.s_addr);
    if (fromPort) *fromPort = ntohs(s.sin_port);
    return n;
}

bool UdpSocket::setReceiveBufferSize(int bytes)
{
    if (!open()) return false;
    if (::setsockopt(fd_, SOL_SOCKET, SO_RCVBUF, &bytes, sizeof bytes) != 0) {
        fail("SO_RCVBUF");
        return false;
    }
    return true;
}

} // namespace lyra::net
