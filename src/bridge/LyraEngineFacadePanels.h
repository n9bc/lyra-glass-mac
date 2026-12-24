// Lyra — the facade's Panels category: what the native tool panels
// (Observatory/Panels) read and write.  Each panel reaches the same engine
// model its Qt dock used, through that model's own setters, so a change made
// in either window is the same change: it applies live and persists exactly
// as before (the RX EQ to QSettings "rxeq/state", the TX EQ with the profile).
//
// Foundation only (imported from Swift).  Main thread only.

#import "LyraEngineFacade.h"

NS_ASSUME_NONNULL_BEGIN

/// Which panel's state changed: "rxeq", "txeq", "<panel>.spectrum" when only
/// a new analyzer frame arrived, a watched panel object's name, "mode" when
/// the receiver's mode changed, "station" when Prefs' callsign or grid did, or
/// "engine" / "stream" for the values the panels show from those unwatched
/// objects.
typedef void (^LyraPanelChangeCallback)(NSString *panel);

/// What the CW decoder just produced.
typedef NS_ENUM(NSInteger, LyraCwDecodeEvent) {
    /// Classic (fldigi) decoder: one decoded unit, in `text`.
    LyraCwDecodeEventChar = 0,
    /// Deep CW's newly committed characters, in `text`.
    LyraCwDecodeEventDeepCw = 1,
    /// The receive speed, `value` WPM.
    LyraCwDecodeEventRxWpm = 2,
    /// The active engine changed.
    LyraCwDecodeEventEngineChanged = 3,
};

/// Runs on the main thread for each decoder event.  `text` is empty for the
/// events that carry none.
typedef void (^LyraCwDecodeCallback)(LyraCwDecodeEvent event, NSInteger source,
                                     NSString *text, NSInteger value);

/// The software keyer's type-ahead line, on the main thread: `committed` is on the air,
/// `pending` is the tail that Backspace can still edit.
typedef void (^LyraCwTypeAheadCallback)(NSString *committed, NSString *pending);

/// The two parametric equalisers.  Tx shapes the mic rack, Rx the receive
/// audio after the receiver's DSP.
typedef NS_ENUM(NSInteger, LyraEqSide) {
    LyraEqSideTx = 0,
    LyraEqSideRx = 1,
};

/// One equaliser's state.  The band arrays are numBands long, in band order.
@interface LyraEqReading : NSObject
@property (nonatomic) BOOL bypass;
@property (nonatomic) double makeupDb;
@property (nonatomic) NSInteger selectedBand;
@property (nonatomic) NSInteger numBands;
@property (nonatomic, copy) NSArray<NSNumber *> *bandEnabled;   // BOOL
@property (nonatomic, copy) NSArray<NSNumber *> *bandType;      // ParamEq::Type order
@property (nonatomic, copy) NSArray<NSNumber *> *bandFreqHz;
@property (nonatomic, copy) NSArray<NSNumber *> *bandGainDb;
@property (nonatomic, copy) NSArray<NSNumber *> *bandQ;
/// 0 off, 1 spectrum, 2 RTA.
@property (nonatomic) NSInteger analyzerMode;
@property (nonatomic) BOOL accumulate;
@property (nonatomic) BOOL beforeAfter;
/// 0 fast, 1 medium, 2 slow, 3 hold, 4 live.
@property (nonatomic) NSInteger peakDecayMode;
@property (nonatomic) double spectrumNyquistHz;
/// The passband the graph's range follows: the RX bandwidth for Rx, the TX
/// bandwidth for Tx (Hz, current mode).
@property (nonatomic) NSInteger bandwidthHz;
/// The receiver's mode ("USB", "DIGU", ...).
@property (nonatomic, copy) NSString *mode;
@end

/// One QRV board row.
@interface LyraQrvRow : NSObject
@property (nonatomic, copy) NSString *call;
@property (nonatomic, copy) NSString *band;
@property (nonatomic, copy) NSString *mode;
/// The posted frequency, or -1 when the station did not share one.
@property (nonatomic) int64_t hz;
@property (nonatomic, copy) NSString *app;
@property (nonatomic, copy) NSString *note;
/// A Lyra row that shared its frequency: double-click tunes to it.
@property (nonatomic) BOOL spottable;
@end

