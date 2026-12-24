// Lyra — the facade's C++ side, shared by LyraEngineFacade.mm (which owns the
// ivars) and LyraEngineFacadeConsole.mm (the Console category).  Obj-C++ only;
// never imported from Swift.

#pragma once

#import "bridge/LyraEngineFacade.h"

#include <QMetaObject>
#include <QString>

#include <vector>

namespace lyra::dsp { class WdspEngine; }
namespace lyra::ipc { class HL2Stream; class HL2Discovery; }
namespace lyra::profile { class ProfileManager; }
namespace lyra::ui { class MeterModel; class Prefs; class BandMemory; }
namespace lyra::engine { class EngineHost; }

NS_ASSUME_NONNULL_BEGIN

@interface LyraEngineFacade (Internal)

// Null after -invalidate (and, for the engine host, host window and
// bandMemory, until attached).
- (nullable lyra::ipc::HL2Stream *)engineStream;
- (nullable lyra::dsp::WdspEngine *)engineDsp;
- (nullable lyra::ui::MeterModel *)engineMeter;
- (nullable lyra::ui::Prefs *)enginePrefs;
- (nullable lyra::ipc::HL2Discovery *)engineDiscovery;
- (nullable lyra::profile::ProfileManager *)engineProfiles;
// The engine services' composition root (moved services come from here).
- (nullable lyra::engine::EngineHost *)engineHost;
- (void)setEngineHost:(nullable lyra::engine::EngineHost *)host;
- (nullable lyra::ui::BandMemory *)engineBandMemory;
- (void)setEngineBandMemory:(nullable lyra::ui::BandMemory *)bandMemory;

// The status bus's last text (kept by the Console category).
- (QString)lastStatusText;
- (void)setLastStatusText:(const QString &)text;

- (nullable LyraEngineChangeCallback)consoleChangeCallback;
- (void)setEngineChangeCallback:(nullable LyraEngineChangeCallback)callback;
- (nullable LyraEngineAlertCallback)consoleAlertCallback;
- (void)setEngineAlertCallback:(nullable LyraEngineAlertCallback)callback;

// Qt connections -invalidate disconnects.
- (void)addEngineConnection:(const QMetaObject::Connection &)connection;

@end

// Implemented in LyraEngineFacadeConsole.mm.
@interface LyraEngineFacade (ConsoleInternal)

// The factory calls this once.
- (void)connectConsoleSignals;
// Cancels a connect still waiting for the radio layer or the discovery
// sweep, and drops the sweep's connections.  -invalidate calls it.
- (void)cancelConsoleConnect;

@end

NS_ASSUME_NONNULL_END
