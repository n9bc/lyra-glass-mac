// Lyra — the facade's Panels category.  See LyraEngineFacadePanels.h.  Main
// thread only.  Compiled with ARC (see CMakeLists.txt).

#import "bridge/LyraEngineFacadePanels.h"
#import "bridge/LyraEngineFacade+Internal.h"

#include "bridge/facade_values.h"
#include "bridge/panel_objects.h"
#include "CwMacroModel.h"
#include "QsoTracker.h"
#include "combinatormodel.h"
#include "engine/CwSkim.h"
#include "engine/EngineHost.h"
#include "eqmodel.h"
#include "hl2_stream.h"
#include "platemodel.h"
#include "prefs.h"
#include "qrv/QrvClient.h"
#include "qrv/QrvProtocol.h"
#include "speechmodel.h"
#include "spotstore.h"
#include "tunermemory.h"
#include "tx/ClipBank.h"
#include "tx/VoiceKeyer.h"
#include "wdsp_engine.h"

#include <QHash>
#include <QObject>
#include <QVariantList>

#include <objc/runtime.h>

#include <cmath>
#include <memory>
#include <vector>

namespace panel_objects = lyra::bridge::panel_objects;
using lyra::bridge::facade_values::anyVariant;
using lyra::bridge::facade_values::boxed;

using lyra::dsp::WdspEngine;
using lyra::ui::EqModel;
using lyra::ui::Prefs;

@implementation LyraEqReading
@end

/// Holds the panel callback (a category cannot add an ivar).
@interface LyraPanelRelayBox : NSObject
@property (nonatomic, copy, nullable) LyraPanelChangeCallback callback;
@property (nonatomic) BOOL connected;
@property (nonatomic, copy, nullable) LyraCwDecodeCallback cwCallback;
@property (nonatomic, copy, nullable) LyraCwTypeAheadCallback typeAheadCallback;
/// Panels already prepared (-preparePanel:).
@property (nonatomic, strong) NSMutableSet<NSString *> *prepared;
@end

@implementation LyraCwSkimRow
@end

@implementation LyraCwSkimSpot
@end

@implementation LyraCwSkimColumn
@end

@implementation LyraCwSkimReading
@end

@implementation LyraQrvRow
@end

@implementation LyraQrvReading
@end

@implementation LyraPanelRelayBox {
@public
    // One relay per watched panel object, by name.
    QHash<QString, std::shared_ptr<panel_objects::PanelRelay>> _relays;
    // The CW decoder's event connections live on this main-thread object, so the decoder's
    // signals reach the callback on the main thread whatever thread emits them.
    std::unique_ptr<QObject> _cwContext;
    // Main-thread receiver for the keyer's type-ahead signal (emitted off the GUI thread).
    std::unique_ptr<QObject> _typeAheadContext;
}
@end

