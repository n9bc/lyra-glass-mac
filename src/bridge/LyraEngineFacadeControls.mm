// Lyra — the facade's Controls category: receive-side and settings controls
// the native console added after the M4 engine maps (front end, propagation,
// profiles, rack bypass, captured-profile NR, transmit levels, top-bar tools
// and apps, recorder, zero beat), transmit, which goes only
// through TxController (src/engine), and the MCP badge (the MCP server and
// its transmit guard).  See LyraEngineFacade.h.  Main thread
// only.  Compiled with ARC (see CMakeLists.txt).

#import "bridge/LyraEngineFacade.h"
#import "bridge/LyraEngineFacade+Internal.h"

#include "appsstore.h"
#include "combinatormodel.h"
#include "engine/EngineHost.h"
#include "engine/TxController.h"
#include "eqmodel.h"
#include "hl2_stream.h"
#include "mcp/McpServer.h"
#include "mcp/McpTxGuard.h"
#include "platemodel.h"
#include "prefs.h"
#include "profile/ProfileManager.h"
#include "recorder/RecorderEngine.h"
#include "solarservice.h"
#include "speechmodel.h"
#include "wdsp_engine.h"
#include "wire/P2RxBridge.h"

#include <QDebug>
#include <QElapsedTimer>
#include <QObject>
#include <QString>

#include <algorithm>
#include <cmath>

using lyra::dsp::WdspEngine;
using lyra::engine::TxController;
using lyra::ipc::HL2Stream;
using lyra::mcp::McpServer;
using lyra::mcp::TxGuard;
using lyra::profile::ProfileManager;
using lyra::solar::Rating;
using lyra::solar::SolarService;
using lyra::ui::CombinatorModel;
using lyra::ui::EqModel;
using lyra::recorder::RecorderEngine;
using lyra::ui::PlateModel;
using lyra::ui::Prefs;
using lyra::ui::SpeechModel;
using lyra::wire::P2RxBridge;
using lyra::engine::txrules::Refusal;
using lyra::engine::txrules::heldKeyText;
using lyra::engine::txrules::operatorText;

