// Lyra — the engine host's wiring: the QObject::connects that tie the core
// services together, grouped by concern (ticket 07, qt-free-engine).  They
// moved here from main.cpp unchanged and are still plain Qt connects.  The
// host calls each function at the place the code used to sit, so the
// connect order on any one signal is the same as before (slots on one
// signal run in connect order; see the MOX edge in streamToEngine).
//
//   EngineHostWiringTx.cpp         MOX edges, the TX mic source, tune drive,
//                                  the TxControl on the WDSP TXA channel,
//                                  hardware PTT
//   EngineHostWiringModeFilter.cpp mode, PureSignal UI mode, digital drive,
//                                  CTUNE span / filter edges, TX and RX
//                                  bandpass
//   EngineHostWiringProfiles.cpp   profile bindings, auto-recall, the
//                                  "modified" fan-out
//   EngineHostWiringServices.cpp   log verbosity, the weather service
#pragma once

#include "profile/ProfileBindings.h"

namespace lyra::ipc { class HL2Stream; }
namespace lyra::dsp { class WdspEngine; }
namespace lyra::ui { class Prefs; }
namespace lyra::profile { class ProfileManager; }
namespace lyra::wx { class WxService; }

namespace lyra::engine {
class EngineHost;
}

namespace lyra::engine::wiring {

// ---- EngineHostWiringTx.cpp (core) ----
// HL2Stream -> WdspEngine: TX mute and analyzer swap on the MOX edge (in
// that order), RX2, the TX analyzer offset, the CTUNE RX shift, the CW
// pitch and the anti-VOX RMS provider.
void streamToEngine(lyra::ipc::HL2Stream *stream, lyra::dsp::WdspEngine *wdspEngine);
// HL2Stream MOX edge -> Prefs (the TX dB range), seeded now.
void moxToPrefs(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs);
// The operator's TX mic source (codec / TCI / Mac mic) and the VOX mic RMS.
void txMicSource(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs);
// The TUN drive-mode orchestrator (Task #74 / #77 / #78 / #95).
void tuneDrive(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs);

// ---- EngineHostWiringTx.cpp (radio layer, after create_xmtr) ----
// Registers the TxControl on the WDSP TXA channel chid(1,0).
void txControl(lyra::ipc::HL2Stream *stream);
// Task #36: hardware PTT follows Prefs.
void hwPtt(lyra::ui::Prefs *prefs, lyra::ipc::HL2Stream *stream);

// ---- EngineHostWiringModeFilter.cpp (radio layer) ----
// TX mode and rack bypass follow the RX mode; PureSignal UI mode; Prefs
// mode / RX2 mode / RX2 bandwidth -> engine; digital-mode TX drive.
void txModeFollow(lyra::ipc::HL2Stream *stream, lyra::dsp::WdspEngine *wdspEngine,
                  lyra::ui::Prefs *prefs, lyra::engine::EngineHost *host);
// CTUNE display span and filter edges, then the TX bandpass.
void ctuneAndTxBandpass(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs,
                        lyra::dsp::WdspEngine *wdspEngine);
// Task #53: the shared filterLow drives the RX bandpass.
void rxFilterLow(lyra::ui::Prefs *prefs, lyra::dsp::WdspEngine *wdspEngine);

// ---- EngineHostWiringProfiles.cpp ----
// The capture / apply bindings ProfileManager is built with.
lyra::profile::ProfileBindings profileBindings(lyra::ipc::HL2Stream *stream,
                                               lyra::ui::Prefs *prefs,
                                               lyra::dsp::WdspEngine *wdspEngine);
// Per-mode auto-recall and the "modified" fan-out from live state.
void profilesFollow(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs,
                    lyra::dsp::WdspEngine *wdspEngine,
                    lyra::profile::ProfileManager *profiles);
// The TX rack models mark the active profile modified (from start()).
void rackDirtyTracking(lyra::profile::ProfileManager *profiles);

// ---- EngineHostWiringServices.cpp ----
// Verbose logging follows Prefs (seeded now).
void logVerbosityFollow(lyra::ui::Prefs *prefs);
// The weather service re-reads its config on a station-location change.
void wxFollow(lyra::ui::Prefs *prefs, lyra::wx::WxService *wx);

} // namespace lyra::engine::wiring
