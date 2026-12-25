// Lyra — MCP transmit guard.  See McpTxGuard.h.

#include "mcp/McpTxGuard.h"

#include "engine/TxRules.h"
#include "tx/CwMorse.h"

#include <QDateTime>
#include <QDebug>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QTimer>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>

namespace lyra::mcp {

namespace {

// What the keyer can send (src/tx/CwMorse.cpp's table), and space.
constexpr const char kCwChars[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,?/=+-():;'\"@!& ";

QJsonObject refuse(const QString &code, const QString &message)
{
    QJsonObject o;
    o.insert(QStringLiteral("error"), code);
    o.insert(QStringLiteral("message"), message);
    return o;
}

QString pct(double v)
{
    return QString::number(v, 'f', v < 10 ? 1 : 0) + QLatin1Char('%');
}

QString mhz(double hz)
{
    return QString::number(hz / 1e6, 'f', 6) + QStringLiteral(" MHz");
}

// The drive a kind keys at, as the cap is held to it.
double driveFor(TxKind k, const TxPort::Radio &r)
{
    if (k == TxKind::Tune) return r.tuneDrivePct;
    if (k == TxKind::Cw) return r.cwDrivePct;
    return r.drivePct;
}

// The band plan's objection for a kind: 2-Tone's tones can sit outside a
// narrow TX filter.
const QString &bandProblemFor(TxKind k, const TxPort::Radio &r)
{
    return k == TxKind::TwoTone ? r.twoToneBandProblem : r.bandProblem;
}

// Text for a drive above the cap.
QString driveText(TxKind k, const TxPort::Radio &r)
{
    if (k == TxKind::Tune) return QStringLiteral("TUNE drive is %1").arg(pct(r.tuneDrivePct));
    if (k == TxKind::Cw && r.cwDrivePct > r.drivePct + 0.05)
        return QStringLiteral("CW at the drive of %1 keys as hot as %2 voice or TUNE drive (on the HL2 the "
                              "keyed CW carrier skips the IQ gain)")
            .arg(pct(r.drivePct), pct(r.cwDrivePct));
    return QStringLiteral("the drive is %1").arg(pct(driveFor(k, r)));
}

}  // namespace

QString txKindName(TxKind k)
{
    switch (k) {
    case TxKind::Mox: return QStringLiteral("mox");
    case TxKind::Tune: return QStringLiteral("tune");
    case TxKind::TwoTone: return QStringLiteral("two_tone");
    case TxKind::Cw: return QStringLiteral("cw");
    case TxKind::None: break;
    }
    return {};
}

QString txKindLabel(TxKind k)
{
    switch (k) {
    case TxKind::Mox: return QStringLiteral("MOX");
    case TxKind::Tune: return QStringLiteral("TUNE");
    case TxKind::TwoTone: return QStringLiteral("2-Tone");
    case TxKind::Cw: return QStringLiteral("CW");
    case TxKind::None: break;
    }
    return {};
}

TxGuard::TxGuard(TxPort *port, QObject *parent)
    : QObject(parent), port_(port), timer_(new QTimer(this))
{
    auto elapsed = std::make_shared<QElapsedTimer>();
    elapsed->start();
    clock_ = [elapsed] { return elapsed->elapsed(); };
    timer_->setInterval(kPollMs);
    connect(timer_, &QTimer::timeout, this, &TxGuard::poll);
}

TxGuard::~TxGuard()
{
    // The server is going away: nothing of MCP's stays keyed.
    if (phase_ != Phase::Idle && port_) {
        inOwnPress_ = true;
        port_->unkeyAll();
        inOwnPress_ = false;
        qInfo().noquote() << "[mcp-tx] key-up: the MCP server stopped";
    }
}

qint64 TxGuard::now() const
{
    return clock_ ? clock_() : 0;
}

TxPort::Radio TxGuard::radio() const
{
    return port_ ? port_->radio() : TxPort::Radio{};
}

void TxGuard::setAllowed(bool on)
{
    // Only a change counts: writing "on" again does not re-arm.
    if (on == allowed_) return;
    allowed_ = on;
    record(on ? QStringLiteral("the operator allowed MCP transmit")
              : QStringLiteral("the operator turned MCP transmit off"));
    if (!on && phase_ != Phase::Idle) end(QStringLiteral("MCP transmit was turned off in Lyra"), false);
    if (on && blocked_) {
        blocked_ = false;
        blockReason_.clear();
    }
    emit changed();
}

void TxGuard::setLimits(const TxLimits &l)
{
    limits_.maxSeconds = std::clamp(l.maxSeconds, 1, kMaxSecondsCeiling);
    limits_.maxDrivePct = std::clamp(l.maxDrivePct, 0.0, 100.0);
    // A shorter limit applies to a key-down already running.
    if (phase_ != Phase::Idle)
        deadlineMs_ = std::min(deadlineMs_, keyStartMs_ + qint64(limits_.maxSeconds) * 1000);
    emit changed();
    if (phase_ != Phase::Idle) poll();
}

bool TxGuard::modeSuits(TxKind k, const QString &mode)
{
    const QString m = mode.toUpper();
    const bool cw = m == QLatin1String("CWL") || m == QLatin1String("CWU");
    switch (k) {
    case TxKind::Cw: return cw;
    case TxKind::Mox: return !cw && !m.isEmpty();
    case TxKind::TwoTone:
        return m == QLatin1String("LSB") || m == QLatin1String("USB") || m == QLatin1String("DSB")
               || m == QLatin1String("DIGL") || m == QLatin1String("DIGU");
    case TxKind::Tune: return !m.isEmpty();
    case TxKind::None: break;
    }
    return false;
}

bool TxGuard::keyedAs(TxKind k, const TxPort::Radio &r) const
{
    switch (k) {
    case TxKind::Mox: return r.mox && !r.tune && !r.twoTone;
    case TxKind::Tune: return r.mox && r.tune;
    case TxKind::TwoTone: return r.mox && r.twoTone;
    case TxKind::Cw: return r.cwKeying;
    case TxKind::None: break;
    }
    return false;
}

bool TxGuard::keyedOther(TxKind k, const TxPort::Radio &r) const
{
    // MCP's own MOX, TUNE and 2-Tone are Manual-source MOX; another source's
    // MOX (PTT, TCI, serial, VOX, keyer) is someone else's.  An operator's
    // console press, which is Manual too, reaches consolePress instead.
    const bool otherMox = r.mox && !r.manualSource;
    switch (k) {
    case TxKind::Mox: return r.tune || r.twoTone || r.noise || r.cwKeying || otherMox;
    case TxKind::Tune: return r.twoTone || r.noise || r.cwKeying || otherMox;
    case TxKind::TwoTone: return r.tune || r.noise || r.cwKeying || otherMox;
    // A P2 rig's keyer raises MOX itself (Manual) while it sends.
    case TxKind::Cw: return r.tune || r.twoTone || r.noise || otherMox;
    case TxKind::None: return r.mox || r.tune || r.twoTone || r.noise || r.cwKeying;
    }
    return false;
}

int TxGuard::morseUnits(const QString &text, QChar *bad)
{
    const QString up = text.toUpper();
    for (const QChar c : up) {
        if (c.unicode() > 127 || !std::strchr(kCwChars, char(c.unicode())) || c.unicode() == 0) {
            if (bad) *bad = c;
            return -1;
        }
    }
    // At 12 WPM a dit is exactly 100 ms.
    const auto el = lyra::tx::cwTextToElements(up.toStdString(), 12, 50);
    qint64 us = 0;
    for (const auto &e : el) us += e.durationUs;
    return int((us + 50000) / 100000);
}

QJsonObject TxGuard::refusal(TxKind kind, const QString &cwText) const
{
    if (blocked_)
        return refuse(QStringLiteral("blocked"),
                      QStringLiteral("MCP transmit is stopped until the operator re-arms it in Lyra (%1)")
                          .arg(blockReason_));
    if (!allowed_)
        return refuse(QStringLiteral("not_allowed"),
                      QStringLiteral("the operator has not allowed MCP transmit (Lyra Settings, MCP, "
                                     "\"Allow MCP clients to transmit\", off by default)"));
    if (kind == TxKind::None) return refuse(QStringLiteral("invalid"), QStringLiteral("nothing to key"));

    const TxPort::Radio r = radio();
    if (!r.streaming)
        return refuse(QStringLiteral("not_streaming"), QStringLiteral("the radio is not streaming"));
    if (!r.consoleTxLive)
        return refuse(QStringLiteral("console_tx_off"),
                      QStringLiteral("the console's TX switch is off; the operator turns it on in Lyra"));
    if (keyedOther(TxKind::None, r))
        return refuse(QStringLiteral("busy"),
                      r.mox || r.cwKeying
                          ? QStringLiteral("the radio is already transmitting")
                          : QStringLiteral("a test signal (TUNE, 2-Tone or noise) is armed"));
    if (r.vox)
        return refuse(QStringLiteral("vox_on"),
                      QStringLiteral("VOX is on; MCP keys only while VOX is off"));
    if (r.txInhibit) return refuse(QStringLiteral("tx_inhibit"), QStringLiteral("TX inhibit is on"));
    if (r.swrTripped)
        return refuse(QStringLiteral("swr_tripped"), QStringLiteral("the SWR protection has tripped"));
    const QString &lockout = kind == TxKind::Tune ? r.tuneLockoutWhy : r.txLockoutWhy;
    if (r.txLockout || !lockout.isEmpty())
        return refuse(QStringLiteral("tx_lockout"),
                      lockout.isEmpty() ? QStringLiteral("a TX lockout is on") : lockout);
    if (!modeSuits(kind, r.mode)) {
        QString why;
        switch (kind) {
        case TxKind::Cw: why = QStringLiteral("send_cw needs CWL or CWU"); break;
        case TxKind::Mox: why = QStringLiteral("set_mox is for voice and data modes; in CW use send_cw"); break;
        case TxKind::TwoTone: why = QStringLiteral("2-Tone needs LSB, USB, DSB, DIGL or DIGU"); break;
        default: why = QStringLiteral("no transmit mode"); break;
        }
        return refuse(QStringLiteral("wrong_mode"), QStringLiteral("%1 (the mode is %2)").arg(why, r.mode));
    }
    if (kind == TxKind::Cw && r.cwDriveZero)
        return refuse(QStringLiteral("drive_zero"), QStringLiteral("the drive is at 0%; raise it to send CW"));
    if (kind == TxKind::Cw && r.cwFilter)
        return refuse(QStringLiteral("cw_split_filter"),
                      QString::fromUtf8(lyra::engine::txrules::operatorText(
                          r.cwXit ? lyra::engine::txrules::Refusal::CwXit
                                  : lyra::engine::txrules::Refusal::CwFilter)));
    if (const QString &bp = bandProblemFor(kind, r); !bp.isEmpty())
        return refuse(QStringLiteral("out_of_band"),
                      QStringLiteral("the band plan objects at %1: %2").arg(mhz(r.txHz), bp));
    if (driveFor(kind, r) > limits_.maxDrivePct + 1e-6)
        return refuse(QStringLiteral("drive_above_cap"),
                      QStringLiteral("%1, above MCP's cap of %2").arg(driveText(kind, r), pct(limits_.maxDrivePct)));
    const qint64 since = now() - lastEndMs_;
    if (since < kCooldownMs)
        return refuse(QStringLiteral("cooldown"),
                      QStringLiteral("wait %1 ms after the last MCP key-down").arg(kCooldownMs - since));
    if (kind == TxKind::Cw) {
        const QString t = cwText.trimmed();
        if (t.isEmpty()) return refuse(QStringLiteral("no_text"), QStringLiteral("no text to send"));
        if (cwText.size() > kMaxCwChars)
            return refuse(QStringLiteral("too_long"),
                          QStringLiteral("at most %1 characters per send_cw").arg(kMaxCwChars));
        QChar bad;
        const int units = morseUnits(cwText, &bad);
        if (units < 0)
            return refuse(QStringLiteral("bad_text"),
                          QStringLiteral("the keyer cannot send '%1' (letters, digits, space and "
                                         ". , ? / = + - ( ) : ; ' \" @ ! &)")
                              .arg(bad));
        // As the keyer will send it: at its speed and weight (CwMorse scales
        // the marks by weight/50 and the gaps inside a character by
        // (100 - weight)/50), plus its PTT lead and hang.
        const auto el = lyra::tx::cwTextToElements(cwText.toUpper().toStdString(), std::clamp(r.cwWpm, 5, 100),
                                                   std::clamp(r.cwWeight, 10, 90));
        qint64 us = 0;
        for (const auto &e : el) us += e.durationUs;
        const double secs = us / 1e6 + 0.5;
        if (secs > limits_.maxSeconds)
            return refuse(QStringLiteral("too_long"),
                          QStringLiteral("that takes about %1 s at %2 WPM, over the %3 s limit")
                              .arg(qRound(secs)).arg(r.cwWpm).arg(limits_.maxSeconds));
    }
    return {};
}

QJsonObject TxGuard::key(TxKind kind, std::optional<int> seconds, const QString &cwText,
                         const QString &client)
{
    const QString label = txKindLabel(kind);
    const int limit = limits_.maxSeconds;
    const int secs = std::clamp(seconds.value_or(limit), 1, limit);

    if (phase_ != Phase::Idle) {
        if (kind != kind_ || kind == TxKind::Cw) {
            const QJsonObject r = refuse(QStringLiteral("busy"),
                                         QStringLiteral("MCP is already keying %1; stop_transmit first")
                                             .arg(txKindLabel(kind_)));
            record(QStringLiteral("refused %1 for %2: %3")
                       .arg(label, client.isEmpty() ? QStringLiteral("an unnamed client") : client,
                            r.value(QStringLiteral("message")).toString()));
            return r;
        }
        // The same kind again: a new end from now, never past the limit.
        deadlineMs_ = std::min(now() + qint64(secs) * 1000, keyStartMs_ + qint64(limit) * 1000);
        record(QStringLiteral("%1 extended by %2: %3 s left")
                   .arg(label, client.isEmpty() ? QStringLiteral("an unnamed client") : client,
                        QString::number(qRound(secondsLeft()))));
        emit changed();
        QJsonObject o = status();
        o.insert(QStringLiteral("extended"), true);
        return o;
    }

    const QJsonObject no = refusal(kind, cwText);
    if (!no.isEmpty()) {
        record(QStringLiteral("refused %1 for %2: %3")
                   .arg(label, client.isEmpty() ? QStringLiteral("an unnamed client") : client,
                        no.value(QStringLiteral("message")).toString()));
        return no;
    }

    const TxPort::Radio r = radio();
    phase_ = Phase::Pending;
    kind_ = kind;
    client_ = client;
    cwText_ = kind == TxKind::Cw ? cwText : QString();
    keyStartMs_ = now();
    grantedSeconds_ = kind == TxKind::Cw ? limit : secs;
    deadlineMs_ = keyStartMs_ + qint64(grantedSeconds_) * 1000;
    ++keyDowns_;
    const double drive = driveFor(kind, r);
    // One arg() call: a client's name is its own text, and a second arg()
    // would fill any %n in it.
    record(QStringLiteral("key-down %1 for %2: %3 %4, drive %5, at most %6 s%7")
               .arg(label, client.isEmpty() ? QStringLiteral("an unnamed client") : client, mhz(r.txHz), r.mode,
                    pct(drive), QString::number(grantedSeconds_),
                    kind == TxKind::Cw ? QStringLiteral(", \"%1\"").arg(cwText) : QString()));

    inOwnPress_ = true;
    if (port_) port_->keyDown(kind, cwText_);
    inOwnPress_ = false;
    timer_->start();
    emit changed();
    poll();
    if (phase_ == Phase::Idle) {
        // Ended at once (the port refused or a check failed on the way).
        QJsonObject o = refuse(QStringLiteral("did_not_key"), lastEnd_);
        return o;
    }
    QJsonObject o = status();
    o.insert(QStringLiteral("note"),
             QStringLiteral("answered at once; get_transmit follows it, stop_transmit ends it"));
    return o;
}

QJsonObject TxGuard::stop(const QString &why, const QString &client)
{
    const bool wasOurs = phase_ != Phase::Idle;
    const TxPort::Radio r = radio();
    const bool anything = keyedOther(TxKind::None, r);
    const QString who = client.isEmpty() ? QStringLiteral("an unnamed client") : client;
    if (wasOurs) {
        end(QStringLiteral("%1 (%2)").arg(why, who), false);
    } else {
        // Not MCP's: release it anyway; a stop is a stop.  Even with nothing
        // keyed, so a key-down still in its TR delay ends too.
        inOwnPress_ = true;
        if (port_) port_->unkeyAll();
        inOwnPress_ = false;
        record(anything ? QStringLiteral("released the radio's key for %1: %2").arg(who, why)
                        : QStringLiteral("stop for %1: nothing was keyed").arg(who));
        emit changed();
    }
    QJsonObject o = status();
    o.insert(QStringLiteral("stopped"), true);
    o.insert(QStringLiteral("was_keyed"), wasOurs || anything);
    return o;
}

void TxGuard::operatorStop()
{
    if (phase_ != Phase::Idle) {
        end(QStringLiteral("the operator pressed Stop"), true);
        return;
    }
    inOwnPress_ = true;
    if (port_) port_->unkeyAll();
    inOwnPress_ = false;
    setBlocked(QStringLiteral("the operator pressed Stop"));
    emit changed();
}

void TxGuard::rearm()
{
    if (!blocked_) return;
    blocked_ = false;
    blockReason_.clear();
    record(QStringLiteral("the operator re-armed MCP transmit"));
    emit changed();
}

void TxGuard::consolePress(const QString &what)
{
    if (inOwnPress_ || phase_ == Phase::Idle) return;
    end(QStringLiteral("the operator pressed %1").arg(what), true);
}

double TxGuard::secondsLeft() const
{
    if (phase_ == Phase::Idle) return 0;
    return std::max<qint64>(0, deadlineMs_ - now()) / 1000.0;
}

void TxGuard::setBlocked(const QString &why)
{
    if (!blocked_) record(QStringLiteral("MCP transmit blocked until the operator re-arms: %1").arg(why));
    blocked_ = true;
    blockReason_ = why;
}

void TxGuard::end(const QString &why, bool block, bool unkey)
{
    const TxKind k = kind_;
    const qint64 held = now() - keyStartMs_;
    phase_ = Phase::Idle;
    kind_ = TxKind::None;
    cwText_.clear();
    timer_->stop();
    if (unkey && port_) {
        inOwnPress_ = true;
        port_->unkeyAll();
        inOwnPress_ = false;
    }
    lastEndMs_ = now();
    lastEnd_ = QStringLiteral("%1 ended after %2 s: %3")
                   .arg(txKindLabel(k), QString::number(held / 1000.0, 'f', 1), why);
    record(QStringLiteral("key-up: %1").arg(lastEnd_));
    if (block) setBlocked(why);
    emit changed();
}

void TxGuard::poll()
{
    if (phase_ == Phase::Idle) {
        timer_->stop();
        return;
    }
    const TxPort::Radio r = radio();
    const qint64 t = now();

    // The operator's and the radio's conditions first: these block.
    if (!allowed_) return end(QStringLiteral("MCP transmit was turned off in Lyra"), false);
    if (!r.consoleTxLive) return end(QStringLiteral("the console's TX switch went off"), true);
    if (!r.streaming) return end(QStringLiteral("the radio stopped streaming"), true);
    if (r.txInhibit) return end(QStringLiteral("TX inhibit came on"), true);
    if (r.swrTripped) return end(QStringLiteral("the SWR protection tripped"), true);
    if (r.txLockout)
        return end(r.txLockoutWhy.isEmpty() ? QStringLiteral("a TX lockout came on") : r.txLockoutWhy, true);
    if (kind_ == TxKind::Cw && r.cwDriveZero) return end(QStringLiteral("the drive went to 0%"), true);
    if (r.vox) return end(QStringLiteral("VOX came on"), true);
    if (keyedOther(kind_, r)) {
        // Another source (a PTT, TCI, serial) keyed MOX over MCP's key-down:
        // the radio is theirs now.  Its PTT acts on edges and would not key
        // again, so its MOX stays; only what MCP armed is released.
        if (r.mox && !r.manualSource) {
            const TxKind k = kind_;
            end(QStringLiteral("another source keyed the radio"), true, false);
            if (port_) {
                inOwnPress_ = true;
                port_->releaseOwn(k);
                inOwnPress_ = false;
            }
            return;
        }
        return end(QStringLiteral("something else keyed the radio"), true);
    }

    // MCP's own limits: these end the key-down without blocking.
    if (t >= deadlineMs_)
        return end(QStringLiteral("the %1 s limit").arg(qRound((deadlineMs_ - keyStartMs_) / 1000.0)), false);
    if (driveFor(kind_, r) > limits_.maxDrivePct + 1e-6)
        return end(QStringLiteral("%1, above MCP's cap of %2").arg(driveText(kind_, r), pct(limits_.maxDrivePct)),
                   false);
    if (const QString &bp = bandProblemFor(kind_, r); !bp.isEmpty())
        return end(QStringLiteral("the band plan objects at %1: %2").arg(mhz(r.txHz), bp), false);
    if (!modeSuits(kind_, r.mode)) return end(QStringLiteral("the mode changed to %1").arg(r.mode), false);

    const bool ours = keyedAs(kind_, r);
    if (phase_ == Phase::Pending) {
        if (ours) {
            phase_ = Phase::OnAir;
            record(QStringLiteral("on air: %1").arg(txKindLabel(kind_)));
            emit changed();
        } else if (t - keyStartMs_ > kConfirmMs) {
            return end(kind_ == TxKind::Cw ? QStringLiteral("the keyer did not start")
                                           : QStringLiteral("the radio did not key"),
                       false);
        }
        return;
    }
    if (!ours) {
        if (kind_ == TxKind::Cw) return end(QStringLiteral("the text was sent"), false, false);
        return end(QStringLiteral("the transmitter was unkeyed outside MCP (a console press, PTT, "
                                  "the TX timeout or a protection)"),
                   true);
    }
}

void TxGuard::record(const QString &text)
{
    qInfo().noquote() << "[mcp-tx]" << text;
    events_.append({QDateTime::currentDateTimeUtc().toString(Qt::ISODate), text});
    while (events_.size() > 20) events_.removeFirst();
}

QJsonObject TxGuard::status() const
{
    QJsonObject o;
    o.insert(QStringLiteral("allowed"), allowed_);
    o.insert(QStringLiteral("blocked"), blocked_);
    if (blocked_) o.insert(QStringLiteral("blocked_reason"), blockReason_);
    QString state = QStringLiteral("idle");
    if (phase_ == Phase::Pending) state = QStringLiteral("requested");
    else if (phase_ == Phase::OnAir) state = QStringLiteral("on_air");
    o.insert(QStringLiteral("state"), state);
    if (phase_ != Phase::Idle) {
        o.insert(QStringLiteral("kind"), txKindName(kind_));
        o.insert(QStringLiteral("seconds_left"), std::round(secondsLeft() * 10) / 10);
        o.insert(QStringLiteral("seconds_granted"), grantedSeconds_);
        o.insert(QStringLiteral("seconds_keyed"), std::round((now() - keyStartMs_) / 100.0) / 10);
        if (!client_.isEmpty()) o.insert(QStringLiteral("client"), client_);
        if (kind_ == TxKind::Cw) o.insert(QStringLiteral("cw_text"), cwText_);
    }
    QJsonObject lim;
    lim.insert(QStringLiteral("max_seconds"), limits_.maxSeconds);
    lim.insert(QStringLiteral("max_drive_percent"), limits_.maxDrivePct);
    o.insert(QStringLiteral("limits"), lim);
    if (!lastEnd_.isEmpty()) o.insert(QStringLiteral("last_end"), lastEnd_);
    o.insert(QStringLiteral("key_downs"), keyDowns_);
    QJsonArray ev;
    for (const Event &e : events_) {
        QJsonObject x;
        x.insert(QStringLiteral("utc"), e.utc);
        x.insert(QStringLiteral("text"), e.text);
        ev.append(x);
    }
    o.insert(QStringLiteral("events"), ev);
    return o;
}

}  // namespace lyra::mcp