namespace {

// A feed number ("143", " 7 ", "N/A", "") as an integer, or -1.
NSInteger feedNumber(const QString &raw)
{
    bool ok = false;
    const double v = raw.trimmed().toDouble(&ok);
    return ok && std::isfinite(v) ? static_cast<NSInteger>(std::lround(v)) : -1;
}

NSInteger ratingCode(Rating r)
{
    switch (r) {
    case Rating::Good: return 1;
    case Rating::Fair: return 2;
    case Rating::Poor: return 3;
    case Rating::Unknown: break;
    }
    return 0;
}

// The P2 bridge only while its session runs (ActiveFrontEndModel::p2Active).
// Protocol 2 is dropped and the console build has no P2 bridge (it was
// MainWindow's, 1a.5c), so there is never one; the P2 branches go in Phase 5.
P2RxBridge *runningP2Bridge(LyraEngineFacade *)
{
    return nullptr;
}

// The console's tool labels and the panel names behind them, in top-bar order.
// Every one opens as a native panel (NativePanels); the names were the Qt
// docks' and stay as the panels' keys.
// `bench` marks the transmit-side panels (PureSignal, Amp): listed so the chip
// can say why it is off, never opened from the console until the M5b bench.
struct ToolDock {
    const char *label;
    const char *dock;
    bool bench;
};
constexpr ToolDock kToolDocks[] = {
    // The rack panels (top bar Speech … RX EQ), not listed as tools.
    {"Speech", "txspeech", false},
    {"EQ", "txeq", false},
    {"Combinator", "txcombinator", false},
    {"Plating", "txplate", false},
    {"RX EQ", "rxeq", false},
    {"Tuner", "tuner", false},
    {"CW Decoder", "cwdecoder", false},
    {"QSO", "qsotracker", false},
    {"PureSignal", "ps", true},
    {"Amp", "ampview", true},
    {"QRV", "qrv", false},
    {"Freq cal", "freqcal", false},
    // The keying panels the deck's keyer strip opens (they key the radio).
    {"Voice Keyer", "voicekeyer", true},
    {"CW", "cwconsole", true},
};

const ToolDock *toolForLabel(const QString &label)
{
    for (const ToolDock &t : kToolDocks)
        if (label == QLatin1String(t.label)) return &t;
    return nullptr;
}

bool isRackPanel(const ToolDock &t)
{
    for (const char *r : {"txspeech", "txeq", "txcombinator", "txplate", "rxeq"})
        if (qstrcmp(t.dock, r) == 0) return true;
    return false;
}

// The console's TxController: the host's, the one the MCP transmit guard also
// keys through and watches, so the guard sees every console press.
TxController *txController(lyra::engine::EngineHost *host)
{
    return host ? host->txController() : nullptr;
}

// The MCP server's transmit guard; null without a host, a server or a guard.
TxGuard *mcpGuard(lyra::engine::EngineHost *host)
{
    McpServer *mcp = host ? host->mcp() : nullptr;
    return mcp ? mcp->txGuard() : nullptr;
}

// App shortcut names live in QSettings; the console re-reads its state on
// every engine change (meters included), so keep them for two seconds.
const QVector<lyra::AppShortcut> &cachedApps()
{
    static QVector<lyra::AppShortcut> apps;
    static QElapsedTimer age;
    if (!age.isValid() || age.elapsed() > 2000) {
        apps = lyra::AppShortcuts::load();
        age.restart();
    }
    return apps;
}

// LyraControlsReading's refusedPresses.  Main thread only.
NSInteger refusedPresses = 0;

// Whether a line of the stream's log is a press of the operator's at a time when
// keying is refused.  A refusal that says what the last one did has no signal of
// its own, and neither has a KEY jack or foot switch.  If the wording changes there,
// a refusal is only not shown again.
bool isRefusedPress(const QString &line)
{
    using namespace lyra::engine::txrules;
    if (line.startsWith(QLatin1String("key-jack status bits: PTT=1"))) {
        // A paddle sends one for every element.
        static QElapsedTimer since;
        if (since.isValid() && since.elapsed() < 1000) return false;
        since.start();
        return true;
    }
    const QLatin1String blocked("TX: keying BLOCKED (");
    if (!line.startsWith(blocked)) return false;
    const QStringView source = QStringView(line).mid(blocked.size());
    // As HL2Stream::noteKeyRefused: nobody pressed anything for these.
    return !source.startsWith(QLatin1String(sourceName(Source::Mcp)))
        && !source.startsWith(QLatin1String(sourceName(Source::WaterfallId)));
}

}  // namespace

@implementation LyraPropagationReading
@end

@implementation LyraControlsReading
@end

@implementation LyraEngineFacade (Controls)

- (void)connectControlsSignals
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (!host) return;
    __weak LyraEngineFacade *weakSelf = self;
    auto fire = [weakSelf](LyraEngineChange group) {
        LyraEngineFacade *s = weakSelf;
        LyraEngineChangeCallback cb = [s consoleChangeCallback];
        if (cb) cb(group);
    };
