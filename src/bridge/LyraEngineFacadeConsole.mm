// Lyra — the facade's Console category: what the native console reads and
// calls (Observatory/Backend/EngineFacade.swift).  See LyraEngineFacade.h.
// Engine APIs per .superpowers/sdd/m3-engine-api-map.md §A-§C and, for the
// spectrum, waterfall and overlays, m4-engine-api-map.md.  Main thread
// only.  Compiled with ARC (see CMakeLists.txt).

#import <objc/runtime.h>
#import "bridge/LyraEngineFacade.h"
#import "bridge/LyraEngineFacade+Internal.h"

#include "bandmemory.h"
#include "bandplan.h"
#include "engine/ConnectionController.h"
#include "engine/EngineHost.h"
#include "genslots.h"
#include "hl2_discovery.h"
#include "hl2_stream.h"
#include "logbuffer.h"
#include "metermodel.h"
#include "palettes.h"
#include "prefs.h"
#include "profile/ProfileManager.h"
#include "recorder/BandReplay.h"
#include "rig/RigRegistry.h"
#include "spotstore.h"
#include "statusbus.h"
#include "timesync.h"
#include "wdsp_engine.h"
#include "wire/P2RxBridge.h"

#include "color_hex.h"
#include <QCoreApplication>
#include <QMetaObject>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>

#include <cmath>
#include <memory>

using lyra::dsp::WdspEngine;
using lyra::ipc::HL2Discovery;
using lyra::ipc::HL2Stream;
using lyra::profile::ProfileManager;
using lyra::ui::BandMemory;
using lyra::ui::BandPlan;
using lyra::ui::MeterModel;
using lyra::ui::Prefs;
using lyra::ui::SpotStore;
using lyra::wire::P2RxBridge;

namespace {
// WDSP txaMeterType ordinals (wdsp_engine.h, WdspEngine::txMeterRaw), as
// MeterModel's TX level meters use them: MIC peak, ALC average.
constexpr int kTxaMicPk = 0;
constexpr int kTxaAlcAv = 13;

// Console connect state (one facade).  Each -connectRadio and -disconnectRadio
// bumps the generation, so a superseded readiness retry or sweep does nothing.
quint64 sConnectGeneration = 0;
bool sRadioWasInUse = false;   // the last connect scan's status byte said busy
QMetaObject::Connection sConsoleScanFound;
QMetaObject::Connection sConsoleScanDone;
QMetaObject::Connection sConsoleAudioBlock;
QMetaObject::Connection sConsoleReplayBlock;
QMetaObject::Connection sConsoleVoiceBlock;
// SpotStore::changed fires per spot during a cluster burst; each overlay change
// makes the console re-query and rebuild the overlays.  Coalesce to about 4 Hz.
constexpr int kSpotOverlayCoalesceMs = 250;

void dropConsoleScan()
{
    QObject::disconnect(sConsoleScanFound);
    QObject::disconnect(sConsoleScanDone);
}

// The P2 bridge while a P2 session runs, else null.  Protocol 2 is dropped
// and its bridge was MainWindow's, which the console build no longer builds
// (1a.5c), so there is never one; the P2 branches go in Phase 5.
// What plays an old band in place of the radio's, or null.
lyra::recorder::BandReplay *replayOf(LyraEngineFacade *f)
{
    lyra::engine::EngineHost *host = [f engineHost];
    auto *br = host ? host->bandReplay() : nullptr;
    return br && br->active() ? br : nullptr;
}

P2RxBridge *runningP2(LyraEngineFacade *)
{
    return nullptr;
}
}  // namespace

@implementation LyraRadioReading
@end
@implementation LyraFilterReading
@end
@implementation LyraDspReading
@end
@implementation LyraFrontEndReading
@end
@implementation LyraAudioReading
@end
@implementation LyraMeterReading
@end
@implementation LyraTelemetryReading
@end
@implementation LyraTransmitReading
@end
@implementation LyraSessionReading
@end
@implementation LyraLinkReading
@end
@implementation LyraDisplayReading
@end
@implementation LyraSegmentReading
@end
@implementation LyraLandmarkReading
@end
@implementation LyraSpotReading
@end
@implementation LyraNotchReading
@end
@implementation LyraOverlayReading
@end

@implementation LyraEngineFacade (ConsoleInternal)

#pragma mark Signals

- (void)connectConsoleSignals
{
    // Every signal maps to one EngineChange group; the console re-reads live.
    // The lambdas hold self weakly and -invalidate disconnects them.
    __weak LyraEngineFacade *weakSelf = self;

#define LYRA_CHANGE(sender, signal, group)                                   \
    do {                                                                     \
        if (sender) {                                                        \
            [self addEngineConnection:QObject::connect(                      \
                sender, signal, sender, [weakSelf]() {                       \
                    LyraEngineFacade *s = weakSelf;                          \
                    LyraEngineChangeCallback cb = [s consoleChangeCallback]; \
                    if (cb) cb(group);                                       \
                })];                                                         \
        }                                                                    \
    } while (0)

    HL2Stream *st = [self engineStream];
    WdspEngine *we = [self engineDsp];
    MeterModel *mm = [self engineMeter];
    Prefs *pr = [self enginePrefs];
    ProfileManager *pm = [self engineProfiles];

    const LyraEngineChange radio = LyraEngineChangeRadio;
    LYRA_CHANGE(st, &HL2Stream::runningChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::rx1FreqChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::rx2FreqChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::vfoBHzChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::subEnabledChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::focusedRxChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::splitEnabledChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::rptActiveChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::ritChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::xitChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::ctuneChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::lnaGainChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::autoLnaChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::adcOverloadChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::hl2RxPortChanged, radio);
    // Transmit state the console shows (never drives): on-air, inhibit, levels.
    LYRA_CHANGE(st, &HL2Stream::moxActiveChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::txDisplayActiveChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::txInhibitChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::txDriveLevelChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::micGainDbChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::voxEnabledChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::attOnTxEnabledChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::swrProtectEnabledChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::psArmedChanged, radio);
    LYRA_CHANGE(st, &HL2Stream::psFeedbackLevelChanged, radio);
    LYRA_CHANGE(we, &WdspEngine::markerOffsetChanged, radio);
    LYRA_CHANGE(pr, &Prefs::tuneDrivePctChanged, radio);
    LYRA_CHANGE(pr, &Prefs::wfIdEnabledChanged, radio);

    const LyraEngineChange dsp = LyraEngineChangeDsp;
    LYRA_CHANGE(we, &WdspEngine::modeChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::modeRx2Changed, dsp);
    LYRA_CHANGE(we, &WdspEngine::bandwidthChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::bandwidthRx2Changed, dsp);
    LYRA_CHANGE(we, &WdspEngine::agcModeChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::agcThreshDbChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::autoAgcThreshChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::autoAgcMarginDbChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::nrChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::nbChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::binChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::anfChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::snbChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::lmsChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::squelchChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::apfChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::notchesChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::hoverListeningChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::spanChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::modeChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::modeRx2Changed, dsp);
    LYRA_CHANGE(pr, &Prefs::rxBandwidthChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::rx2BandwidthChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::filterLowChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::txFilterLowChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::txBandwidthChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::bwLockedChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::sampleRateChanged, dsp);

    // Display geometry (map §3): the span follows rate, zoom and the MOX
    // analyzer swap (spanChanged above); ctuneChanged, ritChanged and
    // markerOffsetChanged are in the radio group.  The ADC count decides
    // whether the RX2 analyzer exists.
    LYRA_CHANGE(we, &WdspEngine::zoomChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::passbandChanged, dsp);
    LYRA_CHANGE(we, &WdspEngine::passbandRx2Changed, dsp);
    LYRA_CHANGE(st, &HL2Stream::dualAdcChanged, radio);
    // Spectrum display preferences (map §2, §7).  The dB pairs also fire
    // when Prefs swaps to the TX pair on a MOX edge.
    LYRA_CHANGE(pr, &Prefs::dbMinChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::dbMaxChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::dbAutoChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::waterfallDbMinChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::waterfallDbMaxChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::waterfallDbAutoChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::waterfallSpeedChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::waterfallPaletteChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::waterfallColorChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::peakEnabledChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::peakHoldSecsChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::peakDecayDbpsChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::smoothingChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::gridLevelChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::targetFpsChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::noiseFloorEnabledChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::noiseFloorColorChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::cursorReadoutChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::peakShowAudioHzChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::peakShowDbChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::peakColorChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::zoomChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::panScrollStepHzChanged, dsp);
    LYRA_CHANGE(pr, &Prefs::panRound100Changed, dsp);
    LYRA_CHANGE(pr, &Prefs::vfoStickyWheelChanged, dsp);

    // Band-plan preferences change what the overlays hold.  -attachEngineHost:
    // connects BandPlan and the SpotStore.
    const LyraEngineChange overlays = LyraEngineChangeOverlays;
    LYRA_CHANGE(pr, &Prefs::bandPlanSegmentsChanged, overlays);
    LYRA_CHANGE(pr, &Prefs::bandPlanLandmarksChanged, overlays);
    LYRA_CHANGE(pr, &Prefs::bandPlanBeaconsChanged, overlays);
    LYRA_CHANGE(pr, &Prefs::bandPlanRegionChanged, overlays);
    LYRA_CHANGE(pr, &Prefs::bandPlanCountryChanged, overlays);
    LYRA_CHANGE(pr, &Prefs::bandPlanColorsChanged, overlays);
    LYRA_CHANGE(pr, &Prefs::bandPlanEdgesChanged, overlays);
    LYRA_CHANGE(pr, &Prefs::bandPlanClassEdgesChanged, overlays);
    // The transmit advisory's switches (LyraEngineFacadeBandPlan.h).
    LYRA_CHANGE(pr, &Prefs::bandPlanTxWarnChanged, overlays);
    LYRA_CHANGE(pr, &Prefs::cbBandEnabledChanged, overlays);

    const LyraEngineChange audio = LyraEngineChangeAudio;
    LYRA_CHANGE(we, &WdspEngine::volumeChanged, audio);
    LYRA_CHANGE(we, &WdspEngine::mutedChanged, audio);
    LYRA_CHANGE(we, &WdspEngine::volumeRx2Changed, audio);
    LYRA_CHANGE(we, &WdspEngine::mutedRx2Changed, audio);
    LYRA_CHANGE(we, &WdspEngine::afGainChanged, audio);
    LYRA_CHANGE(we, &WdspEngine::balanceChanged, audio);
    LYRA_CHANGE(we, &WdspEngine::monEnabledChanged, audio);
    LYRA_CHANGE(we, &WdspEngine::monVolumeChanged, audio);
    LYRA_CHANGE(we, &WdspEngine::audioDeviceChanged, audio);

    // AGC max gain notifies on levelsChanged (5 Hz); MeterModel ticks at 20 Hz.
    LYRA_CHANGE(we, &WdspEngine::levelsChanged, LyraEngineChangeMeters);
    LYRA_CHANGE(mm, &MeterModel::updated, LyraEngineChangeMeters);

    LYRA_CHANGE(st, &HL2Stream::statsChanged, LyraEngineChangeStats);
    LYRA_CHANGE(pr, &Prefs::autoStartOnLaunchChanged, LyraEngineChangeStats);

    LYRA_CHANGE(pm, &ProfileManager::activeChanged, LyraEngineChangeSession);
    LYRA_CHANGE(pm, &ProfileManager::modifiedChanged, LyraEngineChangeSession);

#undef LYRA_CHANGE
}

