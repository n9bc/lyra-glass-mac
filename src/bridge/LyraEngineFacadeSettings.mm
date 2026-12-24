// Lyra — the facade's Settings category.  See LyraEngineFacadeSettings.h.
// Main thread only.  Compiled with ARC (see CMakeLists.txt).

#import <objc/runtime.h>
#import "bridge/LyraEngineFacadeSettings.h"
#import "bridge/LyraEngineFacade+Internal.h"

#include "bridge/facade_values.h"
#include "bridge/settings_pages.h"
#include "bridge/settings_relay.h"
#include "engine/ConnectionController.h"
#include "engine/EngineHost.h"
#include "hl2_discovery.h"
#include "hl2_stream.h"
#include "mcp/McpServer.h"
#include "mcp/McpTxGuard.h"
#include "metermodel.h"
#include "profile/ProfileManager.h"
#include "dxcluster_feeder.h"
#include "qrv/QrvClient.h"
#include "spothole_feeder.h"
#include "tci_server.h"
#include "tunermemory.h"
#include "tx/VoiceKeyer.h"
#include "palettes.h"
#include "prefs.h"
#include "wdsp_engine.h"
#include "wire/P2RxBridge.h"
#include "xvtrslots.h"

#include <QCoreApplication>
#include <QMetaProperty>
#include <QSettings>
#include <QString>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

using lyra::bridge::SettingsRelay;
using lyra::bridge::facade_values::anyVariant;
using lyra::bridge::facade_values::boxed;
using lyra::bridge::facade_values::unboxed;
using lyra::dsp::WdspEngine;
using lyra::ui::Prefs;

namespace {

QString qs(NSString *s) { return QString::fromNSString(s); }

// Keys that are not Prefs properties.  The RX waterfall pair reports through
// the live (MOX-following) property's signal.
NSString *const kRxWfMin = @"rxWaterfallDbMin";
NSString *const kRxWfMax = @"rxWaterfallDbMax";
NSString *const kDualAdc = @"dualAdc";

const QString kGfxBackendKey = QStringLiteral("ui/graphicsBackend");
const QString kMsaaKey = QStringLiteral("ui/msaaSamples");
const QString kSafeModeKey = QStringLiteral("ui/gfxSafeMode");
const QString kSafeDepthKey = QStringLiteral("ui/gfxSafeDepth");

} // namespace

/// Owns the C++ relay for the facade (a category cannot add an ivar).
@interface LyraSettingsRelayBox : NSObject
@property (nonatomic, copy, nullable) LyraSettingsChangeCallback callback;
@end

@implementation LyraSettingsRelayBox {
@public
    std::unique_ptr<SettingsRelay> _relay;
    // MeterModel's properties, reported as "meter:<property>" page keys.
    std::unique_ptr<SettingsRelay> _meterRelay;
    std::unique_ptr<SettingsRelay> _voiceKeyerRelay;
}
@end

static bool pageServices(LyraEngineFacade *f, lyra::bridge::settings_pages::Services *out);

@implementation LyraEngineFacade (Settings)

static char kRelayBoxKey;

- (LyraSettingsRelayBox *)settingsRelayBox
{
    return objc_getAssociatedObject(self, &kRelayBoxKey);
}

#pragma mark Values

- (nullable id)settingValueForKey:(NSString *)key
{
    Prefs *prefs = [self enginePrefs];
    if (!prefs) return nil;
    if ([key isEqualToString:kRxWfMin]) return @(prefs->rxWaterfallDbMin());
    if ([key isEqualToString:kRxWfMax]) return @(prefs->rxWaterfallDbMax());
    if ([key isEqualToString:kDualAdc]) {
        lyra::ipc::HL2Stream *stream = [self engineStream];
        return @(stream && stream->dualAdc());
    }
    const QByteArray name = qs(key).toUtf8();
    const int idx = prefs->metaObject()->indexOfProperty(name.constData());
    if (idx < 0) return nil;
    return boxed(prefs->metaObject()->property(idx).read(prefs));
}