#define LYRA_CTRL_CHANGE(obj, signal, group)                                  \
    if (obj) [self addEngineConnection:QObject::connect(                     \
        obj, signal, obj, [fire]() { fire(group); })]

    LYRA_CTRL_CHANGE(host->solar(), &SolarService::dataChanged, LyraEngineChangePropagation);

    const LyraEngineChange session = LyraEngineChangeSession;
    LYRA_CTRL_CHANGE(host->txEqModel(), &EqModel::bypassChanged, session);
    LYRA_CTRL_CHANGE(host->rxEqModel(), &EqModel::bypassChanged, session);
    LYRA_CTRL_CHANGE(host->speechModel(), &SpeechModel::changed, session);
    LYRA_CTRL_CHANGE(host->combinatorModel(), &CombinatorModel::bypassChanged, session);
    LYRA_CTRL_CHANGE(host->plateModel(), &PlateModel::bypassChanged, session);
    LYRA_CTRL_CHANGE([self engineProfiles], &ProfileManager::namesChanged, session);

    const LyraEngineChange dsp = LyraEngineChangeDsp;
    WdspEngine *we = [self engineDsp];
    LYRA_CTRL_CHANGE(we, &WdspEngine::noiseCaptureChanged, dsp);
    LYRA_CTRL_CHANGE(we, &WdspEngine::noiseApplyChanged, dsp);
    LYRA_CTRL_CHANGE(we, &WdspEngine::noiseSettingsChanged, dsp);
    LYRA_CTRL_CHANGE(we, &WdspEngine::noiseTuningChanged, dsp);
    LYRA_CTRL_CHANGE(we, &WdspEngine::noiseProfilesChanged, dsp);
    LYRA_CTRL_CHANGE(we, &WdspEngine::zeroBeatChanged, dsp);
    LYRA_CTRL_CHANGE([self enginePrefs], &Prefs::zeroBeatMarkersChanged, dsp);
    LYRA_CTRL_CHANGE([self enginePrefs], &Prefs::spaceBarPttEnabledChanged, LyraEngineChangeRadio);

    LYRA_CTRL_CHANGE(host->recorder(), &RecorderEngine::recordingChanged, session);
    LYRA_CTRL_CHANGE(host->recorder(), &RecorderEngine::elapsed, session);
    LYRA_CTRL_CHANGE([self engineStream], &HL2Stream::paEnabledChanged, LyraEngineChangeRadio);
    LYRA_CTRL_CHANGE([self engineStream], &HL2Stream::psArmedChanged, LyraEngineChangeRadio);
    LYRA_CTRL_CHANGE([self engineStream], &HL2Stream::swrProtectTrippedChanged, LyraEngineChangeRadio);
    LYRA_CTRL_CHANGE([self engineStream], &HL2Stream::swrProtectReasonChanged, LyraEngineChangeRadio);
    LYRA_CTRL_CHANGE([self engineStream], &HL2Stream::keyRefusedTextChanged, LyraEngineChangeRadio);
    LYRA_CTRL_CHANGE([self engineStream], &HL2Stream::cwStopTextChanged, LyraEngineChangeRadio);
    if (HL2Stream *st = [self engineStream]) {
        auto refused = [fire, st] {
            if (st->keyRefusedText().isEmpty()) return;
            ++refusedPresses;
            fire(LyraEngineChangeRadio);
        };
        [self addEngineConnection:QObject::connect(st, &HL2Stream::logLine, st, [refused](const QString &line) {
            if (isRefusedPress(line)) refused();
        })];
        // The console's own presses, the Space bar's too, are refused without a line in that log.
        if (TxController *tx = txController(host))
            [self addEngineConnection:QObject::connect(tx, &TxController::pressed, st, [refused, host](TxController::Press p) {
                TxGuard *guard = mcpGuard(host);
                if (p != TxController::Press::PttUp && !(guard && guard->inOwnPress())) refused();
            })];
    }
    LYRA_CTRL_CHANGE(txController(host), &TxController::liveChanged, LyraEngineChangeRadio);

    // The MCP badge: the server listening, its last client and its transmit
    // switch; the guard keying, ending or stopped.  The countdown has no
    // signal: the console re-reads on its meter ticks and once a second while
    // MCP is keyed (LiveRadioBackend.tick).
    LYRA_CTRL_CHANGE(host->mcp(), &McpServer::statusChanged, session);
    TxGuard *guard = mcpGuard(host);
    LYRA_CTRL_CHANGE(guard, &TxGuard::changed, LyraEngineChangeRadio);
#undef LYRA_CTRL_CHANGE
}

#pragma mark Reads

- (LyraPropagationReading *)consolePropagation
{
    LyraPropagationReading *p = [LyraPropagationReading new];
    p.sfi = p.aIndex = p.kIndex = -1;
    p.bands = @[];
    p.ratings = @[];
    p.updated = @"";
    p.error = @"";
    lyra::engine::EngineHost *host = [self engineHost];
    SolarService *solar = host ? host->solar() : nullptr;
    if (!solar) return p;
    const auto &d = solar->data();
    p.valid = d.valid;
    p.daylight = solar->isDaylight();
    p.sfi = feedNumber(d.sfi);
    p.aIndex = feedNumber(d.aindex);
    p.kIndex = feedNumber(d.kindex);
    p.updated = d.updated.trimmed().toNSString();
    p.error = d.error.toNSString();
    NSMutableArray<NSString *> *bands = [NSMutableArray array];
    NSMutableArray<NSNumber *> *ratings = [NSMutableArray array];
    for (const QString &band : SolarService::bands()) {
        [bands addObject:band.toNSString()];
        [ratings addObject:@(ratingCode(solar->ratingForBand(band)))];
    }
    p.bands = bands;
    p.ratings = ratings;
    return p;
}