#pragma mark Connect

- (void)cancelConsoleConnect
{
    // A pending retry timer sees the new generation and returns; the sweep's
    // handlers are disconnected.
    ++sConnectGeneration;
    dropConsoleScan();
}

@end

@implementation LyraEngineFacade (Console)

#pragma mark Engine host

- (void)attachEngineHost:(void *)engineHost
{
    auto *host = static_cast<lyra::engine::EngineHost *>(engineHost);
    // Once only, and never after -invalidate (which nulls the stream).
    if (!host || [self engineHost] || ![self engineStream]) return;
    [self setEngineHost:host];
    [self setEngineBandMemory:host->bandMemory()];

    __weak LyraEngineFacade *weakSelf = self;
    auto fire = [weakSelf](LyraEngineChange group) {
        LyraEngineFacade *s = weakSelf;
        LyraEngineChangeCallback cb = [s consoleChangeCallback];
        if (cb) cb(group);
    };

    if (auto *br = host->bandReplay()) {
        [self addEngineConnection:QObject::connect(
            br, &lyra::recorder::BandReplay::changed, br,
            [fire] { fire(LyraEngineChangeRadio | LyraEngineChangeDsp); })];
    }

    // Operator alerts, for the console's notifications (mapping D8).
    [self addEngineConnection:QObject::connect(
        host, &lyra::engine::EngineHost::alert, host,
        [weakSelf](const QString &kind, const QString &title, const QString &body, bool sound) {
            LyraEngineFacade *s = weakSelf;
            LyraEngineAlertCallback cb = [s consoleAlertCallback];
            if (cb) cb(kind.toNSString(), title.toNSString(), body.toNSString(), sound);
        })];

    if (lyra::ui::StatusBus *bus = host->statusBus()) {
        [self addEngineConnection:QObject::connect(
            bus, &lyra::ui::StatusBus::message, bus,
            [weakSelf, fire](const QString &text, int) {
                LyraEngineFacade *s = weakSelf;
                if (!s) return;
                [s setLastStatusText:text];
                fire(LyraEngineChangeSession);
            })];
    }

    // The spot bank (fed by the cluster, SpotHole and TCI) and band plan: the
    // overlays re-read when either changes.
    // Spot changes are coalesced: the first one arms a single-shot timer and the
    // rest until it fires are folded into that one notification (main thread).
    if (SpotStore *spots = host->spotStore()) {
        auto pending = std::make_shared<bool>(false);
        [self addEngineConnection:QObject::connect(
            spots, &SpotStore::changed, spots, [spots, pending, fire]() {
                if (*pending) return;
                *pending = true;
                QTimer::singleShot(kSpotOverlayCoalesceMs, spots, [pending, fire]() {
                    *pending = false;
                    fire(LyraEngineChangeOverlays);
                });
            })];
    }
    if (BandPlan *plan = host->bandPlan()) {
        [self addEngineConnection:QObject::connect(
            plan, &BandPlan::regionChanged, plan, [fire]() { fire(LyraEngineChangeOverlays); })];
    }
    // The Gen tab's chips: which slot owns RX1, and a slot reset that does not
    // move the dial (so no frequency change would re-read it).
    if (lyra::ui::GenSlots *gen = host->genSlots()) {
        [self addEngineConnection:QObject::connect(
            gen, &lyra::ui::GenSlots::activeChanged, gen, [fire]() { fire(LyraEngineChangeRadio); })];
        [self addEngineConnection:QObject::connect(
            gen, &lyra::ui::GenSlots::slotChanged, gen, [fire](int) { fire(LyraEngineChangeRadio); })];
    }

    // Prefs.rxBandwidth -> WdspEngine: in the Qt UI only the QML
    // ModeFilterPanel binds this, and the console build has no QML (map §B).
    Prefs *pr = [self enginePrefs];
    WdspEngine *we = [self engineDsp];
    if (pr && we) {
        [self addEngineConnection:QObject::connect(
            pr, &Prefs::rxBandwidthChanged, we,
            // During a band replay this is the live band's, which Live sets.
            [pr, we]() { if (!we->bandReplay()) we->setBandwidth(pr->rxBandwidth()); })];
        we->setBandwidth(pr->rxBandwidth());

        // Prefs.zoom -> WdspEngine (map H3): the QML Binding that did this
        // is not in the console build, so the engine would stay at zoom 1 and
        // ignore the saved zoom.  The console writes zoom through Prefs only,
        // so it persists and this one binding keeps the engine in step.
        [self addEngineConnection:QObject::connect(
            pr, &Prefs::zoomChanged, we, [pr, we]() { we->setZoom(pr->zoom()); })];
        we->setZoom(pr->zoom());
    }

    // The solar feed, rack stages, profiles and NR-C (the Controls category).
    [self connectControlsSignals];

    fire(LyraEngineChangeRadio | LyraEngineChangeDsp | LyraEngineChangeAudio
         | LyraEngineChangeMeters | LyraEngineChangeStats | LyraEngineChangeSession
         | LyraEngineChangeOverlays | LyraEngineChangePropagation);
}

