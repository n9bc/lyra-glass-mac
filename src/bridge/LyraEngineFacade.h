// Lyra — Obj-C facade over the C++ radio engine for the native SwiftUI console.
//
// Holds raw (non-owning) pointers to HL2Stream, WdspEngine and MeterModel
// (plus Prefs, HL2Discovery, ProfileManager and, once attached, the
// EngineHost), subscribes to their Qt signals (through the Console category),
// and exposes control methods plus a few reads (saved radio IP, spectrum copy,
// band table).  The Console category below serves the native console
// (Observatory/Backend/EngineFacade.swift).  No Qt or C++ type appears in this
// header: it is imported from Swift, so it pulls in Foundation only.
//
// Threading: Qt signals fire on the main thread, so the console change
// callback runs on the main thread too.  All methods must be called from the
// main thread.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// A block of received audio (mono float32 at rateHz), delivered on the main thread; `samples`
// is valid only for the call, so copy out of it.
typedef void (^LyraConsoleAudioBlockHandler)(const float *samples, NSInteger count, NSInteger rateHz, BOOL voice);

/// Which groups of engine state changed.  The bit values match the Swift
/// `EngineChange` option set.
typedef NS_OPTIONS(NSInteger, LyraEngineChange) {
    LyraEngineChangeRadio   = 1 << 0,
    LyraEngineChangeDsp     = 1 << 1,
    LyraEngineChangeAudio   = 1 << 2,
    LyraEngineChangeMeters  = 1 << 3,
    LyraEngineChangeStats   = 1 << 4,
    LyraEngineChangeSession = 1 << 5,
    // Spots, the band plan or the band-plan preferences changed.
    LyraEngineChangeOverlays = 1 << 6,
    // The HamQSL solar feed (SolarService) changed.
    LyraEngineChangePropagation = 1 << 7,
};

typedef void (^LyraEngineChangeCallback)(LyraEngineChange change);
// An operator alert (EngineHost::alert): kind is "ownCall", "weather",
// "timeSync" or "chime" (a sound with no text).  Called on the main thread.
typedef void (^LyraEngineAlertCallback)(NSString *kind, NSString *title,
                                        NSString *body, BOOL sound);

#pragma mark Console readings
// Plain value bags filled by the Console category's reads, one per
// `EngineState` field group.  Units and sentinels are as in EngineState.swift.

@interface LyraRadioReading : NSObject
@property (nonatomic) uint32_t rx1Hz;
@property (nonatomic) NSInteger markerOffsetHz;
@property (nonatomic) uint32_t rx2Hz;
@property (nonatomic) NSInteger markerOffsetHzRx2;
@property (nonatomic) NSInteger cwPitchHz;
@property (nonatomic) uint32_t vfoBHz;
@property (nonatomic) BOOL subEnabled;
@property (nonatomic) BOOL splitEnabled;
/// The split is a repeater's offset.
@property (nonatomic) BOOL rptActive;
@property (nonatomic) NSInteger focusedRx;
@property (nonatomic) BOOL ritEnabled;
@property (nonatomic) NSInteger ritHz;
@property (nonatomic) BOOL xitEnabled;
@property (nonatomic) NSInteger xitHz;
@property (nonatomic) BOOL ctuneEnabled;
@property (nonatomic) uint32_t ctuneCenterHz;
@property (nonatomic) NSInteger splitShiftHz;
/// An old stretch of the band plays: rx1Hz, the CTUN centre, the mode and the filter are its own.
@property (nonatomic) BOOL replaying;
/// Where the radio itself still is then, for the logbook: the focused receiver's carrier and mode.
@property (nonatomic) int64_t liveCarrierHz;
@property (nonatomic, copy) NSString *liveMode;
/// And RX1's carrier, mode and filter width, whichever has the focus.
@property (nonatomic) int64_t liveMainCarrierHz;
@property (nonatomic, copy) NSString *liveMainMode;
@property (nonatomic) NSInteger liveMainFilterHz;
@end

@interface LyraFilterReading : NSObject
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, copy) NSString *modeRx2;
@property (nonatomic) NSInteger rxBandwidth;
@property (nonatomic) NSInteger rx2Bandwidth;
@property (nonatomic) NSInteger stepHz;
@property (nonatomic) NSInteger stepHzRx2;
@property (nonatomic) NSInteger filterLowHz;
@property (nonatomic) NSInteger txFilterLowHz;
@property (nonatomic) NSInteger txBandwidthHz;
@property (nonatomic) BOOL bwLocked;
@end