- (LyraControlsReading *)consoleControls
{
    LyraControlsReading *c = [LyraControlsReading new];
    c.profileNames = @[];
    c.voiceNames = @[];
    c.noiseCaptureSeconds = 5;
    c.noiseStrength = c.noiseFloorDb = c.noiseSmoothing = NAN;
    c.noiseProfileNames = @[];
    c.noiseProfileInfos = @[];
    c.noiseProfileRateMatches = @[];
    c.noiseActiveProfile = @"";
    c.mcpTxKind = @"";
    c.mcpTxBlockReason = @"";
    c.mcpLastClient = @"";
    if (ProfileManager *pm = [self engineProfiles]) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (const QString &n : pm->names()) [names addObject:n.toNSString()];
        c.profileNames = names;
        NSMutableArray<NSString *> *voices = [NSMutableArray array];
        for (const QString &n : pm->voices()) [voices addObject:n.toNSString()];
        c.voiceNames = voices;
    }
    if (lyra::engine::EngineHost *host = [self engineHost]) {
        if (SpeechModel *m = host->speechModel())
            c.speechOn = m->gateEnabled() || m->agcEnabled() || m->deessEnabled();
        if (EqModel *m = host->txEqModel()) c.txEqOn = !m->bypass();
        if (CombinatorModel *m = host->combinatorModel()) c.combinatorOn = !m->bypass();
        if (PlateModel *m = host->plateModel()) c.plateOn = !m->bypass();
        if (EqModel *m = host->rxEqModel()) {
            c.rxEqAvailable = YES;
            c.rxEqOn = !m->bypass();
        }
    }
    if (WdspEngine *we = [self engineDsp]) {
        c.noiseCapturing = we->noiseCapturing();
        c.noiseCaptureProgress = we->noiseCaptureProgress();
        c.noiseProfileValid = we->noiseProfileValid();
        c.noiseApplyEnabled = we->noiseApplyEnabled();
        c.noiseCaptureSeconds = we->noiseCaptureSeconds();
        c.noiseStrength = we->noiseStrength();
        c.noiseFloorDb = we->noiseFloorDb();
        c.noiseSmoothing = we->noiseSmoothing();
        c.noiseFftSize = we->noiseFftSize();
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        NSMutableArray<NSString *> *infos = [NSMutableArray array];
        NSMutableArray<NSNumber *> *matches = [NSMutableArray array];
        const int rate = we->sampleRate();
        for (const QString &n : we->noiseProfiles()) {
            [names addObject:n.toNSString()];
            [infos addObject:we->noiseProfileInfo(n).toNSString()];
            [matches addObject:@(we->noiseProfileRate(n) == rate)];
        }
        c.noiseProfileNames = names;
        c.noiseProfileInfos = infos;
        c.noiseProfileRateMatches = matches;
        c.noiseActiveProfile = we->noiseActiveProfile().toNSString();
        c.zeroBeatActive = we->zeroBeatActive();
        c.zeroBeatValid = we->zeroBeatValid();
        c.zeroBeatOffsetHz = we->zeroBeatOffsetHz();
    }
    if (Prefs *pr = [self enginePrefs]) {
        c.zeroBeatOn = pr->zeroBeatMarkers();
        c.spaceBarPtt = pr->spaceBarPttEnabled();
    }

    NSMutableArray<NSString *> *tools = [NSMutableArray array];
    NSMutableArray<NSString *> *open = [NSMutableArray array];
    if (lyra::engine::EngineHost *host = [self engineHost]) {
        HL2Stream *st = [self engineStream];
        // Open panels are the native ones (NativePanels.mergeOpen adds them).
        for (const ToolDock &t : kToolDocks) {
            if (!isRackPanel(t)) [tools addObject:@(t.label)];
        }
        if (TxController *tx = txController(host)) c.txLive = tx->live();
        if (st) c.paEnabled = st->paEnabled();
        c.swrTripReason = (st && st->swrProtectTripped())
            ? (st->swrProtectReason().isEmpty() ? @"SWR" : st->swrProtectReason().toNSString())
            : @"";
        const QString refused = st ? st->keyRefusedText() : QString();
        c.keyRefusedText = refused.toNSString();
        c.keyRefusedByKey = !refused.isEmpty()
            && (refused == QLatin1String(operatorText(Refusal::KeyHeld))
                || refused == QLatin1String(heldKeyText()));
        c.refusedPresses = refusedPresses;
        c.cwStopText = st ? st->cwStopText().toNSString() : @"";
        if (RecorderEngine *r = host->recorder()) {
            c.recorderAvailable = YES;
            c.recording = r->isRecording();
            c.recordingSeconds = static_cast<double>(r->elapsedMs()) / 1000.0;
        }
        if (McpServer *mcp = host->mcp()) {
            c.mcpRunning = mcp->isListening();
            c.mcpAllowTransmit = mcp->allowTransmit();
            c.mcpLastClient = mcp->lastClient().toNSString();
        }
        if (TxGuard *g = mcpGuard(host)) {
            c.mcpTxKeyed = g->keyed();
            c.mcpTxOnAir = g->onAir();
            c.mcpTxKind = lyra::mcp::txKindLabel(g->kind()).toNSString();
            c.mcpTxSecondsLeft = g->secondsLeft();
            c.mcpTxBlocked = g->blocked();
            c.mcpTxBlockReason = g->blockReason().toNSString();
        }
    }
    c.toolNames = tools;
    c.openToolNames = open;
    NSMutableArray<NSString *> *apps = [NSMutableArray array];
    for (const auto &e : cachedApps()) {
        if (e.path.trimmed().isEmpty()) continue;
        const QString label = lyra::AppShortcuts::displayName(e);
        if (!label.isEmpty()) [apps addObject:label.toNSString()];
    }
    c.appNames = apps;
    return c;
}