/// The QRV board client's state.
@interface LyraQrvReading : NSObject
/// QRV is turned on in Settings → Network.
@property (nonatomic) BOOL optIn;
/// This station is on the board (heartbeats running).
@property (nonatomic) BOOL publishing;
@property (nonatomic, copy) NSString *callsign;
@property (nonatomic, copy) NSString *lastError;
@property (nonatomic, copy) NSArray<LyraQrvRow *> *rows;
@end

/// One signal CW Skim is following (Skim row).
@interface LyraCwSkimRow : NSObject
@property (nonatomic) NSInteger rowId;
@property (nonatomic) double freqHz;
@property (nonatomic) double snrDb;
@property (nonatomic) NSInteger wpm;
@property (nonatomic, copy) NSString *text;
@property (nonatomic) int64_t firstSeenMs;
@property (nonatomic) int64_t lastHeardMs;
@end

/// A Skim spot.
@interface LyraCwSkimSpot : NSObject
@property (nonatomic, copy) NSString *call;
@property (nonatomic) double freqHz;
@property (nonatomic) double snrDb;
@property (nonatomic) NSInteger wpm;
@property (nonatomic) int64_t lastHeardMs;
@end

/// CW Skim's state.
@interface LyraCwSkimReading : NSObject
@property (nonatomic) BOOL enabled;
/// "off", "loading", "model not found", "outside CW segment", "paused for TX", "skimming".
@property (nonatomic, copy) NSString *status;
@property (nonatomic, copy) NSArray<LyraCwSkimRow *> *rows;
@property (nonatomic, copy) NSArray<LyraCwSkimSpot *> *spots;
/// The Live tab: RX1's carrier and the skim span (0, 0 outside the CW segment).
@property (nonatomic) double vfoHz;
@property (nonatomic) double spanLowHz;
@property (nonatomic) double spanHighHz;
/// The Skim colour setting, "#rrggbb".
@property (nonatomic, copy) NSString *skimColor;
/// The Spectrum card's waterfall speed setting.
@property (nonatomic) NSInteger spectrumRowsPerSecond;
@end

/// One column of the Live tab's waterfall.  db holds Float32 dB over the noise floor, lowest
/// frequency first, binHz apart from lowHz.
@interface LyraCwSkimColumn : NSObject
@property (nonatomic) int64_t serial;
@property (nonatomic) double lowHz;
@property (nonatomic) double binHz;
@property (nonatomic, copy) NSData *db;
@end

@interface LyraEngineFacade (Panels)

/// Runs on the main thread when a panel's state changes, from any window.
/// Pass nil to stop.
- (void)setPanelChangeCallback:(nullable LyraPanelChangeCallback)callback;

/// Asks the console to re-read its state (a native panel opened or closed).
- (void)notifyConsoleChange:(LyraEngineChange)change;

/// The CW decoder's output stream, for the native decoder panel.  The decoder's
/// state (on/off, engine, model availability, blank penalty) reports as an
/// "engine" panel change.  Pass nil to stop.
- (void)setCwDecodeCallback:(nullable LyraCwDecodeCallback)callback;

/// The CW console's send-as-you-type display.  Pass nil to stop.
- (void)setCwTypeAheadCallback:(nullable LyraCwTypeAheadCallback)callback;

/// A native panel opened for the first time: starts what its Qt panel started
/// when it loaded.  "qso" feeds the decoded CW copy to the QSO tracker and keeps
/// its "my call" on Prefs' callsign.  Unknown names do nothing; repeats too.
- (void)preparePanel:(NSString *)panel;

#pragma mark Panel objects

/// A Q_PROPERTY of a panel object, by the object's panel name ("speech",
/// "combinator", "plate", ... see src/bridge/panel_objects.cpp): an NSNumber,
/// NSString, NSArray or NSDictionary.  Nil when the object or property is
/// unknown.
- (nullable id)panelValueForObject:(NSString *)object property:(NSString *)property;
/// Writes through the property's setter, when the object's policy allows it.
- (BOOL)setPanelValue:(id)value object:(NSString *)object property:(NSString *)property;
/// Calls a Q_INVOKABLE the object's policy allows.  Its result boxed, NSNull
/// for a void method that ran, nil when it did not run.
- (nullable id)invokePanelObject:(NSString *)object
                          method:(NSString *)method
                       arguments:(NSArray *)arguments;