- (void)setConsoleChangeCallback:(LyraEngineChangeCallback)callback
{
    [self setEngineChangeCallback:callback];
}

- (void)setConsoleAlertCallback:(LyraEngineAlertCallback)callback
{
    [self setEngineAlertCallback:callback];
}

- (NSString *)consoleLogFilePath
{
    const QString path = lyra::ui::LogBuffer::instance().logFilePath();
    return path.isEmpty() ? nil : path.toNSString();
}

- (NSString *)consoleAppCodename
{
    return @LYRA_VERSION_NAME;
}

- (void)checkClockDrift
{
    if (lyra::engine::EngineHost *host = [self engineHost])
        if (lyra::ui::TimeSync *ts = host->timeSync())
            ts->checkDrift();
}

#pragma mark Reads

- (LyraRadioReading *)consoleRadio
{
    LyraRadioReading *r = [LyraRadioReading new];
    if (HL2Stream *st = [self engineStream]) {
        r.rx1Hz = st->rx1FreqHz();
        r.rx2Hz = st->rx2FreqHz();
        r.vfoBHz = st->vfoBHz();
        r.subEnabled = st->subEnabled();
        r.splitEnabled = st->splitEnabled();
        r.rptActive = st->rptActive();
        r.focusedRx = st->focusedRx();
        r.ritEnabled = st->ritEnabled();
        r.ritHz = st->ritOffsetHz();
        r.xitEnabled = st->xitEnabled();
        r.xitHz = st->xitOffsetHz();
        r.ctuneEnabled = st->ctuneEnabled();
        r.ctuneCenterHz = st->ctuneCenterHz();
    } else {
        r.focusedRx = 1;
    }
    // While an old band plays, the console shows and tunes that one's receiver.
    if (auto *br = replayOf(self)) {
        r.replaying = YES;
        HL2Stream *live = [self engineStream];
        WdspEngine *dsp = [self engineDsp];
        Prefs *prefs = [self enginePrefs];
        if (live && prefs) {
            const bool two = live->focusedRx() == 2 && live->subEnabled();
            r.liveMainCarrierHz = int64_t(live->rx1FreqHz()) + (dsp ? dsp->liveMarkerOffsetHz() : 0);
            r.liveCarrierHz = two ? int64_t(live->rx2FreqHz()) + (dsp ? dsp->markerOffsetHzRx2() : 0)
                                  : r.liveMainCarrierHz;
            r.liveMode = (two ? prefs->modeRx2() : prefs->mode()).toNSString();
            r.liveMainMode = prefs->mode().toNSString();
            r.liveMainFilterHz = prefs->rxBandwidth();
        }
        r.rx1Hz = static_cast<uint32_t>(br->dialHz());
        r.focusedRx = 1;
        r.ritEnabled = NO;
        r.ctuneEnabled = YES;       // a fixed centre, with the dial inside it
        r.ctuneCenterHz = static_cast<uint32_t>(br->centreHz());
    }
    if (WdspEngine *we = [self engineDsp]) {
        r.markerOffsetHz = we->markerOffsetHz();
        r.markerOffsetHzRx2 = we->markerOffsetHzRx2();
        r.cwPitchHz = we->cwPitchHz();
    }
    if (Prefs *pr = [self enginePrefs])
        r.splitShiftHz = pr->splitShiftHz(pr->mode());
    return r;
}

- (LyraFilterReading *)consoleFilter
{
    LyraFilterReading *f = [LyraFilterReading new];
    f.mode = @"";
    f.modeRx2 = @"";
    if (Prefs *pr = [self enginePrefs]) {
        f.mode = pr->mode().toNSString();
        f.modeRx2 = pr->modeRx2().toNSString();
        f.rxBandwidth = pr->rxBandwidth();
        f.rx2Bandwidth = pr->rx2Bandwidth();
        f.stepHz = pr->vfoStepHz(pr->mode());
        f.stepHzRx2 = pr->vfoStepHzRx2(pr->modeRx2());
        f.filterLowHz = pr->filterLow();
        f.txFilterLowHz = pr->txFilterLow();
        f.txBandwidthHz = pr->txBandwidth();
        f.bwLocked = pr->bwLocked();
        if (auto *br = replayOf(self)) {
            f.mode = br->mode().toNSString();
            f.rxBandwidth = br->bandwidth();
            f.filterLowHz = br->filterLow();
            f.stepHz = pr->vfoStepHz(br->mode());
        }
    }
    return f;
}

- (LyraDspReading *)consoleDsp
{
    LyraDspReading *d = [LyraDspReading new];
    d.agcMode = @"";
    d.nrMode = 1;
    d.lmsStrength = d.squelchThreshold = d.apfGainDb = d.binDepth = NAN;
    d.anfStrength = NAN;
    d.nnrMaskFloorDb = d.autoAgcMarginDb = NAN;
    if (WdspEngine *we = [self engineDsp]) {
        d.agcMode = we->agcMode().toNSString();
        d.agcThreshDb = we->agcThreshDb();
        d.agcMaxGainDb = we->agcMaxGainDb();
        d.nbEnabled = we->nbEnabled();
        d.nbStrength = we->nbStrength();
        d.binEnabled = we->binEnabled();
        d.nrEnabled = we->nrEnabled();
        d.nrMode = we->nrMode();
        d.nnrEnabled = we->nnrEnabled();
        d.nnrAvailable = we->nnrAvailable();
        d.anfEnabled = we->anfEnabled();
        d.anfStrength = we->anfStrength();
        d.snbEnabled = we->snbEnabled();
        d.lmsEnabled = we->lmsEnabled();
        d.squelchEnabled = we->squelchEnabled();
        d.apfEnabled = we->apfEnabled();
        d.notchEnabled = we->notchEnabled();
        d.notchCount = we->notchCount();
        d.lmsStrength = we->lmsStrength();
        d.squelchThreshold = we->squelchThreshold();
        d.apfGainDb = we->apfGainDb();
        d.binDepth = we->binDepth();
        d.nnrMaskFloorDb = we->nnrMaskFloorDb();
        d.autoAgcMarginDb = we->autoAgcMarginDb();
        d.nnrModel = we->nnrModel();
        d.autoAgcThresh = we->autoAgcThresh();
        d.aepfEnabled = we->aepfEnabled();
        d.npeMethod = we->npeMethod();
    }
    return d;
}

- (LyraFrontEndReading *)consoleFrontEnd
{
    LyraFrontEndReading *f = [LyraFrontEndReading new];
    HL2Stream *st = [self engineStream];
    if (P2RxBridge *p2 = runningP2(self)) {
        // P2 front end: step attenuator 0..31 dB and its auto step.
        f.lnaDb = p2->rxAttenuationDb();
        f.autoLna = p2->autoStep();
        f.adcOverloadTier = p2->adcOverloadTier();
    } else if (st) {
        f.lnaDb = st->lnaGainDb();
        f.autoLna = st->autoLna();
        f.adcOverloadTier = st->adcOverloadTier();
    }
    f.adcOverload = f.adcOverloadTier >= 2;
    if (st) f.rxPort = st->hl2RxPort();
    return f;
}

