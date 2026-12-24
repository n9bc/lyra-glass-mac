// Lyra — the facade's BandPlan category.  See LyraEngineFacadeBandPlan.h.

#import "bridge/LyraEngineFacadeBandPlan.h"
#import "bridge/LyraEngineFacade+Internal.h"

#include "bands.h"
#include "bandplan.h"
#include "engine/EngineHost.h"
#include "genslots.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "statusbus.h"
#include "time_stations.h"
#include "xvtrslots.h"

#include <QString>
#include <QVariantList>
#include <QVariantMap>

using lyra::ipc::HL2Stream;
using lyra::ui::BandPlan;
using lyra::ui::GenSlots;
using lyra::ui::TimeStations;
using lyra::ui::Prefs;
using lyra::ui::TxWarning;
using lyra::ui::TxWarningInput;
using lyra::ui::XvtrSlots;

@implementation LyraBandEdgeReading
@end

@implementation LyraBandEdgesReading
@end

@implementation LyraCbChannelReading
@end

@implementation LyraTxBandWarningReading
@end

@implementation LyraTxEmissionReading
@end

@implementation LyraGenSlotReading
@end

@implementation LyraTimeStationReading
@end

// The { freq, <labelKey> } maps BandPlan returns, as readings.
static NSArray<LyraBandEdgeReading *> *edgeReadings(const QVariantList &list, const QString &labelKey)
{
    const QString kFreq = QStringLiteral("freq");
    NSMutableArray<LyraBandEdgeReading *> *out = [NSMutableArray arrayWithCapacity:list.size()];
    for (const QVariant &v : list) {
        const QVariantMap m = v.toMap();
        LyraBandEdgeReading *e = [LyraBandEdgeReading new];
        e.hz = m.value(kFreq).toDouble();
        e.label = m.value(labelKey).toString().toNSString();
        [out addObject:e];
    }
    return out;
}

@implementation LyraEngineFacade (BandPlan)

- (LyraBandEdgesReading *)consoleBandEdgesCentreHz:(double)centreHz spanHz:(double)spanHz
{
    LyraBandEdgesReading *r = [LyraBandEdgesReading new];
    r.edges = @[];
    r.classEdges = @[];
    lyra::engine::EngineHost *host = [self engineHost];
    BandPlan *plan = host ? host->bandPlan() : nullptr;
    if (!plan || spanHz <= 0) return r;
    r.edges = edgeReadings(plan->edges(centreHz, spanHz), QStringLiteral("name"));
    r.classEdges = edgeReadings(plan->classEdges(centreHz, spanHz), QStringLiteral("label"));
    return r;
}

- (LyraTxBandWarningReading *)consoleTxBandWarning
{
    LyraTxBandWarningReading *r = [LyraTxBandWarningReading new];
    r.title = @"";
    r.detail = @"";
    HL2Stream *st = [self engineStream];
    Prefs *pr = [self enginePrefs];
    lyra::engine::EngineHost *host = [self engineHost];
    BandPlan *plan = host ? host->bandPlan() : nullptr;
    // The Qt banner keyed on txDisplayActive: the panadapter shows the TX
    // signal, which covers MOX, TUNE, VOX and the hardware PTT.
    if (!st || !pr || !plan || !st->txDisplayActive() || !pr->bandPlanTxWarn()) return r;

    TxWarningInput in;
    in.carrierHz = st->splitEnabled() ? double(st->vfoBHz()) : double(st->rx1FreqHz());
    in.mode = pr->mode();
    in.txLowHz = pr->txFilterLow();
    in.txHighHz = pr->txBandwidth();
    in.fmDeviationHz = st->fmDeviationHz();
    in.cbBandEnabled = pr->cbBandEnabled();
    if (XvtrSlots *xv = st->xvtrSlots()) {
        const int slot = xv->matchingSlot(qint64(in.carrierHz));
        if (slot >= 0) {
            in.xvtrMatched = true;
            in.xvtrRfLoHz = xv->slotRfLoHz(slot);
            in.xvtrRfHiHz = xv->slotRfHiHz(slot);
            in.xvtrName = xv->slotName(slot);
        }
    }
    const TxWarning w = plan->txWarning(in);
    r.out = w.out() ? YES : NO;
    r.title = w.title.toNSString();
    r.detail = w.detail.toNSString();
    return r;
}

- (NSArray<LyraCbChannelReading *> *)consoleCbChannelsCentreHz:(double)centreHz spanHz:(double)spanHz
{
    lyra::engine::EngineHost *host = [self engineHost];
    BandPlan *plan = host ? host->bandPlan() : nullptr;
    if (!plan || spanHz <= 0) return @[];
    const QVariantList list = plan->cbChannels(centreHz, spanHz);
    NSMutableArray<LyraCbChannelReading *> *out = [NSMutableArray arrayWithCapacity:list.size()];
    for (const QVariant &v : list) {
        const QVariantMap m = v.toMap();
        LyraCbChannelReading *c = [LyraCbChannelReading new];
        c.hz = m.value(QStringLiteral("freq")).toDouble();
        c.label = m.value(QStringLiteral("label")).toString().toNSString();
        c.note = m.value(QStringLiteral("note")).toString().toNSString();
        c.mode = m.value(QStringLiteral("mode")).toString().toNSString();
        [out addObject:c];
    }
    return out;
}

