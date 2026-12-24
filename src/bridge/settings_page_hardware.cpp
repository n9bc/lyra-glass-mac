// Lyra — native Settings entries for the Hardware page (SettingsDialog::
// buildHardwareTab): the radio list (saved rigs, the remembered radio and
// whatever answered a Discover), opening and closing a radio, the operator's
// location, the band plan's segment colours, the transmit safety timeout and
// the receive-around-transmit knobs.  Same objects and calls as the classic tab.
//
// Nothing here keys the radio.  Opening a radio starts receive only; the PA
// enable lives on the console's TX deck and is only read here.  Switching to
// another rig's radio records it as the active rig for the next launch: the
// page never restarts Lyra, and refuses while transmitting.
//
// Left out on the Mac: the USB tuning knob and the Performance group
// (Windows raw input, process priority and network throttling), the startup
// programs (Windows .exe slots; the Apps page's auto-start covers it), the
// Protocol 2 hardware profile and bench TX arm (deferred until a Protocol 2
// radio is used on the Mac; a P2 radio still opens with its saved profile),
// and the classic "Restart now" on a rig switch.

#include "bridge/settings_pages_internal.h"

#include "engine/ConnectionController.h"
#include "hardware/HardwareCatalog.h"
#include "hl2_discovery.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "rig/RigRegistry.h"
#include "wdsp_engine.h"
#include "wire/P2RxBridge.h"

#include "net/Ipv4.h"
#include <QPointer>
#include <QSettings>
#include <QStandardPaths>
#include <QVariantList>
#include <QVariantMap>

#include <algorithm>
#include <cctype>
#include <cmath>