- (void)refreshPropagation
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (SolarService *solar = host ? host->solar() : nullptr) solar->refresh();
}

#pragma mark Front end

- (void)setFrontEndValueDb:(NSInteger)db
{
    if (P2RxBridge *p2 = runningP2Bridge(self))
        p2->setRxAttenuationDb(static_cast<int>(db));
    else if (HL2Stream *st = [self engineStream])
        st->setLnaGainDb(static_cast<int>(db));
}

- (void)setFrontEndAuto:(BOOL)on
{
    if (P2RxBridge *p2 = runningP2Bridge(self))
        p2->setAutoStep(on);
    else if (HL2Stream *st = [self engineStream])
        st->setAutoLna(on);
}

- (void)setRxInputPort:(NSInteger)port
{
    if (HL2Stream *st = [self engineStream])
        st->setHl2RxPort(port == 2 ? 2 : 0);
}

#pragma mark Profiles and rack

- (void)loadProfileNamed:(NSString *)name
{
    if (ProfileManager *pm = [self engineProfiles])
        pm->loadByUser(QString::fromNSString(name));
}

- (void)saveActiveProfile
{
    if (ProfileManager *pm = [self engineProfiles]) {
        if (!pm->activeName().isEmpty()) pm->saveActive();
    }
}

- (void)setRackStage:(NSString *)name enabled:(BOOL)on
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (!host) return;
    const QString n = QString::fromNSString(name);
    if (n == QLatin1String("Speech")) {
        if (SpeechModel *m = host->speechModel()) {
            m->setGateEnabled(on);
            m->setAgcEnabled(on);
            m->setDeessEnabled(on);
        }
    } else if (n == QLatin1String("EQ")) {
        if (EqModel *m = host->txEqModel()) m->setBypass(!on);
    } else if (n == QLatin1String("Combinator")) {
        if (CombinatorModel *m = host->combinatorModel()) m->setBypass(!on);
    } else if (n == QLatin1String("Plating")) {
        if (PlateModel *m = host->plateModel()) m->setBypass(!on);
    } else if (n == QLatin1String("RX EQ")) {
        if (EqModel *m = host->rxEqModel()) m->setBypass(!on);
    }
}