@interface LyraDspReading : NSObject
@property (nonatomic, copy) NSString *agcMode;
@property (nonatomic) double agcThreshDb;
@property (nonatomic) double agcMaxGainDb;
@property (nonatomic) BOOL nbEnabled;
@property (nonatomic) double nbStrength;
@property (nonatomic) BOOL binEnabled;
@property (nonatomic) BOOL nrEnabled;
@property (nonatomic) NSInteger nrMode;
@property (nonatomic) BOOL nnrEnabled;
@property (nonatomic) BOOL nnrAvailable;
@property (nonatomic) BOOL anfEnabled;
// ANF strength 0..1 (NaN until the engine reports it) and the SNB blanker.
@property (nonatomic) double anfStrength;
@property (nonatomic) BOOL snbEnabled;
@property (nonatomic) BOOL lmsEnabled;
@property (nonatomic) BOOL squelchEnabled;
@property (nonatomic) BOOL apfEnabled;
@property (nonatomic) BOOL notchEnabled;
@property (nonatomic) NSInteger notchCount;
// Levels shared by both receivers.  NaN means the engine has not reported one.
@property (nonatomic) double lmsStrength;
@property (nonatomic) double squelchThreshold;
@property (nonatomic) double apfGainDb;
@property (nonatomic) double binDepth;
@property (nonatomic) double nnrMaskFloorDb;
@property (nonatomic) double autoAgcMarginDb;
@property (nonatomic) NSInteger nnrModel;
@property (nonatomic) BOOL autoAgcThresh;
// EMNR tuning: the AEPF post-filter and the noise-power estimator
// (0 OSMS, 1 MCRA).
@property (nonatomic) BOOL aepfEnabled;
@property (nonatomic) NSInteger npeMethod;
@end

@interface LyraFrontEndReading : NSObject
@property (nonatomic) NSInteger lnaDb;
@property (nonatomic) BOOL autoLna;
// adcOverload is the red rung only (tier 2), as HL2Stream::adcOverload.
@property (nonatomic) BOOL adcOverload;
// The overload ladder of the front end in use (ActiveFrontEndModel's
// routing): 0 quiet, 1 seen recently (decaying), 2 sustained, the
// auto-attenuator acts on it.
@property (nonatomic) NSInteger adcOverloadTier;
@property (nonatomic) NSInteger rxPort;
@end

@interface LyraAudioReading : NSObject
@property (nonatomic) double afGainDb;
@property (nonatomic) double volume;
@property (nonatomic) BOOL muted;
@property (nonatomic) double volumeRx2;
@property (nonatomic) BOOL mutedRx2;
@property (nonatomic) double balance;
@property (nonatomic) BOOL monEnabled;
@property (nonatomic) double monVolume;
@property (nonatomic, copy) NSString *outputDevice;
// WdspEngine::audioOutputDevices(), read once per facade (the engine enumerates
// them in its constructor and never refreshes). Index 0 is the HL2 jack.
@property (nonatomic, copy) NSArray<NSString *> *outputDevices;
@property (nonatomic) NSInteger outputDeviceIndex;
@end

@interface LyraMeterReading : NSObject
@property (nonatomic) double sMeterDbm;
@property (nonatomic) double sMeterDbmRx2;
@property (nonatomic) double snrDb;
@property (nonatomic) NSInteger spanHz;
@property (nonatomic) NSInteger iqRateHz;
@property (nonatomic) NSInteger sampleRateHz;
@end

// Display geometry from WdspEngine and the spectrum display preferences
// (Prefs, SpotStore).  Units and sentinels as EngineState.Display.
@interface LyraDisplayReading : NSObject
@property (nonatomic) NSInteger spanHz;
@property (nonatomic) NSInteger iqRateHz;
@property (nonatomic) double zoom;
@property (nonatomic) BOOL txOwnsAnalyzer;
@property (nonatomic) double passbandLowHz;
@property (nonatomic) double passbandHighHz;
@property (nonatomic) double passbandLowHzRx2;
@property (nonatomic) double passbandHighHzRx2;
// The RX2 analyzer runs while SUB is on: the radio has two ADCs, or the app
// called -showRx2SpectrumOnOneAdc.
@property (nonatomic) BOOL rx2SpectrumAvailable;
@property (nonatomic) double dbMin;
@property (nonatomic) double dbMax;
@property (nonatomic) BOOL dbAuto;
@property (nonatomic) double waterfallDbMin;
@property (nonatomic) double waterfallDbMax;
@property (nonatomic) BOOL waterfallDbAuto;
@property (nonatomic) NSInteger waterfallSpeed;
@property (nonatomic) NSInteger waterfallPalette;
// 768 bytes (256 RGB triples) for a preset palette; empty for the custom ramp.
@property (nonatomic, copy) NSData *waterfallLut;
// 0xRRGGBB of Prefs.waterfallColor, the custom ramp's base.
@property (nonatomic) uint32_t waterfallBaseRGB;
@property (nonatomic) BOOL peakEnabled;
@property (nonatomic) double peakHoldSecs;
@property (nonatomic) double peakDecayDbps;
@property (nonatomic) NSInteger smoothing;
// Prefs.gridLevel (0-100) and Prefs.targetFps (frames per second).
@property (nonatomic) NSInteger gridLevel;
@property (nonatomic) NSInteger targetFps;
// Prefs.noiseFloorEnabled / noiseFloorColor (0xRRGGBB): the spectrum's noise-floor line.
@property (nonatomic) BOOL noiseFloorEnabled;
@property (nonatomic) uint32_t noiseFloorRGB;
// Prefs.cursorReadout: the frequency label that follows the pointer over the display.
@property (nonatomic) BOOL cursorReadout;
// WdspEngine::hoverHeard: the run that sounds, 0 for none.
@property (nonatomic) uint32_t hoverRun;
// Prefs.peakShowAudioHz / peakShowDb / peakColor: label the strongest peaks in
// the passband with their audio frequency and dB, in peakRGB (0xRRGGBB).
@property (nonatomic) BOOL peakShowAudioHz;
@property (nonatomic) BOOL peakShowDb;
@property (nonatomic) uint32_t peakRGB;
@property (nonatomic) NSInteger scrollStepHz;
@property (nonatomic) BOOL round100;
@property (nonatomic) BOOL stickyWheel;
@property (nonatomic) BOOL bandPlanSegments;
@property (nonatomic) BOOL bandPlanLandmarks;
@property (nonatomic) BOOL bandPlanBeacons;
// Prefs.bandPlanEdges / bandPlanClassEdges: the band-edge lines and the US
// licence-class phone edges (LyraEngineFacadeBandPlan.h reads them).
@property (nonatomic) BOOL bandPlanEdges;
@property (nonatomic) BOOL bandPlanClassEdges;
// Prefs.cbBandEnabled: the 11 m / CB band chip and the channel markers.
@property (nonatomic) BOOL cbBandEnabled;
@property (nonatomic) BOOL showSpots;
@end