- (LyraAudioReading *)consoleAudio
{
    LyraAudioReading *a = [LyraAudioReading new];
    a.outputDevice = @"";
    a.outputDevices = @[];
    if (WdspEngine *we = [self engineDsp]) {
        a.afGainDb = we->afGainDb();
        a.volume = we->volume();
        a.muted = we->muted();
        a.volumeRx2 = we->volumeRx2();
        a.mutedRx2 = we->mutedRx2();
        a.balance = we->balance();
        a.monEnabled = we->monEnabled();
        a.monVolume = we->monVolume();
        // The list never changes after the engine's constructor, so build it once.
        static const void *kDevicesKey = &kDevicesKey;
        NSArray<NSString *> *names = objc_getAssociatedObject(self, kDevicesKey);
        if (!names) {
            NSMutableArray<NSString *> *list = [NSMutableArray array];
            for (const QString &name : we->audioOutputDevices())
                [list addObject:name.toNSString()];
            names = [list copy];
            objc_setAssociatedObject(self, kDevicesKey, names, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        const int index = we->audioDeviceIndex();
        a.outputDevices = names;
        a.outputDeviceIndex = index;
        if (index >= 0 && index < static_cast<int>(names.count))
            a.outputDevice = names[static_cast<NSUInteger>(index)];
    }
    return a;
}

- (LyraMeterReading *)consoleMeters
{
    LyraMeterReading *m = [LyraMeterReading new];
    m.sMeterDbm = -140.0;
    m.sMeterDbmRx2 = -140.0;
    m.snrDb = NAN;
    if (MeterModel *mm = [self engineMeter]) {
        m.sMeterDbm = mm->rxSMeterDbm();
        m.sMeterDbmRx2 = mm->rxSMeterDbmRx2();
        m.snrDb = mm->rxSnrDb();
    }
    if (WdspEngine *we = [self engineDsp]) {
        m.spanHz = we->spanHz();
        m.iqRateHz = we->iqRateHz();
    }
    // The configured rate, known while disconnected; the console shows it in the top bar.
    if (Prefs *pr = [self enginePrefs])
        m.sampleRateHz = pr->sampleRate();
    return m;
}

- (LyraTelemetryReading *)consoleTelemetry
{
    LyraTelemetryReading *t = [LyraTelemetryReading new];
    t.tempC = NAN;
    t.supplyV = NAN;
    t.paCurrentA = NAN;
    if (HL2Stream *st = [self engineStream]) {
        t.tempC = st->hl2TempC();
        t.supplyV = st->hl2SupplyV();
        t.paCurrentA = st->paCurrentA();
    }
    if (P2RxBridge *p2 = runningP2(self)) {
        t.supplyV = p2->supplyVolts();
        t.paCurrentA = p2->paCurrentA();
    }
    return t;
}

- (LyraTransmitReading *)consoleTransmit
{
    LyraTransmitReading *t = [LyraTransmitReading new];
    t.fwdPowerW = NAN;
    t.swr = -1.0;
    t.alcDb = NAN;
    t.micLevelDb = NAN;
    if (HL2Stream *st = [self engineStream]) {
        t.moxActive = st->moxActive();
        t.txDisplayActive = st->txDisplayActive();
        t.txInhibit = st->txInhibit();
        t.driveRaw = st->txDriveLevel();
        t.micGainDb = st->micGainDb();
        t.vox = st->voxEnabled();
        if (Prefs *pr = [self enginePrefs]) t.wfIdArmed = pr->wfIdEnabled();
        t.attOnTx = st->attOnTxEnabled();
        t.swrProtect = st->swrProtectEnabled();
        t.psArmed = st->psArmed();
        t.psFeedback = st->psFeedbackLevel();
        // The calibrated watts (the band's PWR-meter trim applied), the value
        // the Qt PWR meter and the watts cap read.  Not the interval-max take:
        // that one is consumed by the Qt meter's tick.
        t.fwdPowerW = st->fwdPowerCalW();
    }
    if (P2RxBridge *p2 = runningP2(self))
        t.fwdPowerW = p2->forwardPowerW();
    if (Prefs *pr = [self enginePrefs])
        t.tuneDrivePct = pr->tuneDrivePct();
    t.ratedPowerW = 5.0;
    if (MeterModel *mm = [self engineMeter]) {
        t.swr = mm->liveSwr();
        t.ratedPowerW = mm->pwrRatedMaxW();
    }
    // Only while keyed, as MeterModel reads them: the TXA channel is not
    // there to read before the engine has run (GetTXAMeter crashes on it).
    HL2Stream *st = [self engineStream];
    WdspEngine *we = [self engineDsp];
    if (we && st && st->moxActive()) {
        t.alcDb = we->txMeterRaw(kTxaAlcAv);
        t.micLevelDb = we->txMeterRaw(kTxaMicPk);
    }
    return t;
}

- (LyraSessionReading *)consoleSession
{
    LyraSessionReading *s = [LyraSessionReading new];
    s.profileName = @"";
    if (ProfileManager *pm = [self engineProfiles]) {
        s.profileName = pm->activeName().toNSString();
        s.profileModified = pm->isModified();
    }
    s.statusMessage = [self lastStatusText].toNSString();
    return s;
}

- (LyraLinkReading *)consoleLink
{
    namespace reg = lyra::rig::registry;
    LyraLinkReading *l = [LyraLinkReading new];
    const lyra::rig::RigProfile rig = reg::rig(reg::activeRigId());
    HL2Stream *st = [self engineStream];
    P2RxBridge *p2 = runningP2(self);

    l.running = st && st->isRunning();
    l.p2Running = p2 != nullptr;
    l.isP2Rig = lyra::rig::capabilitiesFor(rig.family).protocol == 2;
    l.datagramsPerSec = st ? st->datagramsPerSec() : 0.0;
    l.targetIp = p2 ? p2->targetIp().toNSString()
                    : (st ? st->targetIp().toNSString() : @"");
    l.savedIp = self.savedRadioIp;
    l.rigLabel = (p2 && !p2->modelLabel().isEmpty()) ? p2->modelLabel().toNSString()
                                                      : rig.label.toNSString();

    // Firmware comes only from discovery's remembered record, so it is shown
    // only when that record is for the address the console shows.
    if (HL2Discovery *disc = [self engineDiscovery]) {
        const QVariantMap saved = disc->savedRadio();
        const QString ip = saved.value(QStringLiteral("ip")).toString();
        const int code = saved.value(QStringLiteral("codeVersion"), 0).toInt();
        NSString *shown = (l.running || l.p2Running) ? l.targetIp : l.savedIp;
        if (code > 0 && !ip.isEmpty() && ip == QString::fromNSString(shown)) {
            l.firmware = HL2Discovery::formatFirmware(
                saved.value(QStringLiteral("protocol"), 1).toInt(), code,
                saved.value(QStringLiteral("betaVersion"), 0).toInt()).toNSString();
        }
    }

    Prefs *pr = [self enginePrefs];
    l.autoConnectOnLaunch = pr && pr->autoStartOnLaunch()
                            && !qEnvironmentVariableIsSet("LYRA_SAFE");
    return l;
}

- (LyraDisplayReading *)consoleDisplay
{
    LyraDisplayReading *d = [LyraDisplayReading new];
    d.zoom = 1.0;
    d.waterfallLut = [NSData data];
    if (WdspEngine *we = [self engineDsp]) {
        d.spanHz = we->spanHz();
        d.iqRateHz = we->iqRateHz();
        d.zoom = we->zoom();
        d.txOwnsAnalyzer = we->txOwnsAnalyzer();
        d.passbandLowHz = we->passbandLowHz();
        d.passbandHighHz = we->passbandHighHz();
        d.passbandLowHzRx2 = we->passbandLowHzRx2();
        d.passbandHighHzRx2 = we->passbandHighHzRx2();
    }
    // copySpectrumRx2 returns 0 unless the RX2 analyzer is wanted (map §5).
    if (WdspEngine *we = [self engineDsp]) {
        d.rx2SpectrumAvailable = we->rx2SpectrumWanted();
        d.hoverRun = we->hoverHeard();
    }

    // Prefs defaults where there are no Prefs (EngineState.Display's).
    d.dbMin = -130.0;
    d.dbMax = -20.0;
    d.waterfallDbMin = -120.0;
    d.waterfallDbMax = -20.0;
    d.waterfallSpeed = 20;
    d.waterfallBaseRGB = 0x30B0FF;
    d.noiseFloorEnabled = YES;
    d.noiseFloorRGB = 0x78C88C;
    d.cursorReadout = YES;
    d.peakRGB = 0xFFBE5A;
    d.peakDecayDbps = 10.0;
    d.scrollStepHz = 1000;
    d.bandPlanSegments = YES;
    d.bandPlanLandmarks = YES;
    if (Prefs *pr = [self enginePrefs]) {
        // The live pairs: Prefs returns the TX pair while keyed (map H17).
        d.dbMin = pr->dbMin();
        d.dbMax = pr->dbMax();
        d.dbAuto = pr->dbAuto();
        d.waterfallDbMin = pr->waterfallDbMin();
        d.waterfallDbMax = pr->waterfallDbMax();
        d.waterfallDbAuto = pr->waterfallDbAuto();
        d.waterfallSpeed = pr->waterfallSpeed();
        d.waterfallPalette = pr->waterfallPalette();
        // As Waterfall::rebuildLut: an index past the presets selects the
        // custom ramp from waterfallColor, which the console builds itself.
        const int palette = pr->waterfallPalette();
        if (palette >= 0 && palette < lyra::palettes::names().count()) {
            const lyra::palettes::Lut &lut = lyra::palettes::lut(palette);
            static_assert(sizeof(lyra::palettes::Lut) == 256 * 3, "packed RGB LUT");
            d.waterfallLut = [NSData dataWithBytes:lut.data() length:sizeof(lyra::palettes::Lut)];
        }
        if (const auto base = lyra::color::parseRgb(pr->waterfallColor().toStdString()))
            d.waterfallBaseRGB = *base;
        d.peakEnabled = pr->peakEnabled();
        d.peakHoldSecs = pr->peakHoldSecs();
        d.peakDecayDbps = pr->peakDecayDbps();
        d.smoothing = pr->smoothing();
        d.gridLevel = pr->gridLevel();
        d.targetFps = pr->targetFps();
        d.noiseFloorEnabled = pr->noiseFloorEnabled();
        if (const auto nf = lyra::color::parseRgb(pr->noiseFloorColor().toStdString()))
            d.noiseFloorRGB = *nf;
        d.cursorReadout = pr->cursorReadout();
        d.peakShowAudioHz = pr->peakShowAudioHz();
        d.peakShowDb = pr->peakShowDb();
        if (const auto peak = lyra::color::parseRgb(pr->peakColor().toStdString()))
            d.peakRGB = *peak;
        d.scrollStepHz = pr->panScrollStepHz();
        d.round100 = pr->panRound100();
        d.stickyWheel = pr->vfoStickyWheel();
        d.bandPlanSegments = pr->bandPlanSegments();
        d.bandPlanLandmarks = pr->bandPlanLandmarks();
        d.bandPlanBeacons = pr->bandPlanBeacons();
        d.bandPlanEdges = pr->bandPlanEdges();
        d.bandPlanClassEdges = pr->bandPlanClassEdges();
        d.cbBandEnabled = pr->cbBandEnabled();
    }
    lyra::engine::EngineHost *host = [self engineHost];
    SpotStore *spots = host ? host->spotStore() : nullptr;
    d.showSpots = spots ? spots->showSpots() : NO;
    return d;
}

- (LyraOverlayReading *)consoleOverlaysCentreHz:(double)centreHz spanHz:(double)spanHz
{
    LyraOverlayReading *o = [LyraOverlayReading new];
    o.segments = @[];
    o.landmarks = @[];
    o.spots = @[];
    lyra::engine::EngineHost *host = [self engineHost];
    if (!host || spanHz <= 0) return o;

    const QString kLo = QStringLiteral("lo"), kHi = QStringLiteral("hi"),
                  kLabel = QStringLiteral("label"), kChannel = QStringLiteral("channel"),
                  kQsy = QStringLiteral("qsy"), kFreq = QStringLiteral("freq"),
                  kMode = QStringLiteral("mode"), kBeacon = QStringLiteral("beacon"),
                  kCall = QStringLiteral("call"), kFreqHz = QStringLiteral("freqHz"),
                  kMine = QStringLiteral("mine"), kKind = QStringLiteral("kind"),
                  kColor = QStringLiteral("color"), kAddedMs = QStringLiteral("addedMs"),
                  kCountry = QStringLiteral("country"), kWorked = QStringLiteral("worked"),
                  kNeed = QStringLiteral("need");

    if (BandPlan *plan = host->bandPlan()) {
        NSMutableArray<LyraSegmentReading *> *segments = [NSMutableArray array];
        for (const QVariant &v : plan->segments(centreHz, spanHz)) {
            const QVariantMap m = v.toMap();
            LyraSegmentReading *seg = [LyraSegmentReading new];
            seg.lowHz = m.value(kLo).toDouble();
            seg.highHz = m.value(kHi).toDouble();
            seg.label = m.value(kLabel).toString().toNSString();
            seg.channel = m.value(kChannel).toBool();
            seg.qsyHz = m.contains(kQsy) ? m.value(kQsy).toDouble() : NAN;
            const QString kind = m.value(kKind).toString();
            seg.kind = kind.toNSString();
            // Prefs keeps an override only while it differs from the default.
            const QString hex = m.value(kColor).toString();
            const auto picked = lyra::color::parseRgb(hex.toStdString());
            seg.overrideRGB = (picked
                               && hex.compare(Prefs::defaultBandPlanColor(kind), Qt::CaseInsensitive) != 0)
                ? static_cast<NSInteger>(*picked) : -1;
            [segments addObject:seg];
        }
        o.segments = segments;

        // Both groups: the console filters them by its own flags.
        NSMutableArray<LyraLandmarkReading *> *landmarks = [NSMutableArray array];
        for (const QVariant &v : plan->landmarks(centreHz, spanHz, true, true)) {
            const QVariantMap m = v.toMap();
            LyraLandmarkReading *mark = [LyraLandmarkReading new];
            mark.hz = m.value(kFreq).toDouble();
            mark.label = m.value(kLabel).toString().toNSString();
            mark.mode = m.value(kMode).toString().toNSString();
            mark.beacon = m.value(kBeacon).toBool();
            [landmarks addObject:mark];
        }
        o.landmarks = landmarks;
    }

    if (SpotStore *store = host->spotStore()) {
        NSMutableArray<LyraSpotReading *> *spots = [NSMutableArray array];
        o.spotDisplayMax = store->displayMax();
        for (const QVariant &v : store->spotsInSpan(centreHz, spanHz, /*applyDisplayMax=*/false)) {
            const QVariantMap m = v.toMap();
            LyraSpotReading *spot = [LyraSpotReading new];
            spot.call = m.value(kCall).toString().toNSString();
            spot.hz = m.value(kFreqHz).toDouble();
            spot.mine = m.value(kMine).toBool();
            spot.mode = m.value(kMode).toString().toNSString();
            spot.addedMs = m.value(kAddedMs).toDouble();
            spot.country = m.value(kCountry).toString().toNSString();
            spot.worked = m.value(kWorked).toBool();
            spot.need = m.value(kNeed).toInt();
            spot.text = m.value(QStringLiteral("text")).toString().toNSString();
            [spots addObject:spot];
        }
        o.spots = spots;
    }
    return o;
}

#pragma mark Spectrum

- (void)showRx2SpectrumOnOneAdc
{
    if (WdspEngine *we = [self engineDsp]) we->setRx2SpectrumOnOneAdc(true);
}

- (int)copySpectrumRx2Into:(float *)dst maxBins:(int)maxBins
{
    NSAssert([NSThread isMainThread], @"copySpectrumRx2Into must be called from the main thread");
    WdspEngine *we = [self engineDsp];
    if (!we || !dst || maxBins <= 0) return 0;
    return we->copySpectrumRx2(dst, maxBins);
}

- (int)copyWaterfallInto:(float *)dst maxBins:(int)maxBins
{
    NSAssert([NSThread isMainThread], @"copyWaterfallInto must be called from the main thread");
    WdspEngine *we = [self engineDsp];
    if (!we || !dst || maxBins <= 0) return 0;
    return we->copyWaterfallSpectrum(dst, maxBins);
}

#pragma mark Audio calls

- (void)setConsoleAudioStreaming:(BOOL)on
{
    if (WdspEngine *we = [self engineDsp]) we->setConsoleAudioStreaming(on);
}

- (void)setConsoleAudioBlockHandler:(LyraConsoleAudioBlockHandler)handler
{
    QObject::disconnect(sConsoleAudioBlock);
    QObject::disconnect(sConsoleReplayBlock);
    sConsoleReplayBlock = QMetaObject::Connection();
    sConsoleAudioBlock = QMetaObject::Connection();
    QObject::disconnect(sConsoleVoiceBlock);
    sConsoleVoiceBlock = QMetaObject::Connection();
    WdspEngine *we = [self engineDsp];
    if (!we || !handler) return;
    LyraConsoleAudioBlockHandler copy = [handler copy];
    // The context object lives on the main thread, so the engine's audio-thread emit is queued
    // and the handler runs on main. It copies out of the bytes before returning.
    auto deliver = [copy](const QByteArray &mono, int rateHz, BOOL voice) {
        copy(reinterpret_cast<const float *>(mono.constData()),
             static_cast<NSInteger>(mono.size() / int(sizeof(float))), rateHz, voice);
    };
    sConsoleAudioBlock = QObject::connect(
        we, &WdspEngine::tciAudioBlock, we,
        [deliver, we](const QByteArray &mono, int rateHz) {
            if (!we->bandReplay()) deliver(mono, rateHz, NO);   // then it is TCI's silence
        });
    sConsoleReplayBlock = QObject::connect(
        we, &WdspEngine::consoleReplayBlock, we,
        [deliver](const QByteArray &mono, int rateHz) { deliver(mono, rateHz, NO); });
    sConsoleVoiceBlock = QObject::connect(
        we, &WdspEngine::consoleVoiceBlock, we,
        [deliver](const QByteArray &mono, int rateHz) { deliver(mono, rateHz, YES); });
    [self addEngineConnection:sConsoleAudioBlock];
    [self addEngineConnection:sConsoleReplayBlock];
    [self addEngineConnection:sConsoleVoiceBlock];
}

- (void)setVolumeRx2:(double)volume { if (WdspEngine *we = [self engineDsp]) we->setVolumeRx2(volume); }
- (void)setMutedRx2:(BOOL)on { if (WdspEngine *we = [self engineDsp]) we->setMutedRx2(on); }
- (void)setBalance:(double)balance { if (WdspEngine *we = [self engineDsp]) we->setBalance(balance); }
- (void)setMonEnabled:(BOOL)on { if (WdspEngine *we = [self engineDsp]) we->setMonEnabled(on); }
- (void)setMonVolume:(double)volume { if (WdspEngine *we = [self engineDsp]) we->setMonVolume(volume); }
- (void)setAudioOutputDevice:(NSInteger)index
{
    if (WdspEngine *we = [self engineDsp]) we->setAudioOutputDevice(static_cast<int>(index));
}

#pragma mark DSP level calls

- (void)setNbStrength:(double)strength { if (WdspEngine *we = [self engineDsp]) we->setNbStrength(strength); }
- (void)setLmsStrength:(double)strength { if (WdspEngine *we = [self engineDsp]) we->setLmsStrength(strength); }
- (void)setAnfStrength:(double)strength { if (WdspEngine *we = [self engineDsp]) we->setAnfStrength(strength); }
- (void)setAepfEnabled:(BOOL)on { if (WdspEngine *we = [self engineDsp]) we->setAepfEnabled(on); }
- (void)setNpeMethod:(NSInteger)method
{
    if (WdspEngine *we = [self engineDsp]) we->setNpeMethod(static_cast<int>(method));
}
- (void)setSquelchThreshold:(double)threshold
{
    if (WdspEngine *we = [self engineDsp]) we->setSquelchThreshold(threshold);
}
- (void)setApfGainDb:(double)db { if (WdspEngine *we = [self engineDsp]) we->setApfGainDb(db); }
- (void)setBinDepth:(double)depth { if (WdspEngine *we = [self engineDsp]) we->setBinDepth(depth); }
- (void)setNnrMaskFloorDb:(double)db { if (WdspEngine *we = [self engineDsp]) we->setNnrMaskFloorDb(db); }
- (void)setNrMode:(NSInteger)mode { if (WdspEngine *we = [self engineDsp]) we->setNrMode(static_cast<int>(mode)); }
- (void)setNnrModel:(NSInteger)model
{
    if (WdspEngine *we = [self engineDsp]) we->setNnrModel(static_cast<int>(model));
}
- (void)setAgcThreshDb:(double)db { if (WdspEngine *we = [self engineDsp]) we->setAgcThreshDb(db); }
- (void)setAutoAgcThresh:(BOOL)on { if (WdspEngine *we = [self engineDsp]) we->setAutoAgcThresh(on); }
- (void)setAutoAgcMarginDb:(double)db
{
    if (WdspEngine *we = [self engineDsp]) we->setAutoAgcMarginDb(db);
}

#pragma mark Notch calls

- (NSArray<LyraNotchReading *> *)notches
{
    NSMutableArray<LyraNotchReading *> *list = [NSMutableArray array];
    if (WdspEngine *we = [self engineDsp]) {
        const QString kOffset = QStringLiteral("offsetHz"), kWidth = QStringLiteral("widthHz"),
                      kActive = QStringLiteral("active");
        for (const QVariant &v : we->notches()) {
            const QVariantMap m = v.toMap();
            LyraNotchReading *n = [LyraNotchReading new];
            n.offsetHz = m.value(kOffset).toDouble();
            n.widthHz = m.value(kWidth).toDouble();
            n.active = m.value(kActive).toBool();
            [list addObject:n];
        }
    }
    return list;
}

- (void)addNotch:(double)offsetHz width:(double)widthHz
{
    if (WdspEngine *we = [self engineDsp]) we->addNotch(offsetHz, widthHz);
}

- (void)moveNotch:(NSInteger)index offset:(double)offsetHz
{
    if (WdspEngine *we = [self engineDsp]) we->moveNotch(static_cast<int>(index), offsetHz);
}

- (void)setNotchWidth:(NSInteger)index width:(double)widthHz
{
    if (WdspEngine *we = [self engineDsp]) we->setNotchWidth(static_cast<int>(index), widthHz);
}

- (void)removeNotch:(NSInteger)index
{
    if (WdspEngine *we = [self engineDsp]) we->removeNotch(static_cast<int>(index));
}

#pragma mark Display calls

- (void)setCtuneCenterHz:(uint32_t)hz
{
    if (replayOf(self)) return;     // a recording's centre is where it is
    if (HL2Stream *st = [self engineStream]) st->setCtuneCenterHz(hz);
}

- (void)writeZoomPref:(double)zoom
{
    if (Prefs *pr = [self enginePrefs]) pr->setZoom(zoom);
}

- (void)writeFilterLowPref:(NSInteger)hz
{
    if (auto *br = replayOf(self)) return br->setFilterLow(static_cast<int>(hz));
    if (Prefs *pr = [self enginePrefs]) pr->setFilterLow(static_cast<int>(hz));
}

- (void)writeRxBandwidthPref:(NSInteger)hz
{
    if (auto *br = replayOf(self)) return br->setBandwidth(static_cast<int>(hz));
    if (Prefs *pr = [self enginePrefs]) pr->setRxBandwidth(static_cast<int>(hz));
}

- (void)writeDbMinPref:(double)db
{
    if (Prefs *pr = [self enginePrefs]) pr->setDbMin(db);
}

- (void)writeDbMaxPref:(double)db
{
    if (Prefs *pr = [self enginePrefs]) pr->setDbMax(db);
}

- (void)writeDbAutoPref:(BOOL)on
{
    if (Prefs *pr = [self enginePrefs]) pr->setDbAuto(on);
}

- (void)writeScrollStepPref:(NSInteger)hz
{
    if (Prefs *pr = [self enginePrefs]) pr->setPanScrollStepHz(static_cast<int>(hz));
}

- (void)writeRound100Pref:(BOOL)on
{
    if (Prefs *pr = [self enginePrefs]) pr->setPanRound100(on);
}

- (void)writePeakPrefEnabled:(BOOL)enabled holdSecs:(double)secs
{
    Prefs *pr = [self enginePrefs];
    if (!pr) return;
    if (enabled) pr->setPeakHoldSecs(secs);
    pr->setPeakEnabled(enabled);
}

- (void)writeSmoothingPref:(NSInteger)value
{
    if (Prefs *pr = [self enginePrefs]) pr->setSmoothing(static_cast<int>(value));
}

- (void)writeBandPlanSegmentsPref:(BOOL)on
{
    if (Prefs *pr = [self enginePrefs]) pr->setBandPlanSegments(on);
}

- (void)writeShowSpotsPref:(BOOL)on
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (SpotStore *spots = host ? host->spotStore() : nullptr) spots->setShowSpots(on);
}

- (void)writeSpotDisplayMax:(NSInteger)n
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (SpotStore *spots = host ? host->spotStore() : nullptr) spots->setDisplayMax(int(n));
}