#pragma mark Captured-profile NR

- (void)toggleNoiseCapture
{
    WdspEngine *we = [self engineDsp];
    if (!we) return;
    if (we->noiseCapturing()) we->cancelNoiseCapture();
    else we->startNoiseCaptureDefault();
}

- (void)setNoiseCaptureSeconds:(double)seconds
{
    if (WdspEngine *we = [self engineDsp]) we->setNoiseCaptureSeconds(seconds);
}

- (void)setNoiseApply:(BOOL)on
{
    if (WdspEngine *we = [self engineDsp]) we->setNoiseApply(on);
}

- (void)setNoiseStrength:(double)strength
{
    if (WdspEngine *we = [self engineDsp]) we->setNoiseStrength(strength);
}

- (void)setNoiseFloorDb:(double)db
{
    if (WdspEngine *we = [self engineDsp]) we->setNoiseFloorDb(db);
}

- (void)setNoiseSmoothing:(double)smoothing
{
    if (WdspEngine *we = [self engineDsp]) we->setNoiseSmoothing(smoothing);
}

- (void)setNoiseFftSize:(NSInteger)size
{
    if (WdspEngine *we = [self engineDsp]) we->setNoiseFftSize(static_cast<int>(size));
}

- (BOOL)saveNoiseProfileNamed:(NSString *)name
{
    WdspEngine *we = [self engineDsp];
    return we && name && we->saveNoiseProfile(QString::fromNSString(name));
}

- (BOOL)loadNoiseProfileNamed:(NSString *)name
{
    WdspEngine *we = [self engineDsp];
    return we && name && we->loadNoiseProfile(QString::fromNSString(name));
}

#pragma mark Transmit levels (settings; none keys)

- (void)setTxDrivePct:(NSInteger)pct
{
    const long p = std::clamp<long>(static_cast<long>(pct), 0, 100);
    if (HL2Stream *st = [self engineStream])
        st->setTxDriveLevel(static_cast<int>(std::lround(p * 255.0 / 100.0)));
}

- (void)setTuneDrivePercent:(NSInteger)pct
{
    if (Prefs *pr = [self enginePrefs])
        pr->setTuneDrivePct(std::clamp<int>(static_cast<int>(pct), 0, 100));
}

- (void)setTxMicGainDb:(double)db
{
    if (!std::isfinite(db)) return;
    if (HL2Stream *st = [self engineStream]) st->setMicGainDb(db);
}

#pragma mark Top-bar tools, apps, recorder, zero beat

- (void)toggleToolPanel:(NSString *)name
{
    // Every tool opens as a native panel first (LyraEngineFacade+Engine.swift);
    // the Qt docks this used to open went with MainWindow (1a.5c).
    qInfo().noquote() << "[console] no native panel for tool" << QString::fromNSString(name);
}

- (void)launchAppNamed:(NSString *)name
{
    const QString wanted = QString::fromNSString(name);
    for (const auto &e : lyra::AppShortcuts::load()) {
        if (e.path.trimmed().isEmpty() || lyra::AppShortcuts::displayName(e) != wanted) continue;
        QString msg;
        lyra::AppShortcuts::launch(e, &msg);
        if (!msg.isEmpty()) qInfo().noquote() << "[apps]" << msg;
        return;
    }
}

- (void)toggleRecording
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (RecorderEngine *r = host ? host->recorder() : nullptr) r->toggle();
}

- (void)setZeroBeatOn:(BOOL)on
{
    if (Prefs *pr = [self enginePrefs]) pr->setZeroBeatMarkers(on);
    if (WdspEngine *we = [self engineDsp]) we->setZeroBeatEnabled(on);
}

- (void)setHoverListenOn:(BOOL)on
{
    if (WdspEngine *we = [self engineDsp]) we->setHoverListenEnabled(on);
}