// One band-plan segment (BandPlan::segments), clipped to the window.
@interface LyraSegmentReading : NSObject
@property (nonatomic) double lowHz;
@property (nonatomic) double highHz;
@property (nonatomic, copy) NSString *label;
@property (nonatomic) BOOL channel;
// A channel's unclipped low edge; NaN for other segments.
@property (nonatomic) double qsyHz;
// The segment's colour key: "CW", "DIG", "SSB", "FM", "MIX" or "BC".
@property (nonatomic, copy) NSString *kind;
// 0xRRGGBB of the operator's colour for this kind (Prefs.bandPlanColor), or -1
// while it is still the default, which the console draws from its own palette.
@property (nonatomic) NSInteger overrideRGB;
@end

// One BandPlan::landmarks entry (watering hole or NCDXF beacon).
@interface LyraLandmarkReading : NSObject
@property (nonatomic) double hz;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *mode;
@property (nonatomic) BOOL beacon;
@end

// One SpotStore::spotsInSpan entry; hz is the carrier frequency.
@interface LyraSpotReading : NSObject
@property (nonatomic, copy) NSString *call;
@property (nonatomic) double hz;
@property (nonatomic) BOOL mine;
@property (nonatomic, copy) NSString *mode;
@property (nonatomic) double addedMs;   // last arrival, ms since the epoch
@property (nonatomic, copy) NSString *country;   // DXCC ISO-2, "" if unknown
@property (nonatomic) BOOL worked;   // worked / dupe (SpotStore::setWorked, or the logbook's status 3)
// The logbook's verdict (SpotStore::setLogStatus): 0 none, 1 new DXCC, 2 new band.
@property (nonatomic) NSInteger need;
// The spotter's comment.
@property (nonatomic, copy) NSString *text;
// Who reported it ("W3LPL", "K1TTT-#"), "" when the source gives none (whole list only).
@property (nonatomic, copy) NSString *spotter;
// This station's CW Skim hears it now (whole list only).
@property (nonatomic) BOOL skimHeard;
@end

// One WdspEngine::notches() entry; offsets are from the display centre.
@interface LyraNotchReading : NSObject
@property (nonatomic) double offsetHz;
@property (nonatomic) double widthHz;
@property (nonatomic) BOOL active;
@end

@interface LyraOverlayReading : NSObject
@property (nonatomic, copy) NSArray<LyraSegmentReading *> *segments;
@property (nonatomic, copy) NSArray<LyraLandmarkReading *> *landmarks;
@property (nonatomic, copy) NSArray<LyraSpotReading *> *spots;
// SpotStore::displayMax: the most spot labels shown at once (0 = no limit).
// `spots` is read without it; the console applies it.
@property (nonatomic) NSInteger spotDisplayMax;
@end

@interface LyraTelemetryReading : NSObject
@property (nonatomic) double tempC;
@property (nonatomic) double supplyV;
@property (nonatomic) double paCurrentA;
@end

@interface LyraTransmitReading : NSObject
@property (nonatomic) BOOL moxActive;
@property (nonatomic) BOOL txDisplayActive;
@property (nonatomic) BOOL txInhibit;
@property (nonatomic) NSInteger driveRaw;
@property (nonatomic) NSInteger tuneDrivePct;
@property (nonatomic) double micGainDb;
@property (nonatomic) BOOL vox;
@property (nonatomic) BOOL wfIdArmed;   // Prefs::wfIdEnabled
@property (nonatomic) BOOL attOnTx;
@property (nonatomic) BOOL swrProtect;
@property (nonatomic) BOOL psArmed;
@property (nonatomic) NSInteger psFeedback;
@property (nonatomic) double fwdPowerW;
@property (nonatomic) double ratedPowerW;   // MeterModel::pwrRatedMaxW
@property (nonatomic) double swr;
@property (nonatomic) double alcDb;
@property (nonatomic) double micLevelDb;
@end

@interface LyraSessionReading : NSObject
@property (nonatomic, copy) NSString *profileName;
@property (nonatomic) BOOL profileModified;
@property (nonatomic, copy) NSString *statusMessage;
@end