- (void)writeStepPref:(NSInteger)hz rx2:(BOOL)rx2
{
    Prefs *pr = [self enginePrefs];
    if (!pr) return;
    if (rx2) pr->setVfoStepHzRx2(pr->modeRx2(), static_cast<int>(hz));
    else if (!replayOf(self)) pr->setVfoStepHz(pr->mode(), static_cast<int>(hz));
    // Prefs has no signal for the per-mode step, so say it changed here.
    LyraEngineChangeCallback cb = [self consoleChangeCallback];
    if (cb) cb(LyraEngineChangeDsp);
}

- (void)activateSpotCall:(NSString *)call
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (SpotStore *spots = host ? host->spotStore() : nullptr)
        spots->activate(QString::fromNSString(call));
}

- (void)setElevenRxOnly:(BOOL)on
{
    if (HL2Stream *st = [self engineStream]) st->setElevenRxOnly(on);
}

- (void)showElevenMeters { if (Prefs *pr = [self enginePrefs]) pr->setCbBandEnabled(true); }

- (void)setSplitFromSpots:(BOOL)on
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (SpotStore *spots = host ? host->spotStore() : nullptr) spots->setSplitFromSpots(on);
}

- (void)enableReplay { if (WdspEngine *we = [self engineDsp]) we->enableReplay(); }
- (void)pressReplay { if (WdspEngine *we = [self engineDsp]) we->pressReplay(); }
- (void)stopReplay { if (WdspEngine *we = [self engineDsp]) we->stopReplay(); }
- (NSInteger)replayBackSec { WdspEngine *we = [self engineDsp]; return we ? we->replayBackSec() : 0; }

