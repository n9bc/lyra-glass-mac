// Lyra — TCP sockets.  See TcpSocket.h.

#include "net/TcpSocket.h"

#include "net/Resolve.h"

#include <QPointer>
#include <QSocketNotifier>

#include <algorithm>
#include <arpa/inet.h>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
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

void makeNonBlocking(int fd)
{
    ::fcntl(fd, F_SETFL, ::fcntl(fd, F_GETFL) | O_NONBLOCK);
    ::fcntl(fd, F_SETFD, FD_CLOEXEC);
    const int one = 1;
    ::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
}

void dropNotifier(QSocketNotifier *&n)
{
    if (!n) return;
    // Disabled before the fd closes; deleted later, because this may run
    // inside a slot that notifier is still emitting.
    n->setEnabled(false);
    n->disconnect();
    n->deleteLater();
    n = nullptr;
}

constexpr std::int64_t kReadChunk = 64 * 1024;

} // namespace

// ---- TcpSocket ------------------------------------------------------------

TcpSocket::TcpSocket(QObject *parent) : QObject(parent) {}

TcpSocket::~TcpSocket() { closeFd(); }

void TcpSocket::connectToHost(const std::string &host, std::uint16_t port)
{
    abort();
    error_.clear();
    errno_ = 0;
    state_ = State::Resolving;
    const unsigned serial = ++connectSerial_;
    resolveIpv4(host, this, [this, serial, port](std::optional<Ipv4> addr) {
        if (serial != connectSerial_ || state_ != State::Resolving) return;
        if (!addr) {
            state_ = State::Unconnected;
            error_ = "host not found";
            emit errorOccurred();
            return;
        }
        startConnect(*addr, port);
    });
}

void TcpSocket::startConnect(Ipv4 addr, std::uint16_t port)
{
    fd_ = ::socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd_ < 0) {
        state_ = State::Unconnected;
        errno_ = errno;
        error_ = std::string("socket: ") + std::strerror(errno_);
        emit errorOccurred();
        return;
    }
    makeNonBlocking(fd_);
    peer_ = addr;
    peerPort_ = port;
    const sockaddr_in s = toSockaddr(addr, port);
    const int rc = ::connect(fd_, reinterpret_cast<const sockaddr *>(&s), sizeof s);
    if (rc != 0 && errno != EINPROGRESS) {
        const int err = errno;
        closeFd();
        state_ = State::Unconnected;
        errno_ = err;
        error_ = std::string("connect: ") + std::strerror(err);
        emit errorOccurred();
        return;
    }
    state_ = State::Connecting;
    watch();
    writeN_->setEnabled(true);   // writable == the handshake finished
    readN_->setEnabled(false);
    if (rc == 0) onWritable();   // loopback can connect at once
}

void TcpSocket::adopt(int fd, Ipv4 peer, std::uint16_t peerPort, bool peerLoopback6)
{
    fd_ = fd;
    makeNonBlocking(fd_);
    peer_ = peer;
    peerPort_ = peerPort;
    peerLoopback6_ = peerLoopback6;
    state_ = State::Connected;
    watch();
}

void TcpSocket::watch()
{
    readN_ = new QSocketNotifier(fd_, QSocketNotifier::Read, this);
    connect(readN_, &QSocketNotifier::activated, this, &TcpSocket::onReadable);
    writeN_ = new QSocketNotifier(fd_, QSocketNotifier::Write, this);
    writeN_->setEnabled(false);
    connect(writeN_, &QSocketNotifier::activated, this, &TcpSocket::onWritable);
}

void TcpSocket::updateReadNotifier()
{
    if (!readN_) return;
    const bool room = readLimit_ <= 0 || in_.size() < readLimit_;
    readN_->setEnabled(room && (state_ == State::Connected || state_ == State::Closing));
}

void TcpSocket::setReadBufferSize(std::int64_t bytes)
{
    readLimit_ = bytes;
    updateReadNotifier();
}