/// From now on, any signal of the object reports to the panel callback under
/// the object's name.  Idempotent.
- (void)watchPanelObject:(NSString *)object;

#pragma mark CW Skim

/// Nil when the engine has no CW Skim.  Changes (at most about ten a second)
/// report as the "cwskim" panel change.
- (nullable LyraCwSkimReading *)cwSkimReading;
/// The Live tab's waterfall speed, 0 while none is on screen.  Only while it is over 0 do new
/// columns report, as the "cwskim.columns" panel change.
- (void)setCwSkimColumnsPerSecond:(double)perSecond;
/// The newest waterfall column's serial, 0 before the first.
@property (nonatomic, readonly) int64_t cwSkimColumnSerial;
/// The waterfall columns after `serial`, oldest first, of the last 120.
- (NSArray<LyraCwSkimColumn *> *)readCwSkimColumnsAfter:(int64_t)serial;
/// The CW Skim switch (saved).
- (void)setCwSkimEnabled:(BOOL)on;
/// A Skim row click: RX1 to that carrier, CWU unless already in CW.
- (void)tuneCwSkimHz:(double)hz;
/// A Skim spot click: the spot bus tunes it as a panadapter click does.
- (void)activateCwSkimSpot:(NSString *)call;

#pragma mark QRV board

/// Nil when the client is not built.  Changes report as the "qrv" panel change.
- (nullable LyraQrvReading *)qrvReading;
/// QRV (publish this station) or QRT (leave the board now).
- (void)setQrvPublishing:(BOOL)on;
/// The roster is fetched only while a QRV panel is showing.
- (void)setQrvRosterWatching:(BOOL)on;
/// Tunes the focused receiver to a roster row's frequency and posted mode.
- (void)tuneQrvSpotHz:(int64_t)hz mode:(NSString *)mode;

#pragma mark Equalisers

/// Nil when that equaliser does not exist (engine gone, or not built).
- (nullable LyraEqReading *)eqReadingForSide:(LyraEqSide)side;
/// The summed response in dB at each frequency, as the engine applies it.
- (NSArray<NSNumber *> *)eqResponseForSide:(LyraEqSide)side
                             atFrequencies:(NSArray<NSNumber *> *)hz;
/// The latest analyzer frame, dBFS per bin from DC to Nyquist, as float32.
/// Empty when there is none.
- (NSData *)eqSpectrumForSide:(LyraEqSide)side beforeEq:(BOOL)before;

- (void)setEqBypass:(BOOL)bypass side:(LyraEqSide)side;
- (void)setEqMakeupDb:(double)db side:(LyraEqSide)side;
- (void)setEqSelectedBand:(NSInteger)band side:(LyraEqSide)side;
- (void)setEqBand:(NSInteger)band enabled:(BOOL)on side:(LyraEqSide)side;
- (void)setEqBand:(NSInteger)band type:(NSInteger)type side:(LyraEqSide)side;
- (void)setEqBand:(NSInteger)band freqHz:(double)hz side:(LyraEqSide)side;
- (void)setEqBand:(NSInteger)band gainDb:(double)db side:(LyraEqSide)side;
- (void)setEqBand:(NSInteger)band q:(double)q side:(LyraEqSide)side;
- (void)resetEqBand:(NSInteger)band side:(LyraEqSide)side;
- (void)resetEqAllBandsForSide:(LyraEqSide)side;
- (void)setEqAnalyzerMode:(NSInteger)mode side:(LyraEqSide)side;
- (void)setEqAccumulate:(BOOL)on side:(LyraEqSide)side;
- (void)setEqBeforeAfter:(BOOL)on side:(LyraEqSide)side;
- (void)setEqPeakDecayMode:(NSInteger)mode side:(LyraEqSide)side;

@end

NS_ASSUME_NONNULL_END
