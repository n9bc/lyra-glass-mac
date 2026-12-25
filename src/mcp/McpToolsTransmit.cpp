// Lyra — MCP transmit tools: set_mox, set_tune, set_two_tone, send_cw and
// stop_transmit, and EngineTxPort, the transmit guard's view of the engine.
// See McpEngine.h, McpEngineTxPort.h and McpTxGuard.h.
//
// The tools decide nothing themselves: every key-down goes to TxGuard with
// the client's name, every unkey goes through it too (so each is logged and
// kept in its events), and each tool answers what the guard says.
// EngineTxPort is the one place in MCP that keys, and only the guard calls
// it: the console's own MOX, TUN and 2-Tone presses through TxController,
// and text to the CW keyer.  Main thread only.

#include "mcp/McpEngineTxPort.h"

#include "bandplan.h"
#include "engine/EngineHost.h"
#include "engine/TxController.h"
#include "hl2_stream.h"
#include "mcp/McpEngine.h"
#include "mcp/McpServer.h"
#include "mcp/McpTxGuard.h"
#include "prefs.h"
#include "wdsp_engine.h"

#include <QDebug>
#include <QJsonObject>
#include <QJsonValue>
#include <QLatin1String>
#include <QString>

#include <algorithm>
#include <cmath>
#include <functional>
#include <optional>
#include <utility>

