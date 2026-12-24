// Lyra — the facade's BandPlan category: the band-plan overlays the native
// console draws beyond the segment strip and landmarks (the band-edge lines
// and the US licence-class phone edges), the transmit out-of-band advisory,
// and the transmit signal's width for the split TX marker.  All three were drawn only by the Qt panadapter's QML
// (PanadapterPanel.qml), which Phase 1 deletes.  The advisory's rules live in
// C++ (bandplan.h txWarning), so this category only gathers its inputs.
//
// Foundation only (imported from Swift).  Main thread only.

#import "LyraEngineFacade.h"

NS_ASSUME_NONNULL_BEGIN

/// One vertical marker on the frequency axis.
@interface LyraBandEdgeReading : NSObject
@property (nonatomic) double hz;
/// A band edge's band ("40m"), or a class edge's class ("EXTRA", "GEN"...).
@property (nonatomic, copy) NSString *label;
@end

@interface LyraBandEdgesReading : NSObject
/// BandPlan::edges: the low and high edge of every allocation in view.
@property (nonatomic, copy) NSArray<LyraBandEdgeReading *> *edges;
/// BandPlan::classEdges: US phone sub-band edges by licence class (empty
/// for any other region).
@property (nonatomic, copy) NSArray<LyraBandEdgeReading *> *classEdges;
@end

/// One CB channel marker (BandPlan::cbChannels).
@interface LyraCbChannelReading : NSObject
@property (nonatomic) double hz;
/// "Ch19".
@property (nonatomic, copy) NSString *label;
/// "Highway / truckers", "Emergency", "SSB"... or "".
@property (nonatomic, copy) NSString *note;
/// The click-tune mode for the region: "AM", "USB" or "LSB".
@property (nonatomic, copy) NSString *mode;
@end

/// The transmit out-of-band advisory (bandplan.h TxWarning).
@interface LyraTxBandWarningReading : NSObject
/// Transmitting with the signal outside the band plan.  NO whenever the
/// radio is not transmitting or Prefs.bandPlanTxWarn is off.
@property (nonatomic) BOOL out;
/// "TRANSMITTING OUT OF BAND", "TX BANDWIDTH OVER THE EDGE", ...
@property (nonatomic, copy) NSString *title;
/// The line under it: where the signal is and which edge it crosses.
@property (nonatomic, copy) NSString *detail;
@end

/// The occupied bandwidth of the transmit signal as offsets from its carrier
/// (bandplan.h txEmission): for USB 100 to 2900, for LSB -2900 to -100.
@interface LyraTxEmissionReading : NSObject
@property (nonatomic) double lowOffsetHz;
@property (nonatomic) double highOffsetHz;
@end

/// One GEN general-coverage slot (GenSlots): what its chip recalls.
@interface LyraGenSlotReading : NSObject
/// 1, 2 or 3.
@property (nonatomic) NSInteger slot;
/// The slot's last frequency (Hz) and mode; the slot follows the dial while active.
@property (nonatomic) double hz;
@property (nonatomic, copy) NSString *mode;
/// The operator's label, or "".
@property (nonatomic, copy) NSString *label;
@end

/// One HF time station (TimeStations::stations), in the TIME cycle's order.
@interface LyraTimeStationReading : NSObject
/// "WWV", "CHU"...
@property (nonatomic, copy) NSString *stationId;
/// "WWV (Fort Collins, CO)".
@property (nonatomic, copy) NSString *name;
/// The mode the station is tuned in: "AM", or "USB" for CHU.
@property (nonatomic, copy) NSString *mode;
/// Carrier frequencies in kHz, low to high.
@property (nonatomic, copy) NSArray<NSNumber *> *freqsKhz;
@end

@interface LyraEngineFacade (BandPlan)

/// The shortwave broadcast meter bands (lyra::broadcastBands, 120m ... 13m),
/// shaped like -amateurBands with the band-memory key as the name ("bc_49m").
- (NSArray<NSDictionary<NSString *, id> *> *)consoleBroadcastBands;

/// GEN1..GEN3, in slot order.  Empty with no engine.
- (NSArray<LyraGenSlotReading *> *)consoleGenSlots;
/// GenSlots::activeSlot: the slot that owns RX1 (1..3), or 0.
- (NSInteger)consoleGenActiveSlot;
/// GenSlots::recall: tune RX1 to the slot's frequency and mode and make it
/// active (the engine refuses a jump the TX band lockout blocks).
- (void)recallGenSlot:(NSInteger)slot;
/// GenSlots::resetSlot: back to the coded default (re-tunes if active).
- (void)resetGenSlot:(NSInteger)slot;

/// The HF time stations in the operator-country-first order the TIME cycle uses.
- (NSArray<LyraTimeStationReading *> *)consoleTimeStations;
/// TimeStations::cycleNext: tune the next station and frequency on RX1.
/// The status line ("TIME: WWV 5.000 MHz AM — ...") goes to the status bus.
- (void)cycleTimeStation;
/// TimeStations::tuneEntry: tune one station's frequency directly (indices
/// into -consoleTimeStations); the cycle continues after it.
- (void)tuneTimeStation:(NSInteger)station frequency:(NSInteger)frequency
    NS_SWIFT_NAME(tuneTimeStation(_:frequency:));
/// TimeStations::resetCycle: the next cycle lands on the first entry.
- (void)resetTimeCycle;

/// The band and class edges in the window centreHz +/- spanHz / 2, both lists,
/// whatever the display flags (the console filters by Prefs.bandPlanEdges and
/// bandPlanClassEdges, as it does the landmarks).  Empty for region NONE.
- (LyraBandEdgesReading *)consoleBandEdgesCentreHz:(double)centreHz spanHz:(double)spanHz
    NS_SWIFT_NAME(consoleBandEdges(centreHz:spanHz:));

/// The advisory for the transmission on the air now: the carrier is VFO B
/// under split, else RX1; the mode and TX filter come from Prefs, the FM
/// deviation from the stream, and a transverter slot holding the carrier
/// replaces the HF band check.  Advisory only: it never inhibits transmit.
- (LyraTxBandWarningReading *)consoleTxBandWarning;

/// The transmit signal's width for the current mode (Prefs.mode), TX filter
/// and FM deviation, as offsets from its carrier.  The console draws the
/// split TX passband around VFO B with it.  0 / 0 with no engine.
- (LyraTxEmissionReading *)consoleTxEmission;

/// The CB channels in the window centreHz +/- spanHz / 2.  Empty unless
/// Prefs.cbBandEnabled is on (and for an empty window).
- (NSArray<LyraCbChannelReading *> *)consoleCbChannelsCentreHz:(double)centreHz spanHz:(double)spanHz
    NS_SWIFT_NAME(consoleCbChannels(centreHz:spanHz:));

/// The 11 m / CB band as the band chips need it: one entry shaped like
/// -amateurBands (name "cb_11m", low, high, defaultHz, mode), or none while
/// Prefs.cbBandEnabled is off.  The "cb_" prefix is the band-memory key.
- (NSArray<NSDictionary<NSString *, id> *> *)consoleCbBands;

/// The NCDXF beacon on `hz` right now, as "<call> — <QTH>" (BandPlan::ncdxfStation:
/// 18 stations in 10 s slots on a 3 minute UTC cycle).  "" when `hz` is not a
/// beacon frequency or there is no engine.  The slot moves every 10 s, so ask
/// again rather than cache it.
- (NSString *)consoleNcdxfStationForHz:(double)hz
    NS_SWIFT_NAME(consoleNcdxfStation(hz:));

@end

NS_ASSUME_NONNULL_END