@interface LyraLinkReading : NSObject
@property (nonatomic) BOOL running;
@property (nonatomic) BOOL p2Running;
@property (nonatomic) BOOL isP2Rig;
@property (nonatomic) double datagramsPerSec;
@property (nonatomic, copy) NSString *targetIp;
@property (nonatomic, copy) NSString *savedIp;
@property (nonatomic, copy) NSString *rigLabel;
@property (nonatomic, copy, nullable) NSString *firmware;
@property (nonatomic) BOOL autoConnectOnLaunch;
@end

@interface LyraEngineFacade : NSObject

// Opaque C++ pointers (HL2Stream*, WdspEngine*, MeterModel*) cast to void* at
// the call site.  The facade does not own them; call -invalidate before they
// are destroyed.
+ (instancetype)facadeWithStream:(void *)stream
                             dsp:(void *)dsp
                           meter:(void *)meter;

// As above, plus Prefs*, HL2Discovery* and ProfileManager* for the console
// (null for the console reads and calls they serve to do nothing).
+ (instancetype)facadeWithStream:(void *)stream
                             dsp:(void *)dsp
                           meter:(void *)meter
                           prefs:(nullable void *)prefs
                       discovery:(nullable void *)discovery
                        profiles:(nullable void *)profiles;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

#pragma mark Radio actions

- (void)setRx1FreqHz:(uint32_t)hz;
- (void)setVfoBHz:(uint32_t)hz;
- (void)setSplitEnabled:(BOOL)on;

/// Last-connected radio IP from the rig registry / QSettings.
@property (nonatomic, readonly, copy) NSString *savedRadioIp;
// YES when the radio answered the last connect's scan as in use by another
// program.  The connect goes ahead anyway: the radio can still say so for a
// moment after the other program closed.
@property (nonatomic, readonly) BOOL radioWasInUse;

#pragma mark DSP actions

- (void)setAgcMode:(NSString *)mode;

#pragma mark Audio actions

- (void)setVolume:(double)volume;
- (void)setMuted:(BOOL)on;
- (void)setAfGainDb:(double)db;

#pragma mark Spectrum

// Copies up to maxBins display-width dB values into dst; returns the count
// written (0 when no spectrum is available).
- (int)copySpectrumInto:(float *)dst maxBins:(int)maxBins;

#pragma mark Bands

// One NSDictionary per amateur band, low to high:
// @"name" (NSString), @"low" / @"high" / @"defaultHz" (NSNumber int),
// @"mode" (NSString).
- (NSArray<NSDictionary<NSString *, id> *> *)amateurBands;
// Index into -amateurBands of the band containing hz, or -1.
- (NSInteger)bandIndexForFreq:(NSInteger)hz;

#pragma mark Teardown

// Cancels a pending console connect (its retry timer and discovery sweep),
// disconnects every Qt signal subscription (all made by the Console
// category) and drops the change callback and the C++ pointers.  Safe to call more than once; every
// method is a no-op after (reads return their defaults).  The Observatory
// calls it on QCoreApplication::aboutToQuit.
- (void)invalidate;

@end

#pragma mark - Console (LyraEngineFacadeConsole.mm)

// Serves the native console.  Main thread only.  Reads come live from the C++
// objects on every call; nothing is cached except the last status-bus text.
@interface LyraEngineFacade (Console)

// Late binding to the EngineHost* (it is built after the facade): keeps the
// band memory, follows the alerts, the status bus, the spot store and the
// band plan, binds Prefs.rxBandwidth and Prefs.zoom to the engine (bindings
// that only the QML panels made, and the console build has no QML), and
// subscribes the Controls category.
- (void)attachEngineHost:(void *)engineHost;

// The one change handler (nil clears it).
- (void)setConsoleChangeCallback:(nullable LyraEngineChangeCallback)callback;
// The one alert handler (nil clears it).  The console posts each alert as a
// macOS notification.
- (void)setConsoleAlertCallback:(nullable LyraEngineAlertCallback)callback;
// The engine log file's path (LogBuffer), or nil before it is open.
- (nullable NSString *)consoleLogFilePath;
// The release's codename, shown in About next to the bundle version.
- (NSString *)consoleAppCodename;
// Starts a PC clock-drift check; its result arrives as a "timeSync" alert.
- (void)checkClockDrift;

- (LyraRadioReading *)consoleRadio;
- (LyraFilterReading *)consoleFilter;
- (LyraDspReading *)consoleDsp;
- (LyraFrontEndReading *)consoleFrontEnd;
- (LyraAudioReading *)consoleAudio;
- (LyraMeterReading *)consoleMeters;
- (LyraTelemetryReading *)consoleTelemetry;
- (LyraTransmitReading *)consoleTransmit;
- (LyraSessionReading *)consoleSession;
- (LyraLinkReading *)consoleLink;
- (LyraDisplayReading *)consoleDisplay;
// Every segment, landmark (digital and beacons) and spot in the window
// centreHz +/- spanHz / 2; the console applies its display flags itself.
// Empty until the host window is attached.  Allocates: call on a change, not
// per frame.
- (LyraOverlayReading *)consoleOverlaysCentreHz:(double)centreHz spanHz:(double)spanHz
    NS_SWIFT_NAME(consoleOverlays(centreHz:spanHz:));

#pragma mark Spectrum (console)