- (NSArray<LyraSpotReading *> *)consoleAllSpots
{
    lyra::engine::EngineHost *host = [self engineHost];
    SpotStore *store = host ? host->spotStore() : nullptr;
    if (!store) return @[];
    const QString kCall = QStringLiteral("call"), kFreqHz = QStringLiteral("freqHz"),
                  kMode = QStringLiteral("mode"), kText = QStringLiteral("text"),
                  kAddedMs = QStringLiteral("addedMs"), kCountry = QStringLiteral("country"),
                  kWorked = QStringLiteral("worked"), kNeed = QStringLiteral("need"),
                  kSpotter = QStringLiteral("spotter"), kSkimHeard = QStringLiteral("skimHeard");
    NSMutableArray<LyraSpotReading *> *spots = [NSMutableArray array];
    for (const QVariant &v : store->allSpots()) {
        const QVariantMap m = v.toMap();
        LyraSpotReading *spot = [LyraSpotReading new];
        spot.call = m.value(kCall).toString().toNSString();
        spot.hz = m.value(kFreqHz).toDouble();
        spot.mode = m.value(kMode).toString().toNSString();
        spot.text = m.value(kText).toString().toNSString();
        spot.addedMs = m.value(kAddedMs).toDouble();
        spot.country = m.value(kCountry).toString().toNSString();
        spot.worked = m.value(kWorked).toBool();
        spot.need = m.value(kNeed).toInt();
        spot.spotter = m.value(kSpotter).toString().toNSString();
        spot.skimHeard = m.value(kSkimHeard).toBool();
        [spots addObject:spot];
    }
    return spots;
}