- (BOOL)setSettingValue:(id)value forKey:(NSString *)key
{
    Prefs *prefs = [self enginePrefs];
    if (!prefs) return NO;
    if ([key isEqualToString:kRxWfMin] || [key isEqualToString:kRxWfMax]) {
        if (![value isKindOfClass:[NSNumber class]]) return NO;
        const double v = [(NSNumber *)value doubleValue];
        if ([key isEqualToString:kRxWfMin]) prefs->setRxWaterfallDbMin(v);
        else prefs->setRxWaterfallDbMax(v);
        return YES;
    }
    // The switch also starts the estimator (WdspEngine::setZeroBeatEnabled), as the console's
    // control does; in Qt the QML tuning panel did that, and the native console has no such panel.
    if ([key isEqualToString:@"zeroBeatMarkers"]) {
        if (![value isKindOfClass:[NSNumber class]]) return NO;
        [self setZeroBeatOn:[(NSNumber *)value boolValue]];
        return YES;
    }
    const QByteArray name = qs(key).toUtf8();
    const int idx = prefs->metaObject()->indexOfProperty(name.constData());
    if (idx < 0) return NO;
    const QMetaProperty p = prefs->metaObject()->property(idx);
    if (!p.isWritable()) return NO;
    const QVariant v = unboxed(value, p.typeId());
    if (!v.isValid()) return NO;
    return p.write(prefs, v) ? YES : NO;
}

