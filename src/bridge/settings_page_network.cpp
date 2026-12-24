// Lyra — native Settings entries for the Network page (SettingsDialog::
// buildNetworkTab): the TCI server (its RX-out gain is the Prefs property
// tciRxGainDb), DX-cluster spot display, SpotHole and
// telnet cluster feeds, and the QRV board.  Same setters as the classic tab.
// The MCP server has its own page (settings_page_mcp.cpp).
//
// Left out on the Mac: "Open QRV panel", which opens a Qt dock in the hidden
// engine window.

#include "bridge/settings_pages_internal.h"

#include "dxcluster_feeder.h"
#include "qrv/QrvClient.h"
#include "qrv/QrvProtocol.h"
#include "spothole_feeder.h"
#include "spotstore.h"
#include "tci_server.h"

#include <QPointer>
#include <QRegularExpression>
#include <QVariantMap>


namespace lyra::bridge::settings_pages {

namespace {

using lyra::qrv::QrvClient;
using lyra::ui::DxClusterFeeder;
using lyra::ui::SpotHoleFeeder;
using lyra::ui::SpotStore;
using lyra::ui::TciServer;

// SpotHole only reports its status as a signal; keep the last message so
// the page can show it whenever it opens.  The cluster keeps its own.
struct FeedStatus {
    QString spotHole;
    QPointer<SpotHoleFeeder> watchedHole;
};

FeedStatus &feedStatus()
{
    static FeedStatus st;
    return st;
}

void watchFeeds(const Services &s)
{
    FeedStatus &st = feedStatus();
    if (s.spotHole && st.watchedHole != s.spotHole) {
        st.watchedHole = s.spotHole;
        QObject::connect(s.spotHole, &SpotHoleFeeder::statusChanged, s.spotHole,
                         [](const QString &m) { feedStatus().spotHole = m; });
    }
}

void registerTci(Table &t)
{
    bind(t, "tci.host", &Services::tci, &TciServer::bindHost, &TciServer::setBindHost,
         [](const QString &h) { return !h.trimmed().isEmpty(); });
    bind(t, "tci.port", &Services::tci, &TciServer::port, &TciServer::setPort, between(1, 65535));
    bind(t, "tci.rateLimitMs", &Services::tci, &TciServer::rateLimitMs, &TciServer::setRateLimitMs,
         between(0, 1000));
    bind(t, "tci.sendInitialState", &Services::tci, &TciServer::sendInitialState,
         &TciServer::setSendInitialState);
    bind(t, "tci.cwluBecomesCw", &Services::tci, &TciServer::cwluBecomesCw, &TciServer::setCwluBecomesCw);
    bind(t, "tci.combo", &Services::tci, &TciServer::comboEnabled, &TciServer::setComboEnabled);
    bind(t, "tci.emulateExpertSdr3", &Services::tci, &TciServer::emulateExpertSdr3,
         &TciServer::setEmulateExpertSdr3);
    bind(t, "tci.emulateSunSdr2", &Services::tci, &TciServer::emulateSunSdr2, &TciServer::setEmulateSunSdr2);
    // The classic box shows running(), and turning it on starts the server.
    bind(t, "tci.running", &Services::tci, &TciServer::running, &TciServer::setEnabled);
    t.entries["tci.status"] = {[](const Services &s) -> QVariant {
        if (!s.tci) return {};
        return QVariantMap{{QStringLiteral("running"), s.tci->running()},
                           {QStringLiteral("clients"), int(s.tci->clientCount())},
                           {QStringLiteral("error"), s.tci->bindError()}};
    }, nullptr};
}

void registerSpots(Table &t)
{
    bind(t, "spots.show", &Services::spots, &SpotStore::showSpots, &SpotStore::setShowSpots);
    bind(t, "spots.max", &Services::spots, &SpotStore::maxSpots, &SpotStore::setMaxSpots, between(1, 5000));
    bind(t, "spots.displayMax", &Services::spots, &SpotStore::displayMax, &SpotStore::setDisplayMax,
         between(0, 1000));
    bind(t, "spots.bucketMax", &Services::spots, &SpotStore::bucketMax, &SpotStore::setBucketMax,
         between(0, 100));
    bind(t, "spots.bucketHz", &Services::spots, &SpotStore::bucketHz, &SpotStore::setBucketHz,
         between(50, 20000));
    // In minutes, as the classic spin box shows it.
    t.entries["spots.lifetimeMin"] = {
        [](const Services &s) -> QVariant { return s.spots ? QVariant(s.spots->lifetimeSec() / 60) : QVariant(); },
        [](const Services &s, const QVariant &v) -> bool {
            bool ok = false;
            const int m = v.toInt(&ok);
            if (!s.spots || !ok || m < 0 || m > 1440) return false;
            s.spots->setLifetimeSec(m * 60);
            return true;
        }};
    bind(t, "spots.modeFilter", &Services::spots, &SpotStore::modeFilter, &SpotStore::setModeFilter);
    bind(t, "spots.regionFilter", &Services::spots, &SpotStore::regionFilter, &SpotStore::setRegionFilter);
    bind(t, "spots.colorMode", &Services::spots, &SpotStore::colorMode, &SpotStore::setColorMode, between(0, 4));
    bind(t, "spots.singleColor", &Services::spots, &SpotStore::singleColor, &SpotStore::setSingleColor);
    bind(t, "spots.legend", &Services::spots, &SpotStore::legendOn, &SpotStore::setLegendOn);
    bind(t, "spots.highlightOwn", &Services::spots, &SpotStore::highlightOwn, &SpotStore::setHighlightOwn);
    bind(t, "spots.highlightColor", &Services::spots, &SpotStore::highlightColor, &SpotStore::setHighlightColor);
    bind(t, "spots.flashNew", &Services::spots, &SpotStore::flashNew, &SpotStore::setFlashNew);
    bind(t, "spots.flashColor", &Services::spots, &SpotStore::flashColor, &SpotStore::setFlashColor);
    bind(t, "spots.flashSec", &Services::spots, &SpotStore::flashSec, &SpotStore::setFlashSec, between(1, 60));
    bind(t, "spots.skimColor", &Services::spots, &SpotStore::skimColor, &SpotStore::setSkimColor);
    bind(t, "spots.notifyOwn", &Services::spots, &SpotStore::notifyOwn, &SpotStore::setNotifyOwn);
    bind(t, "spots.notifyCooldownMin", &Services::spots, &SpotStore::notifyCooldownMin,
         &SpotStore::setNotifyCooldownMin, between(0, 240));
    t.actions["spots.clear"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.spots) return false;
        s.spots->clearAll();
        return true;
    };

