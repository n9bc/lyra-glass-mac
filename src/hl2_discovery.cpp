// Lyra — HPSDR Protocol 1 discovery implementation.  See
// hl2_discovery.h for the protocol summary + the operator-bench-
// verified Python reference at ../lyra/protocol/discovery.py.

#include "hl2_discovery.h"

#include "net/UdpSocket.h"

#include <QSettings>
#include <QtEndian>
#include <QtDebug>
#include <algorithm>

namespace lyra::ipc {

namespace {
QString boardName(int boardId) {
    switch (boardId) {
        case 0:  return QStringLiteral("Atlas");
        case 1:  return QStringLiteral("Hermes");
        case 2:  return QStringLiteral("HermesII");
        case 4:  return QStringLiteral("Angelia");
        case 5:  return QStringLiteral("Orion");
        case 6:  return QStringLiteral("HermesLite");
        case 10: return QStringLiteral("OrionMKII");
        default: return QStringLiteral("Unknown(%1)").arg(boardId);
    }
}

// Protocol-2 board table — reply byte [11].  DIFFERENT numbering from
// the P1 table above (per the openHPSDR P2 discovery spec / p2app
// reference).  Board 1 = Hermes-class is the BrickSDR2's reply, verified
// on N8SDR's unit (MAC 00:1c:c0:a2:22:5c); 10 = Saturn / ANAN G2.
QString boardNameP2(int boardId) {
    switch (boardId) {
        case 0:  return QStringLiteral("Atlas");
        case 1:  return QStringLiteral("Hermes");
        case 2:  return QStringLiteral("HermesII");
        case 3:  return QStringLiteral("Angelia");
        case 4:  return QStringLiteral("Orion");
        case 5:  return QStringLiteral("OrionMKII");
        case 6:  return QStringLiteral("HermesLite");
        case 10: return QStringLiteral("Saturn (ANAN G2)");
        default: return QStringLiteral("P2 board %1").arg(boardId);
    }
}
} // namespace

void HL2Discovery::rememberRadio(const QString &ip, const QString &mac,
                                 const QString &boardName_,
                                 int codeVersion, int betaVersion,
                                 bool busy, int numRxs, int protocol) {
    QSettings s;
    s.beginGroup(QStringLiteral("lastRadio"));
    s.setValue(QStringLiteral("ip"), ip);
    s.setValue(QStringLiteral("mac"), mac);
    s.setValue(QStringLiteral("boardName"), boardName_);
    s.setValue(QStringLiteral("codeVersion"), codeVersion);
    s.setValue(QStringLiteral("betaVersion"), betaVersion);
    s.setValue(QStringLiteral("busy"), busy);
    s.setValue(QStringLiteral("numRxs"), numRxs);
    s.setValue(QStringLiteral("protocol"), protocol);
    s.endGroup();

    // Also keep a cumulative known-IP list so the directed-unicast leg of
    // future sweeps can re-find this radio across a subnet change (the Thetis
    // cross-subnet mechanism).  Append-unique (move-to-most-recent), cap 16.
    // Written only on the main/UI thread (mainwindow.cpp, settingsdialog.cpp);
    // knownRadioIps() reads it on the worker thread — single-writer, and the
    // whole-StringList setValue is atomic, so no torn read / lost update.
    if (!ip.isEmpty()) {
        QStringList ips = s.value(QStringLiteral("knownRadios/ips")).toStringList();
        ips.removeAll(ip);
        ips.append(ip);
        while (ips.size() > 16) ips.removeFirst();
        s.setValue(QStringLiteral("knownRadios/ips"), ips);
    }
}

QString HL2Discovery::formatFirmware(int protocol, int codeVersion,
                                     int betaVersion) {
    if (protocol == 2) {
        QString s = QStringLiteral("v%1.%2")
                        .arg(codeVersion / 10)
                        .arg(codeVersion % 10);
        if (betaVersion > 0)
            s += QStringLiteral(".%1").arg(betaVersion);
        return s;
    }
    return QStringLiteral("v%1.%2").arg(codeVersion).arg(betaVersion);
}

QVariantMap HL2Discovery::savedRadio() const {
    QSettings s;
    s.beginGroup(QStringLiteral("lastRadio"));
    QVariantMap m;
    // Keys match the QML radioModel fields so QML can append directly.
    m[QStringLiteral("ip")]          = s.value(QStringLiteral("ip"));
    m[QStringLiteral("mac")]         = s.value(QStringLiteral("mac"));
    m[QStringLiteral("boardName")]   = s.value(QStringLiteral("boardName"));
    m[QStringLiteral("codeVersion")] = s.value(QStringLiteral("codeVersion"), 0);
    m[QStringLiteral("betaVersion")] = s.value(QStringLiteral("betaVersion"), 0);
    // busy is a LIVE discovery state (another client holds the radio).
    // The remembered entry can't know it without a fresh sweep, so
    // never show stale BUSY — Lyra's own connection is conveyed by the
    // green "connected" border + Close button instead.
    m[QStringLiteral("busy")]        = false;
    m[QStringLiteral("numRxs")]      = s.value(QStringLiteral("numRxs"), 0);
    // Default 1 (P1) for records written before the protocol key existed.
    m[QStringLiteral("protocol")]    = s.value(QStringLiteral("protocol"), 1);
    s.endGroup();
    return m;
}

void HL2Discovery::forgetRadio(const QString &ip) {
    if (ip.isEmpty()) return;
    QSettings s;
    // Clear the remembered record only if it's this IP.
    s.beginGroup(QStringLiteral("lastRadio"));
    const bool savedMatch = (s.value(QStringLiteral("ip")).toString() == ip);
    s.endGroup();
    if (savedMatch) s.remove(QStringLiteral("lastRadio"));
    // Drop it from the cumulative directed-unicast known-IP list too, so a
    // removed radio stops being probed every sweep.
    QStringList known = s.value(QStringLiteral("knownRadios/ips")).toStringList();
    if (known.removeAll(ip) > 0)
        s.setValue(QStringLiteral("knownRadios/ips"), known);
    // Clear the auto-connect IP if it points here, so next launch
    // doesn't reconnect to the radio the operator just removed.
    if (s.value(QStringLiteral("radio/lastIp")).toString() == ip)
        s.remove(QStringLiteral("radio/lastIp"));
}

HL2Discovery::HL2Discovery(QObject *parent) : QObject(parent) {
    deadline_.setSingleShot(true);
    connect(&deadline_, &QTimer::timeout,
            this, &HL2Discovery::onSweepDeadline);

    attemptTimer_.setSingleShot(false);
    connect(&attemptTimer_, &QTimer::timeout, this, [this]() {
        if (attemptsRemaining_-- > 0) {
            sendBroadcastFromAllSockets();
        } else {
            attemptTimer_.stop();
        }
    });

    // Unicast probe(): close the probe socket when its window ends.  If the
    // radio replied, onProbeReadyRead already emitted radioFound; if not, the
    // caller's manual list entry simply stays (Open still connects).
    probeDeadline_.setSingleShot(true);
    connect(&probeDeadline_, &QTimer::timeout, this,
            [this]() {
                if (!probeResolved_) {
                    probeResolved_ = true;
                    emit probeFinished(false, probeIp_, 0);
                }
                releaseUdpLater(probeSock_);
            });
}

void HL2Discovery::releaseUdpLater(std::unique_ptr<lyra::net::UdpSocket> &sock) {
    if (!sock) return;
    lyra::net::UdpSocket *raw = sock.release();
    QObject::disconnect(raw, nullptr, this, nullptr);
    raw->close();
    raw->setParent(nullptr);   // ~HL2Discovery must not also delete this
    raw->deleteLater();
}

void HL2Discovery::releaseScanSockets() {
    for (auto &s : sockets_)
        releaseUdpLater(s);
    sockets_.clear();
    socketBroadcast_.clear();
}

HL2Discovery::~HL2Discovery() = default;

QByteArray HL2Discovery::buildDiscoveryPacket() {
    QByteArray pkt(kPacketLen, char{0});
    pkt[0] = static_cast<char>(0xEF);
    pkt[1] = static_cast<char>(0xFE);
    pkt[2] = static_cast<char>(0x02);
    return pkt;
}

QByteArray HL2Discovery::buildDiscoveryPacketP2() {
    // 60 bytes, all zero except byte [4] = 0x02 (discovery command).  The
    // size IS part of the protocol: a P2 radio only acts on a size-60
    // packet on port 1024, and a P1 radio ignores it (wrong magic/size).
    QByteArray pkt(kPacketLenP2, char{0});
    pkt[4] = static_cast<char>(0x02);
    return pkt;
}

std::vector<HL2Discovery::LocalIf> HL2Discovery::localIPv4Interfaces() const {
    std::vector<LocalIf> out;
    for (const lyra::net::Ipv4Interface &iface : lyra::net::ipv4Interfaces()) {
        if (!iface.up || !iface.running) continue;
        if (iface.loopback) continue;
        if ((iface.ip >> 24) == 127) continue;
        // Link-local / APIPA (169.254.x.x) interfaces are DELIBERATELY
        // INCLUDED here — do NOT re-add a skip.  On a direct PC<->HL2
        // cable with no DHCP server, both ends fall back to 169.254.x.x
        // and the radio is ONLY reachable on that interface; skipping it
        // made direct-connect radios undiscoverable (Add-by-IP was the
        // only workaround — a second user reported exactly this).  The
        // up + running checks above already drop dead/junk link-local
        // NICs, so this only adds an *active* direct-connect segment.
        // iface.broadcast is the subnet-directed broadcast (IP|~mask),
        // e.g. 10.10.30.255 — or 169.254.255.255 for a /16 APIPA NIC; it
        // may be unset on some adapters, in which case the limited
        // 255.255.255.255 broadcast in sendBroadcastFromAllSockets()
        // still reaches the radio on that segment.
        out.push_back(LocalIf{iface.ip, iface.broadcast});
    }
    return out;
}

QStringList HL2Discovery::knownRadioIps() const {
    QSettings s;
    QStringList raw = s.value(QStringLiteral("knownRadios/ips")).toStringList();
    raw << s.value(QStringLiteral("lastRadio/ip")).toString();
    raw << s.value(QStringLiteral("radio/lastIp")).toString();

    QStringList out;
    for (const QString &ip : raw) {
        const QString t = ip.trimmed();
        if (t.isEmpty() || out.contains(t)) continue;
        if (!lyra::net::parseIpv4(t.toStdString())) continue;
        out.append(t);
    }
    return out;
}

bool HL2Discovery::parseReply(const QByteArray &data,
                              lyra::net::Ipv4 sender,
                              RadioInfo &out) const {
    // deskHPSDR new_discovery.c skips 1444-byte IQ frames that can land
    // on the discovery socket while a P2 radio is already streaming.
    if (data.size() == 1444) return false;
    if (data.size() < 24) return false;
    const auto u = reinterpret_cast<const std::uint8_t*>(data.constData());

    // The sender IP is common to both reply shapes.
    const QString ip = QString::fromStdString(lyra::net::formatIpv4(sender));

    // ---- Protocol 1 (Metis) reply: 0xEFFE magic + status ------------
    if (u[0] == 0xEF && u[1] == 0xFE) {
        const std::uint8_t status = u[2];
        if (status != 0x02 && status != 0x03) return false;

        out.protocol    = 1;
        out.ip          = ip;
        out.mac = QString::asprintf(
            "%02X:%02X:%02X:%02X:%02X:%02X",
            u[3], u[4], u[5], u[6], u[7], u[8]);
        out.codeVersion = u[9];
        out.boardId     = u[10];
        out.boardName   = boardName(out.boardId);
        out.isBusy      = (status == 0x03);

        if (out.boardId == kBoardHL2) {
            out.eeConfig = u[11];
            if (data.size() > 16) {
                out.fixedIpHl2 = QString::asprintf(
                    "%d.%d.%d.%d", u[16], u[15], u[14], u[13]);
            }
            if (data.size() > 19) out.numRxs      = u[19];
            if (data.size() > 21) out.betaVersion = u[21];
        } else {
            if (data.size() > 20) out.numRxs = u[20];
        }
        return true;
    }

    // ---- Protocol 2 (openHPSDR) reply: zero sequence + status -------
    // Distinguished from P1 by the four leading zero bytes (P1 leads with
    // 0xEFFE) and from stray traffic by the size-24 minimum + status byte.
    if (u[0] == 0 && u[1] == 0 && u[2] == 0 && u[3] == 0 &&
        (u[4] == 0x02 || u[4] == 0x03)) {
        out.protocol    = 2;
        out.ip          = ip;
        out.mac = QString::asprintf(
            "%02X:%02X:%02X:%02X:%02X:%02X",
            u[5], u[6], u[7], u[8], u[9], u[10]);
        out.boardId     = u[11];
        out.boardName   = boardNameP2(out.boardId);
        // deskHPSDR (new_discovery.c): Brick2 = MAC 02:B2:xx,
        // Brick3 = 02:B3:xx. Protocol is still Hermes / Angelia class;
        // the MAC names the product so the operator sees Brick, not a
        // generic board id. Other MACs (incl. N8SDR 00:1c:c0:…) keep
        // the board table name; P2 Hermes still maps to BrickP2.
        if (u[5] == 0x02 && u[6] == 0xB2)
            out.boardName = QStringLiteral("Brick2");
        else if (u[5] == 0x02 && u[6] == 0xB3)
            out.boardName = QStringLiteral("Brick3");
        out.codeVersion = u[13];              // FPGA firmware (deskHPSDR software_version)
        out.isBusy      = (u[4] == 0x03);
        if (data.size() > 20) out.numRxs      = u[20];   // DDC count
        if (data.size() > 23) out.betaVersion = u[23];   // beta / p2app
        // deskHPSDR hard-sets supported_receivers = 2 for every P2
        // device and does not trust a zero [20] for the UI. Brick
        // Hermes-class replies have been seen with [20]=0.
        if (out.numRxs <= 0)
            out.numRxs = 2;
        return true;
    }

    return false;
}

void HL2Discovery::scan(double timeoutSeconds, int attempts, int protocolOnly) {
    scanProtocolOnly_ = protocolOnly;
    deadline_.stop();          // defensive: a scan() arriving mid-sweep
    attemptTimer_.stop();
    foundMacs_.clear();
    totalFound_ = 0;
    releaseScanSockets();
    // Directed-unicast targets for this sweep (Thetis cross-subnet parity).
    sweepKnownIps_ = knownRadioIps();
    attemptsRemaining_ = std::max(0, attempts - 1);

    const std::vector<LocalIf> ifaces = localIPv4Interfaces();
    if (ifaces.empty()) {
        emit logLine(QStringLiteral("ERROR: no usable IPv4 interfaces"));
        emit scanFinished(0);
        return;
    }
    emit logLine(QStringLiteral("Scanning %1 local interface(s)...")
                 .arg(ifaces.size()));

    for (const LocalIf &lif : ifaces) {
        auto sock = std::make_unique<lyra::net::UdpSocket>(this);
        const QString ifIp = QString::fromStdString(lyra::net::formatIpv4(lif.ip));
        // SO_REUSEADDR so multiple interface-bound sockets coexist
        // on the same port (the HL2 reply lands on whichever socket
        // its routing table associated with the broadcast).
        if (!sock->bind(lif.ip, 0, /*shareAddress=*/true)) {
            emit logLine(QStringLiteral("  bind FAILED on %1: %2")
                         .arg(ifIp, QString::fromStdString(sock->errorString())));
            continue;
        }
        connect(sock.get(), &lyra::net::UdpSocket::readyRead,
                this, &HL2Discovery::onReadyRead);
        emit logLine(QStringLiteral("  socket bound to %1:%2  (subnet bcast %3)")
                     .arg(ifIp)
                     .arg(sock->localPort())
                     .arg(lif.broadcast
                              ? QString::fromStdString(lyra::net::formatIpv4(*lif.broadcast))
                              : QStringLiteral("n/a")));
        sockets_.push_back(std::move(sock));
        socketBroadcast_.push_back(lif.broadcast);   // index-aligned
    }

    if (sockets_.empty()) {
        emit logLine(QStringLiteral("ERROR: zero sockets bound; aborting"));
        emit scanFinished(0);
        return;
    }

    if (!sweepKnownIps_.isEmpty()) {
        emit logLine(QStringLiteral("  directed-unicast leg: %1 known IP(s)")
                     .arg(sweepKnownIps_.size()));
    }

    // First broadcast immediately, then schedule retries at half the
    // total timeout window (so a 2-attempt 1.5s scan retries at 0.75s).
    sendBroadcastFromAllSockets();
    if (attemptsRemaining_ > 0) {
        const int periodMs = std::max(100,
            static_cast<int>(timeoutSeconds * 1000.0 / attempts));
        attemptTimer_.start(periodMs);
    }

    deadline_.start(static_cast<int>(timeoutSeconds * 1000.0));
}

void HL2Discovery::sendBroadcastFromAllSockets() {
    // Probe BOTH protocols every sweep: P1 (63 B, 0xEFFE) for the HL2
    // family, P2 (60 B, cmd byte [4]=0x02) for BrickSDR2 / ANAN G2.  A
    // radio ignores the other protocol's probe, so one sweep covers a
    // mixed bench.
    const QByteArray pktP1 = buildDiscoveryPacket();
    const QByteArray pktP2 = buildDiscoveryPacketP2();
    const lyra::net::Ipv4 limited = lyra::net::kBroadcastIpv4;   // 255.255.255.255
    auto send = [](lyra::net::UdpSocket &sock, const QByteArray &pkt,
                   lyra::net::Ipv4 to) {
        return sock.writeDatagram(pkt.constData(),
                                  static_cast<std::size_t>(pkt.size()), to,
                                  kDiscoveryPort);
    };
    for (std::size_t i = 0; i < sockets_.size(); ++i) {
        auto &sock = sockets_[i];
        // (1) Limited broadcast — reaches radios on the attached segment.
        const bool sendP1 = (scanProtocolOnly_ != 2);
        const bool sendP2 = (scanProtocolOnly_ != 1);
        if (sendP1) {
            const std::int64_t sent = send(*sock, pktP1, limited);
            if (sent != pktP1.size()) {
                emit logLine(QStringLiteral("  send via %1 short/failed: %2")
                             .arg(QString::fromStdString(
                                      lyra::net::formatIpv4(sock->localAddress())),
                                  QString::fromStdString(sock->errorString())));
            }
        }
        if (sendP2)
            send(*sock, pktP2, limited);
        // (2) Subnet-directed broadcast (e.g. 10.10.30.255) — some NICs /
        // switches / firewall configs drop (1) but pass this (and vice
        // versa); sending both maximizes the chance the probe arrives.
        const std::optional<lyra::net::Ipv4> b =
            (i < socketBroadcast_.size()) ? socketBroadcast_[i] : std::nullopt;
        if (b && *b != limited) {
            if (sendP1) send(*sock, pktP1, *b);
            if (sendP2) send(*sock, pktP2, *b);
        }
        // (3) Directed unicast to each known radio IP from THIS NIC (Thetis
        // per-NIC fan-out): finds a fixed-IP / different-subnet radio the
        // broadcast can't, and tries every interface so an ambiguous target
        // isn't lost to the wrong egress.  Replies land on this socket's
        // onReadyRead + the shared foundMacs_ de-dup.
        for (const QString &ipStr : sweepKnownIps_) {
            const auto target = lyra::net::parseIpv4(ipStr.toStdString());
            if (!target) continue;
            if (scanProtocolOnly_ != 2)
                send(*sock, pktP1, *target);
            if (scanProtocolOnly_ != 1)
                send(*sock, pktP2, *target);
        }
    }
}

void HL2Discovery::onReadyRead() {
    auto *sock = qobject_cast<lyra::net::UdpSocket*>(sender());
    if (!sock) return;
    static int s_scanIqDumped = 0;
    char raw[2048];
    lyra::net::Ipv4 sender = 0;
    std::int64_t n;
    while ((n = sock->readDatagram(raw, sizeof raw, &sender)) >= 0) {
        // Leftover P2 IQ (1444 B) on a scan socket must not allocate +
        // logLine on the GUI thread — that is a freeze by itself.
        if (n > 128) {
            if (s_scanIqDumped++ == 0) {
                qWarning("[disc] scan socket dumped IQ-sized datagram "
                         "(%lld B) — leftover P2",
                         static_cast<long long>(n));
            }
            continue;
        }
        const QByteArray buf(raw, static_cast<int>(n));

        RadioInfo info;
        if (!parseReply(buf, sender, info))
            continue;
        if (scanProtocolOnly_ != 0 && info.protocol != scanProtocolOnly_)
            continue;
        if (foundMacs_.contains(info.mac)) continue;
        foundMacs_.insert(info.mac);
        ++totalFound_;
        emit logLine(QStringLiteral(
            "  FOUND: %1  %2  %3  P%5  fw=%4  busy=%6  rxs=%7")
            .arg(info.ip, info.mac, info.boardName,
                 formatFirmware(info.protocol, info.codeVersion,
                                info.betaVersion))
            .arg(info.protocol)
            .arg(info.isBusy ? QStringLiteral("yes")
                              : QStringLiteral("no"))
            .arg(info.numRxs));
        emit radioFound(info.ip, info.mac, info.boardName,
                        info.codeVersion, info.betaVersion,
                        info.isBusy, info.numRxs, info.protocol);
    }
}

void HL2Discovery::onSweepDeadline() {
    attemptTimer_.stop();
    releaseScanSockets();
    sweepKnownIps_.clear();
    emit logLine(QStringLiteral("Discovery complete: %1 radio(s) found")
                 .arg(totalFound_));
    emit scanFinished(totalFound_);
}

void HL2Discovery::probe(const QString &ip, double timeoutSeconds,
                         int protocolOnly) {
    const auto target = lyra::net::parseIpv4(ip.toStdString());
    if (ip.isEmpty() || !target) {
        emit logLine(QStringLiteral("probe: invalid IPv4 '%1'").arg(ip));
        return;
    }
    // Fresh socket per probe. Never unique_ptr-destroy a live socket
    // — Windows can reuse the ephemeral port and leftover Brick IQ then
    // fires readyRead on a dying object (0xc0000005).
    releaseUdpLater(probeSock_);
    probeSock_ = std::make_unique<lyra::net::UdpSocket>(this);
    if (!probeSock_->bind(lyra::net::kAnyIpv4, 0)) {
        emit logLine(QStringLiteral("probe: bind failed: %1")
                     .arg(QString::fromStdString(probeSock_->errorString())));
        releaseUdpLater(probeSock_);
        return;
    }
    connect(probeSock_.get(), &lyra::net::UdpSocket::readyRead,
            this, &HL2Discovery::onProbeReadyRead);
    probeIp_             = ip;
    probeResolved_       = false;
    probeProtocolOnly_   = protocolOnly;
    if (protocolOnly != 2) {
        const QByteArray p = buildDiscoveryPacket();
        probeSock_->writeDatagram(p.constData(), static_cast<std::size_t>(p.size()),
                                  *target, kDiscoveryPort);
    }
    if (protocolOnly != 1) {
        const QByteArray p = buildDiscoveryPacketP2();
        probeSock_->writeDatagram(p.constData(), static_cast<std::size_t>(p.size()),
                                  *target, kDiscoveryPort);
    }
    emit logLine(QStringLiteral("probe: unicast discovery to %1:%2 (P%3)")
                 .arg(ip).arg(kDiscoveryPort)
                 .arg(protocolOnly == 0 ? QStringLiteral("1+2")
                                        : QString::number(protocolOnly)));
    probeDeadline_.start(static_cast<int>(timeoutSeconds * 1000.0));
}

void HL2Discovery::onProbeReadyRead() {
    if (!probeSock_) return;
    char raw[2048];
    lyra::net::Ipv4 sender = 0;
    std::uint16_t port = 0;
    std::int64_t n;
    while (probeSock_ &&
           (n = probeSock_->readDatagram(raw, sizeof raw, &sender, &port)) >= 0) {
        // Leftover Protocol-2 IQ is 1444 B. A successful probe used to
        // leave this socket bound; Windows reuses that ephemeral port,
        // and Brick IQ then starves the GUI thread (EP6 stays healthy).
        if (n > 128) {
            static bool loggedFlood = false;
            if (!loggedFlood) {
                loggedFlood = true;
                qWarning("[disc] probe socket dropped %lld-byte UDP from %s:%u "
                         "(leftover P2 IQ — ignoring until probe closes)",
                         static_cast<long long>(n),
                         lyra::net::formatIpv4(sender).c_str(), port);
            }
            continue;
        }
        const QByteArray buf(raw, static_cast<int>(n));

        RadioInfo info;
        if (!parseReply(buf, sender, info)) continue;
        if (probeProtocolOnly_ != 0 && info.protocol != probeProtocolOnly_)
            continue;
        // No foundMacs_ dedup here (that's sweep bookkeeping) — the UI
        // de-dupes/updates by IP, so re-emitting is harmless.
        emit logLine(QStringLiteral(
            "  PROBE FOUND: %1  %2  %3  P%5  fw=%4  busy=%6  rxs=%7")
            .arg(info.ip, info.mac, info.boardName,
                 formatFirmware(info.protocol, info.codeVersion,
                                info.betaVersion))
            .arg(info.protocol)
            .arg(info.isBusy ? QStringLiteral("yes") : QStringLiteral("no"))
            .arg(info.numRxs));
        emit radioFound(info.ip, info.mac, info.boardName,
                        info.codeVersion, info.betaVersion,
                        info.isBusy, info.numRxs, info.protocol);
        // Resolve the probe immediately on the first valid reply (don't
        // wait out the deadline) so a present radio connects snappily.
        // Close the socket NOW — leaving it bound is what let leftover
        // Brick IQ pin the GUI after Start.
        if (!probeResolved_) {
            probeResolved_ = true;
            probeDeadline_.stop();
            const QString ip = probeIp_;
            const int proto = info.protocol;
            releaseUdpLater(probeSock_);
            emit probeFinished(true, ip, proto);
            return;
        }
    }
}

} // namespace lyra::ipc