namespace lyra::mcp {

using lyra::dsp::WdspEngine;
using lyra::engine::EngineHost;
using lyra::engine::TxController;
using lyra::ipc::HL2Stream;
using lyra::ui::BandPlan;
using lyra::ui::Prefs;
using lyra::ui::TxWarning;

namespace {

bool isCwMode(const QString &mode)
{
    return mode.compare(QLatin1String("CWL"), Qt::CaseInsensitive) == 0
           || mode.compare(QLatin1String("CWU"), Qt::CaseInsensitive) == 0;
}

// A warning as the guard words it: the banner's title and the line under it.
QString problemText(const TxWarning &w, bool regionNone)
{
    if (!w.out()) return {};
    QString t = w.title;
    if (!w.detail.isEmpty()) t += QStringLiteral(" (%1)").arg(w.detail);
    if (regionNone)
        t += QStringLiteral("; the band plan region is NONE, so MCP holds to the US table "
                            "(Lyra Settings, Hardware, Band plan)");
    return t;
}

}  // namespace

// ---------------------------------------------------------------------------
// EngineTxPort

EngineTxPort::EngineTxPort(const EngineServices &s, QObject *parent)
    : QObject(parent), host_(s.host), stream_(s.stream), tx_(s.tx), prefs_(s.prefs), engine_(s.engine),
      plan_(s.host ? s.host->bandPlan() : nullptr)
{
}

EngineTxPort::~EngineTxPort() = default;

TxPort::Radio EngineTxPort::radio() const
{
    Radio r;
    HL2Stream *st = stream_.data();
    // No stream: it does not stream, so nothing is keyed or keys.
    if (!st) return r;

    r.streaming = st->isRunning() && st->datagramsPerSec() > 0;
    r.consoleTxLive = tx_ && tx_->live();

    // While MCP holds no key-down, a key request still inside its TR delay
    // (moxActive not yet true) counts as MOX too: MCP never takes over
    // another press in flight.  While MCP holds one, only the wire counts.
    const bool mcpKeyed = guard_ && guard_->keyed();
    r.mox = st->moxActive() || (!mcpKeyed && st->keyIntentOrMox());
    r.tune = st->tuneEnabled();
    r.twoTone = st->twoToneEnabled();
    r.noise = st->noiseEnabled();
    r.vox = st->voxEnabled();
    // A console CW message is keying from the moment the keyer is busy, a
    // little before its queued cwKeyingActive flips.
    r.cwKeying = st->cwKeyingActive() || st->cwKeyerBusy();
    r.manualSource = st->pttSource() == HL2Stream::PttSource::Manual;

    r.txInhibit = st->txInhibit();
    r.swrTripped = st->swrProtectTripped();
    // The other TX lockouts the console honours.  HL2Stream's keying funnel
    // refuses a key-down while the MP4 converter runs, where a
    // transverter rules it out (its own check, asked here), and while a key held
    // down at the radio has the PA held off.
    const auto why = st->keyDownRefusal(lyra::engine::txrules::Source::Console);
    const auto tuneWhy = st->keyDownRefusal(lyra::engine::txrules::Source::Console, /*cw=*/false,
                                            /*tune=*/true);
    const auto xvtrText = [](lyra::engine::txrules::Refusal x) {
        return lyra::engine::txrules::isXvtr(x)
            ? QString::fromUtf8(lyra::engine::txrules::operatorText(x)) : QString();
    };
    r.txLockoutWhy = xvtrText(why);
    r.tuneLockoutWhy = xvtrText(tuneWhy);
    r.txLockout = st->convertLockout() || lyra::engine::txrules::isXvtr(why)
        || why == lyra::engine::txrules::Refusal::KeyHeld
        || tuneWhy == lyra::engine::txrules::Refusal::KeyHeld;   // 0% drive in CW hides it in `why`
    const auto cw = st->keyDownRefusal(lyra::engine::txrules::Source::CwKeyer);
    r.cwFilter = lyra::engine::txrules::isCwFilter(cw);
    r.cwXit = cw == lyra::engine::txrules::Refusal::CwXit;
    r.cwDriveZero = cw == lyra::engine::txrules::Refusal::CwDriveZero;

    const Prefs *pr = prefs_.data();
    // RX1's mode is the transmit mode, as the band plan's advisory takes it.
    r.mode = pr ? pr->mode() : QString();

    // The percent the console's drive control shows for the raw 0..255
    // level (rounded, as the console rounds it), so a drive set to MCP's cap
    // is within it.
    const double drive = std::round(st->txDriveLevel() * 100.0 / 255.0);
    r.drivePct = drive;
    // What TUN keys at, as main.cpp's TUN drive-mode orchestrator sets it:
    // the drive slider, the tune slider or the fixed tune drive.
    r.tuneDrivePct = drive;
    if (pr && pr->tuneDriveMode() == Prefs::TuneDriveTune) r.tuneDrivePct = pr->tuneDrivePct();
    else if (pr && pr->tuneDriveMode() == Prefs::TuneDriveFixed) r.tuneDrivePct = pr->fixedTuneDrivePct();
    // While TUNE is armed, also what it really keys at: the orchestrator sets
    // the override on the arm edge and does not follow a later mode change.
    if (st->tuneEnabled()) {
        const int over = st->tuneDriveOverrideRaw();
        r.tuneDrivePct = std::max(r.tuneDrivePct, over >= 0 ? std::round(over * 100.0 / 255.0) : drive);
    }
    // On the HL2's Protocol 1 path voice, TUNE and 2-Tone go through the IQ
    // fixed gain (rv) as well as the drive byte (rv), so their RF goes as
    // rv squared, while the keyed CW carrier skips that gain and goes as rv
    // (rv = drive% / 93.75 at a neutral PA gain; see tx/TxDriveSplit.h).
    // CW's drive as the voice drive of the same power is then
    // sqrt(93.75 * drive%).  On P2 both go through the byte alone.
    r.cwDrivePct = drive;
    if (!st->p2DrivePath() && drive < 93.75) r.cwDrivePct = std::round(std::sqrt(93.75 * drive) * 10.0) / 10.0;
    r.cwWpm = st->cwKeyerSpeedWpm();
    r.cwWeight = st->cwKeyerWeight();

    // Where it transmits: in CW the keyed carrier is a pitch from the dial,
    // on the CW marker.
    const double dial = eng::txDialHz(*st);
    r.txHz = isCwMode(r.mode) ? dial + st->cwTxCarrierOffsetHz() : dial;
    const double low = pr ? pr->txFilterLow() : 0;
    const double high = pr ? pr->txBandwidth() : 0;
    r.bandProblem = bandProblem(*st, dial, r.mode, low, high);
    // 2-Tone's tones (the postgen, after the TX filter) sit at 700 and 1900 Hz
    // from the carrier whatever the filter: check their span too.
    r.twoToneBandProblem =
        isCwMode(r.mode) ? r.bandProblem
                         : bandProblem(*st, dial, r.mode, std::min(low, double(HL2Stream::kTwoToneFreq1Hz)),
                                       std::max(high, double(HL2Stream::kTwoToneFreq2Hz)));
    return r;
}

QString EngineTxPort::bandProblem(const HL2Stream &st, double dialHz, const QString &mode, double low,
                                  double high) const
{
    const Prefs *pr = prefs_.data();
    const BandPlan *plan = plan_.data();
    // With no band plan nothing can say where is in band, so nothing keys.
    if (!pr || !plan) return QStringLiteral("the band plan is not available");
    // MCP holds to the band plan even when the operator has turned the
    // console's out-of-band banner off (Prefs::bandPlanTxWarn): the banner
    // only warns the operator, while here the same rule refuses an MCP
    // key-down and ends one already keyed.
    const bool none = pr->bandPlanRegion() == QLatin1String("NONE");
    return problemText(eng::guardWarning(*plan, *pr, st, engine_.data(), dialHz, mode, low, high), none);
}

void EngineTxPort::keyDown(TxKind kind, const QString &cwText)
{
    HL2Stream *st = stream_.data();
    if (!st) return;
    if (kind == TxKind::Cw) {
        // The keyer queues text after what it is sending: only from idle.
        if (!st->cwKeyingActive() && !st->cwKeyerBusy())
            st->sendCw(cwText, lyra::engine::txrules::Source::Mcp);
        return;
    }
    TxController *tx = tx_.data();
    if (!tx) {
        qWarning().noquote() << "[mcp-tx] no TxController: the key-down was not pressed";
        return;
    }
    // press() toggles on the wire's MOX: pressed while keyed it would unkey.
    if (st->moxActive()) return;
    switch (kind) {
    case TxKind::Mox: tx->press(TxController::Press::Mox, lyra::engine::txrules::Source::Mcp); break;
    case TxKind::Tune: tx->press(TxController::Press::Tune, lyra::engine::txrules::Source::Mcp); break;
    case TxKind::TwoTone:
        tx->press(TxController::Press::TwoTone, lyra::engine::txrules::Source::Mcp);
        break;
    case TxKind::Cw:
    case TxKind::None: break;
    }
}

void EngineTxPort::unkeyAll()
{
    if (TxController *tx = tx_.data()) {
        // An unconditional keyMox(0) first: it also ends a key-down still in
        // its TR delay, where moxActive is not yet true and a release would
        // do nothing.  Then releaseKeys disarms TUNE and 2-Tone.  VOX is the
        // operator's: MCP never keys with it on and never turns it off.
        tx->press(TxController::Press::PttUp);
        tx->releaseKeys();
    } else {
        qWarning().noquote() << "[mcp-tx] no TxController: MOX, TUNE and 2-Tone could not be released";
    }
    if (HL2Stream *st = stream_.data()) st->abortCw();
}

void EngineTxPort::releaseOwn(TxKind kind)
{
    switch (kind) {
    case TxKind::Tune:
    case TxKind::TwoTone:
        if (TxController *tx = tx_.data()) tx->disarmTestSignals();
        break;
    case TxKind::Cw:
        if (HL2Stream *st = stream_.data()) st->abortCw();
        break;
    case TxKind::Mox:
    case TxKind::None:
        break;
    }
}

// ---------------------------------------------------------------------------
// The tools

namespace {

ToolResult unavailable(const QString &what)
{
    return ToolResult::error(QStringLiteral("unavailable"), QStringLiteral("%1 is not available").arg(what));
}

// The guard's answer as a tool result: a refusal when it carries "error".
ToolResult answer(QJsonObject o)
{
    if (!o.contains(QStringLiteral("error"))) return ToolResult::ok(std::move(o));
    const QString code = o.take(QStringLiteral("error")).toString();
    const QString message = o.take(QStringLiteral("message")).toString();
    return ToolResult::error(code, message, std::move(o));
}

// The name the asking client gave at initialize, for the guard's log and
// events; empty when its connection never initialized.
QString clientOf(const EngineServices &s)
{
    return s.server ? s.server->currentClient() : QString();
}

// set_mox, set_tune and set_two_tone: on keys through the guard; off is a
// stop, never refused, and takes no notice of seconds.
ToolResult keyTool(const EngineServices &s, TxKind kind, const QString &tool, const QJsonObject &a)
{
    TxGuard *g = s.guard;
    if (!g) return unavailable(QStringLiteral("The MCP transmit guard"));
    const QString client = clientOf(s);
    if (!a.value(QStringLiteral("on")).toBool())
        return answer(g->stop(QStringLiteral("%1 off").arg(tool), client));
    std::optional<int> seconds;
    const QJsonValue v = a.value(QStringLiteral("seconds"));
    if (v.isDouble()) seconds = v.toInt();
    ToolResult res = answer(g->key(kind, seconds, QString(), client));
    // The guard grants at most the operator's limit: show what was asked.
    if (seconds) res.data.insert(QStringLiteral("seconds_requested"), *seconds);
    return res;
}

ToolResult sendCw(const EngineServices &s, const QJsonObject &a)
{
    TxGuard *g = s.guard;
    if (!g) return unavailable(QStringLiteral("The MCP transmit guard"));
    const QString client = clientOf(s);
    // A stop wins over text: a stop is never refused.
    if (a.value(QStringLiteral("stop")).toBool())
        return answer(g->stop(QStringLiteral("send_cw stop"), client));
    if (!a.contains(QStringLiteral("text")))
        return ToolResult::error(QStringLiteral("invalid_arguments"),
                                 QStringLiteral("send_cw needs text to send, or stop: true"));
    return answer(g->key(TxKind::Cw, std::nullopt, a.value(QStringLiteral("text")).toString(), client));
}

ToolResult stopTransmit(const EngineServices &s)
{
    TxGuard *g = s.guard;
    if (!g) return unavailable(QStringLiteral("The MCP transmit guard"));
    return answer(g->stop(QStringLiteral("stop_transmit"), clientOf(s)));
}

Tool transmitTool(const QString &name, const QString &title, const QString &description,
                  const QJsonObject &inputSchema, ToolKind kind,
                  std::function<ToolResult(const QJsonObject &)> handler)
{
    Tool t;
    t.name = name;
    t.title = title;
    t.description = description;
    t.inputSchema = inputSchema;
    t.kind = kind;
    // A key-down is not a setting: asking again does something again.
    t.idempotent = kind == ToolKind::Stop;
    t.handler = std::move(handler);
    return t;
}

// The rules every key-down is held to (TxGuard), in each description.
// refusedFor names what this tool is refused for before the shared list.
QString keyRules(const QString &refusedFor)
{
    return QStringLiteral(
               "It keys only while the operator allows MCP transmit (Lyra Settings, MCP, "
               "off by default) and the console's TX switch is on, and is refused out of band, %1, while "
               "anything else is keyed or VOX is on, without the radio streaming, on TX inhibit, an SWR "
               "trip or a TX lockout, and for %2 ms after an MCP key-down ends. Any console press of MOX, "
               "TUN, 2-Tone, VOX or PTT ends it and stops MCP transmit until the operator re-arms it.")
        .arg(refusedFor, QString::number(TxGuard::kCooldownMs));
}

// The limit, said the same way by set_mox, set_tune and set_two_tone.
const char *const kLimitRule =
    "for at most the operator's limit per key-down (Lyra Settings, at most 120 s), then unkeys it by "
    "itself; seconds asks for less, and asking again while keyed sets a new end, never past the limit "
    "counted from key-down.";

QJsonObject keySchema()
{
    return schema::object(
        {{QStringLiteral("on"),
          schema::boolean(QStringLiteral("true keys; false unkeys whatever is keyed, as stop_transmit does"))},
         {QStringLiteral("seconds"),
          schema::integer(QStringLiteral("How long to stay keyed from now, in seconds; never past the "
                                         "operator's limit, which is what it keys for when left out"),
                          1, TxGuard::kMaxSecondsCeiling)}},
        {QStringLiteral("on")});
}

}  // namespace

void addTransmitTools(ToolRegistry &reg, const EngineServices &s)
{
    const QString answers = QStringLiteral(
        "It answers at once with the guard's state (requested, then on_air), and get_transmit follows it; "
        "on: false, like stop_transmit, always unkeys.");

    reg.add(transmitTool(
        QStringLiteral("set_mox"), QStringLiteral("Set MOX"),
        QStringLiteral("Keys the transmitter (MOX) as the console's MOX button does, %1 %2 %3")
            .arg(QLatin1String(kLimitRule),
                 keyRules(QStringLiteral("in CW (send_cw sends CW), with the drive above MCP's drive cap")),
                 answers),
        keySchema(), ToolKind::Transmit,
        [s](const QJsonObject &a) { return keyTool(s, TxKind::Mox, QStringLiteral("set_mox"), a); }));

    reg.add(transmitTool(
        QStringLiteral("set_tune"), QStringLiteral("Set Tune"),
        QStringLiteral("Keys TUNE, a carrier on the dial at the tune drive the console's TUN drive setting "
                       "gives, as the console's TUN button does, %1 %2 %3")
            .arg(QLatin1String(kLimitRule),
                 keyRules(QStringLiteral("with the tune drive above MCP's drive cap")), answers),
        keySchema(), ToolKind::Transmit,
        [s](const QJsonObject &a) { return keyTool(s, TxKind::Tune, QStringLiteral("set_tune"), a); }));

    reg.add(transmitTool(
        QStringLiteral("set_two_tone"), QStringLiteral("Set Two-Tone"),
        QStringLiteral("Keys the 2-Tone test (tones at %1 and %2 Hz) as the console's 2-Tone button does, "
                       "%3 %4 %5")
            .arg(HL2Stream::kTwoToneFreq1Hz)
            .arg(HL2Stream::kTwoToneFreq2Hz)
            .arg(QLatin1String(kLimitRule),
                 keyRules(QStringLiteral("in any mode but LSB, USB, DSB, DIGL and DIGU, when either tone "
                                         "would sit out of band (they come after the TX filter), with the "
                                         "drive above MCP's drive cap")),
                 answers),
        keySchema(), ToolKind::Transmit,
        [s](const QJsonObject &a) { return keyTool(s, TxKind::TwoTone, QStringLiteral("set_two_tone"), a); }));

    reg.add(transmitTool(
        QStringLiteral("send_cw"), QStringLiteral("Send CW"),
        QStringLiteral("Sends text as CW through the console's keyer at the keyer's speed, in CWL or CWU "
                       "only, and ends by itself when the text is sent: at most %1 characters (letters, "
                       "digits, space and . , ? / = + - ( ) : ; ' \" @ ! &), short enough to finish within "
                       "the operator's limit per key-down at the keyer's speed and weight. %2 It answers at "
                       "once with the guard's state, and get_transmit follows it; stop: true, like "
                       "stop_transmit, always unkeys.")
            .arg(TxGuard::kMaxCwChars)
            .arg(keyRules(QStringLiteral(
                "with its keyed power above MCP's drive cap (on the Hermes-Lite 2 a keyed CW carrier is as "
                "hot as voice at sqrt(93.75 x drive) percent, so CW keys only at a low drive; "
                "get_transmit's why_refused.cw says)"))),
        schema::object(
            {{QStringLiteral("text"),
              schema::string(QStringLiteral("The text to send, at most %1 characters").arg(TxGuard::kMaxCwChars),
                             {}, TxGuard::kMaxCwChars)},
             {QStringLiteral("stop"),
              schema::boolean(QStringLiteral("true aborts the CW and unkeys at once, as stop_transmit does"))}}),
        ToolKind::Transmit, [s](const QJsonObject &a) { return sendCw(s, a); }));

    reg.add(transmitTool(
        QStringLiteral("stop_transmit"), QStringLiteral("Stop Transmit"),
        QStringLiteral("Unkeys at once, whoever keyed: releases MOX, TUNE and 2-Tone, aborts CW, and ends any "
                       "MCP key-down. VOX stays as the operator set it. It is never refused. Answers the "
                       "transmit guard's state, with was_keyed."),
        schema::object({}), ToolKind::Stop, [s](const QJsonObject &) { return stopTransmit(s); }));
}

}  // namespace lyra::mcp