- (NSArray<NSDictionary<NSString *, id> *> *)consoleCbBands
{
    Prefs *pr = [self enginePrefs];
    if (!pr || !pr->cbBandEnabled()) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (const lyra::Band &b : lyra::cbBands()) {
        [out addObject:@{
            @"name": [@"cb_" stringByAppendingString:[NSString stringWithUTF8String:b.name]],
            @"low": @(b.low),
            @"high": @(b.high),
            @"defaultHz": @(b.defaultHz),
            @"mode": [NSString stringWithUTF8String:b.mode],
        }];
    }
    return out;
}

- (NSArray<NSDictionary<NSString *, id> *> *)consoleBroadcastBands
{
    NSMutableArray *out = [NSMutableArray array];
    for (const lyra::Band &b : lyra::broadcastBands()) {
        [out addObject:@{
            @"name": [@"bc_" stringByAppendingString:[NSString stringWithUTF8String:b.name]],
            @"low": @(b.low),
            @"high": @(b.high),
            @"defaultHz": @(b.defaultHz),
            @"mode": [NSString stringWithUTF8String:b.mode],
        }];
    }
    return out;
}

- (NSArray<LyraGenSlotReading *> *)consoleGenSlots
{
    lyra::engine::EngineHost *host = [self engineHost];
    GenSlots *gen = host ? host->genSlots() : nullptr;
    if (!gen) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (int n = 1; n <= 3; ++n) {
        LyraGenSlotReading *r = [LyraGenSlotReading new];
        r.slot = n;
        r.hz = gen->slotFreq(n);
        r.mode = gen->slotMode(n).toNSString();
        r.label = gen->slotLabel(n).toNSString();
        [out addObject:r];
    }
    return out;
}

- (NSInteger)consoleGenActiveSlot
{
    lyra::engine::EngineHost *host = [self engineHost];
    GenSlots *gen = host ? host->genSlots() : nullptr;
    return gen ? gen->activeSlot() : 0;
}

- (void)recallGenSlot:(NSInteger)slot
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (GenSlots *gen = host ? host->genSlots() : nullptr) gen->recall(static_cast<int>(slot));
}

- (void)resetGenSlot:(NSInteger)slot
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (GenSlots *gen = host ? host->genSlots() : nullptr) gen->resetSlot(static_cast<int>(slot));
}

- (NSArray<LyraTimeStationReading *> *)consoleTimeStations
{
    lyra::engine::EngineHost *host = [self engineHost];
    TimeStations *time = host ? host->timeStations() : nullptr;
    if (!time) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (const QVariant &v : time->stations()) {
        const QVariantMap m = v.toMap();
        LyraTimeStationReading *r = [LyraTimeStationReading new];
        r.stationId = m.value(QStringLiteral("id")).toString().toNSString();
        r.name = m.value(QStringLiteral("name")).toString().toNSString();
        r.mode = m.value(QStringLiteral("mode")).toString().toNSString();
        NSMutableArray<NSNumber *> *khz = [NSMutableArray array];
        for (const QVariant &f : m.value(QStringLiteral("freqsKhz")).toList())
            [khz addObject:@(f.toInt())];
        r.freqsKhz = khz;
        [out addObject:r];
    }
    return out;
}

// The TIME status line, shown as the Qt Band panel showed it (2.5 s).  Empty
// when the TX band lockout refused the jump.
static void showTimeStatus(lyra::engine::EngineHost *host, const QString &msg)
{
    if (msg.isEmpty() || !host) return;
    if (lyra::ui::StatusBus *bus = host->statusBus()) bus->show(msg, 2500);
}

- (void)cycleTimeStation
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (TimeStations *time = host ? host->timeStations() : nullptr)
        showTimeStatus(host, time->cycleNext());
}

- (void)tuneTimeStation:(NSInteger)station frequency:(NSInteger)frequency
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (TimeStations *time = host ? host->timeStations() : nullptr)
        showTimeStatus(host, time->tuneEntry(static_cast<int>(station), static_cast<int>(frequency)));
}

- (void)resetTimeCycle
{
    lyra::engine::EngineHost *host = [self engineHost];
    if (TimeStations *time = host ? host->timeStations() : nullptr) time->resetCycle();
}

- (NSString *)consoleNcdxfStationForHz:(double)hz
{
    lyra::engine::EngineHost *host = [self engineHost];
    BandPlan *plan = host ? host->bandPlan() : nullptr;
    if (!plan) return @"";
    return plan->ncdxfStation(hz).toNSString();
}

- (LyraTxEmissionReading *)consoleTxEmission
{
    LyraTxEmissionReading *r = [LyraTxEmissionReading new];
    HL2Stream *st = [self engineStream];
    Prefs *pr = [self enginePrefs];
    if (!st || !pr) return r;
    const lyra::ui::TxEmission e = lyra::ui::txEmission(
        pr->mode(), 0.0, pr->txFilterLow(), pr->txBandwidth(), st->fmDeviationHz());
    r.lowOffsetHz = e.minHz;
    r.highOffsetHz = e.maxHz;
    return r;
}

@end