namespace lyra::bridge::settings_pages {

namespace {

using lyra::ipc::HL2Discovery;
using lyra::ipc::HL2Stream;
namespace registry = lyra::rig::registry;

// One radio row, as the classic list keeps it on each item.
struct Radio {
    QString ip, mac, board;
    int codeVersion = 0, betaVersion = 0, numRxs = 0, protocol = 1;
    bool busy = false;
};

// What answered a Discover or an Add-by-IP probe this session.  The classic
// dialog keeps the same rows on its list widget; the native page has no
// widget, so they live here.
struct DiscoveryCache {
    QList<Radio> found;
    QPointer<HL2Discovery> watched;
    bool scanning = false;
    int lastCount = -1;
};

DiscoveryCache &cache()
{
    static DiscoveryCache c;
    return c;
}

bool sameRadio(const Radio &a, const QString &ip, const QString &mac)
{
    if (!a.mac.isEmpty() && !mac.isEmpty()) return a.mac.compare(mac, Qt::CaseInsensitive) == 0;
    return a.ip == ip;
}

// Add or update a row the way the classic addRadio does: matched by MAC (by
// IP while either side has none), keeping a Brick label that discovery would
// call "Hermes", and never letting an unprobed record wipe known firmware.
void merge(QList<Radio> &rows, Radio r)
{
    for (Radio &old : rows) {
        if (!sameRadio(old, r.ip, r.mac)) continue;
        if (old.board.contains(QStringLiteral("Brick"), Qt::CaseInsensitive)
            && r.board.compare(QStringLiteral("Hermes"), Qt::CaseInsensitive) == 0)
            r.board = old.board;
        if (r.codeVersion == 0 && r.numRxs == 0 && (old.codeVersion != 0 || old.numRxs != 0)) {
            r.codeVersion = old.codeVersion;
            r.betaVersion = old.betaVersion;
            r.numRxs = old.numRxs;
        }
        if (r.mac.isEmpty()) r.mac = old.mac;
        old = r;
        return;
    }
    rows.append(r);
}

// Saved rigs first (so known radios show without a sweep), then the radio
// auto-connect remembers, then this session's discoveries.
QList<Radio> radios(const Services &s)
{
    QList<Radio> rows;
    for (const auto &rp : registry::rigs()) {
        if (rp.lastIp.isEmpty()) continue;
        const auto *model = lyra::hardware::modelByKey(rp.hardwareModelKey);
        Radio r;
        r.ip = rp.lastIp;
        r.mac = rp.mac;
        r.board = model ? QString::fromLatin1(model->displayName)
                        : (rp.label.isEmpty() ? QStringLiteral("saved radio") : rp.label);
        r.codeVersion = rp.codeVersion;
        r.betaVersion = rp.betaVersion;
        r.numRxs = rp.numRxs;
        r.protocol = lyra::rig::capabilitiesFor(rp.family).protocol;
        merge(rows, r);
    }
    if (s.discovery) {
        const QVariantMap m = s.discovery->savedRadio();
        if (!m.value(QStringLiteral("ip")).toString().isEmpty()) {
            Radio r;
            r.ip = m.value(QStringLiteral("ip")).toString();
            r.mac = m.value(QStringLiteral("mac")).toString();
            r.board = m.value(QStringLiteral("boardName")).toString();
            r.codeVersion = m.value(QStringLiteral("codeVersion")).toInt();
            r.betaVersion = m.value(QStringLiteral("betaVersion")).toInt();
            r.busy = m.value(QStringLiteral("busy")).toBool();
            r.numRxs = m.value(QStringLiteral("numRxs")).toInt();
            r.protocol = m.value(QStringLiteral("protocol"), 1).toInt();
            merge(rows, r);
        }
    }
    for (const Radio &r : cache().found) merge(rows, r);
    return rows;
}

// The address of the live (or pending Protocol 2) session, or "".
QString connectedIp(const Services &s)
{
    if (s.stream && s.stream->isRunning()) return s.stream->targetIp();
    if (s.p2 && s.p2->isOpen()) return s.p2->targetIp();
    return {};
}

bool anyOpen(const Services &s)
{
    return (s.stream && s.stream->isRunning()) || (s.p2 && s.p2->isOpen());
}

QString firmwareText(const Radio &r)
{
    if (r.codeVersion == 0 && r.numRxs == 0) return QStringLiteral("not probed");
    if (r.protocol == 2)
        return QStringLiteral("P2, fw %1, %2 DDC")
            .arg(HL2Discovery::formatFirmware(2, r.codeVersion, r.betaVersion))
            .arg(r.numRxs);
    return QStringLiteral("gw v%1.%2, %3 rx").arg(r.codeVersion).arg(r.betaVersion).arg(r.numRxs);
}

QVariantMap result(const char *code, QVariantMap extra = {})
{
    extra.insert(QStringLiteral("result"), QString::fromLatin1(code));
    return extra;
}

// The classic Open: stamp the rig identity, offer a rig switch when the radio
// has its own profile, then open it on its own protocol.  Receive only.
QVariant openRadio(const Services &s, const QString &ip)
{
    if (!s.stream || !s.connection) return {};
    if (anyOpen(s)) return result("busy");
    const QList<Radio> rows = radios(s);
    const auto it = std::find_if(rows.begin(), rows.end(), [&ip](const Radio &r) { return r.ip == ip; });
    if (it == rows.end()) return result("unknown");
    const Radio r = *it;

    registry::ensureRig(r.mac, registry::familyForDiscovery(r.protocol, r.board), QString(), r.ip);
    const QString rigId = registry::rigIdForMac(r.mac);
    if (auto p = registry::rig(rigId); p.isValid()) {
        p.codeVersion = r.codeVersion;
        p.betaVersion = r.betaVersion;
        p.numRxs = r.numRxs;
        p.lastIp = r.ip;
        registry::upsertRig(p);
    }
    if (!rigId.isEmpty() && rigId != registry::activeRigId()) {
        const auto p = registry::rig(rigId);
        return result("otherRig", {{QStringLiteral("rigId"), rigId},
                                   {QStringLiteral("label"), p.label.isEmpty() ? rigId : p.label}});
    }
    if (r.protocol == 2) {
        if (!s.p2) return result("noP2");
        s.p2->open(r.ip, r.mac, r.board);
        if (s.discovery) {
            s.discovery->rememberRadio(r.ip, r.mac, r.board, r.codeVersion, r.betaVersion, r.busy, r.numRxs,
                                       r.protocol);
            s.discovery->probe(r.ip);
        }
        return result("opening");
    }
    // A classic ANAN / Hermes over Protocol 1 would be driven with the HL2
    // wire layout, so the classic tab refuses it too.
    if (registry::familyForBoardName(r.board) != lyra::rig::RadioFamily::Hl2) return result("p1Anan");
    if (s.discovery)
        s.discovery->rememberRadio(r.ip, r.mac, r.board, r.codeVersion, r.betaVersion, r.busy, r.numRxs,
                                   r.protocol);
    // Through the connection controller, like every other connect: it arms
    // the "no radio answered" watchdog and refuses a second attempt in flight.
    s.connection->beginConnect(r.ip);
    return result("opening");
}

// Records `rigId` as the rig Lyra loads at its next launch.  Fails closed:
// refuses when the transmit state can't be read, as MainWindow::switchRig does.
QVariant switchRig(const Services &s, const QString &rigId)
{
    if (rigId.isEmpty() || !registry::exists(rigId)) return result("unknown");
    if (rigId == registry::activeRigId()) return result("ok");
    if (s.stream) {
        const QVariant tx = s.stream->property("txDisplayActive");
        if (!tx.isValid()) return result("unknownTx");
        if (tx.toBool()) return result("transmitting");
    }
    registry::setActiveRigId(rigId);
    return result("ok");
}

QVariant removeRadio(const Services &s, const QString &ip, const QString &mac)
{
    const QString rigId = registry::rigIdForMac(mac);
    // Removing the active rig would orphan the config it is running on.
    if (!rigId.isEmpty() && rigId == registry::activeRigId()) return result("activeRig");
    if (s.discovery) s.discovery->forgetRadio(ip);
    if (!rigId.isEmpty()) {
        registry::removeRig(rigId);
        QSettings q;
        if (q.value(QStringLiteral("radio/startupMac")).toString().compare(mac, Qt::CaseInsensitive) == 0)
            q.remove(QStringLiteral("radio/startupMac"));
    }
    auto &found = cache().found;
    found.erase(std::remove_if(found.begin(), found.end(),
                               [&](const Radio &r) { return sameRadio(r, ip, mac); }),
                found.end());
    return result("ok");
}

QVariant addByIp(const Services &s, const QString &text)
{
    const QString ip = text.trimmed();
    if (ip.isEmpty() || !lyra::net::parseIpv4(ip.toStdString()))
        return result("badIp");
    // Protocol unknown until the probe answers (it asks both); a reply
    // replaces this placeholder in place.
    Radio r;
    r.ip = ip;
    r.board = QStringLiteral("manual");
    merge(cache().found, r);
    if (s.discovery) s.discovery->probe(ip);
    return result("ok");
}

void registerRadio(Table &t)
{
    t.actions["hw.status"] = [](const Services &s, const QVariant &) -> QVariant {
        QString state = QStringLiteral("off");
        if (s.stream && s.stream->isRunning()) state = QStringLiteral("p1");
        else if (s.p2 && s.p2->isRunning()) state = QStringLiteral("p2");
        else if (s.p2 && s.p2->isOpen()) state = QStringLiteral("opening");
        return QVariantMap{{QStringLiteral("state"), state},
                           {QStringLiteral("ip"), connectedIp(s)},
                           {QStringLiteral("scanning"), cache().scanning},
                           {QStringLiteral("lastCount"), cache().lastCount},
                           {QStringLiteral("canDiscover"), s.discovery != nullptr}};
    };
    t.actions["hw.radios"] = [](const Services &s, const QVariant &) -> QVariant {
        const QString live = connectedIp(s);
        const QString active = registry::activeRigId();
        QVariantList out;
        for (const Radio &r : radios(s)) {
            const QString rigId = registry::rigIdForMac(r.mac);
            out.append(QVariantMap{
                {QStringLiteral("ip"), r.ip},
                {QStringLiteral("mac"), r.mac},
                {QStringLiteral("board"), r.board},
                {QStringLiteral("firmware"), firmwareText(r)},
                {QStringLiteral("protocol"), r.protocol},
                {QStringLiteral("busy"), r.busy},
                {QStringLiteral("connected"), !live.isEmpty() && r.ip == live},
                {QStringLiteral("activeRig"), !rigId.isEmpty() && rigId == active}});
        }
        return out;
    };
    t.actions["hw.discover"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.discovery) return {};
        watchDiscovery(s.discovery);
        cache().scanning = true;
        s.discovery->scan(1.5, 2);
        return true;
    };
    t.actions["hw.addByIp"] = [](const Services &s, const QVariant &arg) -> QVariant {
        if (s.discovery) watchDiscovery(s.discovery);
        return addByIp(s, arg.toString());
    };
    t.actions["hw.open"] = [](const Services &s, const QVariant &arg) -> QVariant {
        return openRadio(s, arg.toString());
    };
    t.actions["hw.close"] = [](const Services &s, const QVariant &) -> QVariant {
        if (s.stream && s.stream->isRunning()) s.stream->close();
        if (s.p2 && s.p2->isOpen()) s.p2->close();
        return true;
    };
    t.actions["hw.remove"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QVariantMap a = arg.toMap();
        return removeRadio(s, a.value(QStringLiteral("ip")).toString(), a.value(QStringLiteral("mac")).toString());
    };
    t.actions["hw.switchRig"] = [](const Services &s, const QVariant &arg) -> QVariant {
        return switchRig(s, arg.toString());
    };
}

void registerStation(Table &t)
{
    // Manual lat/lon, the fallback when the grid square is blank or invalid.
    // NaN (unset) reads as "".
    auto coordinate = [](bool lat) {
        return [lat](const Services &s) -> QVariant {
            if (!s.prefs) return {};
            const double v = lat ? s.prefs->manualLat() : s.prefs->manualLon();
            return std::isnan(v) ? QString() : QString::number(v, 'f', 4);
        };
    };
    t.entries["hw.manualLat"] = {coordinate(true), nullptr};
    t.entries["hw.manualLon"] = {coordinate(false), nullptr};
    // {lat, lon} as typed: both empty clears the override; both must parse.
    t.actions["hw.setManualLocation"] = [](const Services &s, const QVariant &arg) -> QVariant {
        if (!s.prefs) return {};
        const QVariantMap a = arg.toMap();
        const QString lt = a.value(QStringLiteral("lat")).toString().trimmed();
        const QString ln = a.value(QStringLiteral("lon")).toString().trimmed();
        if (lt.isEmpty() && ln.isEmpty()) {
            s.prefs->setManualLatLon(std::nan(""), std::nan(""));
            return true;
        }
        bool ok1 = false, ok2 = false;
        const double la = lt.toDouble(&ok1);
        const double lo = ln.toDouble(&ok2);
        if (!ok1 || !ok2 || la < -90 || la > 90 || lo < -180 || lo > 180) return {};
        s.prefs->setManualLatLon(la, lo);
        return true;
    };
    t.entries["hw.location"] = {[](const Services &s) -> QVariant {
        double la = 0, lo = 0;
        if (!s.prefs || !s.prefs->operatorLocation(&la, &lo)) return QString();
        return QStringLiteral("%1, %2").arg(la, 0, 'f', 4).arg(lo, 0, 'f', 4);
    }, nullptr};
    t.entries["hw.logDir"] = {[](const Services &) -> QVariant {
        return QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) + QStringLiteral("/logs");
    }, nullptr};
}

