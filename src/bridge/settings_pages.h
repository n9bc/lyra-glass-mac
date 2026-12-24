// Lyra — what the native Settings pages read, write and run, beyond Prefs.
//
// The classic Settings dialog reaches into many engine objects and plain
// QSettings keys.  The native pages (Observatory/Settings) reach the same
// things through three calls, so each page needs no facade method of its own:
//
//   value(key, fallback)  /  setValue(key, value)
//       "qs:<path>"  a QSettings key, read with `fallback` when unset.  No
//           "mcp/" key is writable this way, and mcp/token is not readable
//           (settings_qs_guard.h): MCP goes through its own page's entries.
//       "<object>:<property>"  a Q_PROPERTY of a dialog object ("meter:calDb").
//           Readable freely; writable only from an allowlist (writableByKey),
//           because some properties transmit.  Keying goes through TxController.
//       "<page>.<name>"  an engine value a page shows (settings_page_*.cpp);
//           a family "<prefix><name>" when the names are known only at
//           run time ("mcp.tool.set_band").
//   action(name, arg)
//       a button or a list the page needs ("wx.test", "meter.calibrate", ...).
//
// Writes go through the same objects and setters as the classic dialog, so
// both windows stay in agreement.  Plain C++, main thread only.

#pragma once

#include <QList>
#include <QString>
#include <QVariant>

namespace lyra::ipc { class HL2Stream; class HL2Discovery; }
namespace lyra::dsp { class WdspEngine; }
namespace lyra::wire { class P2RxBridge; }
namespace lyra::wx  { class WxService; }
namespace lyra::profile { class ProfileManager; class CompanionLauncher; }
namespace lyra::tx  { class VoiceKeyer; }
namespace lyra::recorder { class RecorderEngine; class SessionConverter; }
namespace lyra::engine { class ConnectionController; }
namespace lyra::qrv { class QrvClient; }
namespace lyra::mcp { class McpServer; }
namespace lyra::ui {
class Prefs; class UsbBcd; class MemoryStore; class TciServer;
class SpotStore; class SpotHoleFeeder; class DxClusterFeeder;
class MeterModel; class TunerMemory; class CwMacroModel;
}

namespace lyra::bridge::settings_pages {

// The engine objects the native Settings pages write through.  Any may be
// null.  (It was the Qt SettingsDialog's Services list; the console bridge
// fills it from the engine host.)
struct Services {
    lyra::ui::Prefs *prefs = nullptr;
    lyra::ipc::HL2Stream *stream = nullptr;
    lyra::ipc::HL2Discovery *discovery = nullptr;
    lyra::ui::UsbBcd *bcd = nullptr;
    lyra::dsp::WdspEngine *engine = nullptr;
    lyra::wx::WxService *wx = nullptr;
    lyra::ui::MemoryStore *memory = nullptr;
    lyra::ui::TciServer *tci = nullptr;
    lyra::ui::SpotStore *spots = nullptr;
    lyra::ui::SpotHoleFeeder *spotHole = nullptr;
    lyra::ui::DxClusterFeeder *dxCluster = nullptr;
    lyra::ui::MeterModel *meter = nullptr;
    lyra::ui::TunerMemory *tuner = nullptr;
    lyra::tx::VoiceKeyer *voiceKeyer = nullptr;
    lyra::recorder::RecorderEngine *recorder = nullptr;
    lyra::recorder::SessionConverter *converter = nullptr;
    lyra::profile::ProfileManager *profiles = nullptr;
    lyra::profile::CompanionLauncher *companion = nullptr;
    lyra::wire::P2RxBridge *p2 = nullptr;
    lyra::qrv::QrvClient *qrv = nullptr;
    // The engine host's connect path; the native Settings' Open goes
    // through it (watchdog, in-flight guard).
    lyra::engine::ConnectionController *connection = nullptr;
    // The engine host's MCP server, for the Network page's card.
    lyra::mcp::McpServer *mcp = nullptr;
    // The CW macros, for the Backup page: a restore replaces them.
    lyra::ui::CwMacroModel *cwMacros = nullptr;
};

// Invalid when the key is unknown.
QVariant value(const Services &s, const QString &key, const QVariant &fallback);
// False when the key is unknown, read-only or the value unusable.
bool setValue(const Services &s, const QString &key, const QVariant &value);
// Invalid when the action is unknown or did nothing.
QVariant action(const Services &s, const QString &name, const QVariant &arg);

// Starts keeping the Hardware page's list of radios that answer a Discover or
// an Add-by-IP probe.  Idempotent.  Call it before connecting anything that
// re-reads "hw.radios" on radioFound, so the list is current when it does.
void watchDiscovery(lyra::ipc::HL2Discovery *discovery);

} // namespace lyra::bridge::settings_pages