QByteArray TcpSocket::readAll()
{
    QByteArray out;
    out.swap(in_);
    updateReadNotifier();
    return out;
}

QByteArray TcpSocket::read(std::int64_t max)
{
    if (max >= in_.size()) return readAll();
    QByteArray out = in_.left(static_cast<qsizetype>(max));
    in_.remove(0, static_cast<qsizetype>(max));
    updateReadNotifier();
    return out;
}

void TcpSocket::onReadable()
{
    if (fd_ < 0) return;
    bool got = false;
    bool eof = false;
    for (;;) {
        std::int64_t want = kReadChunk;
        if (readLimit_ > 0) want = std::min<std::int64_t>(want, readLimit_ - in_.size());
        if (want <= 0) break;
        const qsizetype at = in_.size();
        in_.resize(at + static_cast<qsizetype>(want));
        const ssize_t n = ::recv(fd_, in_.data() + at, static_cast<size_t>(want), 0);
        if (n > 0) {
            in_.resize(at + n);
            got = true;
            continue;
        }
        in_.resize(at);
        if (n == 0) { eof = true; break; }
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) break;
        const int err = errno;
        if (got) {
            QPointer<TcpSocket> self(this);
            emit readyRead();
            if (!self || fd_ < 0) return;
        }
        fail("recv", err);
        return;
    }
    updateReadNotifier();
    if (got) {
        QPointer<TcpSocket> self(this);
        emit readyRead();
        if (!self || fd_ < 0) return;
    }
    if (eof) finishDisconnect();
}

