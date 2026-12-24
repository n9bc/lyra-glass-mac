// Lyra — MCP read tools: get_state, get_transmit, get_puresignal,
// list_signals, get_spectrum, list_dx_cluster, list_decodes, get_propagation,
// list_radios and get_log.  See McpEngine.h.
//
// Each reads what the native console shows, from the same objects and in the
// same way (src/bridge/LyraEngineFacade*.mm and the Swift panels are the
// reference), and changes nothing: no setter, no scan, nothing sent to a
// cluster node.  The TX meters are read only while keyed, as the console
// reads them.  Main thread only.

#include "audio/MacMicInput.h"
#include "mcp/McpEngine.h"

#include "QsoTracker.h"
#include "bandplan.h"
#include "combinatormodel.h"
#include "dxcluster_feeder.h"
#include "engine/EngineHost.h"
#include "engine/TxController.h"
#include "eqmodel.h"
#include "hl2_discovery.h"
#include "hl2_stream.h"
#include "logbuffer.h"
#include "mcp/McpCwTranscript.h"
#include "mcp/McpServer.h"
#include "mcp/McpTxGuard.h"
#include "metermodel.h"
#include "platemodel.h"
#include "prefs.h"
#include "recorder/BandReplay.h"
#include "profile/ProfileManager.h"
#include "recorder/IqSession.h"
#include "recorder/IqTap.h"
#include "recorder/RecorderEngine.h"
#include "rig/RigRegistry.h"
#include "solarservice.h"
#include "speechmodel.h"
#include "spothole_feeder.h"
#include "spotstore.h"
#include "wdsp_engine.h"
#include "xvtrslots.h"

#include <QDateTime>
#include <QElapsedTimer>
#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QJsonValue>
#include <QRegularExpression>
#include <QSettings>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <algorithm>
#include <cmath>
#include <optional>
#include <utility>
#include <vector>

namespace lyra::mcp {

using lyra::dsp::WdspEngine;
using lyra::ipc::HL2Discovery;
using lyra::ipc::HL2Stream;
using lyra::ui::Prefs;

namespace {

// ---------------------------------------------------------------------------
// Small helpers

const QJsonValue kNull(QJsonValue::Null);

// A reading the engine may not have (NaN): null, else rounded.
QJsonValue reading(double v, int digits = 1)
{
    return std::isfinite(v) ? QJsonValue(eng::round(v, digits)) : kNull;
}

// Text the engine may not have: null when empty.
QJsonValue textOrNull(const QString &s)
{
    return s.isEmpty() ? kNull : QJsonValue(s);
}

QJsonValue utc(const QDateTime &t)
{
    return t.isValid() ? QJsonValue(t.toUTC().toString(Qt::ISODate)) : kNull;
}

QJsonValue utcFromMs(qint64 ms)
{
    return ms > 0 ? utc(QDateTime::fromMSecsSinceEpoch(ms)) : kNull;
}

ToolResult unavailable(const QString &what)
{
    return ToolResult::error(QStringLiteral("unavailable"),
                             QStringLiteral("%1 is not available.").arg(what));
}

// The radio's address as the console's link line shows it while stopped:
// the active rig's last address, else the auto-connect address.
QString savedRadioIp()
{
    namespace reg = lyra::rig::registry;
    QString ip = reg::rig(reg::activeRigId()).lastIp;
    if (ip.isEmpty()) ip = QSettings().value(QStringLiteral("radio/lastIp")).toString();
    return ip;
}

// Firmware comes only from discovery's remembered record, and only when that
// record is for the address the console shows (consoleLink).
QString shownFirmware(const EngineServices &s)
{
    if (!s.discovery) return {};
    const QVariantMap saved = s.discovery->savedRadio();
    const QString ip = saved.value(QStringLiteral("ip")).toString();
    const int code = saved.value(QStringLiteral("codeVersion"), 0).toInt();
    const bool running = s.stream && s.stream->isRunning();
    const QString shown = running ? s.stream->targetIp() : savedRadioIp();
    if (code <= 0 || ip.isEmpty() || ip != shown) return {};
    return HL2Discovery::formatFirmware(saved.value(QStringLiteral("protocol"), 1).toInt(), code,
                                        saved.value(QStringLiteral("betaVersion"), 0).toInt());
}

// The RX1 panadapter's centre: the CTUN centre, else the dial moved by RIT
// (SpectrumGeometry.mainCentreHz).
qint64 mainCentreHz(const EngineServices &s)
{
    const HL2Stream *st = s.stream;
    if (const auto *br = eng::replayedBand(s)) return br->centreHz();
    if (st->ctuneEnabled()) return qint64(st->ctuneCenterHz());
    return qint64(st->rx1FreqHz()) + (st->ritEnabled() ? st->ritOffsetHz() : 0);
}

// RX1's carrier where the console draws its VFO line and CW marker: the
// centre, the marker offset (the CW pitch) and the CTUN dial offset.
qint64 mainCarrierHz(const EngineServices &s)
{
    const HL2Stream *st = s.stream;
    const WdspEngine *we = s.engine;
    if (const auto *br = eng::replayedBand(s)) return br->dialHz() + (we ? we->markerOffsetHz() : 0);
    const qint64 dial = st->ctuneEnabled()
                            ? qint64(st->rx1FreqHz()) - qint64(st->ctuneCenterHz())
                            : 0;
    return mainCentreHz(s) + (we ? we->markerOffsetHz() : 0) + dial;
}

QString pttSourceName(HL2Stream::PttSource p)
{
    switch (p) {
    case HL2Stream::PttSource::Manual: return QStringLiteral("manual");
    case HL2Stream::PttSource::HwPtt: return QStringLiteral("hw_ptt");
    case HL2Stream::PttSource::Tci: return QStringLiteral("tci");
    case HL2Stream::PttSource::Serial: return QStringLiteral("serial");
    case HL2Stream::PttSource::Vox: return QStringLiteral("vox");
    case HL2Stream::PttSource::Keyer: return QStringLiteral("keyer");
    }
    return QStringLiteral("unknown");
}

// The CW decoder engines as the console's CW decoder panel names them.
QString cwEngineName(int id)
{
    switch (id) {
    case 0: return QStringLiteral("Classic");
    case 1: return QStringLiteral("Deep CW");
    default: return QStringLiteral("unknown");
    }
}

bool isCwMode(const QString &mode)
{
    const QString m = mode.toUpper();
    return m == QLatin1String("CWU") || m == QLatin1String("CWL");
}

// ---------------------------------------------------------------------------
// Spectrum: read as the console's spectrum pump reads it

constexpr int kBins = 4096;           // the analyzer's display width (SpectrumPump.bins)
constexpr float kEmptyDb = -199.0f;   // at or below: the analyzer had nothing (SpectrumPump)
const QString kUnits = QStringLiteral("dBFS");

struct Frame {
    std::vector<float> db;
    double centreHz = 0;
    double spanHz = 0;
    double floorDb = 0;   // the median bin