- (void)startHoverListenRx2:(BOOL)rx2 offsetHz:(double)hz run:(uint32_t)run
{
    if (WdspEngine *we = [self engineDsp]) we->startHoverListen(rx2, hz, run);
}

- (void)moveHoverListenToOffsetHz:(double)hz
{
    if (WdspEngine *we = [self engineDsp]) we->moveHoverListen(hz);
}

- (void)stopHoverListenRun:(uint32_t)run
{
    if (WdspEngine *we = [self engineDsp]) we->endHoverListen(run);
}

#pragma mark Transmit (TxController)

- (void)txPress:(NSString *)press
{
    TxController *tx = txController([self engineHost]);
    if (!tx) return;
    const QString p = QString::fromNSString(press);
    if (p == QLatin1String("MOX")) tx->press(TxController::Press::Mox);
    else if (p == QLatin1String("TUN")) tx->press(TxController::Press::Tune);
    else if (p == QLatin1String("2-Tone")) tx->press(TxController::Press::TwoTone);
    else if (p == QLatin1String("VOX")) tx->press(TxController::Press::Vox);
    else if (p == QLatin1String("PTT down")) tx->press(TxController::Press::PttDown);
    else if (p == QLatin1String("PTT up")) tx->press(TxController::Press::PttUp);
}

- (void)setConsoleTxLive:(BOOL)on
{
    if (TxController *tx = txController([self engineHost])) tx->setLive(on);
}

- (NSString *)cwKeyerRefusal
{
    using namespace lyra::engine::txrules;
    HL2Stream *st = [self engineStream];
    if (!st) return @"the engine is not running";
    if (const Refusal why = st->keyDownRefusal(Source::CwKeyer); why != Refusal::None) {
        const char *words = operatorText(why);
        return @(*words ? words : reasonText(why));
    }
    // The keyer then stays busy between messages, for up to 30 s, so the end of one is not known.
    if (st->cwTerminal()) return @"a TCI program is holding the radio in transmit for CW";
    return @"";
}

- (BOOL)cwKeyerBusy
{
    HL2Stream *st = [self engineStream];
    return st && st->cwKeyerBusy();
}

- (BOOL)moxKeyed
{
    HL2Stream *st = [self engineStream];
    return st && st->moxActive();
}

- (void)setWfIdArmed:(BOOL)on
{
    if (Prefs *pr = [self enginePrefs]) pr->setWfIdEnabled(on);
}

#pragma mark MCP badge (TxGuard)

- (void)mcpStopTransmit
{
    // Unkeys, never keys: the guard ends MCP's key-down (or releases whatever
    // is keyed) and refuses MCP keying until -mcpRearmTransmit.
    if (TxGuard *g = mcpGuard([self engineHost])) g->operatorStop();
}

- (void)mcpRearmTransmit
{
    // Lets MCP clients key again; the guard still checks every key-down.
    if (TxGuard *g = mcpGuard([self engineHost])) g->rearm();
}

- (void)writeTxFilterLowPref:(NSInteger)hz
{
    if (Prefs *pr = [self enginePrefs]) pr->setTxFilterLow(static_cast<int>(hz));
}

- (void)writeTxBandwidthPref:(NSInteger)hz
{
    if (Prefs *pr = [self enginePrefs]) pr->setTxBandwidth(static_cast<int>(hz));
}

- (void)setTxProtection:(NSString *)name enabled:(BOOL)on
{
    HL2Stream *st = [self engineStream];
    if (!st) return;
    const QString n = QString::fromNSString(name);
    qInfo().noquote() << "[txctl] protection" << n << (on ? 1 : 0);
    if (n == QLatin1String("ATT on TX")) st->setAttOnTxEnabled(on);
    else if (n == QLatin1String("SWR prot")) st->setSwrProtectEnabled(on);
    else if (n == QLatin1String("PA")) st->setPaEnabled(on);
    else if (n == QLatin1String("PS")) st->setPsArmed(on);
}

- (void)logConsoleTrace:(NSString *)line
{
    qInfo().noquote() << "[console]" << QString::fromNSString(line);
}

@end
