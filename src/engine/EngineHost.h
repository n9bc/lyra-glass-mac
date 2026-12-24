// Lyra — EngineHost: the one non-UI composition root for the engine services.
//
// Swift-only Phase 1 moves every engine service the hidden Qt MainWindow
// builds into this object, one group per step, unchanged
// (docs/architecture/swift_only_mapping.md).  main.cpp builds it and hands it
// to the Swift console.  Since step 1a.5c the console build constructs no
// MainWindow; the Qt UI build (until step 1b) still builds one after the host,
// which takes each moved service from the host instead of building it.
//
// stop() is the quit path: main.cpp connects aboutToQuit to it once, and it
// runs the quit order (engine/QuitOrder.h) through a Lifecycle, watchdog
// first.  Its first step, host-services, calls shutdownServices() for the
// moved services while the stream is still open (quit_order_static, the
// lifecycle test).  Nothing in src/engine connects to aboutToQuit.
//
// No Qt Widgets or QML here (engine_no_widgets_static).  Parentless and never
// deleted: services outlive the event loop the same way MainWindow's did.
// Main thread only.

#pragma once

#include "engine/Lifecycle.h"
#include "engine/RxControls.h"

#include <QObject>
#include <QString>

#include <memory>

namespace lyra::ipc { class HL2Discovery; class HL2Stream; }
namespace lyra::dsp { class WdspNative; class WdspEngine; class Hl2Ep6MicSource; }
namespace lyra::ui {
class Prefs; class Bands; class BandPlan; class StatusBus; class GenSlots;
class TimeStations; class TunerMemory; class QsoTracker; class TimeSync;
class SpotStore; class SpotHoleFeeder; class DxClusterFeeder; class NcdxfFollow;
class MeterModel; class BandMemory; class XvtrSlots;
class EqModel; class SpeechModel; class CombinatorModel; class PlateModel;
class CwMacroModel; class TciServer;
}
namespace lyra::tx { class ClipBank; class VoiceKeyer; }
namespace lyra::solar { class SolarService; }
namespace lyra::qrv { class QrvClient; }
namespace lyra::recorder { class RecorderEngine; class SessionConverter; class IqSession; class BandReplay; }
namespace lyra::hardware { class ActiveFrontEndModel; }
namespace lyra::wx { class WxService; }
namespace lyra::profile { class ProfileManager; class CompanionLauncher; }
namespace lyra::mcp { class McpServer; }

namespace lyra::engine {

class ConnectionController;
class CwSkim;
class TxController;

class EngineHost : public QObject {
    Q_OBJECT
public:
    // Builds every engine service and wires them, in start-up order: the
    // core services first (buildCore, moved from main.cpp), then the rest.
    EngineHost();

    // After construction: wires the TX rack into profile dirty-tracking,
    // applies the startup profile, logs the "[txsafety]" and "[compose]"
    // startup lines and schedules the radio layer (startRadioLayer) for the
    // first event-loop turn.
    void start();

    // The smoke-test hook (LYRA_QUIT_AFTER_MS) launches no companion
    // programs.  Read when the radio layer starts.
    void setSkipCompanionAutostart(bool skip) { skipCompanionAutostart_ = skip; }

    // Stops the moved services, in order.  Idempotent: a second call logs and
    // does nothing.  Logs each step as "[shutdown] services: <step>" before it
    // runs, so a hang shows where it stopped.
    void shutdownServices();

    // The quit path: runs the quit order (engine/QuitOrder.h) through the
    // Lifecycle, watchdog first.  main.cpp connects aboutToQuit to it once.
    // Idempotent.
    void stop();
    // After app.exec() returns: marks teardown complete (the watchdog stands
    // down) and deletes the WdspEngine while libwdsp is still loaded.
    void release();

    // Tunes the focused VFO to a QRV-board spot (the QRV panel's click).
    void tuneQrvSpot(qint64 hz, const QString &mode);

    // Called once from main.cpp right after create_rnet(): the radio layer
    // (cmaster, xmtr, rnet) exists from then on.
    void markRadioLayerReady();
    bool radioLayerReady() const { return radioLayerReady_; }

