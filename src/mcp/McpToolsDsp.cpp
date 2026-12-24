// Lyra — MCP DSP tools: receive audio, the receive DSP, RX1's notches, the
// RX EQ, the session recorder and the transmit settings.  See McpEngine.h.
//
// Each tool makes the engine calls the console makes for the same control
// (LyraEngineFacadeConsole.mm, LyraEngineFacadeControls.mm,
// LyraEngineFacadePanels.mm, LiveCommandPlanner.swift).  Most of these
// settings exist once: WdspEngine applies its DSP, AF gain, pan, squelch and
// binaural to both receivers, the notches act on RX1 only, and the RX EQ is
// one curve for both.  Only volume and mute are per receiver, so a shared
// setting sent with receiver 2 is refused: it would change RX1 as well.
//
// Every argument is checked before the first engine call, so a refusal
// changes nothing.  Nothing here keys: set_transmit changes settings only,
// and turns the TX protections on but never off.  Main thread only.

#include "mcp/McpEngine.h"

#include "combinatormodel.h"
#include "engine/EngineHost.h"
#include "eqmodel.h"
#include "hl2_stream.h"
#include "mcp/McpServer.h"
#include "platemodel.h"
#include "prefs.h"
#include "recorder/BandReplay.h"
#include "profile/ProfileManager.h"
#include "recorder/RecorderEngine.h"
#include "speechmodel.h"
#include "wdsp_engine.h"

#include <QJsonArray>
#include <QJsonObject>
#include <QJsonValue>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

#include <algorithm>
#include <cmath>
#include <functional>
#include <utility>
#include <vector>

