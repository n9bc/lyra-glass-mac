// Lyra — DX-cluster telnet spot feeder.  See dxcluster_feeder.h.

#include "dxcluster_feeder.h"

#include "prefs.h"
#include "spotstore.h"
#include "net/TcpSocket.h"

#include <QRegularExpression>
#include <QSettings>
#include <QTime>
#include <QTimer>

#include <cerrno>
#include <cmath>
#include <cstring>

namespace lyra::ui {

namespace {
constexpr auto kKeyEnabled = "spots/telnet/enabled";
constexpr auto kKeyHost    = "spots/telnet/host";
constexpr auto kKeyPort    = "spots/telnet/port";
constexpr auto kKeyCall    = "spots/telnet/login_call";
constexpr auto kKeyCmds    = "spots/telnet/login_commands";
constexpr auto kSourceTag  = "telnet";
// A node that hangs up this soon after the login, with no spot sent, refused it.
constexpr int  kRefusalMs  = 10000;
constexpr int  kCommandsMs = 1500;   // the login commands follow the call by this

// Known mode keywords a cluster comment may carry (so the mode filter works).
QString modeFromComment(const QString &comment) {
    static const QStringList kModes = {
        QStringLiteral("FT8"), QStringLiteral("FT4"), QStringLiteral("CW"),
        QStringLiteral("RTTY"), QStringLiteral("PSK"), QStringLiteral("JS8"),
        QStringLiteral("SSB"), QStringLiteral("USB"), QStringLiteral("LSB"),
        QStringLiteral("AM"),  QStringLiteral("FM"),  QStringLiteral("JT65"),
        QStringLiteral("JT9"), QStringLiteral("MSK144"), QStringLiteral("Q65"),
        QStringLiteral("FST4"), QStringLiteral("OLIVIA"), QStringLiteral("SSTV")};
    const auto toks = comment.toUpper().split(QRegularExpression(QStringLiteral("[^A-Z0-9]+")),
                                              Qt::SkipEmptyParts);
    for (const QString &t : toks)
        if (kModes.contains(t)) return t;
    return QString();
}

// What the node sent, as text with no control characters or telnet commands.
QString plain(const QByteArray &bytes) {
    QString out;
    for (qsizetype i = 0; i < bytes.size(); ++i) {
        if (uchar(bytes[i]) == 0xFF) {   // IAC, a verb and, from WILL to DONT, an option
            ++i;
            if (i < bytes.size() && uchar(bytes[i]) >= 0xFB && uchar(bytes[i]) != 0xFF) ++i;
            continue;
        }
        const QChar c = QLatin1Char(bytes[i]);
        if (c.isPrint()) out += c;
        else if (c.isSpace()) out += QLatin1Char(' ');
    }
    return out;
}

bool isCall(const QString &s) {
    static const QRegularExpression kCall(QStringLiteral("\\A[A-Z0-9/]{1,16}\\z"));
    return kCall.match(s).hasMatch();
}

// A call and the network's suffixes: "K1TTT-#".
bool isSpotter(const QString &s) {
    static const QRegularExpression kSpotter(QStringLiteral("\\A[A-Za-z0-9/#-]{1,16}\\z"));
    return kSpotter.match(s).hasMatch();
}

// "login:", "Please enter your call: >", "Your callsign?"  Not a text that only
// mentions one, nor the prompt of a node one is logged in to ("W1AW de K1TTT >").
bool asksForCall(const QString &text) {
    static const QRegularExpression kAsks(
        QStringLiteral("(login|call).*:[\\s>]*\\z|\\b(login|call(\\s?sign)?)\\s*[?>]\\s*\\z"),
        QRegularExpression::CaseInsensitiveOption);
    return kAsks.match(text).hasMatch();
}

// From the 2200 m band to 300 GHz, as the logbook's SafeFrequency.
bool isSpotKhz(double khz) { return std::isfinite(khz) && khz >= 100.0 && khz < 300000000.0; }
constexpr int kMaxComment = 80;
}

DxClusterFeeder::DxClusterFeeder(SpotStore *store, Prefs *prefs, QObject *parent)
    : DxClusterFeeder(store, prefs, parent, Pace()) {}

DxClusterFeeder::DxClusterFeeder(SpotStore *store, Prefs *prefs, QObject *parent, Pace pace)
    : QObject(parent), store_(store), prefs_(prefs), pace_(pace) {
    QSettings s;
    enabled_   = s.value(QString::fromLatin1(kKeyEnabled), false).toBool();
    host_      = s.value(QString::fromLatin1(kKeyHost), QString()).toString();
    port_      = qBound(1, s.value(QString::fromLatin1(kKeyPort), 7300).toInt(), 65535);
    loginCall_ = s.value(QString::fromLatin1(kKeyCall), QString()).toString();
    loginCmds_ = s.value(QString::fromLatin1(kKeyCmds), QString()).toString();

    retry_ = new QTimer(this);
    retry_->setSingleShot(true);
    connect(retry_, &QTimer::timeout, this, &DxClusterFeeder::openConnection);
    loginTo_ = new QTimer(this);
    loginTo_->setSingleShot(true);
    connect(loginTo_, &QTimer::timeout, this, [this] {
        prompted_ = loginSent_;   // a late prompt is answered now
        sendLogin();
    });
    connectTo_ = new QTimer(this);
    connectTo_->setSingleShot(true);
    connect(connectTo_, &QTimer::timeout, this, &DxClusterFeeder::onNoAnswer);
    cmdsTo_ = new QTimer(this);
    cmdsTo_->setSingleShot(true);
    connect(cmdsTo_, &QTimer::timeout, this, &DxClusterFeeder::sendCommands);
    loginLimit_ = new QTimer(this);
    loginLimit_->setSingleShot(true);
    connect(loginLimit_, &QTimer::timeout, this, &DxClusterFeeder::onLoginLimit);
    probe_ = new QTimer(this);
    connect(probe_, &QTimer::timeout, this, &DxClusterFeeder::onQuiet);

    if (enabled_ && !host_.trimmed().isEmpty()) openConnection();
}

QString DxClusterFeeder::effectiveCall() const {
    QString c = loginCall_.trimmed();
    if (c.isEmpty() && prefs_) c = prefs_->callsign().trimmed();
    return c.toUpper();
}

void DxClusterFeeder::openConnection() {
    if (!enabled_ || host_.trimmed().isEmpty()) return;
    closeConnection();
    buf_.clear();
    loginSent_ = false;
    prompted_  = false;
    cmdsSent_  = false;
    welcomed_  = false;
    replied_   = false;
    complaint_.clear();
    spotCount_ = 0;
    // The node would only wait for it.
    if (effectiveCall().isEmpty()) {
        fail(tr("There is no callsign to log in with. Set yours, or a login call"));
        return;
    }
    sock_ = new lyra::net::TcpSocket(this);
    connect(sock_, &lyra::net::TcpSocket::connected, this, &DxClusterFeeder::onConnected);
    connect(sock_, &lyra::net::TcpSocket::readyRead, this, &DxClusterFeeder::onReadyRead);
    connect(sock_, &lyra::net::TcpSocket::disconnected, this, &DxClusterFeeder::onClosed);
    connect(sock_, &lyra::net::TcpSocket::errorOccurred, this, &DxClusterFeeder::onError);
    // The reason the last one failed stays on show: an attempt can take a while.
    setStatus(failing() ? tr("%1. Trying again now…").arg(problem_)
                        : tr("Connecting to %1 on port %2…").arg(host_.trimmed()).arg(port_));
    connectTo_->start(pace_.connectMs);
    sock_->connectToHost(host_.trimmed().toStdString(), quint16(port_));
}

void DxClusterFeeder::setStatus(const QString &msg) {
    status_ = msg;
    emit statusChanged(msg);
}

void DxClusterFeeder::closeConnection() {
    for (QTimer *t : {loginTo_, connectTo_, cmdsTo_, loginLimit_, probe_}) t->stop();
    if (sock_) {
        sock_->disconnect(this);   // no onClosed re-entry
        sock_->abort();
        sock_->deleteLater();
        sock_ = nullptr;
    }
}

void DxClusterFeeder::onConnected() {
    connectTo_->stop();
    setStatus(tr("Connected to %1, logging in…").arg(host_.trimmed()));
    // Most nodes prompt for the call; if we don't recognise a prompt, send it
    // anyway after a short delay.
    loginTo_->start(pace_.loginMs);
    loginLimit_->start(pace_.loginLimitMs);
}

void DxClusterFeeder::sendLogin() {
    if (!sock_) return;
    const QString c = effectiveCall();
    sock_->write((c + QStringLiteral("\r\n")).toLatin1());
    loginSent_ = true;
    loginTo_->stop();
    awaitReply();
    // Send any operator login-commands a moment later (after the MOTD).
    cmdsSent_ = false;
    cmdsTo_->start(kCommandsMs);
}

void DxClusterFeeder::awaitReply() {
    // What a slow node wrote before its prompt was no welcome.
    if (welcomed_) setStatus(tr("Connected to %1, logging in…").arg(host_.trimmed()));
    welcomed_ = replied_ = false;
    complaint_.clear();
    probe_->stop();
    loginLimit_->start(pace_.loginLimitMs);
    buf_.clear();   // the prompt, which must not read as a second one
    sinceLogin_.start();
}

// The call went out before this prompt.  The node may still read it, so it is
// sent again, and the login commands with it, only when nothing comes of that.
void DxClusterFeeder::onLatePrompt() {
    if (loginTo_->isActive()) {   // it asks once more, so nothing came of it
        prompted_ = true;
        sendLogin();
        return;
    }
    awaitReply();
    cmdsTo_->stop();
    loginTo_->start(pace_.loginMs);
}

void DxClusterFeeder::onReplied() {
    if (!loginSent_ || !loginTo_->isActive()) return;
    prompted_ = true;   // the early call was its answer
    loginTo_->stop();
    if (!cmdsSent_) cmdsTo_->start(kCommandsMs);
}

void DxClusterFeeder::onLoginLimit() {
    if (!sock_ || welcomed_ || spotCount_ > 0) return;
    // A greeting with no line end, or one that only began like an objection.
    if (replied_ || !plain(buf_).trimmed().isEmpty()) welcome();
    else fail(complaint_.isEmpty() ? tr("%1 did not answer the login").arg(host_.trimmed()) : loginRefused());
}

void DxClusterFeeder::welcome() {
    if (welcomed_) return;
    welcomed_ = true;
    problem_.clear();
    setStatus(tr("Logged in to %1 as %2").arg(host_.trimmed(), effectiveCall()));
    watchForQuiet();
}

void DxClusterFeeder::watchForQuiet() {
    loginLimit_->stop();
    sinceData_.start();
    probe_->start(pace_.probeMs);
}

// Nothing came for probeMs.  Writing to a link that died unnoticed makes the
// system report it; one that is only quiet stays.
void DxClusterFeeder::onQuiet() {
    if (!sock_) return;
    if (sinceData_.elapsed() >= pace_.quietMs) fail(tr("Nothing more came from %1").arg(host_.trimmed()));
    else sock_->write("\r\n");
}

void DxClusterFeeder::sendCommands() {
    if (!sock_ || cmdsSent_) return;
    cmdsSent_ = true;
    const QString cmds = loginCmds_.trimmed();
    if (cmds.isEmpty()) return;
    const auto lines = cmds.split(QRegularExpression(QStringLiteral("[\r\n]+")),
                                  Qt::SkipEmptyParts);
    for (const QString &ln : lines)
        sock_->write((ln.trimmed() + QStringLiteral("\r\n")).toLatin1());
}

void DxClusterFeeder::onReadyRead() {
    if (!sock_) return;
    buf_.append(sock_->readAll());
    if (probe_->isActive()) watchForQuiet();   // from now again

    // Process complete lines; keep the trailing partial in the buffer.
    int nl;
    bool lineAsks = false;   // the last line asks for the call
    while ((nl = buf_.indexOf('\n')) >= 0) {
        const QString line = plain(buf_.left(nl)).trimmed();
        buf_.remove(0, nl + 1);
        if (line.isEmpty()) continue;
        lineAsks = asksForCall(line);
        if (loginSent_ && spotCount_ == 0) noteReply(line);
        parseLine(line);
    }
    // Prompts often lack a line end.
    const QString tail = plain(buf_.right(80)).trimmed();
    const bool asks = asksForCall(tail);
    if (!loginSent_) {
        // A whole line may be the banner's, with the real prompt still to come.
        if (asks || (tail.isEmpty() && lineAsks)) {
            prompted_ = asks;
            sendLogin();
        }
    } else if (spotCount_ == 0) {
        if (tail.endsWith(QLatin1Char(':')) && tail.contains(QStringLiteral("password"), Qt::CaseInsensitive)) {
            complaint_ = tr("it asks for a password");
            fail(loginRefused());
            return;
        }
        if (!prompted_) {
            if (asks || (tail.isEmpty() && lineAsks)) onLatePrompt();
            else if (!tail.isEmpty()) onReplied();
        } else if (asks) {   // asked again after an answer: refused
            fail(loginRefused());
            return;
        }
    }
    if (buf_.size() > 8192) buf_.clear();   // runaway guard (no newlines)
}

// A line that came after the login and before any spot: the node's welcome, or why not.
void DxClusterFeeder::noteReply(const QString &line) {
    static const QRegularExpression kAgainst(
        QStringLiteral("\\b(sorry|invalid|not a valid|denied|refused|rejected|not allowed|not authori[sz]ed|"
                       "not permitted|banned|locked out|login failed|too many (users|connections))\\b"),
        QRegularExpression::CaseInsensitiveOption);
    if (asksForCall(line)) return;
    onReplied();
    if (kAgainst.match(line).hasMatch()) {
        complaint_ = line.simplified().left(80);
        while (complaint_.endsWith(QLatin1Char('.')) || complaint_.endsWith(QLatin1Char('!'))) complaint_.chop(1);
        return;
    }
    replied_ = true;
    if (complaint_.isEmpty()) welcome();
}

void DxClusterFeeder::parseLine(const QString &line) {
    // "DX de W3LPL:    14025.0  K1ABC      CW  up 2       1234Z"
    // A node's prompt has no line end, so a spot can follow one on its line.
    static const QRegularExpression kPrompts(QStringLiteral("\\A.*>\\s*(?=DX de )"));
    QString t = line.trimmed();
    t.remove(kPrompts);
    if (!t.startsWith(QStringLiteral("DX de "), Qt::CaseInsensitive)) return;
    t = t.mid(6).trimmed();
    const int colon = t.indexOf(QLatin1Char(':'));
    if (colon <= 0) return;
    QString spotter = t.left(colon).trimmed();
    if (!isSpotter(spotter)) spotter.clear();
    const QString rest = t.mid(colon + 1).trimmed();
    const auto toks = rest.split(QRegularExpression(QStringLiteral("\\s+")),
                                 Qt::SkipEmptyParts);
    if (toks.size() < 2) return;
    bool ok = false;
    const double khz = toks[0].toDouble(&ok);
    if (!ok || !isSpotKhz(khz)) return;
    const QString dxcall = toks[1].toUpper();
    if (!isCall(dxcall)) return;
    QStringList commentToks = toks.mid(2);
    // Drop a trailing time stamp like "1234Z".
    if (!commentToks.isEmpty()) {
        const QString last = commentToks.last();
        if (last.size() >= 3 && (last.endsWith(QLatin1Char('Z')) || last.endsWith(QLatin1Char('z')))) {
            bool tOk = false;
            last.left(last.size() - 1).toInt(&tOk);
            if (tOk) commentToks.removeLast();
        }
    }
    const QString comment = commentToks.join(QLatin1Char(' ')).left(kMaxComment).trimmed();
    const qint64 freqHz = qint64(std::llround(khz * 1000.0));
    const QString mode = modeFromComment(comment);
    QString text = comment;
    if (!spotter.isEmpty()) {
        if (!text.isEmpty()) text += QLatin1String("  ");
        text += QStringLiteral("de ") + spotter;
    }
    store_->addSpot(dxcall, mode, freqHz, 0, text, QString::fromLatin1(kSourceTag), QString(), spotter);
    ++spotCount_;
    if (spotCount_ == 1) { problem_.clear(); watchForQuiet(); }   // it works
    if ((spotCount_ % 10) == 1)
        setStatus(tr("%1 spot(s)").arg(spotCount_));
}

QString DxClusterFeeder::loginRefused() const {
    const QString s = tr("%1 refused the login as %2").arg(host_.trimmed(), effectiveCall());
    return complaint_.isEmpty() ? s : s + QStringLiteral(": ") + complaint_;
}

void DxClusterFeeder::onNoAnswer() {
    const bool naming = sock_ && sock_->state() == lyra::net::TcpSocket::State::Resolving;
    fail(naming ? tr("Can't find %1. Check the name, and that this Mac is online").arg(host_.trimmed())
                : tr("No answer from %1 on port %2").arg(host_.trimmed()).arg(port_));
}

void DxClusterFeeder::onError() {
    // A session that breaks also ends in onClosed.
    if (!sock_ || !connectTo_->isActive()) return;
    const QString h = host_.trimmed();
    const int err = sock_->errorNumber();
    switch (err) {
    case 0:
        fail(tr("Can't find %1. Check the name, and that this Mac is online").arg(h));
        break;
    case ECONNREFUSED:
        fail(tr("%1 refused the connection on port %2").arg(h).arg(port_));
        break;
    case ETIMEDOUT:
        onNoAnswer();
        break;
    default:
        fail(tr("Can't reach %1 on port %2 (%3)").arg(h).arg(port_).arg(QString::fromLocal8Bit(std::strerror(err))));
    }
}

void DxClusterFeeder::onClosed() {
    const bool refused = loginSent_ && spotCount_ == 0 && sinceLogin_.elapsed() < kRefusalMs
                         && (!welcomed_ || !complaint_.isEmpty());
    fail(refused ? loginRefused() : tr("%1 closed the connection").arg(host_.trimmed()));
}

void DxClusterFeeder::fail(const QString &why) {
    closeConnection();
    if (!enabled_) return;
    problem_ = why;
    // One that drops soon after each login is not dialled at the same pace for good.
    if ((welcomed_ || spotCount_ > 0) && sinceLogin_.elapsed() >= pace_.steadyMs) retryMs_ = 0;
    retryMs_ = retryMs_ <= 0 ? pace_.firstRetryMs : qMin(retryMs_ * 2, pace_.lastRetryMs);
    retry_->start(retryMs_);
    setStatus(tr("%1. Trying again at %2").arg(why, QTime::currentTime().addMSecs(retryMs_).toString(QStringLiteral("HH:mm:ss"))));
}

void DxClusterFeeder::reconnectNow() {
    if (!enabled_) return;
    retry_->stop();
    problem_.clear();
    retryMs_ = 0;
    openConnection();
}

void DxClusterFeeder::setEnabled(bool on) {
    if (enabled_ == on) return;
    enabled_ = on;
    QSettings().setValue(QString::fromLatin1(kKeyEnabled), on);
    if (on) {
        reconnectNow();
    } else {
        retry_->stop();
        closeConnection();
        problem_.clear();
        if (store_) store_->clearSource(QString::fromLatin1(kSourceTag));
        setStatus(tr("Off"));
    }
}

void DxClusterFeeder::setHost(const QString &h) {
    const QString v = h.trimmed();
    if (host_ == v) return;
    host_ = v;
    QSettings().setValue(QString::fromLatin1(kKeyHost), v);
    if (enabled_) reconnectNow();
}
void DxClusterFeeder::setPort(int p) {
    p = qBound(1, p, 65535);
    if (port_ == p) return;
    port_ = p;
    QSettings().setValue(QString::fromLatin1(kKeyPort), p);
    if (enabled_) reconnectNow();
}
void DxClusterFeeder::setLoginCall(const QString &c) {
    const QString v = c.trimmed();
    if (loginCall_ == v) return;
    loginCall_ = v;
    QSettings().setValue(QString::fromLatin1(kKeyCall), v);
    if (enabled_) reconnectNow();
}
void DxClusterFeeder::setLoginCommands(const QString &cmds) {
    if (loginCmds_ == cmds) return;
    loginCmds_ = cmds;
    QSettings().setValue(QString::fromLatin1(kKeyCmds), cmds);
}

} // namespace lyra::ui