// As -copySpectrumInto:maxBins:, for the RX2 analyzer (WdspEngine::
// copySpectrumRx2): 0 on a single-ADC radio, where it opens only after
// -showRx2SpectrumOnOneAdc.
- (int)copySpectrumRx2Into:(float *)dst maxBins:(int)maxBins;
// Gives RX2 its spectrum on a radio with one ADC too, from RX2's own stream.
- (void)showRx2SpectrumOnOneAdc;
// The main waterfall row (WdspEngine::copyWaterfallSpectrum).
- (int)copyWaterfallInto:(float *)dst maxBins:(int)maxBins;

#pragma mark Audio terrain tap (console)

// Turns the console's own audio tap on or off (WdspEngine::setConsoleAudioStreaming). It is a
// separate flag from the TCI server's, so neither switches the other's stream off. Main thread.
- (void)setConsoleAudioStreaming:(BOOL)on;
// Sets the one handler that receives each audio block while the tap is on (replacing any earlier
// one; nil removes it). Blocks are queued to the main thread; none arrive while the tap is off.
// `voice` marks the operator's own audio on the air, after the EQ and compression
// (WdspEngine::consoleVoiceBlock); the other blocks are what the receiver hears.
- (void)setConsoleAudioBlockHandler:(nullable LyraConsoleAudioBlockHandler)handler;

#pragma mark Audio calls

// WdspEngine setters; each clamps and persists itself. Main thread.
- (void)setVolumeRx2:(double)volume;
- (void)setMutedRx2:(BOOL)on;
- (void)setBalance:(double)balance;
- (void)setMonEnabled:(BOOL)on;
- (void)setMonVolume:(double)volume;
// Index 0 = HL2 jack, n = PC device n-1. Briefly blocks the main thread
// while the sink restarts.
- (void)setAudioOutputDevice:(NSInteger)index;

#pragma mark DSP level calls

// WdspEngine setters; each clamps and persists itself. Main thread.
- (void)setNbStrength:(double)strength;
- (void)setLmsStrength:(double)strength;
- (void)setAnfStrength:(double)strength;
// EMNR: the AEPF post-filter on or off, and the NPE method (0 OSMS, 1 MCRA).
- (void)setAepfEnabled:(BOOL)on;
- (void)setNpeMethod:(NSInteger)method;
- (void)setSquelchThreshold:(double)threshold;
- (void)setApfGainDb:(double)db;
- (void)setBinDepth:(double)depth;
- (void)setNnrMaskFloorDb:(double)db;
- (void)setNrMode:(NSInteger)mode;
- (void)setNnrModel:(NSInteger)model;
// Clamps to -160...+2; the engine itself releases Auto AGC-T.
- (void)setAgcThreshDb:(double)db;
- (void)setAutoAgcThresh:(BOOL)on;
- (void)setAutoAgcMarginDb:(double)db;

#pragma mark Notch calls

// WdspEngine manual notches (RX1 only).  Offsets are Hz from the display centre.
// Indices shift down on removal; every edit rebuilds the WDSP notch database.
- (NSArray<LyraNotchReading *> *)notches;
// Adds a notch and turns the notch filter on; the width is floored at 10 Hz.
- (void)addNotch:(double)offsetHz width:(double)widthHz;
- (void)moveNotch:(NSInteger)index offset:(double)offsetHz;
// Clamped by the engine to 10...20000 Hz.
- (void)setNotchWidth:(NSInteger)index width:(double)widthHz;
- (void)removeNotch:(NSInteger)index;

#pragma mark Display calls

// HL2Stream::setCtuneCenterHz: moves the locked CTUN display centre.
- (void)setCtuneCenterHz:(uint32_t)hz;
// Prefs writes; the engine follows Prefs.zoom (bound in -attachEngineHost:).
- (void)writeZoomPref:(double)zoom;
// Prefs::setFilterLow (clamped 0...500 by Prefs) and Prefs::setRxBandwidth for the current mode.
- (void)writeFilterLowPref:(NSInteger)hz;
- (void)writeRxBandwidthPref:(NSInteger)hz;
// Prefs::setDbMin / setDbMax / setDbAuto. Prefs writes the live RX or TX pair itself.
- (void)writeDbMinPref:(double)db;
- (void)writeDbMaxPref:(double)db;
- (void)writeDbAutoPref:(BOOL)on;
- (void)writeScrollStepPref:(NSInteger)hz;
- (void)writeRound100Pref:(BOOL)on;
// Off writes only peakEnabled, keeping the hold time for the next time on.
- (void)writePeakPrefEnabled:(BOOL)enabled holdSecs:(double)secs;
- (void)writeSmoothingPref:(NSInteger)value;
- (void)writeBandPlanSegmentsPref:(BOOL)on;
// SpotStore::setShowSpots (persisted under spots/).
- (void)writeShowSpotsPref:(BOOL)on;
- (void)writeSpotDisplayMax:(NSInteger)n;
// Prefs::setVfoStepHz / setVfoStepHzRx2 for the receiver's current mode,
// the keys -consoleFilter reads.
- (void)writeStepPref:(NSInteger)hz rx2:(BOOL)rx2;
// SpotStore::activate: tunes to the spot (the store guards transmit).
- (void)activateSpotCall:(NSString *)call;
// SpotStore::setSplitFromSpots: a clicked spot sets or clears split.
- (void)setSplitFromSpots:(BOOL)on;
// HL2Stream::setElevenRxOnly: nothing may transmit on 11 m.
- (void)setElevenRxOnly:(BOOL)on;
// Prefs::setCbBandEnabled: 11 m among the bands, with its channel markers.
- (void)showElevenMeters;
// Instant replay (WdspEngine): replayBackSec is how far back it started, 0 while live.
- (void)enableReplay;
- (void)pressReplay;
- (void)stopReplay;
- (NSInteger)replayBackSec;
// SpotStore::allSpots: every spot the bank keeps, newest first, whatever the
// display shows (mine is always NO).
- (NSArray<LyraSpotReading *> *)consoleAllSpots;
// SpotStore::setLogStatus: the logbook's verdict for <call> on the band
// holding hz (0 none, 1 new DXCC, 2 new band, 3 worked).
- (void)setSpotLogStatusCall:(NSString *)call hz:(double)hz status:(NSInteger)status;
// SpotStore::showRbn: the display draws these (call, hz, text, spotter and
// addedMs count) in place of the bank's spots; nil goes back to the bank's.
- (void)showRbnSpots:(nullable NSArray<LyraSpotReading *> *)spots;