    double lowHz() const { return centreHz - spanHz / 2; }
    double binHz() const { return spanHz / double(db.size()); }
    // The middle of bins [b0, b1).
    double hzOf(double b0, double b1) const { return lowHz() + (b0 + b1) / 2 * binHz(); }
};

// Bins [b0, b1) of a frame.
struct BinRange {
    int b0 = 0;
    int b1 = kBins;
};

// Why a receiver's spectrum cannot be read now, or nullopt.
std::optional<ToolResult> spectrumRefusal(const EngineServices &s, int rx)
{
    if (!eng::streaming(s))
        return ToolResult::error(QStringLiteral("not_streaming"),
                                 QStringLiteral("The radio is not running, so there is no spectrum; "
                                                "set_running {on: true} starts it."));
    ToolResult out;
    if (eng::rx2Missing(s, rx, &out)) return out;
    // The second analyzer exists only on a radio with two converters, or in an app that asks for it on any.
    if (rx == 2 && !s.engine->rx2SpectrumWanted())
        return ToolResult::error(QStringLiteral("no_rx2_spectrum"),
                                 QStringLiteral("This app does not show a spectrum for RX2 on a radio with one converter."));
    return std::nullopt;
}

// While keyed the analyzer shows the transmitter, not a receiver.
ToolResult transmittingAnswer(int rx, const QString &listKey)
{
    QJsonObject o;
    o.insert(QStringLiteral("receiver"), rx);
    o.insert(QStringLiteral("transmitting"), true);
    o.insert(listKey, QJsonArray());
    o.insert(QStringLiteral("note"),
             QStringLiteral("While transmitting the analyzer shows the transmitter, so there is no receive "
                            "spectrum to read."));
    return ToolResult::ok(o);
}

// Copies all 4096 bins (copySpectrum does not resample a shorter read) and
// takes the frame as the pump does: good only with a bin above the empty
// floor.  RX1 spans the panadapter around its centre; RX2 the whole IQ rate
// around its VFO, unzoomed (LiveSnapshotMapper).
std::optional<ToolResult> readFrame(const EngineServices &s, int rx, Frame *f)
{
    HL2Stream *st = s.stream;
    WdspEngine *we = s.engine;
    f->db.assign(kBins, -200.0f);
    const int n = rx == 2 ? we->copySpectrumRx2(f->db.data(), kBins)
                          : we->copySpectrum(f->db.data(), kBins);
    bool good = n == kBins;
    for (float &v : f->db)
        if (!std::isfinite(v)) v = -200.0f;
    if (good)
        good = std::any_of(f->db.begin(), f->db.end(), [](float v) { return v > kEmptyDb; });
    f->centreHz = rx == 2 ? double(st->rx2FreqHz()) : double(mainCentreHz(s));
    f->spanHz = rx == 2 ? double(we->iqRateHz()) : double(we->spanHz());
    if (!good || f->spanHz <= 0)
        return ToolResult::error(QStringLiteral("no_spectrum"),
                                 QStringLiteral("The analyzer has no spectrum yet; try again in a moment."));
    std::vector<float> sorted = f->db;
    auto mid = sorted.begin() + std::ptrdiff_t(sorted.size() / 2);
    std::nth_element(sorted.begin(), mid, sorted.end());
    f->floorDb = *mid;
    return std::nullopt;
}

// The bins low_hz .. high_hz cover, or the whole span when they are left out.
std::optional<ToolResult> binRange(const Frame &f, const QJsonObject &args, BinRange *r)
{
    const QJsonValue lo = args.value(QStringLiteral("low_hz"));
    const QJsonValue hi = args.value(QStringLiteral("high_hz"));
    const double spanLo = f.lowHz();
    const double spanHi = f.lowHz() + f.spanHz;
    const double a = lo.isDouble() ? lo.toDouble() : spanLo;
    const double b = hi.isDouble() ? hi.toDouble() : spanHi;
    if (lo.isDouble() && hi.isDouble() && a >= b)
        return ToolResult::error(QStringLiteral("bad_range"), QStringLiteral("low_hz must be below high_hz."));
    if (b <= spanLo || a >= spanHi) {
        QJsonObject extra;
        extra.insert(QStringLiteral("span_low_hz"), eng::round(spanLo, 0));
        extra.insert(QStringLiteral("span_high_hz"), eng::round(spanHi, 0));
        return ToolResult::error(QStringLiteral("out_of_span"),
                                 QStringLiteral("%1 .. %2 Hz is outside the spectrum, which spans %3 .. %4 Hz.")
                                     .arg(qint64(std::llround(a)))
                                     .arg(qint64(std::llround(b)))
                                     .arg(qint64(std::llround(spanLo)))
                                     .arg(qint64(std::llround(spanHi))),
                                 extra);
    }
    // Clamped in double first: a far-off edge must not overflow an int.
    const double bw = f.binHz();
    const double first = std::clamp((a - spanLo) / bw, 0.0, double(kBins - 1));
    const double last = std::clamp((b - spanLo) / bw, 1.0, double(kBins));
    r->b0 = int(std::floor(first));
    r->b1 = std::max(int(std::ceil(last)), r->b0 + 1);
    return std::nullopt;
}

void insertGeometry(QJsonObject &o, const Frame &f, const BinRange &r, int rx)
{
    o.insert(QStringLiteral("receiver"), rx);
    o.insert(QStringLiteral("transmitting"), false);
    o.insert(QStringLiteral("centre_hz"), eng::round(f.centreHz, 0));
    o.insert(QStringLiteral("span_hz"), eng::round(f.spanHz, 0));
    o.insert(QStringLiteral("low_hz"), eng::round(f.lowHz() + r.b0 * f.binHz(), 0));
    o.insert(QStringLiteral("high_hz"), eng::round(f.lowHz() + r.b1 * f.binHz(), 0));
    o.insert(QStringLiteral("bin_hz"), eng::round(f.binHz(), 2));
    o.insert(QStringLiteral("units"), kUnits);
    o.insert(QStringLiteral("floor"), eng::round(f.floorDb, 1));   // in units, as each level
}

// ---------------------------------------------------------------------------
// get_state

QJsonObject frontEndState(const HL2Stream *st)
{
    QJsonObject f;
    const int tier = st->adcOverloadTier();
    f.insert(QStringLiteral("lna_gain_db"), st->lnaGainDb());
    f.insert(QStringLiteral("auto_lna"), st->autoLna());
    f.insert(QStringLiteral("adc_overload_tier"), tier);
    f.insert(QStringLiteral("adc_overload"), tier >= 2);
    f.insert(QStringLiteral("rx_port"), st->hl2RxPort() == 2 ? QStringLiteral("Alt") : QStringLiteral("RF1"));
    return f;
}

QJsonObject dspState(const WdspEngine *we)
{
    QJsonObject d;
    d.insert(QStringLiteral("agc"), eng::agcName(we->agcMode()));
    d.insert(QStringLiteral("agc_threshold_db"), reading(we->agcThreshDb(), 1));
    d.insert(QStringLiteral("auto_agc"), we->autoAgcThresh());
    d.insert(QStringLiteral("nb"), we->nbEnabled());
    d.insert(QStringLiteral("nb_level"), reading(we->nbStrength(), 2));
    d.insert(QStringLiteral("snb"), we->snbEnabled());
    d.insert(QStringLiteral("nr"), we->nrEnabled());
    d.insert(QStringLiteral("nr_mode"), we->nrMode());
    d.insert(QStringLiteral("nnr"), we->nnrEnabled());
    d.insert(QStringLiteral("anf"), we->anfEnabled());
    d.insert(QStringLiteral("squelch"), we->squelchEnabled());
    // 0 to 100, as set_audio's squelch_level takes it.
    d.insert(QStringLiteral("squelch_level"), int(std::lround(we->squelchThreshold() * 100.0)));
    d.insert(QStringLiteral("apf"), we->apfEnabled());
    d.insert(QStringLiteral("binaural"), we->binEnabled());
    d.insert(QStringLiteral("notches_on"), we->notchEnabled());
    d.insert(QStringLiteral("notch_count"), we->notchCount());
    return d;
}

QJsonObject audioState(const WdspEngine *we)
{
    QJsonObject a;
    a.insert(QStringLiteral("af_gain_db"), reading(we->afGainDb(), 1));
    a.insert(QStringLiteral("balance"), reading(we->balance(), 2));
    a.insert(QStringLiteral("monitor_on"), we->monEnabled());
    a.insert(QStringLiteral("monitor_volume_percent"), int(std::lround(100.0 * we->monVolume())));
    return a;
}

// Readings count only while the radio streams, as the console shows them;
// below -40 C the temperature is not reported yet (LiveSnapshotMapper).
QJsonObject telemetryState(const EngineServices &s)
{
    QJsonObject t;
    const HL2Stream *st = s.stream;
    const bool live = eng::streaming(s);
    const double temp = st->hl2TempC();
    t.insert(QStringLiteral("temp_c"), live && std::isfinite(temp) && temp >= -40.0 ? reading(temp, 1) : kNull);
    t.insert(QStringLiteral("supply_v"), live ? reading(st->hl2SupplyV(), 2) : kNull);
    t.insert(QStringLiteral("pa_current_a"), live ? reading(st->paCurrentA(), 2) : kNull);
    return t;
}

QJsonObject mcpState(const EngineServices &s)
{
    QJsonObject m;
    if (s.server) {
        m.insert(QStringLiteral("endpoint"), s.server->endpoint());
        m.insert(QStringLiteral("listening"), s.server->isListening());
        m.insert(QStringLiteral("allow_control"), s.server->allowControl());
        m.insert(QStringLiteral("allow_transmit"), s.server->allowTransmit());
        m.insert(QStringLiteral("token_set"), !s.server->token().isEmpty());
        m.insert(QStringLiteral("tools_off"), QJsonArray::fromStringList(s.server->toolsOff()));
    }
    if (s.guard) {
        QJsonObject g = s.guard->status();
        g.remove(QStringLiteral("events"));   // get_transmit lists them
        m.insert(QStringLiteral("transmit"), g);
    }
    return m;
}

ToolResult getState(const EngineServices &s)
{
    HL2Stream *st = s.stream;
    WdspEngine *we = s.engine;
    if (!st || !we) return unavailable(QStringLiteral("The engine"));
    Prefs *pr = s.prefs;
    namespace reg = lyra::rig::registry;

    QJsonObject o;

    QJsonObject radio;
    radio.insert(QStringLiteral("running"), st->isRunning());
    radio.insert(QStringLiteral("datagrams_per_sec"), eng::round(st->datagramsPerSec(), 0));
    radio.insert(QStringLiteral("target_ip"), textOrNull(st->targetIp()));
    radio.insert(QStringLiteral("saved_ip"), textOrNull(savedRadioIp()));
    radio.insert(QStringLiteral("rig"), textOrNull(reg::rig(reg::activeRigId()).label));
    radio.insert(QStringLiteral("firmware"), textOrNull(shownFirmware(s)));
    o.insert(QStringLiteral("radio"), radio);

    QJsonArray receivers;
    receivers.append(eng::receiverState(s, 1));
    receivers.append(eng::receiverState(s, 2));
    o.insert(QStringLiteral("receivers"), receivers);
    o.insert(QStringLiteral("selected_receiver"), eng::selectedReceiver(s));

    o.insert(QStringLiteral("front_end"), frontEndState(st));
    o.insert(QStringLiteral("dsp"), dspState(we));
    o.insert(QStringLiteral("audio"), audioState(we));
    o.insert(QStringLiteral("telemetry"), telemetryState(s));

    QJsonObject tx;
    tx.insert(QStringLiteral("transmitting"), eng::transmitting(s));
    tx.insert(QStringLiteral("mox"), st->moxActive());
    tx.insert(QStringLiteral("tune"), st->tuneEnabled());
    tx.insert(QStringLiteral("two_tone"), st->twoToneEnabled());
    tx.insert(QStringLiteral("cw_keying"), st->cwKeyingActive());
    tx.insert(QStringLiteral("tx_inhibit"), st->txInhibit());
    tx.insert(QStringLiteral("console_tx_live"), s.tx ? QJsonValue(s.tx->live()) : kNull);
    o.insert(QStringLiteral("transmit"), tx);

    o.insert(QStringLiteral("mcp"), mcpState(s));

    QJsonObject station;
    station.insert(QStringLiteral("callsign"), pr ? textOrNull(pr->callsign()) : kNull);
    station.insert(QStringLiteral("grid"), pr ? textOrNull(pr->gridSquare()) : kNull);
    o.insert(QStringLiteral("station"), station);

    QJsonObject profile;
    if (s.profiles) {
        profile.insert(QStringLiteral("name"), textOrNull(s.profiles->activeName()));
        profile.insert(QStringLiteral("modified"), s.profiles->isModified());
    }
    o.insert(QStringLiteral("profile"), profile);

    QJsonObject recording;
    if (lyra::recorder::RecorderEngine *rec = s.host ? s.host->recorder() : nullptr) {
        recording.insert(QStringLiteral("on"), rec->isRecording());
        recording.insert(QStringLiteral("elapsed_s"), eng::round(rec->elapsedMs() / 1000.0, 1));
    }
    o.insert(QStringLiteral("recording"), recording);
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// get_transmit

QString warningKindName(lyra::ui::TxWarning::Kind k)
{
    using K = lyra::ui::TxWarning::Kind;
    switch (k) {
    case K::None: break;
    case K::OutOfBand: return QStringLiteral("out_of_band");
    case K::OverEdge: return QStringLiteral("over_edge");
    case K::OverXvtrEdge: return QStringLiteral("over_transverter_edge");
    case K::OffChannel: return QStringLiteral("off_channel");
    case K::TooWide: return QStringLiteral("too_wide");
    }
    return QString();
}

// The band plan's warning for where and how it would transmit, by the
// transmit guard's own check (eng::guardWarning: the TX VFO with XIT, in CW
// the keyed carrier, and with region NONE the US table), so it says what the
// guard refuses on.  Whether or not anything is keyed and whether or not the
// console's banner is on.
QJsonValue bandPlanWarning(const EngineServices &s)
{
    HL2Stream *st = s.stream;
    Prefs *pr = s.prefs;
    lyra::ui::BandPlan *plan = s.host ? s.host->bandPlan() : nullptr;
    if (!st || !pr || !plan) return kNull;
    const lyra::ui::TxWarning w = eng::guardWarning(*plan, *pr, *st, s.engine, eng::txDialHz(*st), pr->mode(),
                                                    pr->txFilterLow(), pr->txBandwidth());
    if (!w.out()) return kNull;
    QJsonObject o;
    o.insert(QStringLiteral("kind"), warningKindName(w.kind));
    o.insert(QStringLiteral("title"), w.title);
    o.insert(QStringLiteral("detail"), w.detail);
    if (w.kind == lyra::ui::TxWarning::Kind::OverEdge || w.kind == lyra::ui::TxWarning::Kind::OverXvtrEdge)
        o.insert(QStringLiteral("edge_hz"), eng::round(w.edgeHz, 0));
    o.insert(QStringLiteral("console_banner_on"), pr->bandPlanTxWarn());
    if (pr->bandPlanRegion() == QLatin1String("NONE"))
        o.insert(QStringLiteral("note"), QStringLiteral("The band plan region is NONE, so MCP holds to the US table"));
    return o;
}

// Why the transmit tool `tool` would be refused now: its own switch first, as
// a call checks it before the guard, then the guard's rules.
QJsonValue refusalText(const EngineServices &s, const QString &tool, TxKind kind,
                       const QString &cwText = QString())
{
    if (s.server && !s.server->toolEnabled(tool)) return McpServer::toolDisabledMessage();
    const TxGuard *guard = s.guard;
    if (!guard) return QStringLiteral("The MCP transmit guard is not available.");
    const QJsonObject r = guard->refusal(kind, cwText);
    if (r.isEmpty()) return kNull;
    return r.value(QStringLiteral("message"));
}

ToolResult getTransmit(const EngineServices &s)
{
    HL2Stream *st = s.stream;
    WdspEngine *we = s.engine;
    Prefs *pr = s.prefs;
    if (!st || !we || !pr) return unavailable(QStringLiteral("The transmitter"));
    lyra::engine::EngineHost *host = s.host;

    QJsonObject o;
    const QString mode = pr->mode();
    o.insert(QStringLiteral("mode"), mode);
    // Where it transmits: VFO B under split, else RX1, moved by XIT.
    const qint64 dial = st->splitEnabled() ? qint64(st->vfoBHz()) : qint64(st->rx1FreqHz());
    const qint64 txHz = dial + (st->xitEnabled() ? st->xitOffsetHz() : 0);
    o.insert(QStringLiteral("tx_hz"), double(txHz));
    if (isCwMode(mode))   // the keyed carrier sits on the CW marker
        o.insert(QStringLiteral("cw_carrier_hz"), double(txHz + st->cwTxCarrierOffsetHz()));
    o.insert(QStringLiteral("band"), eng::bandName(txHz));
    o.insert(QStringLiteral("split_on"), st->splitEnabled());
    o.insert(QStringLiteral("xit_on"), st->xitEnabled());
    o.insert(QStringLiteral("xit_hz"), st->xitOffsetHz());

    const double drivePct = st->txDriveLevel() * 100.0 / 255.0;
    o.insert(QStringLiteral("drive_percent"), eng::round(drivePct, 1));
    o.insert(QStringLiteral("max_drive_percent"), st->maxDrivePct());
    QString tuneMode = QStringLiteral("drive_slider");
    double tunePct = drivePct;
    if (pr->tuneDriveMode() == Prefs::TuneDriveTune) {
        tuneMode = QStringLiteral("tune_slider");
        tunePct = pr->tuneDrivePct();
    } else if (pr->tuneDriveMode() == Prefs::TuneDriveFixed) {
        tuneMode = QStringLiteral("fixed");
        tunePct = pr->fixedTuneDrivePct();
    }
    o.insert(QStringLiteral("tune_drive_mode"), tuneMode);
    o.insert(QStringLiteral("tune_drive_percent"), eng::round(tunePct, 1));
    o.insert(QStringLiteral("mic_gain_db"), reading(st->micGainDb(), 1));
    o.insert(QStringLiteral("vox_on"), st->voxEnabled());
    o.insert(QStringLiteral("monitor_on"), we->monEnabled());
    o.insert(QStringLiteral("monitor_volume_percent"), int(std::lround(100.0 * we->monVolume())));
    o.insert(QStringLiteral("cw_wpm"), st->cwKeyerSpeedWpm());
    QJsonObject filter;
    filter.insert(QStringLiteral("low_hz"), pr->txFilterLow());
    filter.insert(QStringLiteral("high_hz"), pr->txBandwidth());
    o.insert(QStringLiteral("tx_filter"), filter);

    QJsonObject flags;
    flags.insert(QStringLiteral("transmitting"), eng::transmitting(s));
    flags.insert(QStringLiteral("mox"), st->moxActive());
    flags.insert(QStringLiteral("tune"), st->tuneEnabled());
    flags.insert(QStringLiteral("two_tone"), st->twoToneEnabled());
    flags.insert(QStringLiteral("cw_keying"), st->cwKeyingActive());
    flags.insert(QStringLiteral("noise_generator"), st->noiseEnabled());
    flags.insert(QStringLiteral("ptt_source"), pttSourceName(st->pttSource()));
    o.insert(QStringLiteral("flags"), flags);

    QJsonObject prot;
    prot.insert(QStringLiteral("swr_protect_on"), st->swrProtectEnabled());
    prot.insert(QStringLiteral("swr_tripped"), st->swrProtectTripped());
    prot.insert(QStringLiteral("swr_reason"), textOrNull(st->swrProtectReason()));
    prot.insert(QStringLiteral("swr_limit"), reading(st->swrProtectLimit(), 2));
    prot.insert(QStringLiteral("att_on_tx_on"), st->attOnTxEnabled());
    prot.insert(QStringLiteral("pa_on"), st->paEnabled());
    prot.insert(QStringLiteral("tx_inhibit"), st->txInhibit());
    prot.insert(QStringLiteral("convert_lockout"), st->convertLockout());
    prot.insert(QStringLiteral("tx_timeout_s"), st->txTimeoutSec());
    prot.insert(QStringLiteral("tx_timeout_bypass"), st->txTimeoutBypass());
    o.insert(QStringLiteral("protections"), prot);

    // Only while keyed, as the console reads them: the TXA meters are not
    // there to read before the transmitter has run (txMeterRaw).
    if (st->moxActive()) {
        constexpr int kTxaMicPk = 0;
        constexpr int kTxaAlcAv = 13;
        QJsonObject m;
        m.insert(QStringLiteral("forward_watts"), reading(st->fwdPowerCalW(), 2));
        lyra::ui::MeterModel *mm = host ? host->meter() : nullptr;
        const double swr = mm ? mm->liveSwr() : -1.0;
        m.insert(QStringLiteral("swr"), swr > 0 ? reading(swr, 2) : kNull);
        m.insert(QStringLiteral("alc_db"), reading(we->txMeterRaw(kTxaAlcAv), 1));
        m.insert(QStringLiteral("mic_db"), reading(we->txMeterRaw(kTxaMicPk), 1));
        o.insert(QStringLiteral("meters"), m);
    } else {
        o.insert(QStringLiteral("meters"), kNull);
    }

    // The Mac microphone (mic source "micpc"): open or not, and the level it
    // captures before any TX processing, so a silent mic can be told from a
    // gated or unrouted one.
    {
        auto &mic = lyra::audio::MacMicInput::instance();
        QJsonObject mo;
        mo.insert(QStringLiteral("open"), mic.running());
        mo.insert(QStringLiteral("device"), mic.deviceName().isEmpty()
                      ? QStringLiteral("macOS default input") : mic.deviceName());
        const float rms = mic.rmsLin();
        mo.insert(QStringLiteral("level_dbfs"),
                  rms > 0.0f ? reading(20.0 * std::log10(double(rms)), 1) : kNull);
        o.insert(QStringLiteral("mac_mic"), mo);
    }

    QJsonObject profile;
    if (s.profiles) {
        profile.insert(QStringLiteral("name"), textOrNull(s.profiles->activeName()));
        profile.insert(QStringLiteral("modified"), s.profiles->isModified());
        profile.insert(QStringLiteral("choices"), QJsonArray::fromStringList(s.profiles->names()));
    }
    o.insert(QStringLiteral("profile"), profile);

    QJsonObject rack;
    if (host) {
        if (lyra::ui::SpeechModel *m = host->speechModel()) {
            rack.insert(QStringLiteral("gate_on"), m->gateEnabled());
            rack.insert(QStringLiteral("agc_on"), m->agcEnabled());
            rack.insert(QStringLiteral("deesser_on"), m->deessEnabled());
        }
        if (lyra::ui::EqModel *m = host->txEqModel()) rack.insert(QStringLiteral("eq_on"), !m->bypass());
        if (lyra::ui::CombinatorModel *m = host->combinatorModel())
            rack.insert(QStringLiteral("combinator_on"), !m->bypass());
        if (lyra::ui::PlateModel *m = host->plateModel()) rack.insert(QStringLiteral("plate_on"), !m->bypass());
    }
    o.insert(QStringLiteral("rack"), rack);

    o.insert(QStringLiteral("console_tx_live"), s.tx ? QJsonValue(s.tx->live()) : kNull);
    o.insert(QStringLiteral("mcp_transmit"), s.guard ? QJsonValue(s.guard->status()) : kNull);
    QJsonObject why;
    why.insert(QStringLiteral("mox"), refusalText(s, QStringLiteral("set_mox"), TxKind::Mox));
    why.insert(QStringLiteral("tune"), refusalText(s, QStringLiteral("set_tune"), TxKind::Tune));
    why.insert(QStringLiteral("two_tone"), refusalText(s, QStringLiteral("set_two_tone"), TxKind::TwoTone));
    why.insert(QStringLiteral("cw"), refusalText(s, QStringLiteral("send_cw"), TxKind::Cw, QStringLiteral("TEST")));
    o.insert(QStringLiteral("why_refused"), why);
    o.insert(QStringLiteral("band_plan_warning"), bandPlanWarning(s));
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// get_puresignal

// A curve as [x, y] pairs, leaving out the points the Amp View does not plot
// (a negative or missing coordinate).
QJsonArray ampCurve(const QVariantList &xs, const QVariantList &ys)
{
    QJsonArray out;
    const qsizetype n = std::min(xs.size(), ys.size());
    for (qsizetype i = 0; i < n; ++i) {
        const double x = xs.at(i).toDouble();
        const double y = ys.at(i).toDouble();
        if (!std::isfinite(x) || !std::isfinite(y) || x < 0 || y < 0) continue;
        out.append(QJsonArray{eng::round(x, 4), eng::round(y, 4)});
    }
    return out;
}

ToolResult getPureSignal(const EngineServices &s)
{
    HL2Stream *st = s.stream;
    if (!st) return unavailable(QStringLiteral("PureSignal"));
    Prefs *pr = s.prefs;

    // As the PureSignal panel decides: off in the focused receiver's
    // digital, CW and FM modes (RX2's mode while it is on and focused).
    QString mode;
    if (pr) mode = (st->subEnabled() && st->focusedRx() == 2) ? pr->modeRx2() : pr->mode();
    static const QStringList kOffModes{QStringLiteral("DIGU"), QStringLiteral("DIGL"), QStringLiteral("DRM"),
                                       QStringLiteral("CWL"),  QStringLiteral("CWU"),  QStringLiteral("FM")};
    const bool offMode = kOffModes.contains(mode.toUpper());
    const bool lockout = st->psDigitalLockout() || offMode;
    const bool live = st->psLiveArmed() && !offMode;
    const bool tx = st->moxActive();
    const int fb = st->psFeedbackLevel();
    // Feedback zones: low below 129, ok 129..181, hot above 181; idle unless
    // keyed with PureSignal live.
    QString zone = QStringLiteral("idle");
    if (tx && live) zone = fb > 181 ? QStringLiteral("hot") : fb >= 129 ? QStringLiteral("ok") : QStringLiteral("low");
    const int spr = st->psFeedSpr();
    auto ddc = [spr](int dbfs) { return spr <= 0 || dbfs <= -999 ? kNull : QJsonValue(dbfs); };

    QJsonObject o;
    o.insert(QStringLiteral("armed"), st->psArmed());
    o.insert(QStringLiteral("attested"), st->psAttestation());
    o.insert(QStringLiteral("live"), live);
    o.insert(QStringLiteral("off_in_mode"), lockout ? textOrNull(mode.toUpper()) : kNull);
    o.insert(QStringLiteral("digital_lockout"), lockout);
    o.insert(QStringLiteral("transmitting"), tx);
    o.insert(QStringLiteral("feedback_level"), fb);
    o.insert(QStringLiteral("feedback_zone"), zone);
    o.insert(QStringLiteral("auto_att_db"), st->psAutoAttDb());
    o.insert(QStringLiteral("correcting"), st->psCorrecting());
    o.insert(QStringLiteral("cal_count"), st->psCalCount());
    o.insert(QStringLiteral("fsm_state"), st->psFsmState());
    o.insert(QStringLiteral("ddc0_dbfs"), ddc(st->psDdc0Dbfs()));
    o.insert(QStringLiteral("ddc1_dbfs"), ddc(st->psDdc1Dbfs()));
    o.insert(QStringLiteral("feed_spr"), spr);
    o.insert(QStringLiteral("hw_peak"), reading(st->psHwPeak(), 3));
    o.insert(QStringLiteral("max_tx"), reading(st->psMaxTx(), 3));
    o.insert(QStringLiteral("get_pk"), reading(st->psGetPk(), 3));

    // The Amp View's GetPSInfo readouts, by slot.
    const QVariantList info = st->psInfo();
    QJsonArray infoArr;
    for (const QVariant &v : info) infoArr.append(v.toInt());
    o.insert(QStringLiteral("info"), infoArr);
    auto slot = [&info](int i) { return i < info.size() ? info.at(i).toInt() : 0; };
    QJsonObject named;
    named.insert(QStringLiteral("txrx"), slot(0));
    named.insert(QStringLiteral("mag"), slot(1));
    named.insert(QStringLiteral("phc"), slot(2));
    named.insert(QStringLiteral("phs"), slot(3));
    named.insert(QStringLiteral("sln_chk"), slot(6));
    named.insert(QStringLiteral("rxs"), slot(7));
    named.insert(QStringLiteral("dg_cnt"), slot(13));
    o.insert(QStringLiteral("info_slots"), named);

    // The Amp View's transfer plot: measured and correction curves, 0..1.
    QJsonObject plot;
    plot.insert(QStringLiteral("held"), st->psAmpPlotHeld());
    plot.insert(QStringLiteral("measured"), ampCurve(st->psAmpMagX(), st->psAmpMagY()));
    plot.insert(QStringLiteral("correction"), ampCurve(st->psAmpCorrX(), st->psAmpCorrY()));
    o.insert(QStringLiteral("amp_plot"), plot);
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// list_signals, get_spectrum

ToolResult listSignals(const EngineServices &s, const QJsonObject &args)
{
    if (!s.stream || !s.engine) return unavailable(QStringLiteral("The spectrum"));
    const int rx = eng::receiver(s, args);
    if (auto no = spectrumRefusal(s, rx)) return *no;
    if (s.engine->txOwnsAnalyzer()) return transmittingAnswer(rx, QStringLiteral("signals"));
    Frame f;
    if (auto no = readFrame(s, rx, &f)) return *no;
    BinRange r;
    if (auto no = binRange(f, args, &r)) return *no;

    const double minSnr = args.value(QStringLiteral("min_snr_db")).toDouble(6.0);
    const int limit = args.value(QStringLiteral("limit")).toInt(40);
    // A run of bins over half the threshold is one signal; its strongest
    // bin must clear the whole threshold.
    const float half = float(f.floorDb + minSnr / 2);
    struct Hit {
        int peak;
        int b0;
        int b1;
    };
    std::vector<Hit> hits;
    for (int i = r.b0; i < r.b1;) {
        if (f.db[size_t(i)] <= half) {
            ++i;
            continue;
        }
        int j = i;
        int peak = i;
        while (j < r.b1 && f.db[size_t(j)] > half) {
            if (f.db[size_t(j)] > f.db[size_t(peak)]) peak = j;
            ++j;
        }
        if (f.db[size_t(peak)] - f.floorDb >= minSnr) hits.push_back({peak, i, j});
        i = j;
    }
    std::stable_sort(hits.begin(), hits.end(),
                     [&f](const Hit &a, const Hit &b) { return f.db[size_t(a.peak)] > f.db[size_t(b.peak)]; });

    QJsonArray found;
    for (const Hit &h : hits) {
        if (found.size() >= limit) break;
        const double level = f.db[size_t(h.peak)];
        QJsonObject sig;
        sig.insert(QStringLiteral("hz"), eng::round(f.hzOf(h.peak, h.peak + 1), 0));
        sig.insert(QStringLiteral("width_hz"), eng::round((h.b1 - h.b0) * f.binHz(), 0));
        sig.insert(QStringLiteral("level"), eng::round(level, 1));
        sig.insert(QStringLiteral("snr_db"), eng::round(level - f.floorDb, 1));
        found.append(sig);
    }

    QJsonObject o;
    insertGeometry(o, f, r, rx);
    o.insert(QStringLiteral("min_snr_db"), eng::round(minSnr, 1));
    o.insert(QStringLiteral("found"), int(hits.size()));
    o.insert(QStringLiteral("signals"), found);
    return ToolResult::ok(o);
}

ToolResult getSpectrum(const EngineServices &s, const QJsonObject &args)
{
    if (!s.stream || !s.engine) return unavailable(QStringLiteral("The spectrum"));
    const int rx = eng::receiver(s, args);
    if (auto no = spectrumRefusal(s, rx)) return *no;
    if (s.engine->txOwnsAnalyzer()) return transmittingAnswer(rx, QStringLiteral("points"));
    Frame f;
    if (auto no = readFrame(s, rx, &f)) return *no;
    BinRange r;
    if (auto no = binRange(f, args, &r)) return *no;

    // Each point is the strongest bin of its slice, as the console bins the
    // spectrum into columns.
    const int width = r.b1 - r.b0;
    const int n = std::min(args.value(QStringLiteral("points")).toInt(256), width);
    QJsonArray points;
    for (int c = 0; c < n; ++c) {
        const int i0 = r.b0 + int(qint64(c) * width / n);
        const int i1 = std::min(std::max(r.b0 + int(qint64(c + 1) * width / n), i0 + 1), r.b1);
        float top = f.db[size_t(i0)];
        for (int i = i0 + 1; i < i1; ++i) top = std::max(top, f.db[size_t(i)]);
        points.append(QJsonArray{eng::round(f.hzOf(i0, i1), 0), eng::round(top, 1)});
    }

    QJsonObject o;
    insertGeometry(o, f, r, rx);
    o.insert(QStringLiteral("points"), points);
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// list_dx_cluster

ToolResult listDxCluster(const EngineServices &s, const QJsonObject &args)
{
    lyra::engine::EngineHost *host = s.host;
    lyra::ui::SpotStore *store = host ? host->spotStore() : nullptr;
    if (!store) return unavailable(QStringLiteral("The spot store"));
    const int limit = args.value(QStringLiteral("limit")).toInt(50);

    QJsonObject o;
    QJsonObject cluster;
    if (lyra::ui::DxClusterFeeder *dx = host->dxCluster()) {
        cluster.insert(QStringLiteral("enabled"), dx->enabled());
        cluster.insert(QStringLiteral("host"), textOrNull(dx->host().trimmed()));
        cluster.insert(QStringLiteral("port"), dx->port());
        // The call it logs in with: its own, else the station's.
        QString call = dx->loginCall().trimmed();
        if (call.isEmpty() && s.prefs) call = s.prefs->callsign().trimmed();
        cluster.insert(QStringLiteral("login_call"), textOrNull(call.toUpper()));
    }
    o.insert(QStringLiteral("cluster"), cluster);
    QJsonObject spothole;
    if (lyra::ui::SpotHoleFeeder *sh = host->spotHole()) spothole.insert(QStringLiteral("enabled"), sh->enabled());
    o.insert(QStringLiteral("spothole"), spothole);
    o.insert(QStringLiteral("shown_on_panadapter"), store->showSpots());

    // The cluster and SpotHole feeders keep the spotter at the end of the
    // text: "<comment>  de <spotter>".
    static const QRegularExpression kSpotter(QStringLiteral("^(?:(.*\\S)\\s+)?de (\\S+)$"));
    const QVariantList all = store->allSpots();
    QJsonArray spots;
    for (const QVariant &v : all) {
        if (spots.size() >= limit) break;
        const QVariantMap m = v.toMap();
        const QString source = m.value(QStringLiteral("source")).toString();
        const QString text = m.value(QStringLiteral("text")).toString();
        QString comment = text;
        QJsonValue spotter = kNull;
        if (source == QLatin1String("telnet") || source == QLatin1String("spothole")) {
            const QRegularExpressionMatch mt = kSpotter.match(text);
            if (mt.hasMatch()) {
                comment = mt.captured(1);
                spotter = mt.captured(2);
            }
        }
        const double hz = m.value(QStringLiteral("freqHz")).toDouble();
        QJsonObject sp;
        sp.insert(QStringLiteral("call"), m.value(QStringLiteral("call")).toString());
        sp.insert(QStringLiteral("hz"), hz);
        sp.insert(QStringLiteral("band"), textOrNull(eng::bandName(qint64(hz))));
        sp.insert(QStringLiteral("mode"), textOrNull(m.value(QStringLiteral("mode")).toString()));
        sp.insert(QStringLiteral("comment"), textOrNull(comment));
        sp.insert(QStringLiteral("spotter"), spotter);
        sp.insert(QStringLiteral("country"), textOrNull(m.value(QStringLiteral("country")).toString()));
        sp.insert(QStringLiteral("continent"), textOrNull(m.value(QStringLiteral("continent")).toString()));
        sp.insert(QStringLiteral("source"), source);
        sp.insert(QStringLiteral("utc"), utcFromMs(m.value(QStringLiteral("addedMs")).toLongLong()));
        sp.insert(QStringLiteral("first_utc"), utcFromMs(m.value(QStringLiteral("firstSeenMs")).toLongLong()));
        spots.append(sp);
    }
    o.insert(QStringLiteral("total"), int(all.size()));
    o.insert(QStringLiteral("spots"), spots);
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// list_decodes

ToolResult listDecodes(const EngineServices &s)
{
    WdspEngine *we = s.engine;
    if (!we) return unavailable(QStringLiteral("The CW decoder"));
    HL2Stream *st = s.stream;

    QJsonObject o;
    const int engineId = we->cwDecodeEngine();
    const QString mode = we->mode();
    QJsonObject decoder;
    decoder.insert(QStringLiteral("on"), we->cwDecodeEnabled());
    decoder.insert(QStringLiteral("engine"), cwEngineName(engineId));
    decoder.insert(QStringLiteral("engine_id"), engineId);
    // What the console's WPM readout shows: the engine that drives it.
    const int wpm = s.cw ? s.cw->wpm() : 0;
    decoder.insert(QStringLiteral("wpm"), wpm > 0 ? QJsonValue(wpm) : kNull);
    decoder.insert(QStringLiteral("rx1_mode"), mode);
    decoder.insert(QStringLiteral("cw_mode"), isCwMode(mode));
    decoder.insert(QStringLiteral("cw_pitch_hz"), we->cwPitchHz());
    // Deep CW's model loads on the first switch to it; until then it reads
    // not loaded with no error.
    QJsonObject deepCw;
    deepCw.insert(QStringLiteral("model_loaded"), we->cwDeepCwAvailable());
    deepCw.insert(QStringLiteral("model_error"), textOrNull(we->cwModelError()));
    deepCw.insert(QStringLiteral("blank_penalty"), we->cwBlankPenalty());
    decoder.insert(QStringLiteral("deep_cw"), deepCw);
    o.insert(QStringLiteral("decoder"), decoder);

    // What RX1 hears: the radio, or an IQ file playing in its place
    // (LYRA_IQ_PLAYBACK).  labels_file is where Deep CW's text is being kept
    // beside the recording, if anywhere.
    QJsonObject source;
    lyra::recorder::IqSession *iq = s.host ? s.host->iqSession() : nullptr;
    const QString playing = iq ? iq->playbackPath() : QString();
    lyra::recorder::IqTap &tap = lyra::recorder::IqTap::instance();
    if (!playing.isEmpty()) {
        source.insert(QStringLiteral("kind"), QStringLiteral("iq_playback"));
        source.insert(QStringLiteral("file"), playing);
        source.insert(QStringLiteral("position_s"),
                      std::round(tap.playbackSeconds() * 10.0) / 10.0);
        source.insert(QStringLiteral("pass"), tap.playbackPass());
    } else {
        source.insert(QStringLiteral("kind"), QStringLiteral("radio"));
        source.insert(QStringLiteral("iq_recording"), tap.recording());
    }
    source.insert(QStringLiteral("labels_file"),
                  textOrNull(iq ? iq->labelsPath() : QString()));
    o.insert(QStringLiteral("source"), source);

    QJsonArray rows;
    const QString all = s.cw ? s.cw->text() : QString();
    if (!all.isEmpty()) {
        constexpr int kRowChars = 2000;
        QJsonObject row;
        row.insert(QStringLiteral("mode"), QStringLiteral("CW"));
        if (st) {
            const qint64 hz = mainCarrierHz(s);
            row.insert(QStringLiteral("hz"), double(hz));
            row.insert(QStringLiteral("band"), textOrNull(eng::bandName(hz)));
        } else {
            row.insert(QStringLiteral("hz"), kNull);
        }
        row.insert(QStringLiteral("wpm"), wpm > 0 ? QJsonValue(wpm) : kNull);
        row.insert(QStringLiteral("text"), all.right(kRowChars));
        row.insert(QStringLiteral("cut"), all.size() > kRowChars);
        row.insert(QStringLiteral("first_heard_utc"), utc(s.cw->firstHeardUtc()));
        row.insert(QStringLiteral("last_heard_utc"), utc(s.cw->lastHeardUtc()));
        rows.append(row);
    }
    o.insert(QStringLiteral("rows"), rows);

    lyra::ui::QsoTracker *qso = s.host ? s.host->qsoTracker() : nullptr;
    if (qso) {
        QJsonObject q;
        q.insert(QStringLiteral("stage"), qso->stageName());
        q.insert(QStringLiteral("stage_id"), qso->stage());
        q.insert(QStringLiteral("their_call"), textOrNull(qso->theirCall()));
        q.insert(QStringLiteral("rst"), textOrNull(qso->theirRst()));
        q.insert(QStringLiteral("name"), textOrNull(qso->theirName()));
        q.insert(QStringLiteral("qth"), textOrNull(qso->theirQth()));
        q.insert(QStringLiteral("dxcc"), textOrNull(qso->theirDxcc()));
        o.insert(QStringLiteral("qso"), q);
    } else {
        o.insert(QStringLiteral("qso"), kNull);
    }
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// get_propagation

// The feed's numbers are kept as its strings ("", "N/A", "?" when missing).
QJsonValue feedNumber(const QString &raw)
{
    bool ok = false;
    const double v = raw.trimmed().toDouble(&ok);
    return ok && std::isfinite(v) ? QJsonValue(v) : kNull;
}

QString ratingName(lyra::solar::Rating r)
{
    using lyra::solar::Rating;
    switch (r) {
    case Rating::Good: return QStringLiteral("good");
    case Rating::Fair: return QStringLiteral("fair");
    case Rating::Poor: return QStringLiteral("poor");
    case Rating::Unknown: break;
    }
    return QStringLiteral("unknown");
}

QJsonObject conditions(const QHash<QString, QString> &h)
{
    QJsonObject o;
    for (auto it = h.cbegin(); it != h.cend(); ++it) o.insert(it.key(), it.value());
    return o;
}

ToolResult getPropagation(const EngineServices &s)
{
    lyra::solar::SolarService *solar = s.host ? s.host->solar() : nullptr;
    if (!solar) return unavailable(QStringLiteral("The solar data"));
    const lyra::solar::SolarData &d = solar->data();
    const bool day = solar->isDaylight();

    QJsonObject o;
    o.insert(QStringLiteral("valid"), d.valid);
    o.insert(QStringLiteral("error"), textOrNull(d.error));
    o.insert(QStringLiteral("updated"), textOrNull(d.updated.trimmed()));
    o.insert(QStringLiteral("sfi"), feedNumber(d.sfi));
    o.insert(QStringLiteral("sunspots"), feedNumber(d.sunspots));
    o.insert(QStringLiteral("a_index"), feedNumber(d.aindex));
    o.insert(QStringLiteral("k_index"), feedNumber(d.kindex));
    const QString xray = d.xray.trimmed();
    o.insert(QStringLiteral("xray"), xray.isEmpty() || xray == QLatin1String("N/A") || xray == QLatin1String("?")
                                          ? kNull
                                          : QJsonValue(xray));
    o.insert(QStringLiteral("solar_wind"), feedNumber(d.solarwind));
    o.insert(QStringLiteral("is_daylight"), day);
    o.insert(QStringLiteral("have_location"), solar->haveLocation());

    // Each band's rating as the panel shows it: its HamQSL group's
    // condition for day or night here; 160 m and 6 m are not predicted.
    QJsonArray bands;
    const QStringList bandNames = lyra::solar::SolarService::bands();
    for (const QString &band : bandNames) {
        QJsonObject b;
        b.insert(QStringLiteral("band"), band + QLatin1Char('m'));
        b.insert(QStringLiteral("rating"), ratingName(solar->ratingForBand(band)));
        bands.append(b);
    }
    o.insert(QStringLiteral("bands"), bands);
    QJsonObject cond;
    cond.insert(QStringLiteral("day"), conditions(d.bandDay));
    cond.insert(QStringLiteral("night"), conditions(d.bandNight));
    o.insert(QStringLiteral("conditions"), cond);
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// list_radios

QJsonObject rigJson(const lyra::rig::RigProfile &r, const QString &activeId, bool running)
{
    const lyra::rig::RadioCapabilities caps = lyra::rig::capabilitiesFor(r.family);
    const int protocol = caps.protocol == 2 ? 2 : 1;
    QJsonObject o;
    o.insert(QStringLiteral("rig_id"), r.rigId);
    o.insert(QStringLiteral("label"), textOrNull(r.label));
    o.insert(QStringLiteral("mac"), textOrNull(r.mac));
    o.insert(QStringLiteral("family"), textOrNull(caps.familyName));
    o.insert(QStringLiteral("model"), textOrNull(r.hardwareModelKey));
    o.insert(QStringLiteral("last_ip"), textOrNull(r.lastIp));
    o.insert(QStringLiteral("firmware"),
             r.codeVersion > 0 ? QJsonValue(HL2Discovery::formatFirmware(protocol, r.codeVersion, r.betaVersion))
                               : kNull);
    o.insert(QStringLiteral("receivers"), r.numRxs > 0 ? QJsonValue(r.numRxs) : kNull);
    o.insert(QStringLiteral("last_seen"), textOrNull(r.lastSeen));
    const bool active = !activeId.isEmpty() && r.rigId == activeId;
    o.insert(QStringLiteral("active"), active);
    o.insert(QStringLiteral("open"), active && running);
    return o;
}

ToolResult listRadios(const EngineServices &s)
{
    namespace reg = lyra::rig::registry;
    HL2Stream *st = s.stream;
    const bool running = st && st->isRunning();
    const QString activeId = reg::activeRigId();

    QJsonObject o;
    QJsonObject open;
    open.insert(QStringLiteral("running"), running);
    open.insert(QStringLiteral("ip"), st ? textOrNull(st->targetIp()) : kNull);
    open.insert(QStringLiteral("datagrams_per_sec"), st ? eng::round(st->datagramsPerSec(), 0) : 0.0);
    open.insert(QStringLiteral("rig_id"), textOrNull(activeId));
    o.insert(QStringLiteral("open"), open);
    o.insert(QStringLiteral("saved_ip"), textOrNull(savedRadioIp()));

    QJsonValue saved = kNull;
    if (s.discovery) {
        const QVariantMap m = s.discovery->savedRadio();
        const QString ip = m.value(QStringLiteral("ip")).toString();
        if (!ip.isEmpty()) {
            const int protocol = m.value(QStringLiteral("protocol"), 1).toInt();
            const int code = m.value(QStringLiteral("codeVersion"), 0).toInt();
            const int rxs = m.value(QStringLiteral("numRxs"), 0).toInt();
            QJsonObject r;
            r.insert(QStringLiteral("ip"), ip);
            r.insert(QStringLiteral("mac"), textOrNull(m.value(QStringLiteral("mac")).toString()));
            r.insert(QStringLiteral("board"), textOrNull(m.value(QStringLiteral("boardName")).toString()));
            r.insert(QStringLiteral("protocol"), protocol);
            r.insert(QStringLiteral("firmware"),
                     code > 0 ? QJsonValue(HL2Discovery::formatFirmware(
                                    protocol, code, m.value(QStringLiteral("betaVersion"), 0).toInt()))
                              : kNull);
            r.insert(QStringLiteral("receivers"), rxs > 0 ? QJsonValue(rxs) : kNull);
            saved = r;
        }
    }
    o.insert(QStringLiteral("saved_radio"), saved);

    QJsonValue active = kNull;
    QJsonArray rigs;
    const QList<lyra::rig::RigProfile> known = reg::rigs();
    for (const lyra::rig::RigProfile &r : known) {
        const QJsonObject j = rigJson(r, activeId, running);
        if (j.value(QStringLiteral("active")).toBool()) active = j;
        rigs.append(j);
    }
    o.insert(QStringLiteral("active_rig"), active);
    o.insert(QStringLiteral("rigs"), rigs);
    o.insert(QStringLiteral("last_scan"), kNull);
    o.insert(QStringLiteral("note"),
             QStringLiteral("The radios a discovery scan finds are not kept where this tool can read them, and "
                            "it never starts a scan."));
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// get_log

// The MCP token, anything after a bearer, token, password or API key, and
// email addresses become [redacted].
QString redact(QString line, const QString &token)
{
    static const QRegularExpression kSecret(
        QStringLiteral("(Bearer\\s+|token=|password=|passwd=|apikey=|api_key=)\\S+"),
        QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression kEmail(QStringLiteral("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"));
    const QString hidden = QStringLiteral("[redacted]");
    if (!token.isEmpty()) line.replace(token, hidden);
    line.replace(kSecret, QStringLiteral("\\1[redacted]"));
    line.replace(kEmail, hidden);
    return line;
}

ToolResult getLog(const EngineServices &s, const QJsonObject &args)
{
    constexpr qsizetype kMaxChars = 100000;
    // The search runs on the main thread, beside the radio: a pattern is held
    // to PCRE2's match limits, and the whole scan, newest line first, to a
    // time budget.
    constexpr qint64 kBudgetMs = 50;
    const int want = std::clamp(args.value(QStringLiteral("lines")).toInt(200), 1, 5000);
    const QString match = args.value(QStringLiteral("match")).toString();
    const QString patternText = args.value(QStringLiteral("pattern")).toString();
    QRegularExpression pattern;
    if (!patternText.isEmpty()) {
        // A pattern-start setting such as (*LIMIT_MATCH=n) would lift the
        // limits put in front of it; later in a pattern PCRE2 refuses one.
        if (patternText.startsWith(QLatin1String("(*")))
            return ToolResult::error(QStringLiteral("bad_pattern"),
                                     QStringLiteral("pattern cannot start with (*: pattern-start settings are "
                                                    "not taken."));
        pattern = QRegularExpression(QStringLiteral("(*LIMIT_MATCH=20000)(*LIMIT_DEPTH=1000)") + patternText,
                                     QRegularExpression::CaseInsensitiveOption);
        if (!pattern.isValid())
            return ToolResult::error(QStringLiteral("bad_pattern"),
                                     QStringLiteral("pattern is not a valid regular expression (%1).")
                                         .arg(pattern.errorString()));
    }

    lyra::ui::LogBuffer &log = lyra::ui::LogBuffer::instance();
    const QString token = s.server ? s.server->token() : QString();
    const QStringList all = log.text().split(QLatin1Char('\n'));
    QStringList kept;   // the newest `want` matches, newest first
    int total = 0;
    int searched = 0;
    int matching = 0;
    bool outOfTime = false;
    QElapsedTimer clock;
    clock.start();
    for (qsizetype i = all.size() - 1; i >= 0; --i) {
        const QString &raw = all.at(i);
        if (raw.isEmpty()) continue;
        ++total;
        if (outOfTime) continue;
        if (clock.elapsed() >= kBudgetMs) {
            outOfTime = true;
            continue;
        }
        ++searched;
        // Redacted before it is matched, so a filter cannot find a secret.
        const QString line = redact(raw, token);
        if (!match.isEmpty() && !line.contains(match, Qt::CaseInsensitive)) continue;
        if (!patternText.isEmpty() && !pattern.match(line).hasMatch()) continue;
        ++matching;
        if (kept.size() < want) kept.append(line);
    }

    // Newest last, newest kept within the character cap.
    QStringList out;
    qsizetype used = 0;
    bool truncated = false;
    for (const QString &line : std::as_const(kept)) {
        const qsizetype need = line.size() + (out.isEmpty() ? 0 : 1);
        if (used + need > kMaxChars) {
            if (out.isEmpty()) out.prepend(line.right(kMaxChars));
            truncated = true;
            break;
        }
        out.prepend(line);
        used += need;
    }

    QJsonObject o;
    o.insert(QStringLiteral("log_file"), textOrNull(log.logFilePath()));
    o.insert(QStringLiteral("verbose"), log.verbose());
    o.insert(QStringLiteral("total_lines"), total);
    o.insert(QStringLiteral("searched_lines"), searched);
    o.insert(QStringLiteral("matching_lines"), matching);
    o.insert(QStringLiteral("returned_lines"), int(out.size()));
    o.insert(QStringLiteral("truncated"), truncated || outOfTime);
    if (outOfTime)
        o.insert(QStringLiteral("note"), QStringLiteral("The search stopped at its time limit after the newest %1 "
                                                        "lines; a narrower match or pattern searches further.")
                                             .arg(searched));
    o.insert(QStringLiteral("lines"), QJsonArray::fromStringList(out));
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// Registration

Tool readTool(const QString &name, const QString &title, const QString &description,
              const QJsonObject &inputSchema)
{
    Tool t;
    t.name = name;
    t.title = title;
    t.description = description;
    t.inputSchema = inputSchema;
    t.kind = ToolKind::Read;
    t.idempotent = true;
    return t;
}

schema::Prop rangeProp(const QString &name, const QString &edge)
{
    return {name, schema::number(QStringLiteral("The %1 edge of the range to read, RF Hz; the span's own "
                                                "edge when left out.")
                                     .arg(edge),
                                 0, 6e9)};
}

}  // namespace

void addReadTools(ToolRegistry &reg, const EngineServices &s)
{
    {
        Tool t = readTool(
            QStringLiteral("get_state"), QStringLiteral("Get State"),
            QStringLiteral("Reads the radio and both receivers as the console shows them: the link, each "
                           "receiver's frequency, mode, filter and offsets, the front end, DSP, audio, "
                           "telemetry and a transmit summary. Also answers MCP's own switches and transmit "
                           "guard state, the station, the profile and the recorder. Changes nothing."),
            schema::object({}));
        t.handler = [s](const QJsonObject &) { return getState(s); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("get_transmit"), QStringLiteral("Get Transmit"),
            QStringLiteral("Reads transmit's settings and state as the console's TX panel shows them: mode and "
                           "TX frequency, drive and tune drive, mic, TX filter, protections, the TX rack, the "
                           "band plan's warning for where and how it would transmit, and the meters while "
                           "keyed. Also answers MCP's transmit guard state and, for set_mox, set_tune, "
                           "set_two_tone and send_cw, why each would be refused now (null when it would be "
                           "allowed). Changes nothing."),
            schema::object({}));
        t.handler = [s](const QJsonObject &) { return getTransmit(s); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("get_puresignal"), QStringLiteral("Get PureSignal"),
            QStringLiteral("Reads PureSignal as the console's PureSignal and Amp View panels show it: armed, "
                           "live, feedback level and zone, auto attenuation, correction state, the calibration "
                           "counters and the amplifier's measured and correction curves. PureSignal is off in "
                           "the CW, digital and FM modes. Read only: it never arms or resets PureSignal."),
            schema::object({}));
        t.handler = [s](const QJsonObject &) { return getPureSignal(s); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("list_signals"), QStringLiteral("List Signals"),
            QStringLiteral("Finds signals in a receiver's spectrum, the console's panadapter: peaks at least "
                           "min_snr_db over the noise floor (the median bin), neighbouring bins merged, "
                           "strongest first. Answers each one's frequency (RF Hz, the peak bin's centre), "
                           "width, level in dBFS and SNR, with the floor, centre and span. While transmitting "
                           "it answers transmitting: true and no signals. Refused while the radio is not "
                           "running, and for RX2 while it is off or has no spectrum of its own."),
            schema::object({
                {QStringLiteral("receiver"), schema::receiver()},
                rangeProp(QStringLiteral("low_hz"), QStringLiteral("low")),
                rangeProp(QStringLiteral("high_hz"), QStringLiteral("high")),
                {QStringLiteral("min_snr_db"),
                 schema::number(QStringLiteral("How far over the floor a peak must be, dB (default 6)."), 1, 60)},
                {QStringLiteral("limit"),
                 schema::integer(QStringLiteral("The most signals to answer (default 40)."), 1, 200)},
            }));
        t.handler = [s](const QJsonObject &args) { return listSignals(s, args); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("get_spectrum"), QStringLiteral("Get Spectrum"),
            QStringLiteral("Reads a receiver's spectrum as [hz, level] points across the panadapter's span, or "
                           "low_hz to high_hz, each point the strongest bin of its slice. Levels are dBFS; it "
                           "also answers the centre, span and noise floor (the median bin). While transmitting "
                           "it answers transmitting: true and no points. Refused while the radio is not "
                           "running, and for RX2 while it is off or has no spectrum of its own."),
            schema::object({
                {QStringLiteral("receiver"), schema::receiver()},
                {QStringLiteral("points"),
                 schema::integer(QStringLiteral("How many points (default 256); fewer when the range holds "
                                                "fewer bins."),
                                 16, 2048)},
                rangeProp(QStringLiteral("low_hz"), QStringLiteral("low")),
                rangeProp(QStringLiteral("high_hz"), QStringLiteral("high")),
            }));
        t.handler = [s](const QJsonObject &args) { return getSpectrum(s, args); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("list_dx_cluster"), QStringLiteral("List DX Cluster"),
            QStringLiteral("Lists the DX cluster feed's settings and the spots Lyra holds (telnet cluster, "
                           "SpotHole and TCI), newest first: call, frequency, band, mode, comment, spotter, "
                           "country, continent, source and when it was spotted (UTC). Read only: nothing is "
                           "sent to the cluster node."),
            schema::object({
                {QStringLiteral("limit"),
                 schema::integer(QStringLiteral("The most spots to answer (default 50)."), 1, 500)},
            }));
        t.handler = [s](const QJsonObject &args) { return listDxCluster(s, args); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("list_decodes"), QStringLiteral("List Decodes"),
            QStringLiteral("Reads the CW decoder: whether it is on, its engine (Classic or Deep CW) and speed, "
                           "whether the Deep CW model is loaded, and the text it has decoded (the last 2000 "
                           "characters) with RX1's CW carrier and when it was first and last heard. Also says "
                           "what RX1 hears: the radio, or an IQ file playing in its place, and where Deep CW's "
                           "labels for an IQ capture or playback are written. The decoder runs only while RX1 "
                           "is in CW mode (CWU or CWL). Also answers "
                           "the QSO the console's QSO tracker follows, which it does once the console's QSO "
                           "panel has been opened. Changes nothing."),
            schema::object({}));
        t.handler = [s](const QJsonObject &) { return listDecodes(s); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("get_propagation"), QStringLiteral("Get Propagation"),
            QStringLiteral("Reads the solar data the console's propagation panel shows (from HamQSL): solar "
                           "flux, sunspots, A and K index, X-ray, solar wind and when they were updated. Also "
                           "answers each band's rating (good, fair, poor or unknown) for day or night at the "
                           "station, as the panel derives it. Changes nothing."),
            schema::object({}));
        t.handler = [s](const QJsonObject &) { return getPropagation(s); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("list_radios"), QStringLiteral("List Radios"),
            QStringLiteral("Lists what Lyra knows of radios: the remembered radio with its firmware, the saved "
                           "rigs and which one is active, and which radio is open and whether it streams. It "
                           "never starts a discovery scan."),
            schema::object({}));
        t.handler = [s](const QJsonObject &) { return listRadios(s); };
        reg.add(std::move(t));
    }
    {
        Tool t = readTool(
            QStringLiteral("get_log"), QStringLiteral("Get Log"),
            QStringLiteral("Reads the end of Lyra's diagnostic log, newest last: the last lines (default 200) "
                           "of those containing match (any case) and matching pattern (a regular expression, "
                           "any case). The MCP token, bearer tokens, passwords, API keys and email addresses "
                           "are redacted first. At most 100000 characters come back, the newest kept. The "
                           "search runs newest first within a time limit: searched_lines says how far it got, "
                           "matching_lines counts the matches among them, and truncated says when lines were "
                           "cut or the search stopped early. An invalid pattern, or one starting with (*, is "
                           "refused with bad_pattern."),
            schema::object({
                {QStringLiteral("lines"),
                 schema::integer(QStringLiteral("How many of the newest matching lines (default 200)."), 1, 5000)},
                {QStringLiteral("match"),
                 schema::string(QStringLiteral("Only lines containing this text, any case."), {}, 200)},
                {QStringLiteral("pattern"),
                 schema::string(QStringLiteral("Only lines matching this regular expression, any case."), {}, 200)},
            }));
        t.handler = [s](const QJsonObject &args) { return getLog(s, args); };
        reg.add(std::move(t));
    }
}

}  // namespace lyra::mcp