- (void)setSettingsChangeCallback:(nullable LyraSettingsChangeCallback)callback
{
    LyraSettingsRelayBox *box = [self settingsRelayBox];
    if (!callback) {
        if (box) {
            box->_voiceKeyerRelay.reset();
            box->_meterRelay.reset();
            box->_relay.reset();
            box.callback = nil;
        }
        objc_setAssociatedObject(self, &kRelayBoxKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!box) {
        box = [LyraSettingsRelayBox new];
        objc_setAssociatedObject(self, &kRelayBoxKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    box.callback = callback;
    if (box->_relay) return;   // already watching; only the callback changed

    Prefs *prefs = [self enginePrefs];
    if (!prefs) return;
    __weak LyraSettingsRelayBox *weakBox = box;
    auto notifyKey = [weakBox](NSString *key) {
        LyraSettingsRelayBox *b = weakBox;
        if (b && b.callback) b.callback(key);
    };
    box->_relay = std::make_unique<SettingsRelay>(prefs, [notifyKey](const QByteArray &name) {
        NSString *key = QString::fromUtf8(name).toNSString();
        notifyKey(key);
        if ([key isEqualToString:@"micSource"]) notifyKey(@"audio.changed");
        else if ([key isEqualToString:@"waterfallDbMin"]) notifyKey(kRxWfMin);
        else if ([key isEqualToString:@"waterfallDbMax"]) notifyKey(kRxWfMax);
    });
    // Band-plan segment colours are not a property, so the Hardware page's swatches
    // ("hw.bandPlanColor.<kind>") hear a change from the classic dialog this way.
    QObject::connect(prefs, &Prefs::bandPlanColorsChanged, box->_relay.get(),
                     [notifyKey]() { notifyKey(@"hw.bandPlanColors"); });
    if (lyra::ipc::HL2Stream *stream = [self engineStream]) {
        // Owned by the relay, so dropping the relay drops this connection too.
        QObject::connect(stream, &lyra::ipc::HL2Stream::dualAdcChanged, box->_relay.get(),
                         [notifyKey]() { notifyKey(kDualAdc); });
        // The header Freq Cal panel sets the same trim.
        QObject::connect(stream, &lyra::ipc::HL2Stream::freqCorrectionChanged, box->_relay.get(),
                         [notifyKey]() { notifyKey(@"cal.correction"); });
    }
    // Page values that change outside the Settings window: the Meter panel's
    // style chip, and noise profiles captured from the console.
    lyra::bridge::settings_pages::Services sv;
    if (pageServices(self, &sv)) {
        if (sv.meter) {
            box->_meterRelay = std::make_unique<SettingsRelay>(
                sv.meter, [notifyKey](const QByteArray &name) {
                    notifyKey((QStringLiteral("meter:") + QString::fromUtf8(name)).toNSString());
                }, nullptr, /*writableOnly=*/true);
        }
        if (sv.engine) {
            QObject::connect(sv.engine, &lyra::dsp::WdspEngine::noiseProfilesChanged,
                             box->_relay.get(), [notifyKey]() { notifyKey(@"noise.list"); });
            // The Audio page's engine value (the output chip).
            QObject::connect(sv.engine, &lyra::dsp::WdspEngine::audioDeviceChanged,
                             box->_relay.get(),
                             [notifyKey]() { notifyKey(@"audio.changed"); });
        }
        if (sv.profiles) {
            using lyra::profile::ProfileManager;
            QObject::connect(sv.profiles, &ProfileManager::namesChanged, box->_relay.get(),
                             [notifyKey]() { notifyKey(@"profiles.changed"); });
            QObject::connect(sv.profiles, &ProfileManager::activeChanged, box->_relay.get(),
                             [notifyKey](const QString &) { notifyKey(@"profiles.changed"); });
            QObject::connect(sv.profiles, &ProfileManager::modifiedChanged, box->_relay.get(),
                             [notifyKey](bool) { notifyKey(@"profiles.changed"); });
        }
        // The VOX page's switch, set here, from the console, or released by TX off.
        if (sv.stream) {
            using lyra::ipc::HL2Stream;
            QObject::connect(sv.stream, &HL2Stream::voxEnabledChanged, box->_relay.get(),
                             [notifyKey](bool) { notifyKey(@"vox.changed"); });
            // Pages whose stream values also change outside the window: the console's WPM,
            // the TX panel's mic gain, ATT and PROT lamps, a TCI client, or the classic dialog.
            auto relay = [&](auto signal, NSString *key) {
                QObject::connect(sv.stream, signal, box->_relay.get(), [notifyKey, key]() { notifyKey(key); });
            };
            for (auto sig : {&HL2Stream::cwKeyerSpeedWpmChanged, &HL2Stream::cwKeyerWeightChanged,
                             &HL2Stream::cwBreakInModeChanged, &HL2Stream::cwHangDelayMsChanged,
                             &HL2Stream::cwSidetoneLevelChanged})
                relay(sig, @"cw.changed");
            for (auto sig : {&HL2Stream::cwIambicChanged, &HL2Stream::cwModeBChanged,
                             &HL2Stream::cwRevPaddleChanged, &HL2Stream::cwStrictSpacingChanged,
                             &HL2Stream::cwSidetoneOnChanged})
                relay(sig, @"cw.changed");
            for (auto sig : {&HL2Stream::moxDelayMsChanged, &HL2Stream::rfDelayMsChanged,
                             &HL2Stream::spaceMoxDelayMsChanged, &HL2Stream::pttOutDelayMsChanged,
                             &HL2Stream::txStopDelayMsChanged, &HL2Stream::alcDecayMsChanged,
                             &HL2Stream::levelerDecayMsChanged, &HL2Stream::fmEmphasisModeChanged,
                             &HL2Stream::attOnTxDbChanged, &HL2Stream::swrProtectActionChanged,
                             &HL2Stream::foldMinDrivePctChanged})
                relay(sig, @"tx.changed");
            for (auto sig : {&HL2Stream::micBoostChanged, &HL2Stream::levelerOnChanged,
                             &HL2Stream::phrotEnabledChanged, &HL2Stream::ctcssEnabledChanged,
                             &HL2Stream::attOnTxEnabledChanged, &HL2Stream::rx2GroundOnTxChanged,
                             &HL2Stream::txInhibitChanged, &HL2Stream::swrProtectEnabledChanged,
                             &HL2Stream::swrProtectDuringTuneChanged})
                relay(sig, @"tx.changed");
            for (auto sig : {&HL2Stream::micGainDbChanged, &HL2Stream::alcMaxGainLinearChanged,
                             &HL2Stream::levelerMaxGainLinearChanged, &HL2Stream::amCarrierPctChanged,
                             &HL2Stream::fmDeviationHzChanged, &HL2Stream::ctcssToneHzChanged,
                             &HL2Stream::swrProtectLimitChanged})
                relay(sig, @"tx.changed");
            // The Filters / BCD page's table and IO board.  Not the live pins or the dial,
            // which the page polls rather than re-rendering the window on every tuning step.
            for (auto sig : {&HL2Stream::ocAccessoryChanged, &HL2Stream::ioboardStatusChanged,
                             &HL2Stream::ioboardSettingsChanged})
                relay(sig, @"oc.changed");
            relay(&HL2Stream::bandVoltsOutputChanged, @"oc.changed");
            if (lyra::ui::XvtrSlots *xv = sv.stream->xvtrSlots())
                QObject::connect(xv, &lyra::ui::XvtrSlots::slotsChanged, box->_relay.get(),
                                 [notifyKey]() { notifyKey(@"oc.changed"); });
            // The PA Gain page's amp cap, also armed from the console's TX panel.
            QObject::connect(sv.stream, &HL2Stream::maxOutputWChanged, box->_relay.get(),
                             [notifyKey](double) { notifyKey(@"pa.changed"); });
            QObject::connect(sv.stream, &HL2Stream::capArmedChanged, box->_relay.get(),
                             [notifyKey](bool) { notifyKey(@"pa.changed"); });
            // The console's Pitch control edits the same pitch.
            if (sv.engine)
                QObject::connect(sv.engine, &lyra::dsp::WdspEngine::cwPitchChanged, box->_relay.get(),
                                 [notifyKey]() { notifyKey(@"cw.changed"); });
            // The Hardware page: the connection (also opened by the console) and the
            // transmit safety values, which the console's PA chip and the classic tab edit.
            for (auto sig : {&HL2Stream::runningChanged, &HL2Stream::autoLnaChanged, &HL2Stream::hl2RxPortChanged})
                relay(sig, @"hw.changed");
            for (auto sig : {&HL2Stream::txTimeoutBypassChanged, &HL2Stream::paEnabledChanged,
                             &HL2Stream::psAttestationChanged})
                relay(sig, @"hw.changed");
            relay(&HL2Stream::txTimeoutSecChanged, @"hw.changed");
        }
        if (sv.engine) {
            using lyra::dsp::WdspEngine;
            for (auto sig : {&WdspEngine::autoMuteOnTxChanged, &WdspEngine::rxResumeDelayMsChanged})
                QObject::connect(sv.engine, sig, box->_relay.get(), [notifyKey]() { notifyKey(@"hw.changed"); });
        }
        if (sv.p2) {
            using lyra::wire::P2RxBridge;
            for (auto sig : {&P2RxBridge::runningChanged, &P2RxBridge::openChanged})
                QObject::connect(sv.p2, sig, box->_relay.get(), [notifyKey]() { notifyKey(@"hw.changed"); });
        }
        // Radios answering a Discover.  The page's list is kept first, so it is
        // current when the page re-reads it.
        if (sv.discovery) {
            using lyra::ipc::HL2Discovery;
            lyra::bridge::settings_pages::watchDiscovery(sv.discovery);
            QObject::connect(sv.discovery, &HL2Discovery::radioFound, box->_relay.get(),
                             [notifyKey]() { notifyKey(@"hw.changed"); });
            QObject::connect(sv.discovery, &HL2Discovery::scanFinished, box->_relay.get(),
                             [notifyKey](int) { notifyKey(@"hw.changed"); });
        }
        if (sv.prefs)
            QObject::connect(sv.prefs, &lyra::ui::Prefs::locationChanged, box->_relay.get(),
                             [notifyKey]() { notifyKey(@"hw.changed"); });
        // The Tuner page: antennas, points and the match window, set here or from the
        // tuner panel.  Not matchChanged / currentChanged, which follow the dial.
        if (sv.tuner) {
            using lyra::ui::TunerMemory;
            for (auto sig : {&TunerMemory::antennasChanged, &TunerMemory::activeChanged,
                             &TunerMemory::pointsChanged, &TunerMemory::matchToleranceChanged})
                QObject::connect(sv.tuner, sig, box->_relay.get(), [notifyKey]() { notifyKey(@"tuner.changed"); });
        }
        // The Network page: TCI server state, the spot feeds' status, QRV.
        if (sv.tci) {
            QObject::connect(sv.tci, &lyra::ui::TciServer::runningChanged, box->_relay.get(),
                             [notifyKey]() { notifyKey(@"net.changed"); });
            QObject::connect(sv.tci, &lyra::ui::TciServer::clientCountChanged, box->_relay.get(),
                             [notifyKey](int) { notifyKey(@"net.changed"); });
        }
        // The MCP card: the server listening, its last client, and the
        // transmit guard keying, ending or stopped (also from the console's badge).
        if (sv.mcp) {
            QObject::connect(sv.mcp, &lyra::mcp::McpServer::statusChanged, box->_relay.get(),
                             [notifyKey]() { notifyKey(@"net.changed"); });
            if (lyra::mcp::TxGuard *guard = sv.mcp->txGuard())
                QObject::connect(guard, &lyra::mcp::TxGuard::changed, box->_relay.get(),
                                 [notifyKey]() { notifyKey(@"net.changed"); });
        }
        if (sv.spotHole)
            QObject::connect(sv.spotHole, &lyra::ui::SpotHoleFeeder::statusChanged, box->_relay.get(),
                             [notifyKey](const QString &) { notifyKey(@"net.changed"); });
        if (sv.dxCluster)
            QObject::connect(sv.dxCluster, &lyra::ui::DxClusterFeeder::statusChanged, box->_relay.get(),
                             [notifyKey](const QString &) { notifyKey(@"net.changed"); });
        if (sv.qrv) {
            using lyra::qrv::QrvClient;
            for (auto sig : {&QrvClient::optInChanged, &QrvClient::callsignChanged, &QrvClient::noteChanged,
                             &QrvClient::shareHzChanged, &QrvClient::apiBaseChanged,
                             &QrvClient::installKeyChanged})
                QObject::connect(sv.qrv, sig, box->_relay.get(), [notifyKey]() { notifyKey(@"net.changed"); });
        }
        if (sv.voiceKeyer) {
            box->_voiceKeyerRelay = std::make_unique<SettingsRelay>(
                sv.voiceKeyer, [notifyKey](const QByteArray &name) {
                    notifyKey((QStringLiteral("voicekeyer:") + QString::fromUtf8(name)).toNSString());
                }, nullptr, /*writableOnly=*/true);
        }
    }
}

#pragma mark Palettes

- (NSArray<NSString *> *)settingsPaletteNames
{
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (const QString &n : lyra::palettes::names())
        [out addObject:n.toNSString()];
    return out;
}

- (NSData *)settingsPaletteLutAtIndex:(NSInteger)index
{
    if (index < 0 || index >= lyra::palettes::names().size()) return [NSData data];
    const lyra::palettes::Lut &lut = lyra::palettes::lut(static_cast<int>(index));
    return [NSData dataWithBytes:lut.data() length:sizeof(lut)];
}

#pragma mark Graphics

- (NSString *)settingsGraphicsBackend
{
    return QSettings().value(kGfxBackendKey, QStringLiteral("auto")).toString().toLower().toNSString();
}

- (void)setSettingsGraphicsBackend:(NSString *)backend
{
    static NSSet<NSString *> *const allowed =
        [NSSet setWithArray:@[@"auto", @"vulkan", @"d3d12", @"d3d11", @"opengl"]];
    if (![allowed containsObject:backend]) return;
    QSettings s;
    s.setValue(kGfxBackendKey, qs(backend));
    // Same as the Qt dialog: picking a backend is taking control, so the
    // crash-ladder latch no longer applies.
    s.remove(kSafeModeKey);
    s.remove(kSafeDepthKey);
}

- (NSInteger)settingsMsaaSamples
{
    const int v = QSettings().value(kMsaaKey, 4).toInt();
    return (v == 0 || v == 2 || v == 4 || v == 8) ? v : 4;
}

- (void)setSettingsMsaaSamples:(NSInteger)samples
{
    if (samples != 0 && samples != 2 && samples != 4 && samples != 8) return;
    QSettings().setValue(kMsaaKey, static_cast<int>(samples));
}

- (BOOL)settingsGraphicsSafeMode
{
    return QSettings().value(kSafeModeKey, false).toBool();
}

- (void)leaveGraphicsSafeMode
{
    QSettings s;
    s.remove(kSafeModeKey);
    s.remove(kSafeDepthKey);
}

#pragma mark Layouts

- (NSArray<NSString *> *)settingsLayoutSlotNames
{
    // Mirrors the Qt Visuals tab's SUB layout list.
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    QSettings s;
    for (int i = 1; i <= 4; ++i) {
        QString name = s.value(QStringLiteral("layouts/%1/name").arg(i)).toString();
        const bool empty = s.value(QStringLiteral("layouts/%1/windowState").arg(i))
                               .toByteArray().isEmpty();
        if (name.isEmpty()) name = QStringLiteral("Layout %1").arg(i);
        if (empty) name = QStringLiteral("%1 — (empty)").arg(name);
        [out addObject:name.toNSString()];
    }
    return out;
}

#pragma mark DSP

- (BOOL)settingsDspMinPhaseForFamily:(NSInteger)family tx:(BOOL)tx
{
    WdspEngine *dsp = [self engineDsp];
    if (!dsp || family < 0 || family > 3) return NO;
    const auto fam = static_cast<WdspEngine::DspFamily>(family);
    if (tx && fam == WdspEngine::DspFamily::CW) return NO;
    return dsp->dspFilterMinPhase(fam, tx) ? YES : NO;
}

- (void)setSettingsDspMinPhase:(BOOL)minPhase family:(NSInteger)family tx:(BOOL)tx
{
    WdspEngine *dsp = [self engineDsp];
    if (!dsp || family < 0 || family > 3) return;
    const auto fam = static_cast<WdspEngine::DspFamily>(family);
    if (tx && fam == WdspEngine::DspFamily::CW) return;   // no CW transmit filter
    dsp->setDspFilterMinPhase(fam, tx, minPhase);
}

#pragma mark IQ sample rate

- (BOOL)applySettingsSampleRate:(NSInteger)hz
{
    if (hz != 96000 && hz != 192000 && hz != 384000) return NO;
    lyra::engine::EngineHost *host = [self engineHost];
    lyra::engine::RxControls *rx = host ? host->rxControls() : nullptr;
    if (!rx) return NO;
    rx->applySampleRate(static_cast<int>(hz));
    return YES;
}

#pragma mark Page values and actions

// The services the native pages work on, all from the engine host (1a.5a).
// No Qt Settings dialog is built for them any more (the classic dialog was
// retired, and this used to build a hidden one only to read its services).
// Services the console does not create stay null: the USB-BCD board, the
// memory bank (D11) and Protocol 2.
// Every page treats a null service as absent.
static bool pageServices(LyraEngineFacade *f, lyra::bridge::settings_pages::Services *out)
{
    lyra::engine::EngineHost *h = [f engineHost];
    if (!h) return false;
    lyra::bridge::settings_pages::Services s{};
    s.prefs = [f enginePrefs];
    s.stream = [f engineStream];
    s.discovery = [f engineDiscovery];
    s.bcd = nullptr;
    s.engine = [f engineDsp];
    s.wx = h->wx();
    s.memory = nullptr;
    s.tci = h->tci();
    s.mcp = h->mcp();
    s.cwMacros = h->cwMacros();
    s.spots = h->spotStore();
    s.spotHole = h->spotHole();
    s.dxCluster = h->dxCluster();
    s.meter = h->meter();
    s.tuner = h->tunerMemory();
    s.voiceKeyer = h->voiceKeyer();
    s.recorder = h->recorder();
    s.converter = h->converter();
    s.profiles = [f engineProfiles];
    s.companion = h->companion();
    s.p2 = nullptr;
    s.qrv = h->qrv();
    s.connection = h->connection();
    *out = s;
    return true;
}

- (nullable id)pageSettingForKey:(NSString *)key fallback:(nullable id)fallback
{
    lyra::bridge::settings_pages::Services sv{};
    if (!pageServices(self, &sv)) return fallback;
    const QVariant v = lyra::bridge::settings_pages::value(sv, qs(key), anyVariant(fallback));
    id out = v.isValid() ? boxed(v) : nil;
    return out ?: fallback;
}

- (BOOL)setPageSetting:(id)value forKey:(NSString *)key
{
    lyra::bridge::settings_pages::Services sv{};
    if (!pageServices(self, &sv)) return NO;
    const bool ok = lyra::bridge::settings_pages::setValue(sv, qs(key), anyVariant(value));
    if (ok && [key hasPrefix:@"meterCard."]) [self tellConsoleOfGlassPage];
    return ok ? YES : NO;
}

/// The console reads Lyra Glass's transverters and meter card with everything but meter
/// ticks, and with no radio connected nothing else might change for a long time.
- (void)tellConsoleOfGlassPage
{
    if (LyraEngineChangeCallback cb = [self consoleChangeCallback]) cb(LyraEngineChangeRadio);
}

- (nullable id)performSettingsAction:(NSString *)name argument:(nullable id)argument
{
    lyra::bridge::settings_pages::Services sv{};
    if (!pageServices(self, &sv)) return nil;
    // VOX on keys the radio on voice: the same TxController press as the console's
    // VOX button, inert while console TX is off.  Returns VOX's state afterwards.
    if ([name isEqualToString:@"vox.toggle"]) {
        [self txPress:@"VOX"];
        return sv.stream ? @(sv.stream->voxEnabled()) : nil;
    }
    const QVariant v = lyra::bridge::settings_pages::action(sv, qs(name), anyVariant(argument));
    if ([name isEqualToString:@"xvtr.set"]) [self tellConsoleOfGlassPage];
    return v.isValid() ? boxed(v) : nil;
}


@end
