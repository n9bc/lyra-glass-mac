// Lyra — Obj-C++ facade over HL2Stream / WdspEngine / MeterModel.  See
// LyraEngineFacade.h.  Compiled with ARC (see CMakeLists.txt).

#import "bridge/LyraEngineFacade.h"
#import "bridge/LyraEngineFacade+Internal.h"

#include "bands.h"
#include "engine/EngineHost.h"
#include "hl2_stream.h"
#include "recorder/BandReplay.h"
#include "rig/RigRegistry.h"
#include "wdsp_engine.h"

#include <QSettings>

#include <QMetaObject>
#include <QObject>
#include <QString>

#include <vector>

using lyra::dsp::WdspEngine;
using lyra::ipc::HL2Discovery;
using lyra::ipc::HL2Stream;
using lyra::profile::ProfileManager;
using lyra::ui::BandMemory;
using lyra::ui::MeterModel;
using lyra::ui::Prefs;

@interface LyraEngineFacade () {
    HL2Stream *_stream;
    WdspEngine *_dsp;
    MeterModel *_meter;
    Prefs *_prefs;
    HL2Discovery *_discovery;
    ProfileManager *_profiles;
    lyra::engine::EngineHost *_engineHost;
    BandMemory *_bandMemory;
    QString _lastStatusText;
    std::vector<QMetaObject::Connection> _connections;
    LyraEngineChangeCallback _consoleChangeCallback;
    LyraEngineAlertCallback _consoleAlertCallback;
}
@end

@implementation LyraEngineFacade

+ (instancetype)facadeWithStream:(void *)stream dsp:(void *)dsp meter:(void *)meter
{
    return [self facadeWithStream:stream dsp:dsp meter:meter
                            prefs:nullptr discovery:nullptr profiles:nullptr];
}

+ (instancetype)facadeWithStream:(void *)stream
                             dsp:(void *)dsp
                           meter:(void *)meter
                           prefs:(void *)prefs
                       discovery:(void *)discovery
                        profiles:(void *)profiles
{
    return [[self alloc] initWithStream:static_cast<HL2Stream *>(stream)
                                    dsp:static_cast<WdspEngine *>(dsp)
                                  meter:static_cast<MeterModel *>(meter)
                                  prefs:static_cast<Prefs *>(prefs)
                              discovery:static_cast<HL2Discovery *>(discovery)
                               profiles:static_cast<ProfileManager *>(profiles)];
}

- (instancetype)initWithStream:(HL2Stream *)stream
                           dsp:(WdspEngine *)dsp
                         meter:(MeterModel *)meter
                         prefs:(Prefs *)prefs
                     discovery:(HL2Discovery *)discovery
                      profiles:(ProfileManager *)profiles
{
    self = [super init];
    if (!self) return nil;
    _stream = stream;
    _dsp = dsp;
    _meter = meter;
    _prefs = prefs;
    _discovery = discovery;
    _profiles = profiles;
    _engineHost = nullptr;
    _bandMemory = nullptr;
    [self connectConsoleSignals];
    return self;
}

- (void)dealloc
{
    [self invalidate];
}

#pragma mark Radio actions

- (void)setRx1FreqHz:(uint32_t)hz
{
    auto *host = static_cast<lyra::engine::EngineHost *>(_engineHost);
    auto *br = host ? host->bandReplay() : nullptr;
    if (br && br->active()) br->tune(hz);
    else if (_stream) _stream->setRx1FreqHz(hz);
}
- (void)setVfoBHz:(uint32_t)hz { if (_stream) _stream->setVfoBHz(hz); }
- (void)setSplitEnabled:(BOOL)on { if (_stream) _stream->setSplitEnabled(on); }

- (NSString *)savedRadioIp
{
    QString ip = lyra::rig::registry::rig(
        lyra::rig::registry::activeRigId()).lastIp;
    if (ip.isEmpty())
        ip = QSettings().value(QStringLiteral("radio/lastIp")).toString();
    return ip.toNSString();
}

#pragma mark DSP actions

- (void)setAgcMode:(NSString *)mode
{
    if (_dsp) _dsp->setAgcMode(QString::fromNSString(mode));
}

#pragma mark Audio actions

- (void)setVolume:(double)volume { if (_dsp) _dsp->setVolume(volume); }
- (void)setMuted:(BOOL)on { if (_dsp) _dsp->setMuted(on); }
- (void)setAfGainDb:(double)db { if (_dsp) _dsp->setAfGainDb(db); }

#pragma mark Spectrum

- (int)copySpectrumInto:(float *)dst maxBins:(int)maxBins
{
    NSAssert([NSThread isMainThread], @"copySpectrumInto must be called from the main thread");
    if (!_dsp || !dst || maxBins <= 0) return 0;
    return _dsp->copySpectrum(dst, maxBins);
}

#pragma mark Bands

- (NSArray<NSDictionary<NSString *, id> *> *)amateurBands
{
    NSMutableArray *bands = [NSMutableArray array];
    for (const lyra::Band &b : lyra::amateurBands()) {
        [bands addObject:@{
            @"name": [NSString stringWithUTF8String:b.name],
            @"low": @(b.low),
            @"high": @(b.high),
            @"defaultHz": @(b.defaultHz),
            @"mode": [NSString stringWithUTF8String:b.mode],
        }];
    }
    return bands;
}

- (NSInteger)bandIndexForFreq:(NSInteger)hz
{
    return lyra::bandIndexForFreq(static_cast<int>(hz));
}

#pragma mark Teardown

- (void)invalidate
{
    // The console's pending connect (retry timer, discovery sweep) first: its
    // connections are not in _connections.
    [self cancelConsoleConnect];
    for (const QMetaObject::Connection &c : _connections)
        QObject::disconnect(c);
    _connections.clear();
    _consoleChangeCallback = nil;
    _consoleAlertCallback = nil;
    _stream = nullptr;
    _dsp = nullptr;
    _meter = nullptr;
    _prefs = nullptr;
    _discovery = nullptr;
    _profiles = nullptr;
    _engineHost = nullptr;
    _bandMemory = nullptr;
}

@end

#pragma mark - Internal (see LyraEngineFacade+Internal.h)

@implementation LyraEngineFacade (Internal)

- (HL2Stream *)engineStream { return _stream; }
- (WdspEngine *)engineDsp { return _dsp; }
- (MeterModel *)engineMeter { return _meter; }
- (Prefs *)enginePrefs { return _prefs; }
- (HL2Discovery *)engineDiscovery { return _discovery; }
- (ProfileManager *)engineProfiles { return _profiles; }
- (lyra::engine::EngineHost *)engineHost { return _engineHost; }
- (void)setEngineHost:(lyra::engine::EngineHost *)host { _engineHost = host; }
- (BandMemory *)engineBandMemory { return _bandMemory; }
- (void)setEngineBandMemory:(BandMemory *)bandMemory { _bandMemory = bandMemory; }
- (QString)lastStatusText { return _lastStatusText; }
- (void)setLastStatusText:(const QString &)text { _lastStatusText = text; }
- (LyraEngineChangeCallback)consoleChangeCallback { return _consoleChangeCallback; }

- (void)setEngineChangeCallback:(LyraEngineChangeCallback)callback
{
    _consoleChangeCallback = [callback copy];
}

- (LyraEngineAlertCallback)consoleAlertCallback { return _consoleAlertCallback; }

- (void)setEngineAlertCallback:(LyraEngineAlertCallback)callback
{
    _consoleAlertCallback = [callback copy];
}

- (void)addEngineConnection:(const QMetaObject::Connection &)connection
{
    _connections.push_back(connection);
}

@end