    bind(t, "spothole.enabled", &Services::spotHole, &SpotHoleFeeder::enabled, &SpotHoleFeeder::setEnabled);
    bind(t, "spothole.sources", &Services::spotHole, &SpotHoleFeeder::subSource, &SpotHoleFeeder::setSubSource);
    bind(t, "spothole.bandOnly", &Services::spotHole, &SpotHoleFeeder::currentBandOnly,
         &SpotHoleFeeder::setCurrentBandOnly);
    bind(t, "spothole.intervalSec", &Services::spotHole, &SpotHoleFeeder::intervalSec,
         &SpotHoleFeeder::setIntervalSec, between(10, 600));
    t.entries["spothole.maxAgeMin"] = {
        [](const Services &s) -> QVariant {
            return s.spotHole ? QVariant(s.spotHole->maxAgeSec() / 60) : QVariant();
        },
        [](const Services &s, const QVariant &v) -> bool {
            bool ok = false;
            const int m = v.toInt(&ok);
            if (!s.spotHole || !ok || m < 1 || m > 120) return false;
            s.spotHole->setMaxAgeSec(m * 60);
            return true;
        }};
    t.actions["spothole.refresh"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.spotHole) return false;
        watchFeeds(s);
        s.spotHole->refresh();
        return true;
    };

    bind(t, "cluster.enabled", &Services::dxCluster, &DxClusterFeeder::enabled, &DxClusterFeeder::setEnabled);
    bind(t, "cluster.host", &Services::dxCluster, &DxClusterFeeder::host, &DxClusterFeeder::setHost);
    bind(t, "cluster.port", &Services::dxCluster, &DxClusterFeeder::port, &DxClusterFeeder::setPort,
         between(1, 65535));
    bind(t, "cluster.loginCall", &Services::dxCluster, &DxClusterFeeder::loginCall,
         &DxClusterFeeder::setLoginCall);
    // Shown on one line with ';' between commands, stored one per line.
    t.entries["cluster.loginCommands"] = {
        [](const Services &s) -> QVariant {
            if (!s.dxCluster) return {};
            QString c = s.dxCluster->loginCommands();
            return c.replace(QLatin1Char('\n'), QStringLiteral("; "));
        },
        [](const Services &s, const QVariant &v) -> bool {
            if (!s.dxCluster) return false;
            QStringList cmds;
            for (const QString &part : v.toString().split(QRegularExpression(QStringLiteral("[;\n]"))))
                if (!part.trimmed().isEmpty()) cmds << part.trimmed();
            s.dxCluster->setLoginCommands(cmds.join(QLatin1Char('\n')));
            return true;
        }};
    t.actions["cluster.reconnect"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.dxCluster) return false;
        s.dxCluster->reconnectNow();
        return true;
    };

    t.entries["feeds.status"] = {[](const Services &s) -> QVariant {
        watchFeeds(s);
        return QVariantMap{{QStringLiteral("spotHole"), feedStatus().spotHole},
                           {QStringLiteral("cluster"), s.dxCluster ? s.dxCluster->status() : QString()},
                           {QStringLiteral("clusterFailing"), s.dxCluster && s.dxCluster->failing()}};
    }, nullptr};
}

void registerQrv(Table &t)
{
    bind(t, "qrv.optIn", &Services::qrv, &QrvClient::optIn, &QrvClient::setOptIn);
    bind(t, "qrv.callsign", &Services::qrv, &QrvClient::callsign, &QrvClient::setCallsign);
    bind(t, "qrv.note", &Services::qrv, &QrvClient::note, &QrvClient::setNote);
    bind(t, "qrv.shareHz", &Services::qrv, &QrvClient::shareHz, &QrvClient::setShareHz);
    bind(t, "qrv.apiBase", &Services::qrv, &QrvClient::apiBase, &QrvClient::setApiBase);
    // Only the truncated form ever leaves the client.
    t.entries["qrv.installKey"] = {[](const Services &s) -> QVariant {
        return s.qrv ? lyra::qrv::truncatedKey(s.qrv->installKey()) : QString();
    }, nullptr};
    t.actions["qrv.regenerateKey"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.qrv) return false;
        s.qrv->regenerateInstallKey();
        return true;
    };
}

} // namespace

void registerNetworkPage(Table &t)
{
    registerTci(t);
    registerSpots(t);
    registerQrv(t);
}

} // namespace lyra::bridge::settings_pages