void TcpSocket::onWritable()
{
    if (fd_ < 0) return;
    if (state_ == State::Connecting) {
        int err = 0;
        socklen_t len = sizeof err;
        ::getsockopt(fd_, SOL_SOCKET, SO_ERROR, &err, &len);
        if (err != 0) {
            closeFd();
            state_ = State::Unconnected;
            errno_ = err;
            error_ = std::string("connect: ") + std::strerror(err);
            emit errorOccurred();
            return;
        }
        const int one = 1;
        ::setsockopt(fd_, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
        state_ = State::Connected;
        writeN_->setEnabled(!out_.isEmpty());
        updateReadNotifier();
        emit connected();
        return;
    }
    flush();
}

void TcpSocket::flush()
{
    std::int64_t sent = 0;
    while (!out_.isEmpty()) {
        const ssize_t n = ::send(fd_, out_.constData(), static_cast<size_t>(out_.size()), 0);
        if (n > 0) {
            out_.remove(0, n);
            sent += n;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
        fail("send", errno);
        return;
    }
    if (writeN_) writeN_->setEnabled(!out_.isEmpty());
    if (sent > 0) {
        QPointer<TcpSocket> self(this);
        emit bytesWritten(sent);
        if (!self || fd_ < 0) return;
    }
    if (state_ == State::Closing && out_.isEmpty()) finishDisconnect();
}

void TcpSocket::write(const QByteArray &data)
{
    if (data.isEmpty()) return;
    if (state_ != State::Connected && state_ != State::Connecting) return;
    out_ += data;
    if (writeN_ && state_ == State::Connected) writeN_->setEnabled(true);
}

void TcpSocket::disconnectFromHost()
{
    if (state_ == State::Resolving || state_ == State::Connecting) {
        abort();
        return;
    }
    if (state_ != State::Connected) return;
    state_ = State::Closing;
    if (out_.isEmpty()) finishDisconnect();
}

void TcpSocket::finishDisconnect()
{
    if (fd_ < 0) return;
    out_.clear();
    closeFd();
    state_ = State::Unconnected;
    emit disconnected();
}

void TcpSocket::abort()
{
    ++connectSerial_;
    closeFd();
    out_.clear();
    in_.clear();
    state_ = State::Unconnected;
}

void TcpSocket::closeFd()
{
    dropNotifier(readN_);
    dropNotifier(writeN_);
    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }
}

void TcpSocket::fail(const std::string &what, int err)
{
    errno_ = err;
    error_ = what + ": " + std::strerror(err);
    const bool wasConnected = state_ == State::Connected || state_ == State::Closing;
    QPointer<TcpSocket> self(this);
    emit errorOccurred();
    if (!self) return;
    if (wasConnected) {
        finishDisconnect();
    } else {
        closeFd();
        state_ = State::Unconnected;
    }
}

// ---- TcpServer ------------------------------------------------------------

TcpServer::TcpServer(QObject *parent) : QObject(parent) {}

TcpServer::~TcpServer() { close(); }

bool TcpServer::listen(Ipv4 addr, std::uint16_t port)
{
    const sockaddr_in s = toSockaddr(addr, port);
    return startListening(AF_INET, reinterpret_cast<const sockaddr *>(&s), sizeof s);
}

bool TcpServer::listenIpv6Loopback(std::uint16_t port)
{
    sockaddr_in6 s{};
    s.sin6_len = sizeof s;
    s.sin6_family = AF_INET6;
    s.sin6_port = htons(port);
    s.sin6_addr = in6addr_loopback;
    return startListening(AF_INET6, reinterpret_cast<const sockaddr *>(&s), sizeof s);
}

bool TcpServer::startListening(int family, const sockaddr *addr, unsigned addrLen)
{
    close();
    error_.clear();
    fd_ = ::socket(family, SOCK_STREAM, IPPROTO_TCP);
    if (fd_ < 0) {
        error_ = std::string("socket: ") + std::strerror(errno);
        return false;
    }
    makeNonBlocking(fd_);
    const int one = 1;
    ::setsockopt(fd_, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (family == AF_INET6) ::setsockopt(fd_, IPPROTO_IPV6, IPV6_V6ONLY, &one, sizeof one);
    if (::bind(fd_, addr, addrLen) != 0 || ::listen(fd_, SOMAXCONN) != 0) {
        error_ = std::strerror(errno);
        ::close(fd_);
        fd_ = -1;
        return false;
    }
    notifier_ = new QSocketNotifier(fd_, QSocketNotifier::Read, this);
    connect(notifier_, &QSocketNotifier::activated, this, &TcpServer::onReadable);
    return true;
}

void TcpServer::close()
{
    dropNotifier(notifier_);
    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }
    for (TcpSocket *s : pending_) delete s;
    pending_.clear();
}

std::uint16_t TcpServer::serverPort() const
{
    sockaddr_storage s{};
    socklen_t l = sizeof s;
    if (fd_ < 0 || ::getsockname(fd_, reinterpret_cast<sockaddr *>(&s), &l) != 0) return 0;
    if (s.ss_family == AF_INET6) return ntohs(reinterpret_cast<const sockaddr_in6 &>(s).sin6_port);
    return ntohs(reinterpret_cast<const sockaddr_in &>(s).sin_port);
}

TcpSocket *TcpServer::nextPendingConnection()
{
    if (pending_.empty()) return nullptr;
    TcpSocket *s = pending_.front();
    pending_.pop_front();
    return s;
}

void TcpServer::onReadable()
{
    bool any = false;
    for (;;) {
        sockaddr_storage peer{};
        socklen_t len = sizeof peer;
        const int fd = ::accept(fd_, reinterpret_cast<sockaddr *>(&peer), &len);
        if (fd < 0) {
            if (errno == EINTR) continue;
            break;   // EAGAIN, or a connection that died in the queue
        }
        auto *s = new TcpSocket(this);
        if (peer.ss_family == AF_INET6) {
            const auto &p6 = reinterpret_cast<const sockaddr_in6 &>(peer);
            s->adopt(fd, 0, ntohs(p6.sin6_port), IN6_IS_ADDR_LOOPBACK(&p6.sin6_addr));
        } else {
            const auto &p4 = reinterpret_cast<const sockaddr_in &>(peer);
            s->adopt(fd, ntohl(p4.sin_addr.s_addr), ntohs(p4.sin_port));
        }
        pending_.push_back(s);
        any = true;
    }
    if (any) emit newConnection();
}

} // namespace lyra::net