- (void)setSpotLogStatusCall:(NSString *)call hz:(double)hz status:(NSInteger)status
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (SpotStore *spots = host ? host->spotStore() : nullptr)
        spots->setLogStatus(QString::fromNSString(call), qint64(hz), int(status));
}

- (void)showRbnSpots:(nullable NSArray<LyraSpotReading *> *)spots
{
    lyra::engine::EngineHost *host = [self engineHost];
    SpotStore *store = host ? host->spotStore() : nullptr;
    if (!store) return;
    QVector<SpotStore::RbnSpot> list;
    list.reserve(qsizetype(spots.count));
    for (LyraSpotReading *spot in spots)
        list.append({QString::fromNSString(spot.call), qint64(spot.hz), QString::fromNSString(spot.text),
                     QString::fromNSString(spot.spotter), qint64(spot.addedMs)});
    store->showRbn(spots != nil, list);
}

#pragma mark Connection

- (void)connectRadio
{
    dropConsoleScan();
    [self connectRadioGeneration:++sConnectGeneration];
}

// One connect attempt: wait for the radio layer, leave a live session alone,
// clear a dead attempt, then find the radio by scanning (see connectRadio in
// LyraEngineFacade.h).
- (void)connectRadioGeneration:(quint64)generation
{
    if (generation != sConnectGeneration) return;  // superseded or cancelled
    sRadioWasInUse = false;
    lyra::engine::EngineHost *engineHost = [self engineHost];
    HL2Stream *st = [self engineStream];
    if (!engineHost || !st) return;
    lyra::engine::ConnectionController *conn = engineHost->connection();

    // create_rnet() runs after FFTW wisdom loads, and beginConnect refuses
    // ("radio layer not ready yet") until it has.  A launch-time connect gets
    // here first, so wait for the host to say the radio layer is up.
    if (!engineHost->radioLayerReady()) {
        qInfo("[console] connect: waiting for the radio layer");
        __weak LyraEngineFacade *weakSelf = self;
        QObject::connect(engineHost, &lyra::engine::EngineHost::radioLayerReadyChanged,
                         engineHost, [weakSelf, generation]() {
                             [weakSelf connectRadioGeneration:generation];
                         }, Qt::SingleShotConnection);
        return;
    }

    // A live session is left alone: then there is nothing to connect.  A P1
    // stream that is running without data is a dead attempt (the socket opens
    // before any radio contact) or a stalled one; beginConnect ignores a
    // running stream, so close it first.  (Protocol 2 is dropped.)
    if (st->isRunning()) {
        if (st->datagramsPerSec() > 0) return;
        st->close();
    }

    const auto rig = lyra::rig::registry::rig(lyra::rig::registry::activeRigId());
    const QString saved = QString::fromNSString(self.savedRadioIp);
    HL2Discovery *disc = [self engineDiscovery];
    // Protocol 2 is dropped: a P2 rig is handed to beginConnect, which opens
    // only the P1 stream.  The sweep below is P1-only.
    if (!disc || lyra::rig::capabilitiesFor(rig.family).protocol == 2) {
        conn->beginConnect(saved);
        return;
    }

    // The radio's address can change (DHCP, or the HL2's 169.254 fallback), so
    // find it where it is now, as Settings -> Hardware -> Scan does.  Open the
    // HL2 with the active rig's MAC as soon as it answers; otherwise, when the
    // sweep ends, the first other HL2, else the saved address (so the 8 s
    // watchdog and the console's timeout report it).
    struct Sweep {
        bool opened = false;
        QString ip, mac, board;
        int code = 0, beta = 0, numRxs = 0, protocol = 1;
        bool busy = false;
        bool found = false;
    };
    auto sweep = std::make_shared<Sweep>();
    const QString rigMac = rig.mac;
    auto open = [disc, conn, st](const QString &ip, const QString &mac, const QString &board,
                             int code, int beta, bool busy, int numRxs, int protocol) {
        dropConsoleScan();
        sRadioWasInUse = busy;
        if (busy) qWarning("[console] %s says another program is using it", qPrintable(ip));
        disc->rememberRadio(ip, mac, board, code, beta, busy, numRxs, protocol);
        // First connect ever: no rig is active until the next launch, and without
        // one the filter board stays off.  Load this radio's own TX values now.
        // Only an HL2 gets here.
        if (lyra::rig::registry::activeRigId().isEmpty())
            st->setTxCalRigId(lyra::rig::registry::ensureRig(mac, lyra::rig::RadioFamily::Hl2,
                                                            QString(), ip));
        qWarning("[console] scan found %s (%s) — connecting", qPrintable(ip), qPrintable(mac));
        conn->beginConnect(ip);
    };
    sConsoleScanFound = QObject::connect(disc, &HL2Discovery::radioFound, engineHost,
        [sweep, rigMac, generation, open](const QString &ip, const QString &mac,
                                          const QString &board, int code, int beta,
                                          bool busy, int numRxs, int protocol) {
            if (generation != sConnectGeneration || sweep->opened) return;
            if (protocol != 1 || lyra::rig::registry::familyForBoardName(board)
                                     != lyra::rig::RadioFamily::Hl2)
                return;
            if (rigMac.isEmpty() || mac.compare(rigMac, Qt::CaseInsensitive) == 0) {
                sweep->opened = true;
                open(ip, mac, board, code, beta, busy, numRxs, protocol);
                return;
            }
            if (!sweep->found) {
                *sweep = Sweep{false, ip, mac, board, code, beta, numRxs, protocol, busy, true};
            }
        });
    sConsoleScanDone = QObject::connect(disc, &HL2Discovery::scanFinished, engineHost,
        [sweep, generation, open, conn, saved](int) {
            if (generation != sConnectGeneration || sweep->opened) return;
            sweep->opened = true;
            if (sweep->found) {
                open(sweep->ip, sweep->mac, sweep->board, sweep->code, sweep->beta,
                     sweep->busy, sweep->numRxs, sweep->protocol);
                return;
            }
            dropConsoleScan();
            qWarning("[console] scan found no HL2 — trying saved %s", qPrintable(saved));
            conn->beginConnect(saved);
        });
    disc->scan(1.5, 2, 1);
}

