// Lyra — MCP server.  See McpServer.h.

#include "mcp/McpServer.h"

#include "mcp/McpTxGuard.h"
#include "net/TcpSocket.h"

#include <QDebug>
#include <QElapsedTimer>
#include <QJsonDocument>
#include <QPointer>
#include <QSettings>
#include <QTimer>

#include <algorithm>

namespace lyra::mcp {

namespace {

constexpr auto kKeyEnabled = "mcp/enabled";
constexpr auto kKeyPort = "mcp/port";
constexpr auto kKeyAllowControl = "mcp/allow_control";
constexpr auto kKeyAllowTransmit = "mcp/allow_transmit";
constexpr auto kKeyToken = "mcp/token";
constexpr auto kKeyTxMaxSeconds = "mcp/tx_max_seconds";
constexpr auto kKeyTxMaxDrive = "mcp/tx_max_drive_pct";
constexpr auto kGroupTools = "mcp/tools";   // mcp/tools/<name>: one tool's switch

qint64 monoMs()
{
    static QElapsedTimer t = [] {
        QElapsedTimer e;
        e.start();
        return e;
    }();
    return t.elapsed();
}

QByteArray errorBody(const QByteArray &text)
{
    QJsonObject o;
    o.insert(QStringLiteral("error"), QString::fromUtf8(text));
    return QJsonDocument(o).toJson(QJsonDocument::Compact);
}

QString onOff(bool on) { return on ? QStringLiteral("on") : QStringLiteral("off"); }

// As much as one request can take (McpHttp.h), plus slack for the CRLFs
// between requests: a pipelining client's surplus stays in the socket.
constexpr qsizetype kMaxBuffered = HttpParser::kMaxHeaderBytes + HttpParser::kMaxBodyBytes + 8 * 1024;
// The socket's own read buffer, so TCP holds back what is not read.
constexpr qint64 kSocketReadBuffer = 64 * 1024;

// Text a client chose, as one log line: control characters become spaces.
QString oneLine(QString t)
{
    for (QChar &c : t) {
        const QChar::Category k = c.category();
        if (k == QChar::Other_Control || k == QChar::Other_Format || k == QChar::Separator_Line
            || k == QChar::Separator_Paragraph)
            c = QLatin1Char(' ');
    }
    return t;
}

// Header bytes as a log line takes them: printable ASCII, at most max.
QByteArray printable(QByteArray b, qsizetype max = 200)
{
    if (b.size() > max) b = b.left(max) + "...";
    for (char &ch : b)
        if (uchar(ch) < 0x20 || uchar(ch) >= 0x7f) ch = '?';
    return b;
}

}  // namespace

McpServer::McpServer(QObject *parent)
    : QObject(parent), tcp_(new lyra::net::TcpServer(this)), tcp6_(new lyra::net::TcpServer(this)), sweep_(new QTimer(this)),
      protocol_(&registry_)
{
    QSettings s;
    enabled_ = s.value(QLatin1String(kKeyEnabled), false).toBool();
    port_ = quint16(std::clamp(s.value(QLatin1String(kKeyPort), int(kDefaultPort)).toInt(), 1024, 65535));
    allowControl_ = s.value(QLatin1String(kKeyAllowControl), true).toBool();
    allowTransmit_ = s.value(QLatin1String(kKeyAllowTransmit), false).toBool();
    token_ = s.value(QLatin1String(kKeyToken)).toString().trimmed();
    txMaxSeconds_ = std::clamp(s.value(QLatin1String(kKeyTxMaxSeconds), 30).toInt(), 1,
                               TxGuard::kMaxSecondsCeiling);
    txMaxDrivePct_ = std::clamp(s.value(QLatin1String(kKeyTxMaxDrive), 25).toInt(), 0, 100);
    // Only the switches turned off are worth keeping: a tool not named here
    // (one added in a later version, too) starts on.
    s.beginGroup(QLatin1String(kGroupTools));
    for (const QString &name : s.childKeys())
        if (!s.value(name, true).toBool()) toolsOff_.insert(name);
    s.endGroup();

    connect(tcp_, &lyra::net::TcpServer::newConnection, this, [this] { onNewConnection(tcp_); });
    connect(tcp6_, &lyra::net::TcpServer::newConnection, this, [this] { onNewConnection(tcp6_); });
    sweep_->setInterval(5 * 1000);
    connect(sweep_, &QTimer::timeout, this, &McpServer::sweepIdle);

    protocol_.setInstructions([this] { return instructions(); });
    protocol_.setGate([this](const Tool &t) { return refusal(t); });
    protocol_.setCallLog([this](const QString &client, const QString &tool, const QJsonObject &args,
                                const ToolResult &res, qint64 ms) {
        ++calls_;
        QString a = QString::fromUtf8(QJsonDocument(args).toJson(QJsonDocument::Compact));
        if (a.size() > 300) a = a.left(297) + QStringLiteral("...");
        // A connection that never initialized is nobody's: not the last
        // client's.
        const QString who = client.isEmpty() ? QStringLiteral("unnamed client") : client;
        if (res.isError)
            qInfo().noquote() << "[mcp]" << who << tool << a << "-> refused:"
                              << oneLine(res.data.value(QStringLiteral("error")).toString()) << "-"
                              << oneLine(res.data.value(QStringLiteral("message")).toString())
                              << QStringLiteral("(%1 ms)").arg(ms);
        else
            qInfo().noquote() << "[mcp]" << who << tool << a << QStringLiteral("-> ok (%1 ms)").arg(ms);
    });

    logState("settings");
}

McpServer::~McpServer()
{
    stop();
}

void McpServer::setServerVersion(const QString &v)
{
    protocol_.setServerVersion(v);
}

void McpServer::setTxGuard(TxGuard *g)
{
    guard_ = g;
    applyGuardSettings();
}

TxGuard *McpServer::txGuard() const
{
    return guard_.data();
}

void McpServer::applyGuardSettings()
{
    if (!guard_) return;
    TxLimits l;
    l.maxSeconds = txMaxSeconds_;
    l.maxDrivePct = txMaxDrivePct_;
    guard_->setLimits(l);
    guard_->setAllowed(allowTransmit_ && enabled_);
}

void McpServer::save(const char *key, const QVariant &v)
{
    QSettings().setValue(QLatin1String(key), v);
}

void McpServer::setEnabled(bool on)
{
    if (on == enabled_) {
        if (on && !isListening()) start();
        return;
    }
    enabled_ = on;
    save(kKeyEnabled, on);
    if (on) start();
    else stop();
    applyGuardSettings();
    emit statusChanged();
}

void McpServer::setPort(int p)
{
    p = std::clamp(p, 1024, 65535);
    if (quint16(p) == port_) return;
    port_ = quint16(p);
    save(kKeyPort, p);
    // Running, or on but unable to listen (the old port was taken): try the
    // new port now, so the status never blames it for the old one's error.
    if (enabled_) {
        stop();
        start();
    }
    emit statusChanged();
}

void McpServer::setAllowControl(bool on)
{
    if (on == allowControl_) return;
    allowControl_ = on;
    save(kKeyAllowControl, on);
    logState("control");
    emit statusChanged();
}

void McpServer::setAllowTransmit(bool on)
{
    if (on == allowTransmit_) return;
    allowTransmit_ = on;
    save(kKeyAllowTransmit, on);
    applyGuardSettings();
    logState("transmit");
    emit statusChanged();
}

void McpServer::setToken(const QString &t)
{
    const QString v = t.trimmed();
    if (v == token_) return;
    token_ = v;
    save(kKeyToken, v);
    logState("token");
    emit statusChanged();
}

void McpServer::setTxMaxSeconds(int s)
{
    s = std::clamp(s, 1, TxGuard::kMaxSecondsCeiling);
    if (s == txMaxSeconds_) return;
    txMaxSeconds_ = s;
    save(kKeyTxMaxSeconds, s);
    applyGuardSettings();
    logState("limits");
    emit statusChanged();
}

void McpServer::setTxMaxDrivePct(int p)
{
    p = std::clamp(p, 0, 100);
    if (p == txMaxDrivePct_) return;
    txMaxDrivePct_ = p;
    save(kKeyTxMaxDrive, p);
    applyGuardSettings();
    logState("limits");
    emit statusChanged();
}

QString McpServer::toolDisabledMessage()
{
    return QStringLiteral("turned off in Lyra's settings");
}

bool McpServer::toolEnabled(const QString &name) const
{
    return !toolsOff_.contains(name);
}

bool McpServer::setToolEnabled(const QString &name, bool on)
{
    const Tool *t = registry_.find(name);
    if (!t || !hasToolSwitch(*t)) return false;
    if (on == toolEnabled(name)) return true;
    if (on) toolsOff_.remove(name);
    else toolsOff_.insert(name);
    QSettings().setValue(QLatin1String(kGroupTools) + QLatin1Char('/') + name, on);
    // Only new calls are refused: a key-down this tool started runs on to its
    // limit, or until the client stops it (stop_transmit has no switch).
    qInfo().noquote() << QStringLiteral("[mcp] tool %1: %2").arg(name, onOff(on));
    emit statusChanged();
    return true;
}

QStringList McpServer::toolsOff() const
{
    QStringList out;
    for (const Tool &t : registry_.tools())
        if (toolsOff_.contains(t.name) && hasToolSwitch(t)) out << t.name;
    return out;
}

QVariantMap McpServer::restorableSettings() const
{
    QVariantMap m;
    m.insert(QLatin1String(kKeyPort), int(port_));
    m.insert(QLatin1String(kKeyAllowControl), allowControl_);
    m.insert(QLatin1String(kKeyTxMaxSeconds), txMaxSeconds_);
    m.insert(QLatin1String(kKeyTxMaxDrive), txMaxDrivePct_);
    for (const Tool &t : registry_.tools())
        if (hasToolSwitch(t))
            m.insert(QLatin1String(kGroupTools) + QLatin1Char('/') + t.name, toolEnabled(t.name));
    return m;
}

void McpServer::reloadRestorableSettings()
{
    QSettings s;
    // A restored file may hold anything: an int setting that does not read as
    // one keeps its current value; the setters clamp the rest.
    auto readInt = [&s](const char *key, int current) {
        bool ok = false;
        const int v = s.value(QLatin1String(key), current).toInt(&ok);
        return ok ? v : current;
    };
    setAllowControl(s.value(QLatin1String(kKeyAllowControl), allowControl_).toBool());
    setTxMaxSeconds(readInt(kKeyTxMaxSeconds, txMaxSeconds_));
    setTxMaxDrivePct(readInt(kKeyTxMaxDrive, txMaxDrivePct_));
    for (const Tool &t : registry_.tools())
        if (hasToolSwitch(t))
            setToolEnabled(t.name, s.value(QLatin1String(kGroupTools) + QLatin1Char('/') + t.name,
                                           toolEnabled(t.name)).toBool());
    // Last, since a new port restarts the listener.
    setPort(readInt(kKeyPort, port_));
}

std::optional<ToolResult> McpServer::refusal(const Tool &t) const
{
    if (hasToolSwitch(t) && !toolEnabled(t.name))
        return ToolResult::error(QStringLiteral("tool_disabled"), toolDisabledMessage());
    if (t.kind == ToolKind::Control && !allowControl_)
        return ToolResult::error(
            QStringLiteral("not_allowed"),
            QStringLiteral("the operator has not allowed MCP clients to change the radio's settings "
                           "(Lyra Settings, MCP, \"Allow MCP clients to control the radio\")"));
    return std::nullopt;
}

bool McpServer::start()
{
    if (isListening()) return true;
    lastError_.clear();
    if (!tcp_->listen(lyra::net::kLoopbackIpv4, port_)) {
        lastError_ = QString::fromStdString(tcp_->errorString());
        qWarning().noquote() << "[mcp] cannot listen on 127.0.0.1:" + QString::number(port_) + ":" << lastError_;
        emit statusChanged();
        return false;
    }
    // ::1 as well, best effort: a client told "localhost" may try it first.
    if (!tcp6_->listenIpv6Loopback(port_))
        qInfo().noquote() << "[mcp] not on [::1]:" + QString::number(port_) + ":"
                          << QString::fromStdString(tcp6_->errorString());
    sweep_->start();
    logState("listening");
    applyGuardSettings();
    emit statusChanged();
    return true;
}

void McpServer::stop()
{
    if (guard_ && guard_->keyed()) guard_->stop(QStringLiteral("the MCP server stopped"), QString());
    const bool was = tcp_ && tcp_->isListening();
    if (tcp_) tcp_->close();
    if (tcp6_) tcp6_->close();
    if (sweep_) sweep_->stop();
    const auto sockets = conns_.keys();
    for (lyra::net::TcpSocket *s : sockets) {
        delete conns_.take(s);
        s->disconnect(this);
        s->abort();
        s->deleteLater();
    }
    if (was) {
        qInfo().noquote() << "[mcp] stopped";
        emit statusChanged();
    }
}

bool McpServer::isListening() const
{
    return tcp_ && tcp_->isListening();
}

QString McpServer::endpoint() const
{
    return QStringLiteral("http://127.0.0.1:%1/mcp").arg(port_);
}

QString McpServer::statusText() const
{
    if (!enabled_) return QStringLiteral("Off");
    if (!isListening())
        return lastError_.isEmpty() ? QStringLiteral("Not listening")
                                    : QStringLiteral("Cannot listen on port %1: %2").arg(port_).arg(lastError_);
    QString s = QStringLiteral("Listening on %1").arg(endpoint());
    if (!lastClient_.isEmpty()) s += QStringLiteral(", last client %1").arg(lastClient_);
    return s;
}

void McpServer::logState(const char *what) const
{
    qInfo().noquote() << QStringLiteral("[mcp] %1: server %2%3, control %4, transmit %5, token %6, "
                                        "TX limit %7 s, drive cap %8%")
                             .arg(QLatin1String(what), onOff(enabled_),
                                  enabled_ ? QStringLiteral(" (%1)").arg(endpoint()) : QString(),
                                  onOff(allowControl_), onOff(allowTransmit_), onOff(!token_.isEmpty()))
                             .arg(txMaxSeconds_)
                             .arg(txMaxDrivePct_);
}

QString McpServer::instructions() const
{
    return QStringLiteral(
               "Lyra is a software-defined radio console for the Hermes-Lite 2 transceiver. "
               "Frequencies are in Hz; receivers are 1 (RX1) and 2 (RX2). "
               "Read tools (get_state, get_transmit, list_signals, get_spectrum ...) always work. "
               "Control tools change receive and transmit settings but never key the transmitter; "
               "they work while the operator allows MCP control. "
               "Transmit tools (set_mox, set_tune, set_two_tone, send_cw) key the transmitter only while "
               "the operator allows MCP transmit in Lyra's settings and the console's TX switch is on, "
               "for at most %1 s per key-down, at no more than %2% drive, inside the band plan, and never "
               "while anything else is keyed. They answer at once; get_transmit shows what happened. "
               "stop_transmit always unkeys. The operator can stop MCP transmit at any time, and then it "
               "stays stopped until the operator re-arms it. "
               "Transmit only when the operator has asked you to, on a frequency and in a mode the "
               "operator's licence allows, into a dummy load for testing, and identify as the rules require.")
        .arg(txMaxSeconds_)
        .arg(txMaxDrivePct_);
}

void McpServer::onNewConnection(lyra::net::TcpServer *server)
{
    while (server->hasPendingConnections()) {
        lyra::net::TcpSocket *s = server->nextPendingConnection();
        if (!s) break;
        // Belt and braces: listen() binds loopback, so nothing else connects.
        if (!s->peerIsLoopback() || conns_.size() >= kMaxConnections) {
            if (conns_.size() >= kMaxConnections) logRefusal(503, "too many connections");
            s->abort();
            s->deleteLater();
            continue;
        }
        auto *c = new Conn;
        c->lastActiveMs = monoMs();
        conns_.insert(s, c);
        s->setReadBufferSize(kSocketReadBuffer);
        connect(s, &lyra::net::TcpSocket::readyRead, this, [this, s] { onReadyRead(s); });
        connect(s, &lyra::net::TcpSocket::bytesWritten, this, [this, s] { onBytesWritten(s); });
        connect(s, &lyra::net::TcpSocket::disconnected, this, [this, s] { onDisconnected(s); });
        emit statusChanged();
    }
}

void McpServer::onDisconnected(lyra::net::TcpSocket *s)
{
    if (Conn *c = conns_.take(s)) delete c;
    s->deleteLater();
    emit statusChanged();
}

void McpServer::drop(lyra::net::TcpSocket *s)
{
    delete conns_.take(s);
    s->disconnect(this);
    s->abort();
    s->deleteLater();
    emit statusChanged();
}

void McpServer::closeConn(lyra::net::TcpSocket *s, Conn *c)
{
    if (c) {
        if (c->closingSinceMs >= 0) return;
        c->closingSinceMs = monoMs();
    }
    // Once what is written has gone; disconnected (which deletes c) may come
    // at once.
    s->disconnectFromHost();
}

void McpServer::sweepIdle()
{
    const qint64 t = monoMs();
    const auto sockets = conns_.keys();
    for (lyra::net::TcpSocket *s : sockets) {
        Conn *c = conns_.value(s);
        if (!c) continue;
        if (c->closingSinceMs >= 0) {
            // Its answers have not gone: the client is not reading them.
            if (t - c->closingSinceMs > kCloseGraceMs) drop(s);
            continue;
        }
        if (c->requestStartMs >= 0 && t - c->requestStartMs > kRequestTimeoutMs) {
            logRefusal(408, "a request did not arrive whole in time");
            answer(s, 408, "application/json",
                   errorBody("request not complete within " + QByteArray::number(kRequestTimeoutMs / 1000) + " s"),
                   false);
            continue;
        }
        if (t - c->lastActiveMs > kIdleCloseMs) closeConn(s, c);
    }
}

void McpServer::noteClient(const ClientInfo &client)
{
    if (client.name.isEmpty() || client.name == lastClient_) return;
    lastClient_ = client.name;
    qInfo().noquote() << "[mcp] client" << lastClient_ << client.version << "protocol" << client.protocolVersion;
    emit statusChanged();
}

void McpServer::logRefusal(int status, const QByteArray &why)
{
    // At most one line every 5 s, so a page hammering the port cannot fill the log.
    const qint64 t = monoMs();
    if (t - lastRefusalLogMs_ < 5000) return;
    lastRefusalLogMs_ = t;
    qWarning().noquote() << "[mcp] refused a request (" + QString::number(status) + "):" << QString::fromUtf8(why);
}

void McpServer::answer(lyra::net::TcpSocket *s, int status, const QByteArray &contentType, const QByteArray &body,
                       bool keepAlive, const HttpHeaders &extra)
{
    s->write(httpResponse(status, contentType, body, keepAlive, extra));
    if (!keepAlive) closeConn(s, conns_.value(s));
}

void McpServer::onReadyRead(lyra::net::TcpSocket *s)
{
    Conn *c = conns_.value(s);
    if (!c) return;
    c->lastActiveMs = monoMs();
    if (c->closingSinceMs >= 0) {
        s->readAll();   // closing: whatever else it sends goes unread
        return;
    }
    pump(s, c);
}

void McpServer::onBytesWritten(lyra::net::TcpSocket *s)
{
    Conn *c = conns_.value(s);
    if (!c) return;
    c->lastActiveMs = monoMs();
    if (c->waitingToSend && s->bytesToWrite() <= kMaxUnsentBytes / 2) {
        c->waitingToSend = false;
        pump(s, c);
    }
}

void McpServer::pump(lyra::net::TcpSocket *s, Conn *c)
{
    // inRequest: a tool that spins the event loop must not start this
    // connection's next request inside the one it is answering.
    if (c->passQueued || c->inRequest || c->closingSinceMs >= 0) return;
    // A client that sends requests without reading the answers waits.
    if (s->bytesToWrite() > kMaxUnsentBytes) {
        c->waitingToSend = true;
        return;
    }
    const qint64 room = kMaxBuffered - c->buf.size();
    if (room > 0 && s->bytesAvailable() > 0) c->buf += s->read(room);
    if (c->requestStartMs < 0 && !c->buf.isEmpty()) c->requestStartMs = monoMs();

    const HttpParser::State st = c->parser.feed(c->buf);
    if (st == HttpParser::State::NeedMore) {
        // Only CRLFs between requests: no request is arriving.
        if (c->buf.isEmpty() && !c->parser.midRequest()) c->requestStartMs = -1;
        if (c->parser.wantsContinue()) {
            s->write("HTTP/1.1 100 Continue\r\n\r\n");
            c->parser.markContinueSent();
        }
        return;
    }
    if (st == HttpParser::State::Error) {
        const int status = c->parser.errorStatus();
        const QByteArray text = c->parser.errorText();
        c->buf.clear();
        logRefusal(status, text);
        answer(s, status, "application/json", errorBody(text), false);
        return;
    }
    const HttpRequest r = c->parser.take();
    c->requestStartMs = -1;
    c->inRequest = true;
    handleRequest(s, c, r);
    // Answering may have closed it, and disconnected deletes c.
    if (!conns_.contains(s)) return;
    c->inRequest = false;
    if (c->closingSinceMs >= 0 || s->state() != lyra::net::TcpSocket::State::Connected) return;
    // One request per pass: the next waits its turn behind everything else
    // the main thread has to do.
    if (!c->buf.isEmpty() || s->bytesAvailable() > 0) queuePass(s, c);
}

void McpServer::queuePass(lyra::net::TcpSocket *s, Conn *c)
{
    c->passQueued = true;
    QTimer::singleShot(0, this, [this, p = QPointer<lyra::net::TcpSocket>(s)] {
        if (!p) return;
        Conn *cc = conns_.value(p.data());
        if (!cc) return;
        cc->passQueued = false;
        pump(p.data(), cc);
    });
}

void McpServer::handleRequest(lyra::net::TcpSocket *s, Conn *c, const HttpRequest &r)
{
    const bool keep = r.keepAlive();
    const Admission a = admit(r, port_, token_.toUtf8());
    if (a.status != 0) {
        logRefusal(a.status, a.text + " (" + printable(r.method, 16) + ' ' + printable(r.target) + ", Host " +
                                 printable(r.header("host")) +
                                 (r.hasHeader("origin") ? ", Origin " + printable(r.header("origin")) : QByteArray()) +
                                 ')');
        answer(s, a.status, "application/json", errorBody(a.text), keep && a.status == 405, a.extra);
        return;
    }
    if (!Protocol::acceptsProtocolHeader(r.header("mcp-protocol-version"))) {
        answer(s, 400, "application/json",
               errorBody("unsupported MCP-Protocol-Version " + printable(r.header("mcp-protocol-version"), 40)), keep);
        return;
    }
    lastRequestUtc_ = QDateTime::currentDateTimeUtc();
    noteClient(c->client);
    // The transmit tools name the guard's client by currentClient(): this
    // connection's own, never another's.
    current_ = &c->client;
    const Protocol::Reply rep = protocol_.handle(r.body, &c->client);
    current_ = nullptr;
    noteClient(c->client);   // initialize names it
    if (rep.httpStatus == 202 && rep.body.isEmpty()) {
        answer(s, 202, QByteArray(), QByteArray(), keep);
        return;
    }
    answer(s, rep.httpStatus, "application/json", rep.body, keep);
}

}  // namespace lyra::mcp
