// Lyra — MCP engine tools: the helpers the tool files share.  See McpEngine.h.

#include "mcp/McpEngine.h"

#include "bandplan.h"
#include "bands.h"
#include "engine/EngineHost.h"
#include "hl2_stream.h"
#include "mcp/McpTxGuard.h"
#include "metermodel.h"
#include "prefs.h"
#include "recorder/BandReplay.h"
#include "wdsp_engine.h"
#include "xvtrslots.h"

#include <QJsonValue>

#include <cmath>

namespace lyra::mcp::eng {

using lyra::dsp::WdspEngine;
using lyra::ipc::HL2Stream;
using lyra::ui::BandPlan;
using lyra::ui::MeterModel;
using lyra::ui::Prefs;
using lyra::ui::TxWarning;
using lyra::ui::TxWarningInput;
using lyra::ui::XvtrSlots;

namespace {

bool isCwMode(const QString &mode)
{
    return mode.compare(QLatin1String("CWL"), Qt::CaseInsensitive) == 0
           || mode.compare(QLatin1String("CWU"), Qt::CaseInsensitive) == 0;
}

// The modes whose signal is one sideband, away from the carrier on the dial.
bool isSidebandMode(const QString &mode)
{
    for (const char *m : {"USB", "LSB", "DIGU", "DIGL"})
        if (mode.compare(QLatin1String(m), Qt::CaseInsensitive) == 0) return true;
    return false;
}

// The band plan's warning for a signal on carrierHz, with its input filled
// in as the console's out-of-band banner fills it (consoleTxBandWarning in
// LyraEngineFacadeBandPlan.mm): the mode, the TX passband edges, the FM
// deviation, the CB band and the transverter slot that holds the carrier.
TxWarning warningAt(const BandPlan &plan, const Prefs &pr, const HL2Stream &st, double carrierHz,
                    const QString &mode, double lowHz, double highHz)
{
    TxWarningInput in;
    in.carrierHz = carrierHz;
    in.mode = mode;
    in.txLowHz = lowHz;
    in.txHighHz = highHz;
    in.fmDeviationHz = st.fmDeviationHz();
    in.cbBandEnabled = pr.cbBandEnabled();
    if (XvtrSlots *xv = st.xvtrSlots()) {
        const int slot = xv->matchingSlot(qint64(carrierHz));
        if (slot >= 0) {
            in.xvtrMatched = true;
            in.xvtrRfLoHz = xv->slotRfLoHz(slot);
            in.xvtrRfHiHz = xv->slotRfHiHz(slot);
            in.xvtrName = xv->slotName(slot);
        }
    }
    // Region NONE switches the console's banner off altogether.  MCP still
    // keeps to the amateur bands, on the table NONE falls back to where Lyra
    // still holds a signal to them (amateurBandContains, the waterfall-ID
    // lockout): the US / Region 2 one.
    if (pr.bandPlanRegion() == QLatin1String("NONE"))
        return lyra::ui::txWarning(QStringLiteral("US"), pr.bandPlanCountry(), in);
    return plan.txWarning(in);
}

}  // namespace

const QStringList &modes()
{
    static const QStringList m{QStringLiteral("LSB"), QStringLiteral("USB"), QStringLiteral("CWL"),
                               QStringLiteral("CWU"), QStringLiteral("DSB"), QStringLiteral("AM"),
                               QStringLiteral("SAM"), QStringLiteral("FM"),  QStringLiteral("DIGL"),
                               QStringLiteral("DIGU")};
    return m;
}

int receiver(const EngineServices &s, const QJsonObject &args)
{
    const QJsonValue v = args.value(QStringLiteral("receiver"));
    if (v.isDouble()) return v.toInt() == 2 ? 2 : 1;
    return selectedReceiver(s);
}

int selectedReceiver(const EngineServices &s)
{
    // Split can leave the focus on VFO B with RX2 off; the console then shows
    // RX1 selected.
    return (s.stream && s.stream->focusedRx() == 2 && rx2On(s)) ? 2 : 1;
}

qint64 readoutHz(const EngineServices &s, int rx)
{
    const HL2Stream *st = s.stream;
    const WdspEngine *we = s.engine;
    if (!st) return 0;
    if (rx == 2) {
        if (st->splitEnabled()) return qint64(st->vfoBHz());
        return qint64(st->rx2FreqHz()) + (we ? we->markerOffsetHzRx2() : 0);
    }
    return qint64(st->rx1FreqHz()) + (we ? we->markerOffsetHz() : 0);
}

bool rx2On(const EngineServices &s)
{
    return s.stream && s.stream->subEnabled();
}

bool streaming(const EngineServices &s)
{
    return s.stream && s.stream->isRunning();
}

bool transmitting(const EngineServices &s)
{
    if (s.guard && s.guard->keyed()) return true;
    if (!s.stream) return false;
    // keyIntentOrMox covers a key-down still inside its TR delay (moxActive
    // and txDisplayActive come up only after it), and cwKeyerBusy a console
    // CW message before its queued cwKeyingActive.  An armed test signal
    // (TUNE, 2-Tone, noise) counts too.  Over-refusing is the safe side.
    return s.stream->moxActive() || s.stream->keyIntentOrMox() || s.stream->txDisplayActive()
           || s.stream->cwKeyingActive() || s.stream->cwKeyerBusy() || s.stream->tuneEnabled()
           || s.stream->twoToneEnabled() || s.stream->noiseEnabled();
}

ToolResult refuseWhileTransmitting(const QString &what)
{
    return ToolResult::error(QStringLiteral("transmitting"),
                             QStringLiteral("%1 is refused while transmitting").arg(what));
}

bool rx2Missing(const EngineServices &s, int rx, ToolResult *out)
{
    if (rx != 2 || rx2On(s)) return false;
    if (out)
        *out = ToolResult::error(QStringLiteral("rx2_off"),
                                 QStringLiteral("RX2 is off; set_receiver {receiver: 2, on: true} turns it on"));
    return true;
}

double txDialHz(const HL2Stream &st)
{
    return double(st.splitEnabled() ? st.vfoBHz() : st.rx1FreqHz()) + (st.xitEnabled() ? st.xitOffsetHz() : 0);
}

TxWarning guardWarning(const BandPlan &plan, const Prefs &pr, const HL2Stream &st, const WdspEngine *we,
                       double dialHz, const QString &mode, double lowHz, double highHz)
{
    if (isCwMode(mode)) {
        // The console's banner reads RX1, the DDS, which in CW sits a pitch
        // from the carrier the keyer keys.  So check the carrier where the TX
        // NCO puts it, and where the VFO readout shows it too if that differs.
        const int nco = st.cwTxCarrierOffsetHz();
        TxWarning w = warningAt(plan, pr, st, dialHz + nco, mode, lowHz, highHz);
        if (!w.out() && we && we->markerOffsetHz() != nco)
            w = warningAt(plan, pr, st, dialHz + we->markerOffsetHz(), mode, lowHz, highHz);
        return w;
    }
    // The console's rule: the whole signal, from the TX filter's edges.
    TxWarning w = warningAt(plan, pr, st, dialHz, mode, lowHz, highHz);
    // In SSB and data the carrier on the dial lies outside that passband,
    // and TUNE puts its carrier right there (zero-beat): check it on its own.
    if (!w.out() && isSidebandMode(mode)) w = warningAt(plan, pr, st, dialHz, mode, 0, 0);
    return w;
}

QString bandName(qint64 hz)
{
    if (hz <= 0 || hz > 2147483647) return {};
    const int i = lyra::bandIndexForFreq(int(hz));
    const auto &bands = lyra::amateurBands();
    if (i < 0 || i >= int(bands.size())) return {};
    return QString::fromLatin1(bands[size_t(i)].name);
}

QString agcName(const QString &engineMode)
{
    if (engineMode == QLatin1String("off")) return QStringLiteral("Off");
    if (engineMode == QLatin1String("fast")) return QStringLiteral("Fast");
    if (engineMode == QLatin1String("med")) return QStringLiteral("Medium");
    if (engineMode == QLatin1String("slow")) return QStringLiteral("Slow");
    return engineMode;
}

double round(double v, int digits)
{
    if (!std::isfinite(v)) return 0;
    const double f = std::pow(10.0, digits);
    return std::round(v * f) / f;
}

const lyra::recorder::BandReplay *replayedBand(const EngineServices &s)
{
    const auto *br = s.host ? s.host->bandReplay() : nullptr;
    return br && br->active() ? br : nullptr;
}

QJsonObject receiverState(const EngineServices &s, int rx)
{
    QJsonObject o;
    HL2Stream *st = s.stream;
    WdspEngine *we = s.engine;
    Prefs *pr = s.prefs;
    MeterModel *mm = s.host ? s.host->meter() : nullptr;
    const bool two = rx == 2;

    o.insert(QStringLiteral("receiver"), rx);
    o.insert(QStringLiteral("on"), two ? rx2On(s) : true);
    o.insert(QStringLiteral("selected"), selectedReceiver(s) == rx);
    // The frequencies below are the radio's; what is heard is another moment.
    if (!two && replayedBand(s)) o.insert(QStringLiteral("band_replay"), true);

    qint64 vfo = 0;
    if (st) vfo = two ? qint64(st->rx2FreqHz()) : qint64(st->rx1FreqHz());
    const qint64 readout = readoutHz(s, rx);
    o.insert(QStringLiteral("vfo_hz"), double(readout));
    o.insert(QStringLiteral("dial_hz"), double(vfo));
    o.insert(QStringLiteral("band"), bandName(readout));

    if (pr) o.insert(QStringLiteral("mode"), two ? pr->modeRx2() : pr->mode());

    if (we) {
        const double lo = two ? we->passbandLowHzRx2() : we->passbandLowHz();
        const double hi = two ? we->passbandHighHzRx2() : we->passbandHighHz();
        QJsonObject f;
        f.insert(QStringLiteral("low_hz"), round(lo, 0));
        f.insert(QStringLiteral("high_hz"), round(hi, 0));
        f.insert(QStringLiteral("width_hz"), round(hi - lo, 0));
        o.insert(QStringLiteral("filter"), f);
        o.insert(QStringLiteral("marker_offset_hz"), two ? we->markerOffsetHzRx2() : we->markerOffsetHz());
        o.insert(QStringLiteral("volume_percent"),
                 int(std::lround(100.0 * (two ? we->volumeRx2() : we->volume()))));
        o.insert(QStringLiteral("muted"), two ? we->mutedRx2() : we->muted());
    }

    if (!two && st) {
        o.insert(QStringLiteral("rit_on"), st->ritEnabled());
        o.insert(QStringLiteral("rit_hz"), st->ritOffsetHz());
        o.insert(QStringLiteral("xit_on"), st->xitEnabled());
        o.insert(QStringLiteral("xit_hz"), st->xitOffsetHz());
        o.insert(QStringLiteral("split_on"), st->splitEnabled());
        o.insert(QStringLiteral("tx_vfo_hz"), double(st->vfoBHz()));
        o.insert(QStringLiteral("ctun"), st->ctuneEnabled());
        const qint64 centre = st->ctuneEnabled()
                                  ? qint64(st->ctuneCenterHz())
                                  : vfo + (st->ritEnabled() ? st->ritOffsetHz() : 0);
        o.insert(QStringLiteral("centre_hz"), double(centre));
    }
    if (!two && we) {
        o.insert(QStringLiteral("span_hz"), we->spanHz());
        o.insert(QStringLiteral("zoom"), round(we->zoom(), 2));
        o.insert(QStringLiteral("iq_rate_hz"), we->iqRateHz());
    }
    if (pr) o.insert(QStringLiteral("sample_rate_hz"), pr->sampleRate());
    if (mm) {
        // Only a live reading: with no stream the meter holds its last value
        // or its floor, which is no signal at all.
        const double dbm = two ? mm->rxSMeterDbmRx2() : mm->rxSMeterDbm();
        const bool live = streaming(s) && std::isfinite(dbm) && dbm > -140.0;
        o.insert(QStringLiteral("s_meter_dbm"), live ? QJsonValue(round(dbm, 1)) : QJsonValue(QJsonValue::Null));
        if (!two) {
            const double snr = mm->rxSnrDb();
            o.insert(QStringLiteral("snr_db"),
                     live && std::isfinite(snr) ? QJsonValue(round(snr, 1)) : QJsonValue(QJsonValue::Null));
        }
    }
    return o;
}

}  // namespace lyra::mcp::eng