namespace {

// The one place the panels find each equaliser, hosted by the engine (1a.3c).
EqModel *eqModel(LyraEngineFacade *f, LyraEqSide side)
{
    lyra::engine::EngineHost *engine = [f engineHost];
    if (!engine) return nullptr;
    return side == LyraEqSideRx ? engine->rxEqModel() : engine->txEqModel();
}

// The engine object behind a panel object name; null when unknown or not built.
// Like eqModel(), the one lookup that changes when a model moves.
QObject *panelObject(LyraEngineFacade *f, const QString &name)
{
    lyra::engine::EngineHost *engine = [f engineHost];
    if (!engine || !panel_objects::known(name)) return nullptr;
    if (name == QLatin1String("speech")) return engine->speechModel();
    if (name == QLatin1String("combinator")) return engine->combinatorModel();
    if (name == QLatin1String("plate")) return engine->plateModel();
    if (name == QLatin1String("engine")) return [f engineDsp];
    if (name == QLatin1String("prefs")) return [f enginePrefs];
    if (name == QLatin1String("stream")) return [f engineStream];
    if (name == QLatin1String("spots")) return engine->spotStore();
    if (name == QLatin1String("cwmacros")) return engine->cwMacros();
    if (name == QLatin1String("clips")) return engine->clipBank();
    if (name == QLatin1String("voicekeyer")) return engine->voiceKeyer();
    if (name == QLatin1String("tuner")) return engine->tunerMemory();
    if (name == QLatin1String("qso")) return engine->qsoTracker();
    return nullptr;
}

// CW Skim, hosted by the engine.
lyra::engine::CwSkim *cwSkim(LyraEngineFacade *f)
{
    lyra::engine::EngineHost *engine = [f engineHost];
    return engine ? engine->cwSkim() : nullptr;
}

// The QRV board client, hosted by the engine.
lyra::qrv::QrvClient *qrvClient(LyraEngineFacade *f)
{
    lyra::engine::EngineHost *engine = [f engineHost];
    return engine ? engine->qrv() : nullptr;
}

NSString *panelName(LyraEqSide side) { return side == LyraEqSideRx ? @"rxeq" : @"txeq"; }

template <typename Get>
NSArray<NSNumber *> *bandArray(int n, Get get)
{
    NSMutableArray<NSNumber *> *a = [NSMutableArray arrayWithCapacity:static_cast<NSUInteger>(n)];
    for (int i = 0; i < n; ++i) [a addObject:get(i)];
    return a;
}

// A finite band index the model accepts; the model ignores anything else too.
bool bandOk(EqModel *m, NSInteger band) { return m && band >= 0 && band < m->numBands(); }

} // namespace

@implementation LyraEngineFacade (Panels)

static char kPanelRelayKey;