    // Typed accessors are added as services move, one per moved service.
    // 1a.2: every connect, disconnect and rig-switch path.
    ConnectionController *connection() const { return connection_; }
    // 1a.3d: receive-side logic re-hosted from the QML panels (sample rate,
    // band recall, zero-beat markers, CW decoder start-up).  No Swift control
    // calls it yet.
    RxControls *rxControls() const { return rxControls_.get(); }
    // 1a.3a: the one MeterModel (S-meter, calibration, TX meters) that the
    // console, Legacy Settings, MainWindow and TCI all read.
    lyra::ui::MeterModel *meter() const { return meter_; }
    // 1a.1a: receive-side state (bands, status, front end, tuning slots).
    lyra::hardware::ActiveFrontEndModel *frontEnd() const { return frontEnd_; }
    lyra::ui::Bands *bands() const { return bands_; }
    lyra::ui::BandPlan *bandPlan() const { return bandPlan_; }
    lyra::ui::StatusBus *statusBus() const { return statusBus_; }
    lyra::ui::GenSlots *genSlots() const { return gen_; }
    lyra::ui::TimeStations *timeStations() const { return time_; }
    lyra::ui::TunerMemory *tunerMemory() const { return tuner_; }
    lyra::ui::QsoTracker *qsoTracker() const { return qsoTracker_; }
    // Raw IQ capture / playback from the LYRA_IQ_* launch variables.
    lyra::recorder::IqSession *iqSession() const { return iqSession_; }
    lyra::recorder::BandReplay *bandReplay() const { return bandReplay_; }
    // 1a.3b: band memory and transverter slots.
    lyra::ui::BandMemory *bandMemory() const { return bandMemory_; }
    lyra::ui::XvtrSlots *xvtrSlots() const { return xvtr_; }
    // 1a.3c: the TX audio rack (EQ, speech, combinator, plate), the RX EQ,
    // the CW macro bank, the voice keyer and its clips.
    lyra::ui::EqModel *txEqModel() const { return eqModel_; }
    lyra::ui::EqModel *rxEqModel() const { return rxEqModel_; }
    lyra::ui::SpeechModel *speechModel() const { return speechModel_; }
    lyra::ui::CombinatorModel *combinatorModel() const { return combinatorModel_; }
    lyra::ui::PlateModel *plateModel() const { return plateModel_; }
    lyra::ui::CwMacroModel *cwMacros() const { return cwMacros_; }
    lyra::tx::ClipBank *clipBank() const { return clipBank_; }
    lyra::tx::VoiceKeyer *voiceKeyer() const { return voiceKeyer_; }
    // 1a.4: the keying servers.  shutdownServices() stops them first.
    lyra::ui::TciServer *tci() const { return tci_; }
    // 1a.1c: the session recorder and its offline MP4 converter.
    lyra::recorder::RecorderEngine *recorder() const { return recorder_; }
    lyra::recorder::SessionConverter *converter() const { return converter_; }
    // 1a.1b: network and receive-only services.
    lyra::ui::TimeSync *timeSync() const { return timeSync_; }
    lyra::ui::SpotStore *spotStore() const { return spots_; }
    // CW Skim (off unless the operator turned it on); its Skim spots go to
    // spotStore() with source "skimmer".
    CwSkim *cwSkim() const { return cwSkim_; }
    lyra::ui::SpotHoleFeeder *spotHole() const { return spotHole_; }
    lyra::ui::DxClusterFeeder *dxCluster() const { return dxCluster_; }
    lyra::solar::SolarService *solar() const { return solar_; }
    lyra::qrv::QrvClient *qrv() const { return qrv_; }
    lyra::profile::CompanionLauncher *companion() const { return companion_; }
    lyra::ui::NcdxfFollow *ncdxfFollow() const { return ncdxfFollow_; }
    // The core services (buildCore).
    lyra::ipc::HL2Discovery *discovery() const { return discovery_; }
    lyra::ipc::HL2Stream *stream() const { return stream_; }
    lyra::dsp::WdspNative *wdspNative() const { return wdsp_; }
    lyra::dsp::WdspEngine *wdspEngine() const { return engine_; }
    lyra::ui::Prefs *prefs() const { return prefs_; }
    lyra::profile::ProfileManager *profiles() const { return profiles_; }
    lyra::wx::WxService *wx() const { return wx_; }
    // The console's keying path (MOX, TUN, 2-Tone, VOX, PTT presses), built
    // here so the console and the MCP server key through the same object.
    TxController *txController() const { return txController_; }
    // The MCP server (off unless the operator turned it on).
    lyra::mcp::McpServer *mcp() const { return mcp_; }

signals:
    void radioLayerReadyChanged();
    // The radio layer start has run to its end, whether or not the WDSP
    // library loaded (main.cpp's smoke-test hook arms its quit on it).
    void radioLayerAttempted();
    // 1a.5b: an alert for the operator, which the console posts as a macOS
    // notification (mapping D8; it replaces the Qt tray toast, the beep and
    // the clock-drift message boxes).  kind is "ownCall", "weather",
    // "timeSync" or "chime".  A "chime" has no text: it is the weather
    // alert's sound (Settings -> Weather audio), which follows its "weather"
    // alert when both are on.  sound asks for the alert sound.
    void alert(const QString &kind, const QString &title, const QString &body, bool sound);

private:
    // EngineHostCore.cpp: the core services, moved from main.cpp.
    void buildCore();
    // EngineHostRadioLayer.cpp: main.cpp's deferred radio-layer start.
    void startRadioLayer();

