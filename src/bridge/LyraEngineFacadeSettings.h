// Lyra — the facade's Settings category: what the native Settings window
// (Observatory/Settings) reads and writes.  Prefs properties are addressed by
// their Q_PROPERTY name, so a native pane binds a setting without a new facade
// method; the few settings that are not Prefs properties (the RX-only
// waterfall pair, the restart-to-apply graphics keys, the DSP filter type)
// have their own calls below.  Writes go through the same Prefs / engine
// setters the Qt Settings dialog uses, so both windows stay in sync and every
// change applies live and persists exactly as before.
//
// Foundation only (imported from Swift).  Main thread only.

#import "LyraEngineFacade.h"

NS_ASSUME_NONNULL_BEGIN

/// The name of the setting that changed (a Prefs property name, or one of the
/// extra keys listed under -settingValueForKey:).
typedef void (^LyraSettingsChangeCallback)(NSString *key);

@interface LyraEngineFacade (Settings)

/// The current value: an NSNumber (bool, int or double) or an NSString (colours
/// are "#rrggbb").  Nil when the key is unknown or the engine is gone.
///
/// Keys are Prefs Q_PROPERTY names, plus `rxWaterfallDbMin` /
/// `rxWaterfallDbMax` (the RX waterfall pair; the `waterfallDbMin/Max`
/// properties follow MOX) and `dualAdc` (read-only: the radio has a second
/// converter, so the SUB receiver settings apply).
- (nullable id)settingValueForKey:(NSString *)key;

/// Writes through the setting's own setter.  Returns NO for an unknown or
/// read-only key, or a value of the wrong kind.
- (BOOL)setSettingValue:(id)value forKey:(NSString *)key;

/// Runs on the main thread after any setting changes, from either window.
/// Pass nil to stop.
- (void)setSettingsChangeCallback:(nullable LyraSettingsChangeCallback)callback;

#pragma mark Palettes

/// The palette names, in the order the `palette` / `waterfallPalette` indexes use.
@property (nonatomic, readonly) NSArray<NSString *> *settingsPaletteNames;

/// 256 RGB triples (768 bytes) for the palette at `index`; empty out of range.
- (NSData *)settingsPaletteLutAtIndex:(NSInteger)index;

#pragma mark Restart-to-apply graphics (QSettings, read at launch)

/// "auto", "vulkan", "d3d12", "d3d11" or "opengl".
@property (nonatomic, copy) NSString *settingsGraphicsBackend;
/// 0, 2, 4 or 8.
@property (nonatomic) NSInteger settingsMsaaSamples;
/// A prior startup crash latched graphics safe mode.
@property (nonatomic, readonly) BOOL settingsGraphicsSafeMode;
/// Clears the safe-mode latch (setting the backend clears it too).
- (void)leaveGraphicsSafeMode;

#pragma mark Layouts

/// The four saved layout slots' display names (empty slots say so).
@property (nonatomic, readonly) NSArray<NSString *> *settingsLayoutSlotNames;

#pragma mark DSP filter type

/// Low Latency (minimum phase) for a mode family: 0 Phone, 1 FM, 2 CW, 3 Digital.
/// CW has no transmit filter, so `tx` is ignored there and reads NO.
- (BOOL)settingsDspMinPhaseForFamily:(NSInteger)family tx:(BOOL)tx;
- (void)setSettingsDspMinPhase:(BOOL)minPhase family:(NSInteger)family tx:(BOOL)tx;

#pragma mark IQ sample rate

/// Switches the IQ sample rate: persists Prefs.sampleRate, then sets the
/// radio's wire speed and the WDSP channel and analyzer, in that order
/// (RxControls::applySampleRate).  Writing the `sampleRate` Prefs key alone
/// would only persist it, so the Hardware page calls this instead.  Accepts
/// 96000, 192000 or 384000 (48 kHz is left out, as in the Qt console: it
/// breaks the HL2's EP2 cadence); returns NO for any other rate or with no
/// engine.
- (BOOL)applySettingsSampleRate:(NSInteger)hz;

#pragma mark Page values and actions (src/bridge/settings_pages.cpp)

/// A value a native page shows that is not a Prefs property: "qs:<path>" is a
/// QSettings key (`fallback` when unset); "<page>.<name>" an engine value.
/// NSNumber, NSString, NSArray or NSDictionary; `fallback` when unknown.
- (nullable id)pageSettingForKey:(NSString *)key fallback:(nullable id)fallback;
/// Writes it through the same object or key the classic dialog uses.
- (BOOL)setPageSetting:(id)value forKey:(NSString *)key;
/// Runs a page's button or fetches a page's list; nil when unknown.
- (nullable id)performSettingsAction:(NSString *)name argument:(nullable id)argument;

@end

NS_ASSUME_NONNULL_END