// The kinds the classic Band plan group has a "Segment colors" swatch for.
// MIX and BC keep their defaults there, so they do here too.
constexpr const char *kSwatchKinds[] = {"CW", "DIG", "SSB", "FM"};

// "#rrggbb" and nothing else (QColor would also take names and #argb forms).
bool isRgbHex(const QString &hex)
{
    if (hex.size() != 7 || hex.front() != QLatin1Char('#')) return false;
    for (int i = 1; i < 7; ++i)
        if (!isxdigit(hex.at(i).toLatin1())) return false;
    return true;
}

void registerBandPlanColours(Table &t)
{
    // Prefs keeps "band_plan/color_<kind>" only while it differs from the
    // default, so the classic swatches and this page share one value, and the
    // console redraws on Prefs::bandPlanColorsChanged either way.
    // "hw.bandPlanColor.<kind>" reads "#rrggbb"; writing "" (or the default
    // itself) restores the default.  Opaque colours only, as in the classic
    // dialog (QColorDialog without the alpha channel).
    for (const char *kind : kSwatchKinds) {
        const QString k = QString::fromLatin1(kind);
        t.entries[std::string("hw.bandPlanColor.") + kind] = {
            [k](const Services &s) -> QVariant {
                return s.prefs ? QVariant(s.prefs->bandPlanColor(k)) : QVariant();
            },
            [k](const Services &s, const QVariant &v) -> bool {
                if (!s.prefs || v.typeId() != QMetaType::QString) return false;
                const QString hex = v.toString().trimmed();
                if (hex.isEmpty()) {
                    s.prefs->setBandPlanColor(k, QString());
                    return true;
                }
                if (!isRgbHex(hex)) return false;
                s.prefs->setBandPlanColor(k, hex.toLower());   // lower case, as the classic pick
                return true;
            }};
        t.entries[std::string("hw.bandPlanColorDefault.") + kind] = {
            [k](const Services &) -> QVariant { return lyra::ui::Prefs::defaultBandPlanColor(k); },
            nullptr};
    }
    // The classic Reset button: every swatch back to its default.
    t.actions["hw.resetBandPlanColors"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.prefs) return {};
        for (const char *kind : kSwatchKinds)
            s.prefs->setBandPlanColor(QString::fromLatin1(kind), QString());
        return true;
    };
}