namespace lyra::mcp {

using lyra::dsp::WdspEngine;
using lyra::engine::EngineHost;
using lyra::ipc::HL2Stream;
using lyra::profile::ProfileManager;
using lyra::recorder::RecorderEngine;
using lyra::ui::CombinatorModel;
using lyra::ui::EqModel;
using lyra::ui::PlateModel;
using lyra::ui::Prefs;
using lyra::ui::SpeechModel;

namespace {

// The highest frequency a tool takes, as in the tuning tools.
constexpr qint64 kMaxHz = 2147483647;
// WdspEngine::setAfGainDb clamps to 0 .. this.
constexpr double kMaxAfGainDb = 40.0;
// The console's pan control centres anything this close to centre
// (LiveCommandPlanner.snappedBalance).
constexpr double kPanSnap = 0.06;
// WdspEngine clamps the AGC threshold (WDSP dBFS) to this range.
constexpr double kMinAgcThreshDb = -160.0;
constexpr double kMaxAgcThreshDb = 2.0;
// WdspEngine clamps the APF peak gain to 0 .. this.
constexpr double kMaxApfGainDb = 24.0;
// The neural NR's mask floor, from removing least to removing most
// (WdspEngine::setNnrMaskFloorDb).
constexpr double kNnrFloorLeastDb = -10.0;
constexpr double kNnrFloorMostDb = -50.0;
// MCP's own limit on RX1's notches.  The engine keeps any number and WDSP's
// table holds 1024, but a client that keeps adding has made a mistake.
constexpr int kMaxNotches = 64;
constexpr int kMinNotchWidthHz = 10;
constexpr int kMaxNotchWidthHz = 2000;
constexpr int kDefaultNotchWidthHz = 100;
// EqModel clamps a band's gain and the makeup trim to these, as the
// console's EQ panel does.
constexpr int kEqBands = lyra::dsp::ParamEq::kNumBands;
constexpr double kMaxEqBandDb = 15.0;
constexpr double kMaxEqTrimDb = 24.0;
// Prefs clamps the TX low cut to 0 .. this.
constexpr int kMaxTxLowCutHz = 500;
// The TX high edge (TX BW): the console's SSB filter presets reach 10 kHz.
constexpr int kMinTxHighHz = 1000;
constexpr int kMaxTxHighHz = 10000;
// HL2Stream clamps the mic gain to this range.
constexpr double kMinMicGainDb = -90.0;
constexpr double kMaxMicGainDb = 40.0;

const QJsonValue kNull(QJsonValue::Null);

// ---------------------------------------------------------------------------
// Small helpers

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

// A 0..1 level as a whole percentage.
int percent(double unit)
{
    return int(std::lround(100.0 * unit));
}

bool has(const QJsonObject &a, const char *key)
{
    return a.contains(QLatin1String(key));
}

bool boolArg(const QJsonObject &a, const char *key)
{
    return a.value(QLatin1String(key)).toBool();
}

double numArg(const QJsonObject &a, const char *key)
{
    return a.value(QLatin1String(key)).toDouble();
}

int intArg(const QJsonObject &a, const char *key)
{
    return a.value(QLatin1String(key)).toInt();
}

bool isCw(const QString &mode)
{
    return mode == QLatin1String("CWL") || mode == QLatin1String("CWU");
}

ToolResult unavailable(const QString &what)
{
    return ToolResult::error(QStringLiteral("unavailable"),
                             QStringLiteral("%1 is not available").arg(what));
}

ToolResult badArguments(const QString &why)
{
    return ToolResult::error(QStringLiteral("invalid_arguments"), why);
}

ToolResult nothingToDo(const QString &names)
{
    return ToolResult::error(QStringLiteral("nothing_to_do"),
                             QStringLiteral("Send at least one of %1").arg(names));
}

// A setting the engine keeps once for both receivers, sent with receiver 2.
ToolResult sharedSetting(const QString &message, const QStringList &names)
{
    QJsonObject extra;
    extra.insert(QStringLiteral("shared"), QJsonArray::fromStringList(names));
    return ToolResult::error(QStringLiteral("shared_setting"), message, extra);
}

ToolResult nnrUnavailable()
{
    return ToolResult::error(QStringLiteral("nnr_unavailable"),
                             QStringLiteral("Neural noise reduction (NNR) is not available on this system"));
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

// ---------------------------------------------------------------------------
// set_audio

// The audio settings both receivers share.
QJsonObject sharedAudio(const WdspEngine *we)
{
    QJsonObject o;
    o.insert(QStringLiteral("applies_to"), QStringLiteral("both receivers"));
    o.insert(QStringLiteral("af_gain_db"), reading(we->afGainDb(), 1));
    o.insert(QStringLiteral("pan_percent"), percent(we->balance()));
    o.insert(QStringLiteral("squelch_on"), we->squelchEnabled());
    o.insert(QStringLiteral("squelch_level_percent"), percent(we->squelchThreshold()));
    o.insert(QStringLiteral("binaural"), we->binEnabled());
    return o;
}

ToolResult setAudio(const EngineServices &s, const QJsonObject &a)
{
    WdspEngine *we = s.engine;
    if (!we) return unavailable(QStringLiteral("Receive audio"));

    static const char *const kShared[] = {"af_gain_db", "pan_percent", "squelch_on",
                                          "squelch_level", "binaural"};
    QStringList shared;
    for (const char *k : kShared)
        if (has(a, k)) shared << QLatin1String(k);
    const bool own = has(a, "volume_percent") || has(a, "muted");
    if (!own && shared.isEmpty())
        return nothingToDo(QStringLiteral(
            "volume_percent, muted, af_gain_db, pan_percent, squelch_on, squelch_level or binaural"));

    const int rx = targetReceiver(s, a);
    if (rx == 2 && has(a, "receiver") && !shared.isEmpty())
        return sharedSetting(
            QStringLiteral("%1 %2 one setting for both receivers, so send %3 without receiver 2")
                .arg(shared.join(QStringLiteral(", ")),
                     shared.size() == 1 ? QStringLiteral("is") : QStringLiteral("are"),
                     shared.size() == 1 ? QStringLiteral("it") : QStringLiteral("them")),
            shared);
    ToolResult refusal;
    if (own && eng::rx2Missing(s, rx, &refusal)) return refusal;

    if (has(a, "volume_percent")) {
        const double v = intArg(a, "volume_percent") / 100.0;
        if (rx == 2)
            we->setVolumeRx2(v);
        else
            we->setVolume(v);
    }
    if (has(a, "muted")) {
        const bool m = boolArg(a, "muted");
        if (rx == 2)
            we->setMutedRx2(m);
        else
            we->setMuted(m);
    }
    if (has(a, "af_gain_db")) we->setAfGainDb(numArg(a, "af_gain_db"));
    if (has(a, "pan_percent")) {
        double b = std::clamp(intArg(a, "pan_percent") / 100.0, -1.0, 1.0);
        if (std::abs(b) < kPanSnap) b = 0.0;
        we->setBalance(b);
    }
    // The level before the switch, so squelch opens at the new level.
    if (has(a, "squelch_level")) we->setSquelchThreshold(intArg(a, "squelch_level") / 100.0);
    if (has(a, "squelch_on")) we->setSquelchEnabled(boolArg(a, "squelch_on"));
    if (has(a, "binaural")) we->setBinEnabled(boolArg(a, "binaural"));

    QJsonObject o = eng::receiverState(s, rx);
    o.insert(QStringLiteral("audio"), sharedAudio(we));
    // The SUB mix puts RX1 left and RX2 right, and skips binaural.
    if (we->binEnabled() && eng::rx2On(s))
        o.insert(QStringLiteral("notes"),
                 QJsonArray{QStringLiteral("Binaural waits while RX2 is on: RX1 plays left and RX2 right")});
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// set_dsp

// noise_reduction_method: WdspEngine's NR modes 1 to 4 by name, then the
// neural NR, which the engine keeps as a switch of its own.
const QStringList &nrMethods()
{
    static const QStringList m{QStringLiteral("wiener_spp"), QStringLiteral("wiener"),
                               QStringLiteral("mmse_lsa"), QStringLiteral("trained"),
                               QStringLiteral("neural")};
    return m;
}

// The method noise reduction uses when it is on.
QString nrMethodName(const WdspEngine *we)
{
    if (we->nnrEnabled()) return QStringLiteral("neural");
    return nrMethods().at(std::clamp(we->nrMode(), 1, 4) - 1);
}

// The console's AGC names; agcEngineName gives the engine's for each.
const QStringList &agcNames()
{
    static const QStringList n{QStringLiteral("Off"), QStringLiteral("Fast"), QStringLiteral("Medium"),
                               QStringLiteral("Slow")};
    return n;
}

QString agcEngineName(const QString &name)
{
    static const QStringList e{QStringLiteral("off"), QStringLiteral("fast"), QStringLiteral("med"),
                               QStringLiteral("slow")};
    const int i = int(agcNames().indexOf(name));
    return i < 0 ? QString() : e.at(i);
}

// noise_reduction_level (0 to 100) as the neural NR's mask floor, and back.
double nnrFloorFor(double level)
{
    return kNnrFloorLeastDb + (kNnrFloorMostDb - kNnrFloorLeastDb) * level / 100.0;
}

int nnrLevelPercent(double floorDb)
{
    return int(std::lround(100.0 * (floorDb - kNnrFloorLeastDb) / (kNnrFloorMostDb - kNnrFloorLeastDb)));
}

// get_state's dsp section key for key (McpToolsRead.cpp), then what this
// tool sets that get_state leaves out.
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
    d.insert(QStringLiteral("squelch_level"), percent(we->squelchThreshold()));
    d.insert(QStringLiteral("apf"), we->apfEnabled());
    d.insert(QStringLiteral("binaural"), we->binEnabled());
    d.insert(QStringLiteral("notches_on"), we->notchEnabled());
    d.insert(QStringLiteral("notch_count"), we->notchCount());

    d.insert(QStringLiteral("applies_to"), QStringLiteral("both receivers"));
    d.insert(QStringLiteral("nr_method"), nrMethodName(we));
    d.insert(QStringLiteral("nnr_available"), we->nnrAvailable());
    d.insert(QStringLiteral("nnr_floor_db"), reading(we->nnrMaskFloorDb(), 0));
    d.insert(QStringLiteral("anf_level"), reading(we->anfStrength(), 2));
    d.insert(QStringLiteral("apf_gain_db"), reading(we->apfGainDb(), 1));
    QJsonObject pct;
    pct.insert(QStringLiteral("noise_blanker"), percent(we->nbStrength()));
    pct.insert(QStringLiteral("noise_reduction"), nnrLevelPercent(we->nnrMaskFloorDb()));
    pct.insert(QStringLiteral("auto_notch"), percent(we->anfStrength()));
    pct.insert(QStringLiteral("squelch"), percent(we->squelchThreshold()));
    d.insert(QStringLiteral("levels_percent"), pct);
    return d;
}

ToolResult setDsp(const EngineServices &s, const QJsonObject &a)
{
    WdspEngine *we = s.engine;
    if (!we) return unavailable(QStringLiteral("The receive DSP"));
    QJsonObject settings = a;
    settings.remove(QStringLiteral("receiver"));
    if (settings.isEmpty())
        return nothingToDo(QStringLiteral(
            "agc, agc_threshold_db, agc_auto, noise_blanker, noise_blanker_level, passband_blanker, "
            "noise_reduction, noise_reduction_method, noise_reduction_level, auto_notch, "
            "auto_notch_level, apf or apf_gain_db"));
    if (has(a, "receiver") && intArg(a, "receiver") == 2)
        return sharedSetting(QStringLiteral("The receive DSP is one set of settings for both receivers, "
                                            "so send it without receiver 2"),
                             settings.keys());

    // A threshold set by hand releases Auto AGC-T (WdspEngine::setAgcThreshDb).
    if (has(a, "agc_threshold_db") && has(a, "agc_auto") && boolArg(a, "agc_auto"))
        return badArguments(QStringLiteral(
            "agc_threshold_db turns Auto AGC-T off, so send it or agc_auto true, not both"));

    // Noise reduction.  The engine keeps the classic NR (modes 1 to 4) and the
    // neural NR as two switches, and turning one on turns the other off.
    const bool methodSent = has(a, "noise_reduction_method");
    const QString method = a.value(QStringLiteral("noise_reduction_method")).toString();
    const bool neural = methodSent ? method == QLatin1String("neural") : we->nnrEnabled();
    const bool nrSent = has(a, "noise_reduction");
    const bool nrOn = nrSent ? boolArg(a, "noise_reduction") : (we->nrEnabled() || we->nnrEnabled());
    if (methodSent && neural) {
        if (!we->nnrAvailable()) return nnrUnavailable();
        // Only its switch holds the neural choice, so it cannot wait while off.
        if (!nrOn)
            return badArguments(QStringLiteral(
                "The neural method is chosen by turning it on, so send noise_reduction true with it"));
    }
    if (has(a, "noise_reduction_level") && !we->nnrAvailable()) return nnrUnavailable();

    if (has(a, "agc")) we->setAgcMode(agcEngineName(a.value(QStringLiteral("agc")).toString()));
    if (has(a, "agc_threshold_db")) we->setAgcThreshDb(numArg(a, "agc_threshold_db"));
    if (has(a, "agc_auto")) we->setAutoAgcThresh(boolArg(a, "agc_auto"));
    if (has(a, "noise_blanker_level")) we->setNbStrength(intArg(a, "noise_blanker_level") / 100.0);
    if (has(a, "noise_blanker")) we->setNbEnabled(boolArg(a, "noise_blanker"));
    if (has(a, "passband_blanker")) we->setSnbEnabled(boolArg(a, "passband_blanker"));
    if (has(a, "noise_reduction_level"))
        we->setNnrMaskFloorDb(nnrFloorFor(intArg(a, "noise_reduction_level")));
    if (methodSent && !neural) we->setNrMode(int(nrMethods().indexOf(method)) + 1);
    if (nrSent || methodSent) {
        if (!nrOn) {
            we->setNrEnabled(false);
            we->setNnrEnabled(false);
        } else if (neural) {
            we->setNnrEnabled(true);
        } else {
            we->setNrEnabled(true);
        }
    }
    if (has(a, "auto_notch_level")) we->setAnfStrength(intArg(a, "auto_notch_level") / 100.0);
    if (has(a, "auto_notch")) we->setAnfEnabled(boolArg(a, "auto_notch"));
    if (has(a, "apf_gain_db")) we->setApfGainDb(numArg(a, "apf_gain_db"));
    if (has(a, "apf")) we->setApfEnabled(boolArg(a, "apf"));

    QJsonArray notes;
    // The engine runs the APF only on a receiver in CW.
    if ((has(a, "apf") || has(a, "apf_gain_db")) && !isCw(we->mode())
        && !(eng::rx2On(s) && isCw(we->modeRx2())))
        notes.append(QStringLiteral("APF peaks CW audio, so it acts only while a receiver is in CWL or CWU"));
    if (has(a, "noise_reduction_level") && !we->nnrEnabled())
        notes.append(QStringLiteral(
            "noise_reduction_level is the neural noise reduction's depth, used while its method is neural"));
    QJsonObject o = dspState(we);
    if (!notes.isEmpty()) o.insert(QStringLiteral("notes"), notes);
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// set_notches

struct NotchEntry {
    double offsetHz = 0;
    double widthHz = 0;
    bool active = true;
};

std::vector<NotchEntry> notchList(const WdspEngine *we)
{
    std::vector<NotchEntry> v;
    const QVariantList list = we->notches();
    v.reserve(size_t(list.size()));
    for (const QVariant &e : list) {
        const QVariantMap m = e.toMap();
        v.push_back({m.value(QStringLiteral("offsetHz")).toDouble(),
                     m.value(QStringLiteral("widthHz")).toDouble(),
                     m.value(QStringLiteral("active")).toBool()});
    }
    return v;
}

// RX1's panadapter centre, which the notch offsets count from: the CTUN
// centre with CTUN on, else the dial plus RIT (as eng::receiverState).
qint64 notchCentreHz(const EngineServices &s)
{
    const HL2Stream *st = s.stream;
    if (const auto *br = eng::replayedBand(s)) return br->centreHz();
    if (st->ctuneEnabled()) return qint64(st->ctuneCenterHz());
    return qint64(st->rx1FreqHz()) + (st->ritEnabled() ? st->ritOffsetHz() : 0);
}

// The notch whose width covers offsetHz, the nearest centre when several
// do; -1 when none.
int coveringNotch(const std::vector<NotchEntry> &list, double offsetHz)
{
    int best = -1;
    double bestDistance = 0;
    for (size_t i = 0; i < list.size(); ++i) {
        const double d = std::abs(list[i].offsetHz - offsetHz);
        if (d > list[i].widthHz / 2.0) continue;
        if (best < 0 || d < bestDistance) {
            best = int(i);
            bestDistance = d;
        }
    }
    return best;
}

ToolResult noNotch(const QString &message, int count)
{
    QJsonObject extra;
    extra.insert(QStringLiteral("notch_count"), count);
    return ToolResult::error(QStringLiteral("no_notch"), message, extra);
}

QJsonObject notchState(const EngineServices &s)
{
    const WdspEngine *we = s.engine;
    const qint64 centre = notchCentreHz(s);
    QJsonArray list;
    int index = 1;
    for (const NotchEntry &n : notchList(we)) {
        QJsonObject o;
        o.insert(QStringLiteral("index"), index++);
        o.insert(QStringLiteral("hz"), double(centre + qint64(std::llround(n.offsetHz))));
        o.insert(QStringLiteral("offset_hz"), eng::round(n.offsetHz, 0));
        o.insert(QStringLiteral("width_hz"), eng::round(n.widthHz, 0));
        o.insert(QStringLiteral("active"), n.active);
        list.append(o);
    }
    QJsonObject o;
    o.insert(QStringLiteral("receiver"), 1);
    o.insert(QStringLiteral("centre_hz"), double(centre));
    o.insert(QStringLiteral("notches_on"), we->notchEnabled());
    o.insert(QStringLiteral("notch_count"), int(list.size()));
    o.insert(QStringLiteral("max_notches"), kMaxNotches);
    o.insert(QStringLiteral("notches"), list);
    return o;
}

ToolResult setNotches(const EngineServices &s, const QJsonObject &a)
{
    WdspEngine *we = s.engine;
    HL2Stream *st = s.stream;
    if (!we || !st) return unavailable(QStringLiteral("RX1's notches"));
    const bool adding = has(a, "add_hz");
    if (has(a, "width_hz") && !adding)
        return badArguments(
            QStringLiteral("width_hz is the width of the notch add_hz adds, so send it with add_hz"));

    // Walk the steps on a copy first, so a refusal changes nothing; the
    // engine then takes the same steps, so each index stays right.
    const qint64 centre = notchCentreHz(s);
    std::vector<NotchEntry> list = notchList(we);
    const bool clear = boolArg(a, "clear");
    if (clear) list.clear();

    int removeIndex = -1;
    if (has(a, "remove_index")) {
        const int i = intArg(a, "remove_index");
        if (i > int(list.size()))
            return noNotch(list.empty()
                               ? QStringLiteral("There is no notch %1: RX1 has none").arg(i)
                               : QStringLiteral("There is no notch %1: RX1 has %2").arg(i).arg(int(list.size())),
                           int(list.size()));
        removeIndex = i - 1;
        list.erase(list.begin() + removeIndex);
    }

    int removeCovering = -1;
    if (has(a, "remove_hz")) {
        const qint64 hz = qint64(numArg(a, "remove_hz"));
        removeCovering = coveringNotch(list, double(hz - centre));
        if (removeCovering < 0)
            return noNotch(QStringLiteral("No notch covers %1 Hz").arg(hz), int(list.size()));
        list.erase(list.begin() + removeCovering);
    }

    double addOffset = 0;
    double addWidth = kDefaultNotchWidthHz;
    if (adding) {
        const qint64 hz = qint64(numArg(a, "add_hz"));
        addOffset = double(hz - centre);
        if (has(a, "width_hz")) addWidth = intArg(a, "width_hz");
        // RX1's panadapter shows the whole IQ span around its centre.
        const qint64 half = we->iqRateHz() / 2;
        if (half > 0 && std::abs(addOffset) > double(half)) {
            QJsonObject extra;
            extra.insert(QStringLiteral("low_hz"), double(centre - half));
            extra.insert(QStringLiteral("high_hz"), double(centre + half));
            return ToolResult::error(QStringLiteral("out_of_span"),
                                     QStringLiteral("%1 Hz is outside RX1's panadapter, which covers %2 to %3 Hz")
                                         .arg(hz)
                                         .arg(centre - half)
                                         .arg(centre + half),
                                     extra);
        }
        if (int(list.size()) >= kMaxNotches)
            return ToolResult::error(
                QStringLiteral("notch_limit"),
                QStringLiteral("RX1 has %1 notches, the most these tools set; remove one first").arg(kMaxNotches));
    }

    if (clear)
        for (int i = we->notchCount() - 1; i >= 0; --i) we->removeNotch(i);
    if (removeIndex >= 0) we->removeNotch(removeIndex);
    if (removeCovering >= 0) we->removeNotch(removeCovering);
    if (adding) we->addNotch(addOffset, addWidth);   // turns the notch filter on
    if (has(a, "on")) we->setNotchEnabled(boolArg(a, "on"));
    return ToolResult::ok(notchState(s));
}

// ---------------------------------------------------------------------------
// set_eq

QJsonObject eqState(const EngineServices &s, const EqModel *eq)
{
    QJsonObject o;
    o.insert(QStringLiteral("applies_to"), QStringLiteral("both receivers"));
    o.insert(QStringLiteral("on"), !eq->bypass());
    // The engine sets the RX EQ aside while RX1's mode is digital.
    const QString mode = s.engine ? s.engine->mode() : QString();
    o.insert(QStringLiteral("digital_bypass"),
             mode == QLatin1String("DIGU") || mode == QLatin1String("DIGL"));
    o.insert(QStringLiteral("preamp_db"), reading(eq->makeupDb(), 1));
    o.insert(QStringLiteral("band_count"), eq->numBands());
    QJsonArray bands;
    for (int i = 0; i < eq->numBands(); ++i) {
        const int type = eq->bandType(i);
        const bool usesGain = eq->typeUsesGain(type);
        QJsonObject b;
        b.insert(QStringLiteral("band"), i + 1);
        b.insert(QStringLiteral("type"), eq->typeName(type));
        b.insert(QStringLiteral("enabled"), eq->bandEnabled(i));
        b.insert(QStringLiteral("freq_hz"), reading(eq->bandFreq(i), 0));
        b.insert(QStringLiteral("gain_db"), usesGain ? reading(eq->bandGain(i), 1) : kNull);
        b.insert(QStringLiteral("uses_gain"), usesGain);
        b.insert(QStringLiteral("q"), reading(eq->bandQ(i), 2));
        bands.append(b);
    }
    o.insert(QStringLiteral("bands"), bands);
    return o;
}

ToolResult setEq(const EngineServices &s, const QJsonObject &a)
{
    EqModel *eq = s.host ? s.host->rxEqModel() : nullptr;
    if (!eq) return unavailable(QStringLiteral("The RX EQ"));
    const int n = eq->numBands();
    const bool oneBand = has(a, "band");
    if (oneBand != has(a, "band_gain_db"))
        return badArguments(QStringLiteral("band and band_gain_db go together"));
    if (oneBand && has(a, "gains_db"))
        return badArguments(QStringLiteral(
            "Send gains_db for every band, or band with band_gain_db for one, not both"));

    // The gains to set, by band index.
    std::vector<std::pair<int, double>> gains;
    if (has(a, "gains_db")) {
        const QJsonArray g = a.value(QStringLiteral("gains_db")).toArray();
        if (g.size() != n)
            return badArguments(QStringLiteral("gains_db needs %1 values, one per band from band 1; it has %2")
                                    .arg(n)
                                    .arg(int(g.size())));
        for (int i = 0; i < n; ++i) gains.emplace_back(i, g.at(i).toDouble());
    } else if (oneBand) {
        const int band = intArg(a, "band");
        if (band > n) return badArguments(QStringLiteral("The RX EQ has %1 bands").arg(n));
        gains.emplace_back(band - 1, numArg(a, "band_gain_db"));
    }
    // A pass filter has a slope, not a gain; the console's EQ panel offers none.
    for (const auto &[i, db] : gains) {
        const int type = eq->bandType(i);
        if (db != 0.0 && !eq->typeUsesGain(type)) {
            QJsonObject extra;
            extra.insert(QStringLiteral("band"), i + 1);
            return ToolResult::error(QStringLiteral("no_gain"),
                                     QStringLiteral("Band %1 is a %2, which has no gain; send 0 for it")
                                         .arg(i + 1)
                                         .arg(eq->typeName(type)),
                                     extra);
        }
    }

    if (has(a, "on")) eq->setBypass(!boolArg(a, "on"));
    if (has(a, "preamp_db")) eq->setMakeupDb(numArg(a, "preamp_db"));
    for (const auto &[i, db] : gains)
        if (eq->typeUsesGain(eq->bandType(i))) eq->setBandGain(i, db);
    return ToolResult::ok(eqState(s, eq));
}

// ---------------------------------------------------------------------------
// set_recording

QJsonObject recordingState(const RecorderEngine *rec)
{
    const lyra::recorder::RecorderConfig cfg = rec->config();
    QJsonObject o;
    o.insert(QStringLiteral("recording"), rec->isRecording());
    o.insert(QStringLiteral("kind"), QStringLiteral("audio"));
    o.insert(QStringLiteral("elapsed_s"), eng::round(double(rec->elapsedMs()) / 1000.0, 1));
    // While recording, the session being written; after it, the last one.
    o.insert(QStringLiteral("folder"), textOrNull(rec->sessionDir()));
    o.insert(QStringLiteral("recordings_folder"), rec->recordRoot());
    o.insert(QStringLiteral("records_transmit"), cfg.recordTx);
    o.insert(QStringLiteral("limit_minutes"), cfg.hardLimitMin > 0 ? QJsonValue(cfg.hardLimitMin) : kNull);
    return o;
}

ToolResult setRecording(const EngineServices &s, const QJsonObject &a)
{
    RecorderEngine *rec = s.host ? s.host->recorder() : nullptr;
    if (!rec) return unavailable(QStringLiteral("The recorder"));
    const bool on = boolArg(a, "on");
    if (on && !rec->isRecording()) {
        if (!eng::streaming(s))
            return ToolResult::error(QStringLiteral("not_running"),
                                     QStringLiteral("The recorder records receive audio, so start receiving "
                                                    "first (set_running on: true)"));
        // The recorder says why it did not start through its error signal,
        // inside toggle(); the context object ends the connection after.
        QString why;
        {
            QObject context;
            QObject::connect(rec, &RecorderEngine::error, &context,
                             [&why](const QString &message) { why = message; });
            rec->toggle();
        }
        if (!rec->isRecording()) {
            why = why.simplified();
            if (why.endsWith(QLatin1Char('.'))) why.chop(1);
            return ToolResult::error(QStringLiteral("not_started"),
                                     why.isEmpty() ? QStringLiteral("The recorder did not start") : why);
        }
    } else if (!on && rec->isRecording()) {
        rec->toggle();
    }
    return ToolResult::ok(recordingState(rec));
}

// ---------------------------------------------------------------------------
// set_transmit

// The tune drive mode as get_transmit names it.
QString tuneModeName(int mode)
{
    if (mode == Prefs::TuneDriveTune) return QStringLiteral("tune_slider");
    if (mode == Prefs::TuneDriveFixed) return QStringLiteral("fixed");
    return QStringLiteral("drive_slider");
}

// The settings set_transmit changes, with get_transmit's keys.
QJsonObject transmitSettings(const EngineServices &s)
{
    const HL2Stream *st = s.stream;
    const WdspEngine *we = s.engine;
    const Prefs *pr = s.prefs;
    QJsonObject o;
    o.insert(QStringLiteral("mode"), pr->mode());
    const double drivePct = st->txDriveLevel() * 100.0 / 255.0;
    o.insert(QStringLiteral("drive_percent"), eng::round(drivePct, 1));
    o.insert(QStringLiteral("max_drive_percent"), st->maxDrivePct());
    o.insert(QStringLiteral("mcp_drive_cap_percent"),
             s.server ? QJsonValue(s.server->txMaxDrivePct()) : kNull);
    // What TUNE keys at depends on the tune drive mode Settings choose.
    const int tuneMode = pr->tuneDriveMode();
    double tunePct = drivePct;
    if (tuneMode == Prefs::TuneDriveTune)
        tunePct = pr->tuneDrivePct();
    else if (tuneMode == Prefs::TuneDriveFixed)
        tunePct = pr->fixedTuneDrivePct();
    o.insert(QStringLiteral("tune_drive_mode"), tuneModeName(tuneMode));
    o.insert(QStringLiteral("tune_drive_percent"), eng::round(tunePct, 1));
    o.insert(QStringLiteral("tune_slider_percent"), pr->tuneDrivePct());
    o.insert(QStringLiteral("fixed_tune_drive_percent"), pr->fixedTuneDrivePct());
    o.insert(QStringLiteral("mic_gain_db"), reading(st->micGainDb(), 1));
    o.insert(QStringLiteral("monitor_on"), we->monEnabled());
    o.insert(QStringLiteral("monitor_volume_percent"), percent(we->monVolume()));
    QJsonObject filter;
    filter.insert(QStringLiteral("low_hz"), pr->txFilterLow());
    filter.insert(QStringLiteral("high_hz"), pr->txBandwidth());
    o.insert(QStringLiteral("tx_filter"), filter);
    o.insert(QStringLiteral("bandwidth_lock"), pr->bwLocked());

    QJsonObject prot;
    prot.insert(QStringLiteral("swr_protect_on"), st->swrProtectEnabled());
    prot.insert(QStringLiteral("swr_tripped"), st->swrProtectTripped());
    prot.insert(QStringLiteral("att_on_tx_on"), st->attOnTxEnabled());
    o.insert(QStringLiteral("protections"), prot);

    QJsonObject profile;
    if (s.profiles) {
        profile.insert(QStringLiteral("name"), textOrNull(s.profiles->activeName()));
        profile.insert(QStringLiteral("modified"), s.profiles->isModified());
        profile.insert(QStringLiteral("choices"), QJsonArray::fromStringList(s.profiles->names()));
    }
    o.insert(QStringLiteral("profile"), profile);

    QJsonObject rack;
    if (EngineHost *host = s.host) {
        if (SpeechModel *m = host->speechModel()) {
            rack.insert(QStringLiteral("gate_on"), m->gateEnabled());
            rack.insert(QStringLiteral("agc_on"), m->agcEnabled());
            rack.insert(QStringLiteral("deesser_on"), m->deessEnabled());
        }
        if (EqModel *m = host->txEqModel()) rack.insert(QStringLiteral("eq_on"), !m->bypass());
        if (CombinatorModel *m = host->combinatorModel())
            rack.insert(QStringLiteral("combinator_on"), !m->bypass());
        if (PlateModel *m = host->plateModel()) rack.insert(QStringLiteral("plate_on"), !m->bypass());
    }
    o.insert(QStringLiteral("rack"), rack);
    o.insert(QStringLiteral("transmitting"), eng::transmitting(s));
    return o;
}

// The stored profile name wants names: the exact name, else the one name
// that matches when case is ignored; empty when none does.
QString matchProfile(const QStringList &names, const QString &want)
{
    if (names.contains(want)) return want;
    QString found;
    for (const QString &n : names) {
        if (n.compare(want, Qt::CaseInsensitive) != 0) continue;
        if (!found.isEmpty()) return {};
        found = n;
    }
    return found;
}

// What TUNE keys at in a tune drive mode, as main.cpp's TUN drive-mode
// orchestrator sets it.
int tuneDriveFor(int mode, int sliderPct, int tunePct, int fixedPct)
{
    if (mode == Prefs::TuneDriveFixed) return fixedPct;
    if (mode == Prefs::TuneDriveTune) return tunePct;
    return sliderPct;
}

// Loading profile p with the rest of this set_transmit call: refuses when
// it would raise what TUNE keys at above MCP's drive cap (and above where
// it is now: the operator's own level stays theirs), or turn the TX
// timeout off or lengthen it.  A profile applies no drive level of its own
// (those are per band), only the tune drive mode and the fixed tune level.
ToolResult profileLimits(const EngineServices &s, const QJsonObject &a, const QString &name,
                         const lyra::profile::Profile &p)
{
    HL2Stream *st = s.stream;
    Prefs *pr = s.prefs;
    if (!s.server) return unavailable(QStringLiteral("MCP's drive cap"));
    const int cap = s.server->txMaxDrivePct();
    const int slider = int(std::lround(st->txDriveLevel() * 100.0 / 255.0));
    const int before = tuneDriveFor(pr->tuneDriveMode(), slider, pr->tuneDrivePct(), pr->fixedTuneDrivePct());
    const int mode = p.tuneDriveMode;
    const int sliderAfter = has(a, "drive_percent") ? intArg(a, "drive_percent") : slider;
    int tuneAfter = pr->tuneDrivePct();
    int fixedAfter = p.fixedTuneDrivePct;
    if (has(a, "tune_drive_percent")) {
        // Applied after the load, into the profile's mode (see setTransmit).
        if (mode == Prefs::TuneDriveFixed) fixedAfter = intArg(a, "tune_drive_percent");
        else tuneAfter = intArg(a, "tune_drive_percent");
    }
    const int after = tuneDriveFor(mode, sliderAfter, tuneAfter, fixedAfter);
    if (after > cap && after > before) {
        QJsonObject extra;
        extra.insert(QStringLiteral("cap_percent"), cap);
        extra.insert(QStringLiteral("tune_drive_percent"), after);
        return ToolResult::error(QStringLiteral("drive_above_cap"),
                                 QStringLiteral("Profile %1 would have TUNE key at %2%, above MCP's drive cap of %3%")
                                     .arg(name, QString::number(after), QString::number(cap)),
                                 extra);
    }
    if (!st->txTimeoutBypass()) {
        if (p.txTimeoutBypass)
            return ToolResult::error(QStringLiteral("operator_only"),
                                     QStringLiteral("Profile %1 turns the TX timeout off; protections are turned "
                                                    "off by the operator only")
                                         .arg(name));
        if (p.txTimeoutSec > st->txTimeoutSec())
            return ToolResult::error(QStringLiteral("operator_only"),
                                     QStringLiteral("Profile %1 lengthens the TX timeout from %2 s to %3 s; "
                                                    "protections are loosened by the operator only")
                                         .arg(name, QString::number(st->txTimeoutSec()),
                                              QString::number(p.txTimeoutSec)));
    }
    return ToolResult::ok({});
}

ToolResult setTransmit(const EngineServices &s, const QJsonObject &a)
{
    HL2Stream *st = s.stream;
    WdspEngine *we = s.engine;
    Prefs *pr = s.prefs;
    if (!st || !we || !pr) return unavailable(QStringLiteral("The transmitter"));

    static const char *const kSettings[] = {
        "drive_percent", "tune_drive_percent", "mic_gain_db", "monitor_on", "monitor_volume_percent",
        "tx_filter_low_hz", "tx_filter_high_hz", "profile", "swr_protect_on", "att_on_tx_on",
        "eq_on", "gate_on", "agc_on", "deesser_on", "combinator_on", "plate_on"};
    const bool save = boolArg(a, "save_profile");
    bool any = save;
    for (const char *k : kSettings) any = any || has(a, k);
    if (has(a, "discard_changes") && !has(a, "profile"))
        return badArguments(QStringLiteral("discard_changes goes with profile"));
    if (!any)
        return nothingToDo(QStringLiteral(
            "drive_percent, tune_drive_percent, mic_gain_db, monitor_on, monitor_volume_percent, "
            "tx_filter_low_hz, tx_filter_high_hz, profile, save_profile, swr_protect_on, "
            "att_on_tx_on, eq_on, gate_on, agc_on, deesser_on, combinator_on or plate_on"));

    // The protections can be raised here, never lowered.
    if ((has(a, "swr_protect_on") && !boolArg(a, "swr_protect_on"))
        || (has(a, "att_on_tx_on") && !boolArg(a, "att_on_tx_on")))
        return ToolResult::error(QStringLiteral("operator_only"),
                                 QStringLiteral("Protections are turned off by the operator only"));

    // The TX filter sets where the signal's edges sit, which the band check
    // reads: it does not move while anything transmits.
    if ((has(a, "tx_filter_low_hz") || has(a, "tx_filter_high_hz")) && eng::transmitting(s))
        return eng::refuseWhileTransmitting(QStringLiteral("A TX filter change"));

    // MCP's drive cap holds for every drive these tools set, not only for
    // what they key at.
    if (has(a, "drive_percent") || has(a, "tune_drive_percent")) {
        if (!s.server) return unavailable(QStringLiteral("MCP's drive cap"));
        const int cap = s.server->txMaxDrivePct();
        for (const char *k : {"drive_percent", "tune_drive_percent"}) {
            if (!has(a, k) || intArg(a, k) <= cap) continue;
            QJsonObject extra;
            extra.insert(QStringLiteral("cap_percent"), cap);
            return ToolResult::error(QStringLiteral("drive_above_cap"),
                                     QStringLiteral("%1 %2 is above MCP's drive cap of %3%")
                                         .arg(QLatin1String(k))
                                         .arg(intArg(a, k))
                                         .arg(cap),
                                     extra);
        }
    }

    ProfileManager *pm = s.profiles;
    QString profileName;
    if (has(a, "profile")) {
        if (!pm) return unavailable(QStringLiteral("TX profiles"));
        // ProfileManager refuses a load while keyed too; this says why.
        if (eng::transmitting(s)) return eng::refuseWhileTransmitting(QStringLiteral("Loading a profile"));
        const QString want = a.value(QStringLiteral("profile")).toString().trimmed();
        const QStringList names = pm->names();
        profileName = matchProfile(names, want);
        if (profileName.isEmpty()) {
            QJsonObject extra;
            extra.insert(QStringLiteral("choices"), QJsonArray::fromStringList(names));
            return ToolResult::error(QStringLiteral("unknown_profile"),
                                     QStringLiteral("There is no TX profile named %1").arg(want), extra);
        }
        // A profile carries the TUN drive mode and fixed level and the TX
        // timeout: MCP's drive cap and the operator-only protections hold
        // for what loading it would set too.
        if (ToolResult r = profileLimits(s, a, profileName, pm->storedProfile(profileName)); r.isError) return r;
        if (pm->isModified() && !boolArg(a, "discard_changes")) {
            const QString active = pm->activeName();
            QJsonObject extra;
            extra.insert(QStringLiteral("active_profile"), textOrNull(active));
            const QString why =
                active.isEmpty()
                    ? QStringLiteral("The live settings have unsaved changes that loading would lose; send "
                                     "discard_changes true to load anyway")
                    : QStringLiteral("The live settings have changes not saved to profile %1 that loading would "
                                     "lose; save them first (save_profile true) or send discard_changes true")
                          .arg(active);
            return ToolResult::error(QStringLiteral("profile_modified"), why, extra);
        }
    }
    if (save) {
        if (!pm) return unavailable(QStringLiteral("TX profiles"));
        if (profileName.isEmpty() && pm->activeName().isEmpty())
            return ToolResult::error(QStringLiteral("no_active_profile"),
                                     QStringLiteral("No TX profile is active, so there is none to save into; "
                                                    "a new one is saved under a name in Settings"));
    }

    EngineHost *host = s.host;
    SpeechModel *speech = host ? host->speechModel() : nullptr;
    EqModel *txEq = host ? host->txEqModel() : nullptr;
    CombinatorModel *combinator = host ? host->combinatorModel() : nullptr;
    PlateModel *plate = host ? host->plateModel() : nullptr;
    if ((has(a, "gate_on") || has(a, "agc_on") || has(a, "deesser_on")) && !speech)
        return unavailable(QStringLiteral("The speech processor"));
    if (has(a, "eq_on") && !txEq) return unavailable(QStringLiteral("The TX EQ"));
    if (has(a, "combinator_on") && !combinator) return unavailable(QStringLiteral("The combinator"));
    if (has(a, "plate_on") && !plate) return unavailable(QStringLiteral("The plate"));

    // The profile first, so what else this call sets lands on top of it.
    // load(), not loadByUser(): only the operator's own pick starts the
    // profile's companion program.
    if (!profileName.isEmpty() && !pm->load(profileName))
        return ToolResult::error(QStringLiteral("profile_not_loaded"),
                                 QStringLiteral("Profile %1 did not load").arg(profileName));

    QJsonArray notes;
    if (has(a, "drive_percent")) {
        const int raw = int(std::lround(intArg(a, "drive_percent") * 255.0 / 100.0));
        st->setTxDriveLevel(raw);   // held at the radio's Max TX drive
        if (st->txDriveLevel() < raw)
            notes.append(QStringLiteral("The radio's Max TX drive of %1% held the drive below what was asked")
                             .arg(st->maxDrivePct()));
    }
    if (has(a, "tune_drive_percent")) {
        const int pct = intArg(a, "tune_drive_percent");
        if (pr->tuneDriveMode() == Prefs::TuneDriveFixed)
            pr->setFixedTuneDrivePct(pct);
        else
            pr->setTuneDrivePct(pct);
        if (pr->tuneDriveMode() == Prefs::TuneDriveSlider)
            notes.append(QStringLiteral("The tune drive mode is drive_slider, so TUNE keys at drive_percent; "
                                        "tune_drive_percent counts in the tune_slider mode"));
    }
    if (has(a, "mic_gain_db")) st->setMicGainDb(numArg(a, "mic_gain_db"));
    if (has(a, "monitor_volume_percent")) we->setMonVolume(intArg(a, "monitor_volume_percent") / 100.0);
    if (has(a, "monitor_on")) we->setMonEnabled(boolArg(a, "monitor_on"));
    // The low cut is at most 500 Hz and the high edge at least 1000, so the
    // TX bandpass stays valid after each step.
    if (has(a, "tx_filter_low_hz")) pr->setTxFilterLow(intArg(a, "tx_filter_low_hz"));
    if (has(a, "tx_filter_high_hz")) pr->setTxBandwidth(intArg(a, "tx_filter_high_hz"));
    if (has(a, "tx_filter_low_hz") || has(a, "tx_filter_high_hz")) {
        if (pr->bwLocked())
            notes.append(QStringLiteral("The bandwidth lock is on, so the receive filter followed"));
        if (pr->mode() == QLatin1String("FM"))
            notes.append(QStringLiteral("In FM the transmitted width follows the deviation, not the TX filter"));
    }
    if (has(a, "swr_protect_on")) st->setSwrProtectEnabled(true);
    if (has(a, "att_on_tx_on")) st->setAttOnTxEnabled(true);
    if (has(a, "gate_on")) speech->setGateEnabled(boolArg(a, "gate_on"));
    if (has(a, "agc_on")) speech->setAgcEnabled(boolArg(a, "agc_on"));
    if (has(a, "deesser_on")) speech->setDeessEnabled(boolArg(a, "deesser_on"));
    if (has(a, "eq_on")) txEq->setBypass(!boolArg(a, "eq_on"));
    if (has(a, "combinator_on")) combinator->setBypass(!boolArg(a, "combinator_on"));
    if (has(a, "plate_on")) plate->setBypass(!boolArg(a, "plate_on"));
    // Last, so the profile keeps everything this call set.
    if (save) pm->saveActive();

    QJsonObject o = transmitSettings(s);
    if (!profileName.isEmpty()) o.insert(QStringLiteral("loaded_profile"), profileName);
    if (save) o.insert(QStringLiteral("saved_profile"), pm->activeName());
    if (!notes.isEmpty()) o.insert(QStringLiteral("notes"), notes);
    return ToolResult::ok(o);
}

// ---------------------------------------------------------------------------
// Registration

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

void addDspTools(ToolRegistry &reg, const EngineServices &s)
{
    reg.add(control(
        QStringLiteral("set_audio"), QStringLiteral("Set Audio"),
        QStringLiteral(
            "Sets a receiver's volume and mute, and the audio settings both receivers share (AF gain, "
            "pan, squelch and binaural), as the console's audio controls do. With RX2 on, RX1 plays on "
            "the left and RX2 on the right, pan sets the balance between them, and binaural waits "
            "until RX2 is off. Answers the receiver's state with the shared settings under audio. "
            "Refuses a shared setting sent with receiver 2, and RX2 while it is off."),
        schema::object(
            {{QStringLiteral("receiver"), schema::receiver()},
             {QStringLiteral("volume_percent"),
              schema::integer(QStringLiteral("The receiver's volume, 0 to 100, as its volume control sets it"), 0,
                              100)},
             {QStringLiteral("muted"), schema::boolean(QStringLiteral("Mutes or unmutes the receiver"))},
             {QStringLiteral("af_gain_db"),
              schema::number(QStringLiteral("AF gain for both receivers, 0 to 40 dB"), 0, kMaxAfGainDb)},
             {QStringLiteral("pan_percent"),
              schema::integer(QStringLiteral("Pan for both receivers, -100 (left) to 100 (right); within 6 of 0 "
                                             "is centre"),
                              -100, 100)},
             {QStringLiteral("squelch_on"),
              schema::boolean(QStringLiteral("Squelch on or off, for both receivers"))},
             {QStringLiteral("squelch_level"),
              schema::integer(QStringLiteral("The squelch threshold for both receivers, 0 to 100"), 0, 100)},
             {QStringLiteral("binaural"),
              schema::boolean(QStringLiteral("Binaural pseudo-stereo on one receiver's audio; it waits while "
                                             "RX2 is on"))}}),
        true, [s](const QJsonObject &a) { return setAudio(s, a); }));

    reg.add(control(
        QStringLiteral("set_dsp"), QStringLiteral("Set DSP"),
        QStringLiteral(
            "Sets the receive DSP, as the console's DSP buttons and levels do: AGC and its threshold, the "
            "noise blanker, the spectral blanker (SNB), noise reduction with its method and level, the "
            "auto notch (ANF) and the CW peak filter (APF). It is one set of settings for both receivers, "
            "so receiver 2 is refused. Answers the DSP state as get_state's dsp section shows it, with "
            "nr_method and the levels in percent. Refuses the neural method or its level when neural "
            "noise reduction is not available."),
        schema::object(
            {{QStringLiteral("receiver"),
              schema::integer(QStringLiteral("1, or leave it out: these settings are shared by both receivers, "
                                             "so 2 is refused"),
                              1, 2)},
             {QStringLiteral("agc"), schema::string(QStringLiteral("The AGC speed"), agcNames())},
             {QStringLiteral("agc_threshold_db"),
              schema::number(QStringLiteral("The AGC threshold in WDSP dBFS, -160 to 2 (lower lets weak signals "
                                            "come up more); setting it turns agc_auto off"),
                             kMinAgcThreshDb, kMaxAgcThreshDb)},
             {QStringLiteral("agc_auto"),
              schema::boolean(QStringLiteral("Auto AGC-T: the threshold follows the noise floor"))},
             {QStringLiteral("noise_blanker"),
              schema::boolean(QStringLiteral("The noise blanker (NB) on or off"))},
             {QStringLiteral("noise_blanker_level"),
              schema::integer(QStringLiteral("The noise blanker's strength, 0 to 100"), 0, 100)},
             {QStringLiteral("passband_blanker"),
              schema::boolean(QStringLiteral("The spectral noise blanker (SNB) on or off"))},
             {QStringLiteral("noise_reduction"),
              schema::boolean(QStringLiteral("Noise reduction on or off, with its current method unless "
                                             "noise_reduction_method picks one"))},
             {QStringLiteral("noise_reduction_method"),
              schema::string(QStringLiteral("wiener_spp, wiener, mmse_lsa (the default) and trained are the "
                                            "classic NR's methods; neural is the neural NR (NNR), chosen by "
                                            "turning it on"),
                             nrMethods())},
             {QStringLiteral("noise_reduction_level"),
              schema::integer(QStringLiteral("How much the neural NR removes, 0 (least) to 100 (most)"), 0, 100)},
             {QStringLiteral("auto_notch"),
              schema::boolean(QStringLiteral("The automatic notch filter (ANF) on or off"))},
             {QStringLiteral("auto_notch_level"),
              schema::integer(QStringLiteral("The auto notch's strength, 0 to 100"), 0, 100)},
             {QStringLiteral("apf"),
              schema::boolean(QStringLiteral("The CW audio peak filter (APF) on or off; it acts in CWL and CWU "
                                             "only"))},
             {QStringLiteral("apf_gain_db"),
              schema::number(QStringLiteral("The APF's peak gain, 0 to 24 dB"), 0, kMaxApfGainDb)}}),
        true, [s](const QJsonObject &a) { return setDsp(s, a); }));

    reg.add(control(
        QStringLiteral("set_notches"), QStringLiteral("Set Notches"),
        QStringLiteral(
            "Edits RX1's manual notches, as the console's panadapter notches and NF button do (notches act "
            "on RX1 only): in this order it clears them, removes one by index or by a frequency it covers, "
            "adds one centred on add_hz, then turns the notch filter on or off. A notch keeps its offset "
            "from RX1's panadapter centre, so it moves when that centre moves, and adding one turns the "
            "filter on. Answers notches_on and the notches with index (from 1), hz, offset_hz, width_hz "
            "and active; with no arguments it only answers. Refuses an index or frequency that matches no "
            "notch, a notch outside RX1's panadapter, and more than 64 notches."),
        schema::object(
            {{QStringLiteral("clear"), schema::boolean(QStringLiteral("true removes every notch first"))},
             {QStringLiteral("remove_index"),
              schema::integer(QStringLiteral("Removes the notch with this index, from 1 as the answer lists "
                                             "them"),
                              1, kMaxNotches)},
             {QStringLiteral("remove_hz"),
              schema::integer(QStringLiteral("Removes the notch whose width covers this frequency, in Hz"), 1,
                              kMaxHz)},
             {QStringLiteral("add_hz"),
              schema::integer(QStringLiteral("Adds a notch centred on this frequency, in Hz"), 1, kMaxHz)},
             {QStringLiteral("width_hz"),
              schema::integer(QStringLiteral("The added notch's width in Hz; 100 if left out"), kMinNotchWidthHz,
                              kMaxNotchWidthHz)},
             {QStringLiteral("on"),
              schema::boolean(QStringLiteral("The notch filter (NF) on or off, applied last"))}}),
        false, [s](const QJsonObject &a) { return setNotches(s, a); }));

    reg.add(control(
        QStringLiteral("set_eq"), QStringLiteral("Set RX EQ"),
        QStringLiteral(
            "Sets the receive EQ, as the console's RX EQ panel does: on or bypassed, its overall gain "
            "(preamp_db, the panel's Makeup) and the gain of each band. It is one curve for both "
            "receivers, and the engine bypasses it while RX1's mode is DIGU or DIGL. Answers on, "
            "preamp_db and every band with its type, frequency and gain (null for a band without one); "
            "with no arguments it only answers. Refuses a gain for a band whose type has none, and "
            "gains_db unless it has one value per band."),
        schema::object(
            {{QStringLiteral("on"), schema::boolean(QStringLiteral("The RX EQ on, or false to bypass it"))},
             {QStringLiteral("preamp_db"),
              schema::number(QStringLiteral("The overall gain after the bands (the panel's Makeup), -24 to "
                                            "24 dB"),
                             -kMaxEqTrimDb, kMaxEqTrimDb)},
             {QStringLiteral("gains_db"),
              schema::array(QStringLiteral("Every band's gain in dB, band 1 first, one value per band; 0 for a "
                                           "band without gain"),
                            schema::number(QStringLiteral("A band's gain, -15 to 15 dB"), -kMaxEqBandDb,
                                           kMaxEqBandDb),
                            kEqBands)},
             {QStringLiteral("band"),
              schema::integer(QStringLiteral("One band to set, from 1 (lowest), with band_gain_db"), 1,
                              kEqBands)},
             {QStringLiteral("band_gain_db"),
              schema::number(QStringLiteral("That band's gain, -15 to 15 dB"), -kMaxEqBandDb, kMaxEqBandDb)}}),
        true, [s](const QJsonObject &a) { return setEq(s, a); }));

    reg.add(control(
        QStringLiteral("set_recording"), QStringLiteral("Set Recording"),
        QStringLiteral(
            "Starts or stops the session recorder, as the console's record button does: it records "
            "receive audio (and transmit audio too when Settings > Recording says so) into a new session "
            "folder, and stops by itself at the length limit set there. Answers recording, elapsed_s, the "
            "session folder and the recordings folder. Starting is refused while the radio is not "
            "receiving, and when the recorder cannot start (storage limit reached, folder not writable)."),
        schema::object(
            {{QStringLiteral("on"), schema::boolean(QStringLiteral("true starts recording, false stops"))},
             {QStringLiteral("kind"),
              schema::string(QStringLiteral("What to record: audio, the only kind"), {QStringLiteral("audio")})}},
            {QStringLiteral("on")}),
        false, [s](const QJsonObject &a) { return setRecording(s, a); }));

    reg.add(control(
        QStringLiteral("set_transmit"), QStringLiteral("Set Transmit"),
        QStringLiteral(
            "Changes transmit settings without keying, as the console's transmit controls do: drive, tune "
            "drive, mic gain, the monitor, the TX filter, the TX rack stages, and loading or saving the TX "
            "profile (a profile loads first and save_profile runs last). SWR protection and ATT on TX can "
            "be turned on here, never off. Answers the resulting transmit settings. Refuses drive or tune "
            "drive above MCP's drive cap, loading a profile while transmitting, over unsaved changes "
            "(unless discard_changes is true), or when it would raise what TUNE keys at above the cap or "
            "turn off or lengthen the TX timeout, and a call that sets nothing."),
        schema::object(
            {{QStringLiteral("drive_percent"),
              schema::integer(QStringLiteral("TX drive, 0 to 100 % of full power, as the Drive control sets it; "
                                             "at most MCP's drive cap"),
                              0, 100)},
             {QStringLiteral("tune_drive_percent"),
              schema::integer(QStringLiteral("The drive TUNE keys at, 0 to 100 %: the Tune power control, or the "
                                             "fixed tune drive when Settings fix it; at most MCP's drive cap"),
                              0, 100)},
             {QStringLiteral("mic_gain_db"),
              schema::number(QStringLiteral("Mic gain, -90 to 40 dB"), kMinMicGainDb, kMaxMicGainDb)},
             {QStringLiteral("monitor_on"),
              schema::boolean(QStringLiteral("The TX monitor (MON), to hear your own transmit audio"))},
             {QStringLiteral("monitor_volume_percent"),
              schema::integer(QStringLiteral("The monitor's volume, 0 to 100"), 0, 100)},
             {QStringLiteral("tx_filter_low_hz"),
              schema::integer(QStringLiteral("The TX filter's low cut, 0 to 500 Hz"), 0, kMaxTxLowCutHz)},
             {QStringLiteral("tx_filter_high_hz"),
              schema::integer(QStringLiteral("The TX filter's high edge (TX BW) for the current mode, in Hz; the "
                                             "console offers 2100, 2400, 2700 and 3000"),
                              kMinTxHighHz, kMaxTxHighHz)},
             {QStringLiteral("profile"),
              schema::string(QStringLiteral("Loads this TX profile first, as picking it in the console does, "
                                            "except that it never starts the profile's companion app"),
                             {}, 64)},
             {QStringLiteral("discard_changes"),
              schema::boolean(QStringLiteral("With profile: load it even though the live settings have unsaved "
                                             "changes"))},
             {QStringLiteral("save_profile"),
              schema::boolean(QStringLiteral("true saves the live settings into the active profile, last"))},
             {QStringLiteral("swr_protect_on"),
              schema::boolean(QStringLiteral("Only true: turns SWR protection on"))},
             {QStringLiteral("att_on_tx_on"),
              schema::boolean(QStringLiteral("Only true: turns the attenuator on TX on"))},
             {QStringLiteral("eq_on"), schema::boolean(QStringLiteral("The TX EQ rack stage on, or bypassed"))},
             {QStringLiteral("gate_on"),
              schema::boolean(QStringLiteral("The speech processor's noise gate on or off"))},
             {QStringLiteral("agc_on"), schema::boolean(QStringLiteral("The speech processor's AGC on or off"))},
             {QStringLiteral("deesser_on"),
              schema::boolean(QStringLiteral("The speech processor's de-esser on or off"))},
             {QStringLiteral("combinator_on"),
              schema::boolean(
                  QStringLiteral("The combinator (multiband compressor) rack stage on, or bypassed"))},
             {QStringLiteral("plate_on"),
              schema::boolean(QStringLiteral("The plate reverb rack stage on, or bypassed"))}}),
        true, [s](const QJsonObject &a) { return setTransmit(s, a); }));
}

}  // namespace lyra::mcp