// Connects the active rig through ConnectionController::beginConnect.  Waits
// for the EngineHost's radioLayerReadyChanged when the radio layer is not up
// yet.  Does nothing while a session is live: a running
// P2 session, or a P1 stream with data (datagramsPerSec > 0).  Closes a P1
// stream that is running without data (a dead or stalled attempt), then finds
// a P1 radio with a P1-only discovery sweep: the HL2 with the rig's MAC, else
// the first HL2 found, else the active rig's last IP / radio/lastIp.  P2 rigs
// skip the sweep and go to beginConnect with the saved address (P1 only).
- (void)connectRadio;
// Closes a live P2 session, else the P1 stream.
- (void)disconnectRadio;

// NO when HL2Stream::txBlocksJumpFrom reports the jump blocked.
- (BOOL)requireJumpAllowedFromHz:(uint32_t)fromHz toHz:(uint32_t)toHz;
- (void)stopTxForBlockedJump;
- (void)setRx2FreqHz:(uint32_t)hz;
- (void)setSubEnabled:(BOOL)on;
- (void)setFocusedRx:(NSInteger)rx;
- (void)setRptActive:(BOOL)on;
- (void)setRitEnabled:(BOOL)on;
- (void)setXitEnabled:(BOOL)on;
// HL2Stream::setRitOffsetHz / setXitOffsetHz (clamped there to ±9999 Hz).  The
// nudge forms add to the live offset, so quick wheel ticks never read a stale value.
- (void)setRitOffsetHz:(NSInteger)hz;
- (void)setXitOffsetHz:(NSInteger)hz;
- (void)nudgeRitOffsetHz:(NSInteger)delta;
- (void)nudgeXitOffsetHz:(NSInteger)delta;
- (void)setCtuneEnabled:(BOOL)on;
// Through Prefs, which fans out to the engine, TX and band memory.
- (void)setReceiverMode:(NSString *)mode;
- (void)setReceiverModeRx2:(NSString *)mode;
- (void)setRxBandwidth:(NSInteger)hz;
- (void)setRx2Bandwidth:(NSInteger)hz;
- (void)setBwLocked:(BOOL)on;
// BandMemory::recallFreq for <name>; rx2 tunes and enables the sub receiver.
// An RX1 recall first releases an active GEN slot (GenSlots::deactivate).
- (void)recallBand:(NSString *)name defaultHz:(uint32_t)defaultHz rx2:(BOOL)rx2;
// name is a console DSP function id: NB BIN NR NNR ANF LMS SQ APF NF SNB.
- (void)setDspFunction:(NSString *)name enabled:(BOOL)on;

- (void)quitApplication;

@end

#pragma mark - Controls (LyraEngineFacadeControls.mm)

// HamQSL solar/propagation (SolarService) for the console's Propagation panel.
@interface LyraPropagationReading : NSObject
// False until the first fetch succeeds.
@property (nonatomic) BOOL valid;
@property (nonatomic) BOOL daylight;
// -1 when the feed gave no number ("", "N/A", "?").
@property (nonatomic) NSInteger sfi;
@property (nonatomic) NSInteger aIndex;
@property (nonatomic) NSInteger kIndex;
// SolarService::bands(), low to high ("160" ... "6"), and one rating per band:
// 0 unknown, 1 good, 2 fair, 3 poor (SolarService::ratingForBand).
@property (nonatomic, copy) NSArray<NSString *> *bands;
@property (nonatomic, copy) NSArray<NSNumber *> *ratings;
@property (nonatomic, copy) NSString *updated;
// Non-empty when the last fetch failed (the stale data is still shown).
@property (nonatomic, copy) NSString *error;
@end