void registerTransmit(Table &t)
{
    t.entries["hw.txTimeoutMin"] = {
        [](const Services &s) -> QVariant { return s.stream ? QVariant(s.stream->txTimeoutSec() / 60) : QVariant(); },
        [](const Services &s, const QVariant &v) -> bool {
            bool ok = false;
            const int min = v.toInt(&ok);
            if (!s.stream || !ok || min < HL2Stream::kTxTimeoutMinSec / 60 || min > HL2Stream::kTxTimeoutMaxSec / 60)
                return false;
            s.stream->setTxTimeoutSec(min * 60);
            return true;
        }};
    bind(t, "hw.txTimeoutBypass", &Services::stream, &HL2Stream::txTimeoutBypass, &HL2Stream::setTxTimeoutBypass);
    t.entries["hw.paEnabled"] = {[](const Services &s) -> QVariant {
        return s.stream ? QVariant(s.stream->paEnabled()) : QVariant();
    }, nullptr};
    bind(t, "hw.psAttestation", &Services::stream, &HL2Stream::psAttestation, &HL2Stream::setPsAttestation);
    bind(t, "hw.autoMuteOnTx", &Services::engine, &lyra::dsp::WdspEngine::autoMuteOnTx,
         &lyra::dsp::WdspEngine::setAutoMuteOnTx);
    bind(t, "hw.rxResumeDelayMs", &Services::engine, &lyra::dsp::WdspEngine::rxResumeDelayMs,
         &lyra::dsp::WdspEngine::setRxResumeDelayMs, between(0, 500));
    // The receive input: 0 is RF1, 2 the Alt RX port.
    bind(t, "hw.rxInput", &Services::stream, &HL2Stream::hl2RxPort, &HL2Stream::setHl2RxPort,
         [](const int &port) { return port == 0 || port == 2; });
    t.entries["hw.autoLna"] = {
        [](const Services &s) -> QVariant { return s.stream ? QVariant(s.stream->autoLna()) : QVariant(); },
        [](const Services &s, const QVariant &v) -> bool {
            if (!s.stream || !v.canConvert<bool>()) return false;
            s.stream->setAutoLna(v.toBool());
            return true;
        }};
    bind(t, "hw.autoLnaUndo", &Services::stream, &HL2Stream::autoLnaUndo, &HL2Stream::setAutoLnaUndo);
    bind(t, "hw.autoLnaHoldSec", &Services::stream, &HL2Stream::autoLnaHoldSec, &HL2Stream::setAutoLnaHoldSec,
         between(1, 60));
}

} // namespace

void watchDiscovery(HL2Discovery *discovery)
{
    DiscoveryCache &c = cache();
    if (!discovery || c.watched == discovery) return;
    c.watched = discovery;
    c.found.clear();
    // Context is the discovery object itself: these outlive any window.
    QObject::connect(discovery, &HL2Discovery::radioFound, discovery,
                     [](QString ip, QString mac, QString board, int cv, int bv, bool busy, int nr, int proto) {
                         Radio r;
                         r.ip = ip;
                         r.mac = mac;
                         r.board = board;
                         r.codeVersion = cv;
                         r.betaVersion = bv;
                         r.busy = busy;
                         r.numRxs = nr;
                         r.protocol = proto;
                         merge(cache().found, r);
                     });
    QObject::connect(discovery, &HL2Discovery::scanFinished, discovery, [](int count) {
        cache().scanning = false;
        cache().lastCount = count;
    });
}

void registerHardwarePage(Table &t)
{
    registerRadio(t);
    registerStation(t);
    registerBandPlanColours(t);
    registerTransmit(t);
}

} // namespace lyra::bridge::settings_pages