    lyra::ipc::HL2Discovery *discovery_ = nullptr;
    lyra::ipc::HL2Stream *stream_ = nullptr;
    lyra::dsp::WdspNative *wdsp_ = nullptr;
    lyra::dsp::WdspEngine *engine_ = nullptr;
    lyra::ui::Prefs *prefs_ = nullptr;
    lyra::wx::WxService *wx_ = nullptr;
    lyra::profile::ProfileManager *profiles_ = nullptr;
    // TX-1 Path A: built by startRadioLayer once the WDSP library is loaded;
    // nullptr until then.  Deleted by quit order step mic-source.
    lyra::dsp::Hl2Ep6MicSource *micSource_ = nullptr;
    bool skipCompanionAutostart_ = false;

    // 1a.2
    ConnectionController *connection_ = nullptr;

    // 1a.3a
    lyra::ui::MeterModel *meter_ = nullptr;

    // 1a.3d
    std::unique_ptr<RxControls> rxControls_;

    // 1a.1a
    lyra::hardware::ActiveFrontEndModel *frontEnd_ = nullptr;
    lyra::ui::Bands *bands_ = nullptr;
    lyra::ui::BandPlan *bandPlan_ = nullptr;
    lyra::ui::StatusBus *statusBus_ = nullptr;
    lyra::ui::GenSlots *gen_ = nullptr;
    lyra::ui::TimeStations *time_ = nullptr;
    lyra::ui::TunerMemory *tuner_ = nullptr;
    lyra::ui::QsoTracker *qsoTracker_ = nullptr;

    // 1a.3b
    lyra::ui::BandMemory *bandMemory_ = nullptr;
    lyra::ui::XvtrSlots *xvtr_ = nullptr;

    // 1a.3c
    lyra::ui::EqModel *eqModel_ = nullptr;
    lyra::ui::CwMacroModel *cwMacros_ = nullptr;
    lyra::tx::ClipBank *clipBank_ = nullptr;
    lyra::tx::VoiceKeyer *voiceKeyer_ = nullptr;
    lyra::ui::EqModel *rxEqModel_ = nullptr;
    lyra::ui::SpeechModel *speechModel_ = nullptr;
    lyra::ui::CombinatorModel *combinatorModel_ = nullptr;
    lyra::ui::PlateModel *plateModel_ = nullptr;

    // 1a.4
    lyra::ui::TciServer *tci_ = nullptr;

    // 1a.1c
    lyra::recorder::RecorderEngine *recorder_ = nullptr;
    lyra::recorder::IqSession *iqSession_ = nullptr;
    lyra::recorder::BandReplay *bandReplay_ = nullptr;
    lyra::recorder::SessionConverter *converter_ = nullptr;

    // 1a.1b
    lyra::ui::TimeSync *timeSync_ = nullptr;
    lyra::ui::SpotStore *spots_ = nullptr;
    CwSkim *cwSkim_ = nullptr;
    lyra::ui::SpotHoleFeeder *spotHole_ = nullptr;
    lyra::ui::DxClusterFeeder *dxCluster_ = nullptr;
    lyra::solar::SolarService *solar_ = nullptr;
    lyra::qrv::QrvClient *qrv_ = nullptr;
    lyra::profile::CompanionLauncher *companion_ = nullptr;
    lyra::ui::NcdxfFollow *ncdxfFollow_ = nullptr;
    TxController *txController_ = nullptr;
    lyra::mcp::McpServer *mcp_ = nullptr;

    // 1a.5c: the band-plan advisory's last state: -1 unknown, 0 out of
    // band, 1 in band.
    int lastBandState_ = -1;

    bool radioLayerReady_ = false;
    bool shutDown_ = false;

    Lifecycle lifecycle_;
};

} // namespace lyra::engine
