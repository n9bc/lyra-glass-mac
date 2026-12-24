// Lyra — the facade's BandReplay category: rewinding the whole band, saving
// it, and playing it again (recorder/BandReplay).
//
// Foundation only (imported from Swift).  Main thread only.

#import "LyraEngineFacade.h"

NS_ASSUME_NONNULL_BEGIN

/// The replay, or while nothing plays the stretch there is to rewind.
@interface LyraBandReplayReading : NSObject
@property (nonatomic) BOOL available;       // a replay can start or move
@property (nonatomic) BOOL active;
@property (nonatomic) BOOL fromFile;
@property (nonatomic) BOOL saving;
@property (nonatomic) double length;        // seconds
@property (nonatomic) double position;
@property (nonatomic) double back;          // seconds behind now; to the end in a file
@property (nonatomic) double historySec;    // of the band in memory, whatever plays
@property (nonatomic, copy, nullable) NSDate *start;
@property (nonatomic, copy, nullable) NSDate *at;
@property (nonatomic, copy, nullable) NSDate *end;
@property (nonatomic, copy) NSString *path; // the file, or ""
@end

@interface LyraBandFileReading : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic) double hz;            // 0 = not known
@property (nonatomic, copy) NSString *mode; // "" = not known
@property (nonatomic, copy, nullable) NSDate *start;
@property (nonatomic) double seconds;
@end

@interface LyraEngineFacade (BandReplay)
// Keeps the last three minutes from now on.  The handler is called at each
// change, with a sentence when there is something to tell the operator.
- (void)enableBandReplay:(void (^)(NSString *_Nullable message))changed;
- (LyraBandReplayReading *)bandReplay;
- (NSArray<LyraBandFileReading *> *)bandFiles;
- (void)refreshBandFiles;
- (void)rewindBand:(double)secondsBack;
- (void)skipBand:(double)seconds;
- (void)seekBand:(double)seconds;
- (void)openBandFile:(NSString *)path;
- (void)stopBandReplay;
- (void)saveBand:(double)secondsBack;
- (void)saveBandFromHere;
@end

NS_ASSUME_NONNULL_END