// The rack stages and profiles the top bar shows, plus the captured-profile
// noise reducer (NR-C) the Noise and DSP panel drives.
@interface LyraControlsReading : NSObject
@property (nonatomic, copy) NSArray<NSString *> *profileNames;
// The profiles that change only the transmit audio.
@property (nonatomic, copy) NSArray<NSString *> *voiceNames;
// Rack stages "on" = not bypassed.  Speech is on when any of its stages is.
@property (nonatomic) BOOL speechOn;
@property (nonatomic) BOOL txEqOn;
@property (nonatomic) BOOL combinatorOn;
@property (nonatomic) BOOL plateOn;
@property (nonatomic) BOOL rxEqOn;
@property (nonatomic) BOOL rxEqAvailable;
@property (nonatomic) BOOL noiseCapturing;
@property (nonatomic) double noiseCaptureProgress;
@property (nonatomic) BOOL noiseProfileValid;
@property (nonatomic) BOOL noiseApplyEnabled;
@property (nonatomic) double noiseCaptureSeconds;
// NR-C tuning: strength 1..5 (over-subtraction), floor -30..-3 dB, smoothing
// 0..0.95 (NaN until the engine reports them), and the FFT size
// (2048/4096/8192, 0 until reported).
@property (nonatomic) double noiseStrength;
@property (nonatomic) double noiseFloorDb;
@property (nonatomic) double noiseSmoothing;
@property (nonatomic) NSInteger noiseFftSize;
// The saved noise profiles, in the engine's order, with each one's tag
// ("192k · 4096 · 2026-05-25") and whether it was captured at the IQ rate the
// radio runs now (loadNoiseProfile refuses one that was not).  The three
// arrays line up; noiseActiveProfile is the loaded one ("" = none).
@property (nonatomic, copy) NSArray<NSString *> *noiseProfileNames;
@property (nonatomic, copy) NSArray<NSString *> *noiseProfileInfos;
@property (nonatomic, copy) NSArray<NSNumber *> *noiseProfileRateMatches;
@property (nonatomic, copy) NSString *noiseActiveProfile;
// Top-bar tools: the tool panels the host has (console labels, in order),
// which of them are open, and the Apps shortcuts' display names.
@property (nonatomic, copy) NSArray<NSString *> *toolNames;
@property (nonatomic, copy) NSArray<NSString *> *openToolNames;
@property (nonatomic, copy) NSArray<NSString *> *appNames;
// Session recorder.
@property (nonatomic) BOOL recorderAvailable;
@property (nonatomic) BOOL recording;
@property (nonatomic) double recordingSeconds;
// Zero beat: the Prefs.zeroBeatMarkers switch and the estimator's reading.
@property (nonatomic) BOOL zeroBeatOn;
@property (nonatomic) BOOL zeroBeatActive;
@property (nonatomic) BOOL zeroBeatValid;
@property (nonatomic) double zeroBeatOffsetHz;
// Transmit: the console's TX enable switch (TxController, off at launch) and
// the onboard PA enable.
@property (nonatomic) BOOL txLive;
@property (nonatomic) BOOL paEnabled;
// SWR protect latch (HL2Stream::swrProtectReason): empty while not tripped,
// else e.g. "SWR 3.4:1".  Clears on the next key-down.
@property (nonatomic, copy) NSString *swrTripReason;
// Why the last press or text to key was refused, and why CW is stopped, each
// with what to do about it, for the operator (HL2Stream::keyRefusedText and
// cwStopText).  Empty when there is nothing to say; the refusal goes first.
@property (nonatomic, copy) NSString *keyRefusedText;
// That is about a key or foot switch that is still down, not one of the locks.
@property (nonatomic) BOOL keyRefusedByKey;
// One more with each press refused while keyRefusedText was there already: the
// engine says nothing new then.
@property (nonatomic) NSInteger refusedPresses;
@property (nonatomic, copy) NSString *cwStopText;
// Prefs::spaceBarPttEnabled: the Space bar toggles MOX (through TxController).
@property (nonatomic) BOOL spaceBarPtt;
// The MCP server (McpServer) and its transmit guard (TxGuard), for the top
// bar's MCP badge.  mcpRunning: the server is listening.  mcpAllowTransmit:
// the operator's "Allow MCP clients to transmit".  mcpTxKeyed: MCP holds a
// key-down, asked for or on the air (mcpTxOnAir), of mcpTxKind ("MOX",
// "TUNE", "2-Tone" or "CW"; "" while not keyed) with mcpTxSecondsLeft to go
// (0 while not keyed).  mcpTxBlocked: MCP transmit is stopped until the
// operator re-arms it, for mcpTxBlockReason.  mcpLastClient: the name the
// last MCP client gave ("" before one).
@property (nonatomic) BOOL mcpRunning;
@property (nonatomic) BOOL mcpAllowTransmit;
@property (nonatomic) BOOL mcpTxKeyed;
@property (nonatomic) BOOL mcpTxOnAir;
@property (nonatomic, copy) NSString *mcpTxKind;
@property (nonatomic) double mcpTxSecondsLeft;
@property (nonatomic) BOOL mcpTxBlocked;
@property (nonatomic, copy) NSString *mcpTxBlockReason;
@property (nonatomic, copy) NSString *mcpLastClient;
@end

// Receive-side and settings controls the console added after the M4 maps.
// None of these keys the transmitter.  Main thread only.
@interface LyraEngineFacade (Controls)

// Called once from -attachEngineHost: (the solar service, rack models and
// recorder are the host's).  Subscribes to their change signals.
- (void)connectControlsSignals;

