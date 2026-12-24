// Lyra — MCP tuning tools: frequency, offsets, mode, filter, band, the two
// receivers, the panadapter zoom, the sample rate, start/stop and spots.
// See McpEngine.h.
//
// Each tool makes the engine calls the console makes for the same control
// (LyraEngineFacadeConsole.mm, LiveCommandPlanner.swift).  Nothing here
// keys.  While anything is keyed, a move that would take a VFO or the
// transmit frequency across a band edge, and any band, mode, sample rate or
// stream change, is refused before the first engine call, so a refusal never
// reaches the engine's own band-jump guard, which would un-key instead.
// Main thread only.

#include "mcp/McpEngine.h"

#include "bands.h"
#include "engine/ConnectionController.h"
#include "engine/EngineHost.h"
#include "engine/RxControls.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "rig/RadioCapabilities.h"
#include "rig/RigRegistry.h"
#include "spotstore.h"
#include "wdsp_engine.h"

#include <QJsonArray>
#include <QJsonObject>
#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <functional>
#include <iterator>
#include <limits>
#include <utility>

namespace lyra::mcp {

using lyra::dsp::WdspEngine;
using lyra::engine::ConnectionController;
using lyra::engine::EngineHost;
using lyra::engine::RxControls;
using lyra::ipc::HL2Stream;
using lyra::ui::Prefs;
using lyra::ui::SpotStore;

namespace {

// The highest frequency a tool takes: the band rules work in int Hz.
constexpr qint64 kMaxHz = 2147483647;
// HL2Stream clamps RIT and XIT to this.
constexpr int kMaxOffsetHz = 9999;
// WdspEngine clamps a receive bandwidth to this range.
constexpr int kMinBandwidthHz = 10;
constexpr int kMaxBandwidthHz = 20000;
// Prefs clamps the shared SSB/DIG low cut to 0 .. this.
constexpr int kMaxLowCutHz = 500;
// The console's zoom control.
constexpr double kMinZoom = 1.0;
constexpr double kMaxZoom = 16.0;
// The IQ rates the engine takes (WdspEngine::setSampleRate).
constexpr int kRates[] = {96000, 192000, 384000};

ToolResult unavailable(const QString &what)
{
    return ToolResult::error(QStringLiteral("unavailable"),
                             QStringLiteral("%1 is not available").arg(what));
}

ToolResult badArguments(const QString &why)
{
    return ToolResult::error(QStringLiteral("invalid_arguments"), why);
}

ToolResult invalidFilter(const QString &why)
{
    return ToolResult::error(QStringLiteral("invalid_filter"), why);
}

ToolResult outOfRange(qint64 dialHz)
{
    return ToolResult::error(QStringLiteral("out_of_range"),
                             QStringLiteral("The dial would land at %1 Hz, outside 1 to %2 Hz")
                                 .arg(dialHz)
                                 .arg(kMaxHz));
}

ToolResult refuseBandJump(qint64 fromHz, qint64 toHz)
{
    QJsonObject extra;
    extra.insert(QStringLiteral("from_hz"), double(fromHz));
    extra.insert(QStringLiteral("to_hz"), double(toHz));
    return ToolResult::error(
        QStringLiteral("band_change_while_transmitting"),
        QStringLiteral("That move crosses a band edge, which is refused while transmitting"), extra);
}

// The receiver a per-receiver tool acts on.  Left out, it is the one the
// console shows selected: split can leave the engine's focus on VFO B with
// RX2 off, and the console then shows RX1 selected.
int targetReceiver(const EngineServices &s, const QJsonObject &args)
{
    const int rx = eng::receiver(s, args);
    if (rx == 2 && !args.contains(QStringLiteral("receiver")) && !eng::rx2On(s)) return 1;
    return rx;
}

// The transmit frequency as HL2Stream::pushEffectiveTxFreq makes it: VFO B
// under split, else VFO A, plus XIT when it is on.
qint64 txFrequency(bool split, qint64 vfoB, qint64 vfoA, bool xitOn, int xitHz)
{
    return (split ? vfoB : vfoA) + (xitOn ? xitHz : 0);
}

qint64 txFrequencyNow(const HL2Stream *st)
{
    return txFrequency(st->splitEnabled(), qint64(st->vfoBHz()), qint64(st->rx1FreqHz()),
                       st->xitEnabled(), st->xitOffsetHz());
}

// HL2Stream's rule for a jump while keyed (txJumpCrosses): the amateur bands,
// each gap between them, and the transverter slots.  Computed exactly as the
// engine does on its quint32 VFOs (a 13 cm slot's VFO is above 2^31 Hz), so
// the two always agree.
bool crossesBand(const HL2Stream *st, qint64 fromHz, qint64 toHz)
{
    if (fromHz == toHz) return false;
    const auto vfo = [](qint64 hz) {
        return quint32(std::clamp<qint64>(hz, 0, std::numeric_limits<quint32>::max()));
    };
    const quint32 from = vfo(fromHz);
    const quint32 to = vfo(toHz);
    return lyra::bandJumpCrosses(int(from), int(to), st->xvtrMatchingSlot(qint64(from)),
                                 st->xvtrMatchingSlot(qint64(to)));
}

// The live receiver holds still until the operator clicks Live.
ToolResult bandReplays()
{
    return ToolResult::error(QStringLiteral("band_replay"),
                             QStringLiteral("An old recording of the band is playing in the console, and the "
                                            "receiver stays where it is until the operator clicks Live"));
}

// While anything is keyed, MCP never moves the transmit frequency (txFrom ->
// txTo), even inside a band: the band check would only see a segment edge
// after the signal had crossed it.  A VFO move (from -> to) that leaves the
// transmit frequency where it is is refused across a band edge, before the
// engine's guard sees it and un-keys.
bool keyedJumpRefused(const EngineServices &s, qint64 from, qint64 to, qint64 txFrom,
                      qint64 txTo, ToolResult *out)
{
    if (!eng::transmitting(s)) return false;
    if (txFrom != txTo) {
        QJsonObject extra;
        extra.insert(QStringLiteral("tx_from_hz"), double(txFrom));
        extra.insert(QStringLiteral("tx_to_hz"), double(txTo));
        *out = ToolResult::error(QStringLiteral("transmitting"),
                                 QStringLiteral("Moving the transmit frequency is refused while transmitting"),
                                 extra);
        return true;
    }
    if (crossesBand(s.stream, from, to)) {
        *out = refuseBandJump(from, to);
        return true;
    }
    return false;
}

// One receiver as these tools answer it: vfo_hz is the readout, which in CW
// sits the pitch away from dial_hz.
QJsonObject rxState(const EngineServices &s, int rx)
{
    return eng::receiverState(s, rx);
}

// The console shows the 6m band button only for a Protocol 2 rig.
bool sixMetresOffered()
{
    namespace reg = lyra::rig::registry;
    return lyra::rig::capabilitiesFor(reg::rig(reg::activeRigId()).family).protocol == 2;
}

QStringList bandNames()
{
    QStringList names;
    for (const lyra::Band &b : lyra::amateurBands()) names << QString::fromLatin1(b.name);
    return names;
}

ToolResult setFrequency(const EngineServices &s, const QJsonObject &args)
{
    if (s.stream && s.stream->bandReplayRefuses()) return bandReplays();
    HL2Stream *st = s.stream;
    if (!st) return unavailable(QStringLiteral("The radio"));
    const int rx = targetReceiver(s, args);
    ToolResult refusal;
    if (eng::rx2Missing(s, rx, &refusal)) return refusal;

    const bool hasHz = args.contains(QStringLiteral("hz"));
    const bool hasCentre = args.contains(QStringLiteral("centre_hz"));
    const bool hasCtun = args.contains(QStringLiteral("ctun"));
    if (!hasHz && !hasCentre && !hasCtun)
        return badArguments(QStringLiteral("Send hz, centre_hz or ctun"));
    const qint64 hz = qint64(args.value(QStringLiteral("hz")).toDouble());
    const qint64 centre = qint64(args.value(QStringLiteral("centre_hz")).toDouble());
    const qint64 xit = st->xitEnabled() ? st->xitOffsetHz() : 0;
    const qint64 txFrom = txFrequencyNow(st);

    if (rx == 2) {
        if (hasCtun)
            return ToolResult::error(QStringLiteral("rx1_only"),
                                     QStringLiteral("CTUN is RX1's; RX2's panadapter is centred on its VFO"));
        if (hasHz && hasCentre)
            return badArguments(QStringLiteral(
                "RX2's panadapter is centred on its VFO, so send hz or centre_hz, not both"));
        // Under split RX2 listens on VFO B, which holds the readout itself;
        // otherwise RX2's dial sits the CW marker offset off the readout.
        // Its panadapter centres on the dial either way.
        const bool split = st->splitEnabled();
        const qint64 from = split ? qint64(st->vfoBHz()) : qint64(st->rx2FreqHz());
        qint64 to = hasHz ? hz : centre;
        if (hasHz && !split && s.engine) to -= s.engine->markerOffsetHzRx2();
        if (to < 1 || to > kMaxHz) return outOfRange(to);
        // VFO B is also the transmit frequency.
        const qint64 txTo = split ? to + xit : txFrom;
        if (keyedJumpRefused(s, from, to, txFrom, txTo, &refusal)) return refusal;
        if (split)
            st->setVfoBHz(quint32(to));
        else
            st->setRx2FreqHz(quint32(to));
        return ToolResult::ok(rxState(s, 2));
    }

    // RX1.  With CTUN off the panadapter centres on the dial plus RIT, so a
    // new centre is a VFO move.
    const bool ctun = hasCtun ? args.value(QStringLiteral("ctun")).toBool() : st->ctuneEnabled();
    if (hasHz && hasCentre && !ctun)
        return badArguments(QStringLiteral(
            "With CTUN off the panadapter is centred on the VFO, so send hz or centre_hz, not both"));
    const bool moveVfo = hasHz || (hasCentre && !ctun);
    qint64 dial = 0;
    if (hasHz)
        dial = hz - (s.engine ? s.engine->markerOffsetHz() : 0);
    else if (moveVfo)
        dial = centre - (st->ritEnabled() ? st->ritOffsetHz() : 0);
    if (moveVfo) {
        if (dial < 1 || dial > kMaxHz) return outOfRange(dial);
        const qint64 txTo = st->splitEnabled() ? txFrom : dial + xit;
        if (keyedJumpRefused(s, qint64(st->rx1FreqHz()), dial, txFrom, txTo, &refusal))
            return refusal;
    }
    // CTUN first (turning it on locks the centre at the dial the VFO leaves),
    // then the VFO, then the centre, which the engine keeps within reach of
    // the VFO.
    if (hasCtun) st->setCtuneEnabled(ctun);
    if (moveVfo) st->setRx1FreqHz(quint32(dial));
    if (hasCentre && ctun) st->setCtuneCenterHz(quint32(centre));
    return ToolResult::ok(rxState(s, 1));
}

ToolResult setOffsets(const EngineServices &s, const QJsonObject &args)
{
    if (s.stream && s.stream->bandReplayRefuses()) return bandReplays();
    HL2Stream *st = s.stream;
    if (!st) return unavailable(QStringLiteral("The radio"));
    if (args.isEmpty())
        return badArguments(QStringLiteral(
            "Send at least one of rit_on, rit_hz, xit_on, xit_hz, split_on or tx_vfo_hz"));

    const qint64 rx1 = qint64(st->rx1FreqHz());
    const bool splitNow = st->splitEnabled();
    const bool splitAfter = args.contains(QStringLiteral("split_on"))
                                ? args.value(QStringLiteral("split_on")).toBool()
                                : splitNow;
    const qint64 bNow = qint64(st->vfoBHz());
    qint64 bAfter = args.contains(QStringLiteral("tx_vfo_hz"))
                        ? qint64(args.value(QStringLiteral("tx_vfo_hz")).toDouble())
                        : bNow;
    // As the console's SPLIT does when VFO B was never set: VFO B goes the
    // split shift above VFO A's readout.
    if (!splitNow && splitAfter && bAfter == 0) {
        const int shift = s.prefs ? s.prefs->splitShiftHz(s.prefs->mode()) : 0;
        bAfter = std::clamp<qint64>(rx1 + (s.engine ? s.engine->markerOffsetHz() : 0) + shift, 1,
                                    kMaxHz);
    }
    const bool xitNow = st->xitEnabled();
    const bool xitAfter = args.contains(QStringLiteral("xit_on"))
                              ? args.value(QStringLiteral("xit_on")).toBool()
                              : xitNow;
    const int xitHzNow = st->xitOffsetHz();
    const int xitHzAfter = args.contains(QStringLiteral("xit_hz"))
                               ? args.value(QStringLiteral("xit_hz")).toInt()
                               : xitHzNow;

    // The steps below move the transmit frequency at most twice: to txMid
    // (split and VFO B), then to txTo (XIT).  Each move is checked, and VFO
    // B's own move too while split stays on (the engine guards VFO B then).
    const bool bLive = splitNow && splitAfter;
    const qint64 txFrom = txFrequency(splitNow, bNow, rx1, xitNow, xitHzNow);
    const qint64 txMid = txFrequency(splitAfter, bAfter, rx1, xitNow, xitHzNow);
    const qint64 txTo = txFrequency(splitAfter, bAfter, rx1, xitAfter, xitHzAfter);
    ToolResult refusal;
    if (keyedJumpRefused(s, bLive ? bNow : 0, bLive ? bAfter : 0, txFrom, txMid, &refusal)
        || keyedJumpRefused(s, 0, 0, txMid, txTo, &refusal))
        return refusal;

    // Split off before VFO B moves, VFO B before split on, XIT off before its
    // offset changes and the offset before XIT on, so no step sends the
    // transmit frequency anywhere but txMid or txTo.
    if (splitNow && !splitAfter) {
        st->setSplitEnabled(false);
        // As the console's SPLIT off: focus left on VFO B with RX2 off
        // comes back to RX1.
        if (st->focusedRx() == 2 && !st->subEnabled()) st->setFocusedRx(1);
    }
    if (bAfter != bNow) st->setVfoBHz(quint32(bAfter));
    if (!splitNow && splitAfter) st->setSplitEnabled(true);
    if (xitNow && !xitAfter) st->setXitEnabled(false);
    if (xitHzAfter != xitHzNow) st->setXitOffsetHz(xitHzAfter);
    if (!xitNow && xitAfter) st->setXitEnabled(true);
    if (args.contains(QStringLiteral("rit_hz")))
        st->setRitOffsetHz(args.value(QStringLiteral("rit_hz")).toInt());
    if (args.contains(QStringLiteral("rit_on")))
        st->setRitEnabled(args.value(QStringLiteral("rit_on")).toBool());
    return ToolResult::ok(rxState(s, 1));
}

ToolResult setMode(const EngineServices &s, const QJsonObject &args)
{
    if (s.stream && s.stream->bandReplayRefuses()) return bandReplays();
    Prefs *pr = s.prefs;
    if (!pr) return unavailable(QStringLiteral("The mode setting"));
    const int rx = targetReceiver(s, args);
    ToolResult refusal;
    if (eng::rx2Missing(s, rx, &refusal)) return refusal;
    const QString mode = args.value(QStringLiteral("mode")).toString();
    if (mode != (rx == 2 ? pr->modeRx2() : pr->mode())) {
        if (eng::transmitting(s)) return eng::refuseWhileTransmitting(QStringLiteral("A mode change"));
        if (rx == 2)
            pr->setModeRx2(mode);
        else
            pr->setMode(mode);
    }
    return ToolResult::ok(rxState(s, rx));
}

ToolResult setFilter(const EngineServices &s, const QJsonObject &args)
{
    if (s.stream && s.stream->bandReplayRefuses()) return bandReplays();
    Prefs *pr = s.prefs;
    if (!pr) return unavailable(QStringLiteral("The filter settings"));
    const int rx = targetReceiver(s, args);
    ToolResult refusal;
    if (eng::rx2Missing(s, rx, &refusal)) return refusal;

    const bool hasWidth = args.contains(QStringLiteral("width_hz"));
    const bool hasLow = args.contains(QStringLiteral("low_hz"));
    const bool hasHigh = args.contains(QStringLiteral("high_hz"));
    if (hasWidth && (hasLow || hasHigh))
        return badArguments(QStringLiteral("Send width_hz, or low_hz and high_hz, not both"));
    if (!hasWidth && !(hasLow && hasHigh))
        return badArguments(QStringLiteral("Send width_hz, or both low_hz and high_hz"));

    // The passband each mode makes from the bandwidth and the low cut
    // (WdspEngine::computePassband), turned around.
    const QString mode = rx == 2 ? pr->modeRx2() : pr->mode();
    const bool upper = mode == QLatin1String("USB") || mode == QLatin1String("DIGU");
    const bool lower = mode == QLatin1String("LSB") || mode == QLatin1String("DIGL");
    const bool cw = mode == QLatin1String("CWU") || mode == QLatin1String("CWL");
    const int lowCutNow = pr->filterLow();
    int lowCut = lowCutNow;
    int bandwidth = 0;
    if (hasWidth) {
        bandwidth = args.value(QStringLiteral("width_hz")).toInt();
        if ((upper || lower) && bandwidth < lowCut + kMinBandwidthHz)
            return invalidFilter(QStringLiteral("In %1 the passband runs from the %2 Hz low cut up "
                                                "to width_hz, so width_hz must be at least %3")
                                     .arg(mode)
                                     .arg(lowCut)
                                     .arg(lowCut + kMinBandwidthHz));
    } else {
        const int low = args.value(QStringLiteral("low_hz")).toInt();
        const int high = args.value(QStringLiteral("high_hz")).toInt();
        if (high - low < kMinBandwidthHz)
            return invalidFilter(
                QStringLiteral("high_hz must be at least %1 Hz above low_hz").arg(kMinBandwidthHz));
        if (upper) {
            // From the low cut up to the bandwidth.
            if (low < 0 || low > kMaxLowCutHz)
                return invalidFilter(QStringLiteral("In %1 low_hz is the low cut, 0 to %2 Hz")
                                         .arg(mode)
                                         .arg(kMaxLowCutHz));
            lowCut = low;
            bandwidth = high;
        } else if (lower) {
            // Mirrored: from minus the bandwidth up to minus the low cut.
            if (high > 0 || high < -kMaxLowCutHz)
                return invalidFilter(QStringLiteral("In %1 high_hz is minus the low cut, -%2 to 0 Hz")
                                         .arg(mode)
                                         .arg(kMaxLowCutHz));
            lowCut = -high;
            bandwidth = -low;
        } else {
            // CW centres on the pitch (above the dial in CWU, below in CWL),
            // AM, SAM, DSB and FM on the carrier.  Allow 1 Hz for rounding.
            int centre = 0;
            if (cw) {
                if (!s.engine) return unavailable(QStringLiteral("The CW pitch"));
                centre = s.engine->cwMarkerOffsetForMode(mode);
            }
            if (std::abs(low + high - 2 * centre) > 2) {
                if (cw)
                    return invalidFilter(QStringLiteral("In %1 the passband is centred on %2 Hz, the "
                                                        "pitch, so low_hz and high_hz must sit equally "
                                                        "either side of it")
                                             .arg(mode)
                                             .arg(centre));
                return invalidFilter(QStringLiteral("In %1 the passband is centred on the carrier, "
                                                    "so low_hz must be minus high_hz")
                                         .arg(mode));
            }
            bandwidth = high - low;
        }
    }
    if (bandwidth < kMinBandwidthHz || bandwidth > kMaxBandwidthHz)
        return invalidFilter(QStringLiteral("That makes a %1 Hz bandwidth; it must be %2 to %3 Hz")
                                 .arg(bandwidth)
                                 .arg(kMinBandwidthHz)
                                 .arg(kMaxBandwidthHz));

    // With the bandwidth lock on the TX filter follows, and it does not move
    // while anything transmits (see set_transmit).
    if (pr->bwLocked() && eng::transmitting(s))
        return ToolResult::error(QStringLiteral("transmitting"),
                                 QStringLiteral("The bandwidth lock is on, so a filter change would move the TX "
                                                "filter too, which is refused while transmitting"));
    if (lowCut != lowCutNow) pr->setFilterLow(lowCut);
    if (rx == 2)
        pr->setRx2Bandwidth(bandwidth);
    else
        pr->setRxBandwidth(bandwidth);
    // The console's own bindings carry Prefs to the engine with these same
    // calls; this only matters before a console has attached them.
    if (WdspEngine *we = s.engine) {
        if (we->filterLowHz() != pr->filterLow()) we->setFilterLowHz(pr->filterLow());
        if (rx == 2 && we->bandwidthRx2() != pr->rx2Bandwidth())
            we->setBandwidthRx2(pr->rx2Bandwidth());
        if (rx == 1 && we->bandwidth() != pr->rxBandwidth()) we->setBandwidth(pr->rxBandwidth());
    }
    QJsonObject o = rxState(s, rx);
    o.insert(QStringLiteral("bandwidth_hz"), rx == 2 ? pr->rx2Bandwidth() : pr->rxBandwidth());
    o.insert(QStringLiteral("low_cut_hz"), pr->filterLow());
    o.insert(QStringLiteral("bandwidth_lock"), pr->bwLocked());
    return ToolResult::ok(o);
}

ToolResult setBand(const EngineServices &s, const QJsonObject &args)
{
    if (s.stream && s.stream->bandReplayRefuses()) return bandReplays();
    HL2Stream *st = s.stream;
    RxControls *rxc = s.host ? s.host->rxControls() : nullptr;
    if (!st || !rxc) return unavailable(QStringLiteral("Band recall"));
    const int rx = targetReceiver(s, args);
    ToolResult refusal;
    if (eng::rx2Missing(s, rx, &refusal)) return refusal;

    const QString name = args.value(QStringLiteral("band")).toString();
    const lyra::Band *band = nullptr;
    for (const lyra::Band &b : lyra::amateurBands())
        if (name == QLatin1String(b.name)) band = &b;
    if (!band)
        return ToolResult::error(QStringLiteral("unknown_band"),
                                 QStringLiteral("%1 is not one of Lyra's amateur bands").arg(name));
    if (name == QLatin1String("6m") && !sixMetresOffered())
        return ToolResult::error(QStringLiteral("band_unavailable"),
                                 QStringLiteral("The console offers no 6m band for this radio"));
    if (eng::transmitting(s)) return eng::refuseWhileTransmitting(QStringLiteral("A band change"));

    if (rx == 2) {
        rxc->recallBandSub(name, band->defaultHz);
    } else {
        // As the console's band buttons: focus that split left on VFO B with
        // RX2 off comes back to RX1 first.
        if (st->focusedRx() == 2 && !st->subEnabled()) st->setFocusedRx(1);
        rxc->recallBandRx1(name, band->defaultHz);
    }
    return ToolResult::ok(rxState(s, rx));
}

ToolResult setReceiver(const EngineServices &s, const QJsonObject &args)
{
    if (s.stream && s.stream->bandReplayRefuses()) return bandReplays();
    HL2Stream *st = s.stream;
    if (!st) return unavailable(QStringLiteral("The radio"));
    st->setSubEnabled(args.value(QStringLiteral("on")).toBool());
    QJsonObject o;
    o.insert(QStringLiteral("receivers"), QJsonArray{rxState(s, 1), rxState(s, 2)});
    return ToolResult::ok(o);
}

ToolResult selectReceiver(const EngineServices &s, const QJsonObject &args)
{
    if (s.stream && s.stream->bandReplayRefuses()) return bandReplays();
    HL2Stream *st = s.stream;
    if (!st) return unavailable(QStringLiteral("The radio"));
    const int rx = args.value(QStringLiteral("receiver")).toInt() == 2 ? 2 : 1;
    ToolResult refusal;
    if (eng::rx2Missing(s, rx, &refusal)) return refusal;
    st->setFocusedRx(rx);
    return ToolResult::ok(rxState(s, rx));
}

ToolResult setView(const EngineServices &s, const QJsonObject &args)
{
    Prefs *pr = s.prefs;
    if (!pr) return unavailable(QStringLiteral("The display settings"));
    if (args.value(QStringLiteral("receiver")).toInt() == 2)
        return ToolResult::error(
            QStringLiteral("rx1_only"),
            QStringLiteral("RX2's panadapter always shows its whole IQ span; zoom is RX1's"));
    pr->setZoom(std::clamp(args.value(QStringLiteral("zoom")).toDouble(), kMinZoom, kMaxZoom));
    // The console's binding carries Prefs.zoom to the engine; this only
    // matters before a console has attached it.
    if (WdspEngine *we = s.engine; we && std::abs(we->zoom() - pr->zoom()) > 1e-6)
        we->setZoom(pr->zoom());
    QJsonObject o = rxState(s, 1);
    if (!o.contains(QStringLiteral("zoom"))) o.insert(QStringLiteral("zoom"), eng::round(pr->zoom(), 2));
    return ToolResult::ok(o);
}

ToolResult setSampleRate(const EngineServices &s, const QJsonObject &args)
{
    Prefs *pr = s.prefs;
    RxControls *rxc = s.host ? s.host->rxControls() : nullptr;
    if (!pr || !rxc) return unavailable(QStringLiteral("The sample rate control"));
    const int hz = args.value(QStringLiteral("hz")).toInt();
    if (std::find(std::begin(kRates), std::end(kRates), hz) == std::end(kRates)) {
        QJsonArray rates;
        for (int r : kRates) rates.append(r);
        QJsonObject extra;
        extra.insert(QStringLiteral("rates"), rates);
        return ToolResult::error(QStringLiteral("unsupported_rate"),
                                 QStringLiteral("The IQ rate must be 96000, 192000 or 384000 Hz"), extra);
    }
    if (hz != pr->sampleRate()) {
        if (eng::transmitting(s))
            return eng::refuseWhileTransmitting(QStringLiteral("A sample rate change"));
        // Prefs, then the stream's wire speed, then the WDSP channel, as
        // Settings does.
        rxc->applySampleRate(hz);
    }
    return ToolResult::ok(rxState(s, 1));
}

// running: a wire path is open.  starting: it is open but the radio has sent
// nothing yet (a fresh connect, or a radio that never answered).
QJsonObject runningState(const EngineServices &s)
{
    const HL2Stream *st = s.stream;
    const ConnectionController *conn = s.host ? s.host->connection() : nullptr;
    const bool open = st && st->isRunning();
    const bool running = conn ? conn->radioRunning() : open;
    const bool receiving = open && st->datagramsPerSec() > 0;
    QJsonObject o;
    o.insert(QStringLiteral("running"), running);
    o.insert(QStringLiteral("starting"), running && !receiving);
    o.insert(QStringLiteral("receiving"), receiving);
    if (open) o.insert(QStringLiteral("address"), st->targetIp());
    return o;
}

ToolResult setRunning(const EngineServices &s, const QJsonObject &args)
{
    EngineHost *host = s.host;
    ConnectionController *conn = host ? host->connection() : nullptr;
    if (!s.stream || !conn) return unavailable(QStringLiteral("The connection"));
    const bool on = args.value(QStringLiteral("on")).toBool();
    if (on == conn->radioRunning()) return ToolResult::ok(runningState(s));
    if (!on) {
        if (eng::transmitting(s))
            return eng::refuseWhileTransmitting(QStringLiteral("Stopping the radio"));
        conn->onStartStop();
        return ToolResult::ok(runningState(s));
    }
    // beginConnect does nothing until create_rnet() has run; say so.
    if (!host->radioLayerReady())
        return ToolResult::error(QStringLiteral("not_ready"),
                                 QStringLiteral("The radio layer is still starting; try again in a moment"));
    conn->onStartStop();
    if (!conn->radioRunning())
        return ToolResult::error(QStringLiteral("not_started"),
                                 QStringLiteral("No radio was opened: the active rig has no saved "
                                                "address or uses Protocol 2 (get_log says which); "
                                                "Settings > Hardware > Scan finds the radio"));
    return ToolResult::ok(runningState(s));
}

ToolResult tuneToSpot(const EngineServices &s, const QJsonObject &args)
{
    if (s.stream && s.stream->bandReplayRefuses()) return bandReplays();
    SpotStore *spots = s.host ? s.host->spotStore() : nullptr;
    if (!spots || !s.stream) return unavailable(QStringLiteral("The spot list"));
    const QString call = args.value(QStringLiteral("call")).toString().trimmed();
    // The bank list_dx_cluster lists, not what is on screen: that can be RBN's.
    QVariantMap spot;
    if (!call.isEmpty()) {
        const QVariantList all = spots->allSpots();
        for (const QVariant &v : all) {
            const QVariantMap m = v.toMap();
            if (m.value(QStringLiteral("call")).toString().compare(call, Qt::CaseInsensitive) == 0) {
                spot = m;
                break;
            }
        }
    }
    if (spot.isEmpty())
        return ToolResult::error(QStringLiteral("no_spot"),
                                 QStringLiteral("No spot for %1 is held; list_dx_cluster lists the spots")
                                     .arg(call.isEmpty() ? QStringLiteral("that call") : call));
    // activateOwn() changes the mode, and un-keys for a spot on another band.
    if (eng::transmitting(s)) return eng::refuseWhileTransmitting(QStringLiteral("Tuning to a spot"));
    // activateOwn() writes the spot's frequency to the 32-bit VFO unchecked: a
    // microwave spot (QO-100's 10 GHz) would wrap.  Only where set_frequency
    // can tune.
    const qint64 spotHz = qint64(spot.value(QStringLiteral("tuneHz")).toDouble());
    if (spotHz < 1 || spotHz > kMaxHz) return outOfRange(spotHz);
    spots->activateOwn(spot.value(QStringLiteral("call")).toString());

    QJsonObject sp;
    sp.insert(QStringLiteral("call"), spot.value(QStringLiteral("call")).toString());
    sp.insert(QStringLiteral("hz"), double(spotHz));
    sp.insert(QStringLiteral("mode"), spot.value(QStringLiteral("mode")).toString());
    sp.insert(QStringLiteral("text"), spot.value(QStringLiteral("text")).toString());
    QJsonObject o = rxState(s, 1);
    o.insert(QStringLiteral("spot"), sp);
    return ToolResult::ok(o);
}

// One Control tool.
Tool control(const QString &name, const QString &title, const QString &description,
             const QJsonObject &inputSchema, bool idempotent,
             std::function<ToolResult(const QJsonObject &)> handler)
{
    Tool t;
    t.name = name;
    t.title = title;
    t.description = description;
    t.inputSchema = inputSchema;
    t.kind = ToolKind::Control;
    t.idempotent = idempotent;
    t.handler = std::move(handler);
    return t;
}

}  // namespace

void addTuningTools(ToolRegistry &reg, const EngineServices &s)
{
    reg.add(control(
        QStringLiteral("set_frequency"), QStringLiteral("Set Frequency"),
        QStringLiteral(
            "Tunes a receiver as the console's VFO does: hz is the frequency its readout shows (in CW "
            "the carrier, heard at your pitch), and under split RX2's VFO is VFO B, the transmit "
            "frequency. centre_hz moves the panadapter centre: with RX1's CTUN on (ctun turns it on "
            "or off) only the centre moves, as far as keeps the VFO in view; otherwise the VFO moves "
            "with it. Answers the receiver's state (vfo_hz is the readout). Refused while transmitting when a "
            "VFO or the transmit frequency would cross a band edge, and for RX2 while RX2 is off."),
        schema::object(
            {{QStringLiteral("receiver"), schema::receiver()},
             {QStringLiteral("hz"),
              schema::integer(QStringLiteral("The frequency the VFO readout shows, in Hz (7074000)"),
                              1, kMaxHz)},
             {QStringLiteral("centre_hz"),
              schema::integer(QStringLiteral("The panadapter's centre, in Hz"), 1, kMaxHz)},
             {QStringLiteral("ctun"),
              schema::boolean(QStringLiteral(
                  "RX1's CTUN: on holds the panadapter still while the VFO moves inside it"))}}),
        true, [s](const QJsonObject &a) { return setFrequency(s, a); }));

    reg.add(control(
        QStringLiteral("set_offsets"), QStringLiteral("Set Offsets"),
        QStringLiteral(
            "Sets RX1's RIT and XIT (each an offset and a switch), split, and VFO B (tx_vfo_hz, the "
            "transmit frequency while split is on), as the console's RIT, XIT and SPLIT controls do. "
            "Turning split on while VFO B was never set puts VFO B the console's split shift above "
            "VFO A. Answers RX1's state. Refused while transmitting when the transmit frequency "
            "would cross a band edge."),
        schema::object(
            {{QStringLiteral("rit_on"), schema::boolean(QStringLiteral("RIT on or off"))},
             {QStringLiteral("rit_hz"),
              schema::integer(QStringLiteral("The RIT offset in Hz; it moves receive only"),
                              -kMaxOffsetHz, kMaxOffsetHz)},
             {QStringLiteral("xit_on"), schema::boolean(QStringLiteral("XIT on or off"))},
             {QStringLiteral("xit_hz"),
              schema::integer(QStringLiteral("The XIT offset in Hz; it moves transmit only"),
                              -kMaxOffsetHz, kMaxOffsetHz)},
             {QStringLiteral("split_on"),
              schema::boolean(QStringLiteral("Split: transmit on VFO B, receive on VFO A"))},
             {QStringLiteral("tx_vfo_hz"),
              schema::integer(QStringLiteral("VFO B in Hz, as its readout shows it"), 1, kMaxHz)}}),
        true, [s](const QJsonObject &a) { return setOffsets(s, a); }));

    reg.add(control(
        QStringLiteral("set_mode"), QStringLiteral("Set Mode"),
        QStringLiteral(
            "Sets a receiver's mode, as the console's mode buttons do; RX1's mode is also the "
            "transmit mode, and each mode keeps its own filter width. Answers the receiver's state. "
            "A change is refused while transmitting, and RX2 is refused while RX2 is off."),
        schema::object({{QStringLiteral("receiver"), schema::receiver()},
                        {QStringLiteral("mode"), schema::string(QStringLiteral("The mode"), eng::modes())}},
                       {QStringLiteral("mode")}),
        true, [s](const QJsonObject &a) { return setMode(s, a); }));

    reg.add(control(
        QStringLiteral("set_filter"), QStringLiteral("Set Filter"),
        QStringLiteral(
            "Sets a receiver's passband, as the console's filter buttons and edge drags do: width_hz "
            "is the console's filter width (in SSB and DIG the passband runs from the low cut up to "
            "it; in CW, AM, SAM, DSB and FM it is the whole width, centred on the pitch or the "
            "carrier), or low_hz and high_hz give both edges in Hz from the dial, as the answer's "
            "filter shows them. The SSB and DIG low cut (0 to 500 Hz) is shared by both receivers, "
            "and with the bandwidth lock on RX1's filter carries to transmit. Answers the receiver's "
            "state with bandwidth_hz, low_cut_hz and bandwidth_lock. Refuses edges the mode cannot "
            "make, and RX2 while RX2 is off."),
        schema::object(
            {{QStringLiteral("receiver"), schema::receiver()},
             {QStringLiteral("width_hz"),
              schema::integer(QStringLiteral("The filter width as the console's filter buttons set it"),
                              kMinBandwidthHz, kMaxBandwidthHz)},
             {QStringLiteral("low_hz"),
              schema::integer(QStringLiteral("The passband's low edge, in Hz from the dial"),
                              -kMaxBandwidthHz, kMaxBandwidthHz)},
             {QStringLiteral("high_hz"),
              schema::integer(QStringLiteral("The passband's high edge, in Hz from the dial"),
                              -kMaxBandwidthHz, kMaxBandwidthHz)}}),
        true, [s](const QJsonObject &a) { return setFilter(s, a); }));

    reg.add(control(
        QStringLiteral("set_band"), QStringLiteral("Set Band"),
        QStringLiteral(
            "Moves a receiver to an amateur band, as the console's band buttons do: it recalls the "
            "band's last frequency from band memory (the band's default the first time) with the "
            "band's remembered mode and settings, and asking for the band you are on steps to its "
            "next remembered frequency. Answers the receiver's state. Refused while transmitting, "
            "for 6m unless the console offers it for this radio, and for RX2 while RX2 is off."),
        schema::object({{QStringLiteral("receiver"), schema::receiver()},
                        {QStringLiteral("band"), schema::string(QStringLiteral("The band"), bandNames())}},
                       {QStringLiteral("band")}),
        false, [s](const QJsonObject &a) { return setBand(s, a); }));

    reg.add(control(
        QStringLiteral("set_receiver"), QStringLiteral("Set Receiver"),
        QStringLiteral("Turns RX2, the second receiver, on or off, as the console's SUB button does; "
                       "RX1 is always on. Answers both receivers' states."),
        schema::object(
            {{QStringLiteral("receiver"),
              schema::integer(QStringLiteral("Only 2 (RX2): RX1 is always on"), 2, 2)},
             {QStringLiteral("on"), schema::boolean(QStringLiteral("true turns RX2 on, false off"))}},
            {QStringLiteral("on")}),
        true, [s](const QJsonObject &a) { return setReceiver(s, a); }));

    reg.add(control(
        QStringLiteral("select_receiver"), QStringLiteral("Select Receiver"),
        QStringLiteral(
            "Selects the receiver the console's controls act on, which is also the one these tools "
            "use when receiver is left out, as clicking a receiver in the console does. Answers that "
            "receiver's state. Refuses RX2 while RX2 is off."),
        schema::object({{QStringLiteral("receiver"),
                         schema::integer(QStringLiteral("1 (RX1) or 2 (RX2)"), 1, 2)}},
                       {QStringLiteral("receiver")}),
        true, [s](const QJsonObject &a) { return selectReceiver(s, a); }));

    reg.add(control(
        QStringLiteral("set_view"), QStringLiteral("Set View"),
        QStringLiteral(
            "Sets RX1's panadapter zoom, from 1 (the whole IQ span) to 16, as the console's zoom "
            "control does; RX2's panadapter always shows its whole span. Answers RX1's state, with "
            "zoom and span_hz."),
        schema::object(
            {{QStringLiteral("receiver"), schema::receiver()},
             {QStringLiteral("zoom"),
              schema::number(QStringLiteral("1 (the whole IQ span) to 16"), kMinZoom, kMaxZoom)}},
            {QStringLiteral("zoom")}),
        true, [s](const QJsonObject &a) { return setView(s, a); }));

    reg.add(control(
        QStringLiteral("set_sample_rate"), QStringLiteral("Set Sample Rate"),
        QStringLiteral(
            "Sets the IQ sample rate, which is the widest span the panadapter can show, as Settings "
            "does; the receive chain restarts, so audio and the spectrum drop out for a moment. "
            "Answers RX1's state with sample_rate_hz. A change is refused while transmitting."),
        schema::object(
            {{QStringLiteral("hz"),
              schema::integer(QStringLiteral("96000, 192000 or 384000"), kRates[0], kRates[2])}},
            {QStringLiteral("hz")}),
        true, [s](const QJsonObject &a) { return setSampleRate(s, a); }));

    reg.add(control(
        QStringLiteral("set_running"), QStringLiteral("Set Running"),
        QStringLiteral(
            "Starts or stops receiving, as Start/Stop does: on opens the active rig's saved radio "
            "address without scanning the network (Settings > Hardware > Scan finds a radio that "
            "moved), and off closes the stream. Answers running, starting (open, but nothing from "
            "the radio yet), receiving and address. Stopping is refused while transmitting."),
        schema::object(
            {{QStringLiteral("on"), schema::boolean(QStringLiteral("true starts receiving, false stops"))}},
            {QStringLiteral("on")}),
        true, [s](const QJsonObject &a) { return setRunning(s, a); }));

    reg.add(control(
        QStringLiteral("tune_to_spot"), QStringLiteral("Tune to Spot"),
        QStringLiteral(
            "Tunes RX1 to the DX spot list_dx_cluster lists for a callsign: the VFO goes to the spot's "
            "frequency, or to where CW Skim hears that station, and the mode to the spot's. A CW spot "
            "keeps the CW sideband in use. Answers the spot, with the frequency tuned to, and RX1's "
            "state. Refused while transmitting, and when no spot for that call is held."),
        schema::object({{QStringLiteral("call"),
                         schema::string(QStringLiteral("The spotted station's callsign"), {}, 20)}},
                       {QStringLiteral("call")}),
        true, [s](const QJsonObject &a) { return tuneToSpot(s, a); }));
}

}  // namespace lyra::mcp