- (LyraPanelRelayBox *)panelRelayBox
{
    LyraPanelRelayBox *box = objc_getAssociatedObject(self, &kPanelRelayKey);
    if (!box) {
        box = [LyraPanelRelayBox new];
        objc_setAssociatedObject(self, &kPanelRelayKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return box;
}

- (void)setPanelChangeCallback:(nullable LyraPanelChangeCallback)callback
{
    [self panelRelayBox].callback = callback;
    [self connectPanelSignals];
}

// Once, as soon as the engine host is attached: a callback set before that connects on the
// first reading instead.
- (void)connectPanelSignals
{
    LyraPanelRelayBox *box = [self panelRelayBox];
    if (!box.callback || box.connected || ![self engineHost]) return;
    box.connected = YES;

    __weak LyraPanelRelayBox *weakBox = box;
    auto fire = [weakBox](NSString *panel) {
        LyraPanelChangeCallback cb = weakBox.callback;
        if (cb) cb(panel);
    };
    // -invalidate disconnects all of these with the facade's other connections.
    for (LyraEqSide side : {LyraEqSideTx, LyraEqSideRx}) {
        EqModel *m = eqModel(self, side);
        if (!m) continue;
        NSString *name = panelName(side);
        NSString *frame = [name stringByAppendingString:@".spectrum"];
        auto state = [fire, name]() { fire(name); };
        [self addEngineConnection:QObject::connect(m, &EqModel::bandsChanged, m, state)];
        [self addEngineConnection:QObject::connect(m, &EqModel::bypassChanged, m, state)];
        [self addEngineConnection:QObject::connect(m, &EqModel::makeupDbChanged, m, state)];
        [self addEngineConnection:QObject::connect(m, &EqModel::selectedBandChanged, m, state)];
        [self addEngineConnection:QObject::connect(m, &EqModel::spectrumOptsChanged, m, state)];
        [self addEngineConnection:QObject::connect(
            m, &EqModel::spectrumChanged, m, [fire, frame]() { fire(frame); })];
    }
    // The graph's range follows the bandwidth and the mode.
    if (Prefs *pr = [self enginePrefs]) {
        [self addEngineConnection:QObject::connect(pr, &Prefs::rxBandwidthChanged, pr,
                                                   [fire]() { fire(@"rxeq"); })];
        [self addEngineConnection:QObject::connect(pr, &Prefs::txBandwidthChanged, pr,
                                                   [fire]() { fire(@"txeq"); })];
        // The logbook falls back on Lyra's own call and grid.
        auto station = [fire]() { fire(@"station"); };
        [self addEngineConnection:QObject::connect(pr, &Prefs::callsignChanged, pr, station)];
        [self addEngineConnection:QObject::connect(pr, &Prefs::gridSquareChanged, pr, station)];
    }
    if (lyra::engine::CwSkim *skim = cwSkim(self)) {
        using lyra::engine::CwSkim;
        auto skimChanged = [fire]() { fire(@"cwskim"); };
        for (auto sig : {&CwSkim::enabledChanged, &CwSkim::statusChanged,
                         &CwSkim::rowsChanged, &CwSkim::spotsChanged, &CwSkim::liveChanged})
            [self addEngineConnection:QObject::connect(skim, sig, skim, skimChanged)];
        [self addEngineConnection:QObject::connect(skim, &CwSkim::columnsChanged, skim,
                                                   [fire]() { fire(@"cwskim.columns"); })];
    }
    if (lyra::qrv::QrvClient *qrv = qrvClient(self)) {
        using lyra::qrv::QrvClient;
        auto qrvChanged = [fire]() { fire(@"qrv"); };
        for (auto sig : {&QrvClient::publishingChanged, &QrvClient::lastErrorChanged,
                         &QrvClient::rosterChanged, &QrvClient::optInChanged,
                         &QrvClient::callsignChanged, &QrvClient::installKeyChanged})
            [self addEngineConnection:QObject::connect(qrv, sig, qrv, qrvChanged)];
    }
    // The stream is not watched (its signals fire constantly): the few values the panels
    // show report as "stream".
    if (lyra::ipc::HL2Stream *st = [self engineStream]) {
        using lyra::ipc::HL2Stream;
        auto streamChanged = [fire]() { fire(@"stream"); };
        [self addEngineConnection:QObject::connect(st, &HL2Stream::cwKeyerSpeedWpmChanged, st, streamChanged)];
        [self addEngineConnection:QObject::connect(st, &HL2Stream::moxActiveChanged, st, streamChanged)];
        // The Voice Keyer's REC needs the radio running.
        [self addEngineConnection:QObject::connect(st, &HL2Stream::runningChanged, st, streamChanged)];
    }
    if (WdspEngine *we = [self engineDsp]) {
        [self addEngineConnection:QObject::connect(we, &WdspEngine::modeChanged, we, [fire]() {
            fire(@"rxeq");
            fire(@"txeq");
            fire(@"mode");
        })];
    }
}

- (void)setCwTypeAheadCallback:(nullable LyraCwTypeAheadCallback)callback
{
    LyraPanelRelayBox *box = [self panelRelayBox];
    box.typeAheadCallback = callback;
    if (!callback) {
        box->_typeAheadContext.reset();
        return;
    }
    if (box->_typeAheadContext) return;
    lyra::ipc::HL2Stream *st = [self engineStream];
    if (!st) return;
    box->_typeAheadContext = std::make_unique<QObject>();
    __weak LyraPanelRelayBox *weakBox = box;
    QObject::connect(st, &lyra::ipc::HL2Stream::cwTypeAheadTextChanged, box->_typeAheadContext.get(),
                     [weakBox](const QString &committed, const QString &pending) {
                         LyraCwTypeAheadCallback cb = weakBox.typeAheadCallback;
                         if (cb) cb(committed.toNSString(), pending.toNSString());
                     });
}

- (void)setCwDecodeCallback:(nullable LyraCwDecodeCallback)callback
{
    LyraPanelRelayBox *box = [self panelRelayBox];
    box.cwCallback = callback;
    if (!callback) {
        box->_cwContext.reset();
        return;
    }
    if (box->_cwContext) return;
    WdspEngine *we = [self engineDsp];
    if (!we) return;
    box->_cwContext = std::make_unique<QObject>();
    QObject *ctx = box->_cwContext.get();

    __weak LyraPanelRelayBox *weakBox = box;
    auto emitEvent = [weakBox](LyraCwDecodeEvent e, NSInteger source, const QString &text,
                               NSInteger value) {
        LyraCwDecodeCallback cb = weakBox.cwCallback;
        if (cb) cb(e, source, text.toNSString(), value);
    };
    auto fire = [weakBox](NSString *key) {
        LyraPanelChangeCallback cb = weakBox.callback;
        if (cb) cb(key);
    };
    // -invalidate drops these with the facade's other engine connections.
    auto keep = [self](const QMetaObject::Connection &c) { [self addEngineConnection:c]; };
    keep(QObject::connect(we, &WdspEngine::cwDecodedChar, ctx, [emitEvent](const QString &ch, double) {
        emitEvent(LyraCwDecodeEventChar, 0, ch, 0);
    }));
    keep(QObject::connect(we, &WdspEngine::cwDeepCwText, ctx, [emitEvent](const QString &t) {
        emitEvent(LyraCwDecodeEventDeepCw, 0, t, 0);
    }));
    keep(QObject::connect(we, &WdspEngine::cwRxWpmChanged, ctx, [emitEvent](int wpm) {
        emitEvent(LyraCwDecodeEventRxWpm, 0, QString(), wpm);
    }));
    keep(QObject::connect(we, &WdspEngine::cwDecodeEngineChanged, ctx, [emitEvent, fire]() {
        emitEvent(LyraCwDecodeEventEngineChanged, 0, QString(), 0);
        fire(@"engine");
    }));
    for (auto sig : {&WdspEngine::cwDecodeEnabledChanged, &WdspEngine::cwDeepCwAvailableChanged,
                     &WdspEngine::cwModelErrorChanged, &WdspEngine::cwBlankPenaltyChanged})
        keep(QObject::connect(we, sig, ctx, [fire]() { fire(@"engine"); }));
}

- (void)preparePanel:(NSString *)panel
{
    LyraPanelRelayBox *box = [self panelRelayBox];
    if (!box.prepared) box.prepared = [NSMutableSet set];
    if ([box.prepared containsObject:panel]) return;

    if ([panel isEqualToString:@"qso"]) {
        auto *qso = qobject_cast<lyra::ui::QsoTracker *>(panelObject(self, QStringLiteral("qso")));
        WdspEngine *we = [self engineDsp];
        Prefs *prefs = [self enginePrefs];
        if (!qso || !we || !prefs) return;
        [box.prepared addObject:panel];
        // As QsoTrackerPanel.qml did once loaded: every decoder engine's copy feeds the
        // tracker, which segments it and runs the QSO state machine; "my call" follows Prefs.
        qso->setMyCall(prefs->callsign());
        auto keep = [self](const QMetaObject::Connection &c) { [self addEngineConnection:c]; };
        keep(QObject::connect(prefs, &Prefs::callsignChanged, qso,
                              [qso, prefs]() { qso->setMyCall(prefs->callsign()); }));
        keep(QObject::connect(we, &WdspEngine::cwDecodedChar, qso,
                              [qso](const QString &ch, double) { qso->feedText(ch); }));
        keep(QObject::connect(we, &WdspEngine::cwDeepCwText, qso,
                              [qso](const QString &t) { qso->feedText(t); }));
    }
}

- (void)notifyConsoleChange:(LyraEngineChange)change
{
    if (LyraEngineChangeCallback cb = [self consoleChangeCallback]) cb(change);
}

#pragma mark Panel objects

- (nullable id)panelValueForObject:(NSString *)object property:(NSString *)property
{
    QObject *o = panelObject(self, QString::fromNSString(object));
    if (!o) return nil;
    return boxed(panel_objects::read(o, QString::fromNSString(property).toUtf8()));
}

- (BOOL)setPanelValue:(id)value object:(NSString *)object property:(NSString *)property
{
    const QString name = QString::fromNSString(object);
    QObject *o = panelObject(self, name);
    if (!o) return NO;
    return panel_objects::write(name, o, QString::fromNSString(property).toUtf8(), anyVariant(value))
        ? YES : NO;
}

- (nullable id)invokePanelObject:(NSString *)object
                          method:(NSString *)method
                       arguments:(NSArray *)arguments
{
    const QString name = QString::fromNSString(object);
    QObject *o = panelObject(self, name);
    if (!o) return nil;
    QVariantList args;
    for (id a in arguments) args.append(anyVariant(a));
    bool ran = false;
    const QVariant r = panel_objects::invoke(name, o, QString::fromNSString(method).toUtf8(), args, &ran);
    if (!ran) return nil;
    id b = boxed(r);
    return b ?: [NSNull null];
}

- (void)watchPanelObject:(NSString *)object
{
    const QString name = QString::fromNSString(object);
    LyraPanelRelayBox *box = [self panelRelayBox];
    if (box->_relays.contains(name)) return;
    QObject *o = panelObject(self, name);
    if (!o) return;
    __weak LyraPanelRelayBox *weakBox = box;
    NSString *key = [object copy];
    box->_relays.insert(name, std::make_shared<panel_objects::PanelRelay>(o, [weakBox, key]() {
        LyraPanelChangeCallback cb = weakBox.callback;
        if (cb) cb(key);
    }));
}

#pragma mark CW Skim

- (nullable LyraCwSkimReading *)cwSkimReading
{
    [self connectPanelSignals];
    lyra::engine::CwSkim *skim = cwSkim(self);
    if (!skim) return nil;
    LyraCwSkimReading *r = [LyraCwSkimReading new];
    r.enabled = skim->enabled();
    r.status = skim->status().toNSString();
    const auto rows = skim->rows();
    NSMutableArray<LyraCwSkimRow *> *outRows = [NSMutableArray arrayWithCapacity:NSUInteger(rows.size())];
    for (const auto &x : rows) {
        LyraCwSkimRow *row = [LyraCwSkimRow new];
        row.rowId = x.id;
        row.freqHz = x.freqHz;
        row.snrDb = x.snrDb;
        row.wpm = x.wpm;
        row.text = x.text.toNSString();
        row.firstSeenMs = x.firstSeenMs;
        row.lastHeardMs = x.lastHeardMs;
        [outRows addObject:row];
    }
    r.rows = outRows;
    const auto spots = skim->spots();
    NSMutableArray<LyraCwSkimSpot *> *outSpots = [NSMutableArray arrayWithCapacity:NSUInteger(spots.size())];
    for (const auto &x : spots) {
        LyraCwSkimSpot *sp = [LyraCwSkimSpot new];
        sp.call = x.call.toNSString();
        sp.freqHz = x.freqHz;
        sp.snrDb = x.snrDb;
        sp.wpm = x.wpm;
        sp.lastHeardMs = x.lastHeardMs;
        [outSpots addObject:sp];
    }
    r.spots = outSpots;
    r.vfoHz = skim->vfoHz();
    r.spanLowHz = skim->spanLowHz();
    r.spanHighHz = skim->spanHighHz();
    r.skimColor = skim->skimColor().toNSString();
    r.spectrumRowsPerSecond = skim->spectrumRowsPerSecond();
    return r;
}

- (void)setCwSkimColumnsPerSecond:(double)perSecond
{
    if (lyra::engine::CwSkim *skim = cwSkim(self)) skim->setColumnsPerSecond(perSecond);
}

- (int64_t)cwSkimColumnSerial
{
    lyra::engine::CwSkim *skim = cwSkim(self);
    return skim ? skim->columnSerial() : 0;
}

- (NSArray<LyraCwSkimColumn *> *)readCwSkimColumnsAfter:(int64_t)serial
{
    NSMutableArray<LyraCwSkimColumn *> *out = [NSMutableArray array];
    lyra::engine::CwSkim *skim = cwSkim(self);
    if (!skim) return out;
    for (auto &c : skim->columnsAfter(serial)) {
        LyraCwSkimColumn *col = [LyraCwSkimColumn new];
        col.serial = c.serial;
        col.lowHz = c.lowHz;
        col.binHz = c.binHz;
        // The data keeps the samples themselves, not a copy: they are the whole span.
        auto *db = new std::vector<float>(std::move(c.db));
        col.db = [[NSData alloc] initWithBytesNoCopy:db->data() length:db->size() * sizeof(float)
                                         deallocator:^(void *, NSUInteger) { delete db; }];
        [out addObject:col];
    }
    return out;
}

- (void)setCwSkimEnabled:(BOOL)on
{
    if (lyra::engine::CwSkim *skim = cwSkim(self)) skim->setEnabled(on);
}

- (void)tuneCwSkimHz:(double)hz
{
    if (lyra::engine::CwSkim *skim = cwSkim(self)) skim->tuneTo(hz);
}

- (void)activateCwSkimSpot:(NSString *)call
{
    lyra::engine::EngineHost *engine = [self engineHost];
    if (engine && engine->spotStore()) engine->spotStore()->activate(QString::fromNSString(call));
}

#pragma mark QRV board

- (nullable LyraQrvReading *)qrvReading
{
    [self connectPanelSignals];
    lyra::qrv::QrvClient *qrv = qrvClient(self);
    if (!qrv) return nil;
    LyraQrvReading *r = [LyraQrvReading new];
    r.optIn = qrv->optIn();
    r.publishing = qrv->publishing();
    r.callsign = qrv->callsign().toNSString();
    r.lastError = qrv->lastError().toNSString();
    NSMutableArray<LyraQrvRow *> *rows = [NSMutableArray array];
    for (const lyra::qrv::RosterEntry &e : qrv->roster().entries) {
        LyraQrvRow *row = [LyraQrvRow new];
        row.call = e.call.toNSString();
        row.band = e.band.toNSString();
        row.mode = e.mode.toNSString();
        row.hz = e.hasHz ? e.hz : -1;
        row.app = e.app.toNSString();
        row.note = e.note.toNSString();
        row.spottable = lyra::qrv::isSpottableRow(e);
        [rows addObject:row];
    }
    r.rows = rows;
    return r;
}

- (void)setQrvPublishing:(BOOL)on
{
    if (lyra::qrv::QrvClient *qrv = qrvClient(self)) qrv->setPublishing(on);
}

- (void)setQrvRosterWatching:(BOOL)on
{
    if (lyra::qrv::QrvClient *qrv = qrvClient(self)) qrv->setRosterWatching(on);
}

- (void)tuneQrvSpotHz:(int64_t)hz mode:(NSString *)mode
{
    lyra::engine::EngineHost *engine = [self engineHost];
    if (!engine || hz <= 0) return;
    engine->tuneQrvSpot(static_cast<qint64>(hz), QString::fromNSString(mode));
}

#pragma mark Equalisers

- (nullable LyraEqReading *)eqReadingForSide:(LyraEqSide)side
{
    [self connectPanelSignals];
    EqModel *m = eqModel(self, side);
    if (!m) return nil;
    LyraEqReading *r = [LyraEqReading new];
    const int n = m->numBands();
    r.bypass = m->bypass();
    r.makeupDb = m->makeupDb();
    r.selectedBand = m->selectedBand();
    r.numBands = n;
    r.bandEnabled = bandArray(n, [m](int i) { return @(m->bandEnabled(i)); });
    r.bandType = bandArray(n, [m](int i) { return @(m->bandType(i)); });
    r.bandFreqHz = bandArray(n, [m](int i) { return @(m->bandFreq(i)); });
    r.bandGainDb = bandArray(n, [m](int i) { return @(m->bandGain(i)); });
    r.bandQ = bandArray(n, [m](int i) { return @(m->bandQ(i)); });
    r.analyzerMode = m->analyzerMode();
    r.accumulate = m->accumulate();
    r.beforeAfter = m->beforeAfterMod();
    r.peakDecayMode = m->peakDecayMode();
    r.spectrumNyquistHz = m->specNyquist();
    Prefs *pr = [self enginePrefs];
    r.bandwidthHz = pr ? (side == LyraEqSideRx ? pr->rxBandwidth() : pr->txBandwidth()) : 0;
    WdspEngine *we = [self engineDsp];
    r.mode = we ? we->mode().toNSString() : @"";
    return r;
}

- (NSArray<NSNumber *> *)eqResponseForSide:(LyraEqSide)side
                             atFrequencies:(NSArray<NSNumber *> *)hz
{
    EqModel *m = eqModel(self, side);
    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:hz.count];
    for (NSNumber *f in hz) {
        const double v = m ? m->magnitudeDb(f.doubleValue) : 0.0;
        [out addObject:@(std::isfinite(v) ? v : 0.0)];
    }
    return out;
}

- (NSData *)eqSpectrumForSide:(LyraEqSide)side beforeEq:(BOOL)before
{
    EqModel *m = eqModel(self, side);
    if (!m) return [NSData data];
    const QVariantList bins = before ? m->spectrumPre() : m->spectrumPost();
    std::vector<float> f;
    f.reserve(static_cast<size_t>(bins.size()));
    for (const QVariant &v : bins) f.push_back(static_cast<float>(v.toDouble()));
    return [NSData dataWithBytes:f.data() length:f.size() * sizeof(float)];
}

- (void)setEqBypass:(BOOL)bypass side:(LyraEqSide)side
{
    if (EqModel *m = eqModel(self, side)) m->setBypass(bypass);
}

- (void)setEqMakeupDb:(double)db side:(LyraEqSide)side
{
    EqModel *m = eqModel(self, side);
    if (m && std::isfinite(db)) m->setMakeupDb(db);
}

- (void)setEqSelectedBand:(NSInteger)band side:(LyraEqSide)side
{
    EqModel *m = eqModel(self, side);
    if (bandOk(m, band)) m->setSelectedBand(static_cast<int>(band));
}

- (void)setEqBand:(NSInteger)band enabled:(BOOL)on side:(LyraEqSide)side
{
    EqModel *m = eqModel(self, side);
    if (bandOk(m, band)) m->setBandEnabled(static_cast<int>(band), on);
}

- (void)setEqBand:(NSInteger)band type:(NSInteger)type side:(LyraEqSide)side
{
    EqModel *m = eqModel(self, side);
    if (bandOk(m, band)) m->setBandType(static_cast<int>(band), static_cast<int>(type));
}

- (void)setEqBand:(NSInteger)band freqHz:(double)hz side:(LyraEqSide)side
{
    EqModel *m = eqModel(self, side);
    if (bandOk(m, band) && std::isfinite(hz)) m->setBandFreq(static_cast<int>(band), hz);
}

- (void)setEqBand:(NSInteger)band gainDb:(double)db side:(LyraEqSide)side
{
    EqModel *m = eqModel(self, side);
    if (bandOk(m, band) && std::isfinite(db)) m->setBandGain(static_cast<int>(band), db);
}

- (void)setEqBand:(NSInteger)band q:(double)q side:(LyraEqSide)side
{
    EqModel *m = eqModel(self, side);
    if (bandOk(m, band) && std::isfinite(q)) m->setBandQ(static_cast<int>(band), q);
}

- (void)resetEqBand:(NSInteger)band side:(LyraEqSide)side
{
    EqModel *m = eqModel(self, side);
    if (bandOk(m, band)) m->resetBand(static_cast<int>(band));
}

- (void)resetEqAllBandsForSide:(LyraEqSide)side
{
    if (EqModel *m = eqModel(self, side)) m->resetAll();
}

- (void)setEqAnalyzerMode:(NSInteger)mode side:(LyraEqSide)side
{
    if (EqModel *m = eqModel(self, side)) m->setAnalyzerMode(static_cast<int>(mode));
}

- (void)setEqAccumulate:(BOOL)on side:(LyraEqSide)side
{
    if (EqModel *m = eqModel(self, side)) m->setAccumulate(on);
}

- (void)setEqBeforeAfter:(BOOL)on side:(LyraEqSide)side
{
    if (EqModel *m = eqModel(self, side)) m->setBeforeAfterMod(on);
}

- (void)setEqPeakDecayMode:(NSInteger)mode side:(LyraEqSide)side
{
    if (EqModel *m = eqModel(self, side)) m->setPeakDecayMode(static_cast<int>(mode));
}

@end