- (LyraPropagationReading *)consolePropagation;
- (LyraControlsReading *)consoleControls;
// SolarService::refresh: re-fetch if the cache is stale, else re-emit.
- (void)refreshPropagation;

// Front end: the P2 step attenuator on a running P2 session, else the HL2 LNA
// (ActiveFrontEndModel's routing).
- (void)setFrontEndValueDb:(NSInteger)db;
- (void)setFrontEndAuto:(BOOL)on;
// HL2Stream::setHl2RxPort: 0 RF1, 2 Alt RX.
- (void)setRxInputPort:(NSInteger)port;

// ProfileManager::loadByUser / saveActive.
- (void)loadProfileNamed:(NSString *)name;
- (void)saveActiveProfile;
// Rack bypass: name is Speech, EQ, Combinator, Plating or RX EQ.  Speech
// turns every speech stage (gate, AGC, de-ess) on or off together.
- (void)setRackStage:(NSString *)name enabled:(BOOL)on;

// Captured-profile NR (WdspEngine): start (with the chosen length) or cancel
// a capture, the 3/5/10 s length, and the apply toggle.
- (void)toggleNoiseCapture;
- (void)setNoiseCaptureSeconds:(double)seconds;
- (void)setNoiseApply:(BOOL)on;
// NR-C tuning (WdspEngine clamps and persists each).  A new FFT size drops
// the live capture, the loaded profile and apply: re-capture at the new size.
- (void)setNoiseStrength:(double)strength;
- (void)setNoiseFloorDb:(double)db;
- (void)setNoiseSmoothing:(double)smoothing;
- (void)setNoiseFftSize:(NSInteger)size;
// Save the current capture under a name (overwrites a same-named profile),
// or load a saved one.  NO when there is no capture to save, or the profile
// is missing or was captured at another IQ rate.
- (BOOL)saveNoiseProfileNamed:(NSString *)name;
- (BOOL)loadNoiseProfileNamed:(NSString *)name;

// Transmit levels (settings only: none keys).  Drive is 0..100 % sent as
// round(pct*255/100) to HL2Stream::setTxDriveLevel; tune power is
// Prefs::setTuneDrivePct; mic gain is HL2Stream::setMicGainDb.
- (void)setTxDrivePct:(NSInteger)pct;
- (void)setTuneDrivePercent:(NSInteger)pct;
- (void)setTxMicGainDb:(double)db;

// Top-bar tools.  Shows (floating) or hides the named tool panel; PureSignal
// and Amp are refused here because they belong to the transmit bench (M5b).
- (void)toggleToolPanel:(NSString *)name;
// AppShortcuts::launch for the shortcut with this display name.
- (void)launchAppNamed:(NSString *)name;
// RecorderEngine::toggle (records receive audio; never keys).
- (void)toggleRecording;
// Prefs::setZeroBeatMarkers plus WdspEngine::setZeroBeatEnabled.
- (void)setZeroBeatOn:(BOOL)on;
// Hover to listen (WdspEngine): offsets are from the receiver's carrier.  The
// engine refuses a start on transmit or mute, and ends it by itself.  A stop ends
// only the run it names.
- (void)setHoverListenOn:(BOOL)on;
- (void)startHoverListenRx2:(BOOL)rx2 offsetHz:(double)hz run:(uint32_t)run;
- (void)moveHoverListenToOffsetHz:(double)hz;
- (void)stopHoverListenRun:(uint32_t)run;
// Transmit through TxController (src/engine), the one keying path.  press is
// "MOX", "TUN", "2-Tone" or "VOX"; while console TX is off a key-down is only
// logged, and a release always goes through.
- (void)txPress:(NSString *)press;
- (void)setConsoleTxLive:(BOOL)on;
// What a CW text sent now would meet, read live for Lyra Glass's contest keys
// (CwContestKeyer).  None of these keys.  The first is why the key-down gate
// would refuse the CW keyer, in the words the operator gets for a refused press
// (txrules::operatorText, else reasonText), "" when it would not.
- (NSString *)cwKeyerRefusal;
- (BOOL)cwKeyerBusy;
- (BOOL)moxKeyed;
// Prefs::setWfIdEnabled: arm or disarm the Waterfall ID (WaterfallIdController
// keys each burst through the key-down gate).
- (void)setWfIdArmed:(BOOL)on;
// The MCP badge's buttons (TxGuard); neither keys.  Stop ends MCP's key-down
// (or releases whatever is keyed) and blocks MCP transmit until Re-arm.
- (void)mcpStopTransmit;
- (void)mcpRearmTransmit;
// Transmit protections (settings; none keys): "ATT on TX", "SWR prot", "PA", "PS".
- (void)setTxProtection:(NSString *)name enabled:(BOOL)on;
// TX filter (settings; none keys): Prefs::setTxFilterLow (0...500) and
// Prefs::setTxBandwidth for the current mode family.  With BW lock on, Prefs
// mirrors both to RX itself.
- (void)writeTxFilterLowPref:(NSInteger)hz;
- (void)writeTxBandwidthPref:(NSInteger)hz;
// One "[console]" line in the engine log (command tracing).
- (void)logConsoleTrace:(NSString *)line;

@end

NS_ASSUME_NONNULL_END
