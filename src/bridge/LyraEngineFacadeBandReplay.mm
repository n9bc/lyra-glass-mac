// Lyra — the facade's BandReplay category.  See LyraEngineFacadeBandReplay.h.

#import "bridge/LyraEngineFacadeBandReplay.h"
#import "bridge/LyraEngineFacade+Internal.h"

#include "engine/EngineHost.h"
#include "recorder/BandReplay.h"

#include <QString>

using lyra::recorder::BandReplay;

@implementation LyraBandReplayReading
@end

@implementation LyraBandFileReading
@end

static NSDate *dateAt(qint64 utcMs)
{
    return utcMs > 0 ? [NSDate dateWithTimeIntervalSince1970:double(utcMs) / 1000.0] : nil;
}

static BandReplay *replay(LyraEngineFacade *f)
{
    lyra::engine::EngineHost *host = [f engineHost];
    return host ? host->bandReplay() : nullptr;
}

@implementation LyraEngineFacade (BandReplay)

- (void)enableBandReplay:(void (^)(NSString *_Nullable))changed
{
    BandReplay *br = replay(self);
    if (!br) return;
    [self addEngineConnection:QObject::connect(br, &BandReplay::changed, br, [changed] { changed(nil); })];
    [self addEngineConnection:QObject::connect(br, &BandReplay::filesChanged, br, [changed] { changed(nil); })];
    [self addEngineConnection:QObject::connect(br, &BandReplay::message, br, [changed](const QString &text) {
        changed(text.toNSString());
    })];
    br->setEnabled(true);
}

- (LyraBandReplayReading *)bandReplay
{
    LyraBandReplayReading *r = [LyraBandReplayReading new];
    r.path = @"";
    if (BandReplay *br = replay(self)) {
        const BandReplay::Timeline t = br->timeline();
        r.available = br->available();
        r.active = br->active();
        r.fromFile = br->fromFile();
        r.saving = br->saving();
        r.length = t.length;
        r.position = t.position;
        r.back = t.back;
        r.historySec = br->historySec();
        r.start = dateAt(t.startUtcMs);
        r.at = dateAt(t.positionUtcMs);
        r.end = dateAt(t.endUtcMs);
        r.path = br->path().toNSString();
    }
    return r;
}

- (NSArray<LyraBandFileReading *> *)bandFiles
{
    NSMutableArray *out = [NSMutableArray array];
    BandReplay *br = replay(self);
    if (!br) return out;
    for (const lyra::recorder::BandFile &f : br->files()) {
        LyraBandFileReading *r = [LyraBandFileReading new];
        r.path = QString::fromStdString(f.path).toNSString();
        r.hz = double(f.start.dialHz ? f.start.dialHz : f.start.centerHz);
        r.mode = QString::fromStdString(lyra::recorder::bandModeName(f.start.mode)).toNSString();
        r.start = dateAt(f.start.utcMs);
        r.seconds = f.seconds;
        [out addObject:r];
    }
    return out;
}

- (void)refreshBandFiles { if (BandReplay *br = replay(self)) br->refreshFiles(); }
- (void)rewindBand:(double)secondsBack { if (BandReplay *br = replay(self)) br->rewind(secondsBack); }
- (void)skipBand:(double)seconds { if (BandReplay *br = replay(self)) br->skip(seconds); }
- (void)seekBand:(double)seconds { if (BandReplay *br = replay(self)) br->seek(seconds); }
- (void)openBandFile:(NSString *)path { if (BandReplay *br = replay(self)) br->openFile(QString::fromNSString(path)); }
- (void)stopBandReplay { if (BandReplay *br = replay(self)) br->goLive(); }
- (void)saveBand:(double)secondsBack { if (BandReplay *br = replay(self)) br->save(secondsBack); }
- (void)saveBandFromHere { if (BandReplay *br = replay(self)) br->saveFromHere(); }

@end