- (BOOL)radioWasInUse { return sRadioWasInUse; }

- (void)disconnectRadio
{
    // Cancels a connect still waiting for the radio layer or the sweep.
    [self cancelConsoleConnect];
    if (HL2Stream *st = [self engineStream])
        st->close();
}

#pragma mark Receiver calls

- (BOOL)requireJumpAllowedFromHz:(uint32_t)fromHz toHz:(uint32_t)toHz
{
    HL2Stream *st = [self engineStream];
    return st ? !st->txBlocksJumpFrom(fromHz, toHz) : YES;
}

- (void)stopTxForBlockedJump
{
    if (HL2Stream *st = [self engineStream]) st->stopTxForBlockedJump();
}

- (void)setRx2FreqHz:(uint32_t)hz
{
    if (HL2Stream *st = [self engineStream]) st->setRx2FreqHz(hz);
}

- (void)setSubEnabled:(BOOL)on
{
    if (HL2Stream *st = [self engineStream]) st->setSubEnabled(on);
}

- (void)setFocusedRx:(NSInteger)rx
{
    if (HL2Stream *st = [self engineStream]) st->setFocusedRx(static_cast<int>(rx));
}

- (void)setRptActive:(BOOL)on
{
    if (HL2Stream *st = [self engineStream]) st->setRptActive(on);
}

- (void)setRitEnabled:(BOOL)on
{
    if (HL2Stream *st = [self engineStream]) st->setRitEnabled(on);
}

- (void)setXitEnabled:(BOOL)on
{
    if (HL2Stream *st = [self engineStream]) st->setXitEnabled(on);
}

- (void)setRitOffsetHz:(NSInteger)hz
{
    if (HL2Stream *st = [self engineStream]) st->setRitOffsetHz(static_cast<int>(hz));
}

- (void)setXitOffsetHz:(NSInteger)hz
{
    if (HL2Stream *st = [self engineStream]) st->setXitOffsetHz(static_cast<int>(hz));
}

- (void)nudgeRitOffsetHz:(NSInteger)delta
{
    if (HL2Stream *st = [self engineStream])
        st->setRitOffsetHz(st->ritOffsetHz() + static_cast<int>(delta));
}

- (void)nudgeXitOffsetHz:(NSInteger)delta
{
    if (HL2Stream *st = [self engineStream])
        st->setXitOffsetHz(st->xitOffsetHz() + static_cast<int>(delta));
}

- (void)setCtuneEnabled:(BOOL)on
{
    if (HL2Stream *st = [self engineStream]) st->setCtuneEnabled(on);
}

- (void)setReceiverMode:(NSString *)mode
{
    if (auto *br = replayOf(self)) return br->setMode(QString::fromNSString(mode));
    if (Prefs *pr = [self enginePrefs]) pr->setMode(QString::fromNSString(mode));
}

- (void)setReceiverModeRx2:(NSString *)mode
{
    if (Prefs *pr = [self enginePrefs]) pr->setModeRx2(QString::fromNSString(mode));
}

- (void)setRxBandwidth:(NSInteger)hz
{
    if (auto *br = replayOf(self)) return br->setBandwidth(static_cast<int>(hz));
    if (Prefs *pr = [self enginePrefs]) pr->setRxBandwidth(static_cast<int>(hz));
}

- (void)setRx2Bandwidth:(NSInteger)hz
{
    if (Prefs *pr = [self enginePrefs]) pr->setRx2Bandwidth(static_cast<int>(hz));
}

- (void)setBwLocked:(BOOL)on
{
    if (Prefs *pr = [self enginePrefs]) pr->setBwLocked(on);
}

- (void)recallBand:(NSString *)name defaultHz:(uint32_t)defaultHz rx2:(BOOL)rx2
{
    HL2Stream *st = [self engineStream];
    if (!st || st->bandReplayRefuses()) return;
    const QString band = QString::fromNSString(name);
    const int def = static_cast<int>(defaultHz);
    BandMemory *bm = [self engineBandMemory];
    if (rx2) {
        const int f = bm ? bm->recallFreq(band, static_cast<int>(st->rx2FreqHz()), def, true) : def;
        st->setRx2FreqHz(static_cast<quint32>(f > 0 ? f : def));
        st->setSubEnabled(true);
        if (bm) bm->applyRx2Band(band);
        return;
    }
    // A band chip takes RX1 from a GEN slot first (BandPanel.qml tuneRx1), so
    // the slot does not follow the dial to the new band.
    lyra::engine::EngineHost *host = [self engineHost];
    if (lyra::ui::GenSlots *gen = host ? host->genSlots() : nullptr) gen->deactivate();
    const int f = bm ? bm->recallFreq(band, static_cast<int>(st->rx1FreqHz()), def, false) : def;
    st->setRx1FreqHz(static_cast<quint32>(f > 0 ? f : def));
}

- (void)setDspFunction:(NSString *)name enabled:(BOOL)on
{
    WdspEngine *we = [self engineDsp];
    if (!we) return;
    if ([name isEqualToString:@"NB"]) we->setNbEnabled(on);
    else if ([name isEqualToString:@"BIN"]) we->setBinEnabled(on);
    else if ([name isEqualToString:@"NR"]) we->setNrEnabled(on);
    else if ([name isEqualToString:@"NNR"]) we->setNnrEnabled(on);
    else if ([name isEqualToString:@"ANF"]) we->setAnfEnabled(on);
    else if ([name isEqualToString:@"LMS"]) we->setLmsEnabled(on);
    else if ([name isEqualToString:@"SQ"]) we->setSquelchEnabled(on);
    else if ([name isEqualToString:@"APF"]) we->setApfEnabled(on);
    else if ([name isEqualToString:@"NF"]) we->setNotchEnabled(on);
    else if ([name isEqualToString:@"SNB"]) we->setSnbEnabled(on);
}

#pragma mark App

- (void)quitApplication
{
    QCoreApplication::quit();
}

@end
