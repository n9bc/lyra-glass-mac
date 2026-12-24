// Lyra — MCP engine tools: the tools bound to the running engine, and the
// helpers they share.
//
// installEngineTools() is the one call EngineHost makes: it builds the CW
// transcript, the transmit guard over the console's TX path (TxController,
// the same presses as the console's MOX, TUN and 2-Tone; CW through the
// keyer), registers every tool on the server, and wires the engine's TX
// signals to the guard so it sees each change at once.
//
// The tools live in four files, one per area:
//   McpToolsRead.cpp      get_state, get_transmit, get_puresignal,
//                         list_signals, get_spectrum, list_dx_cluster,
//                         list_decodes, get_propagation, list_radios, get_log
//   McpToolsTuning.cpp    set_frequency, set_offsets, set_mode, set_filter,
//                         set_band, set_receiver, select_receiver, set_view,
//                         set_sample_rate, set_running, tune_to_spot
//   McpToolsDsp.cpp       set_audio, set_dsp, set_notches, set_eq,
//                         set_recording, set_transmit (settings only)
//   McpToolsTransmit.cpp  set_mox, set_tune, set_two_tone, send_cw,
//                         stop_transmit, and EngineTxPort (TxPort over the
//                         engine)
//
// Every engine call goes through the same objects and setters the native
// console uses (src/bridge/LyraEngineFacade*.mm is the reference), so the
// console and MCP stay in agreement.  Nothing here keys the radio except
// EngineTxPort::keyDown, which only TxGuard calls, and nothing names the raw
// keying setters: keying goes through TxController.  Main thread only.

#pragma once

#include "mcp/McpTool.h"

#include <QJsonObject>
#include <QString>
#include <QStringList>

namespace lyra::ipc { class HL2Discovery; class HL2Stream; }
namespace lyra::dsp { class WdspEngine; }
namespace lyra::ui { class BandPlan; class Prefs; struct TxWarning; }
namespace lyra::profile { class ProfileManager; }
namespace lyra::engine { class EngineHost; class TxController; }

namespace lyra::recorder { class BandReplay; }

namespace lyra::mcp {

class McpServer;
class TxGuard;
class CwTranscript;

struct EngineServices {
    // Every other service through the host: host->meter(), host->bandPlan(),
    // host->spotStore(), host->rxControls(), host->connection() ...
    lyra::engine::EngineHost *host = nullptr;
    lyra::ipc::HL2Discovery *discovery = nullptr;
    lyra::ipc::HL2Stream *stream = nullptr;
    lyra::dsp::WdspEngine *engine = nullptr;
    lyra::ui::Prefs *prefs = nullptr;
    lyra::profile::ProfileManager *profiles = nullptr;
    lyra::engine::TxController *tx = nullptr;
    McpServer *server = nullptr;
    TxGuard *guard = nullptr;      // set by installEngineTools
    CwTranscript *cw = nullptr;    // set by installEngineTools
};

// Builds the transcript, the guard and every tool on server.  The guard and
// the transcript are children of server.  Returns the guard.
TxGuard *installEngineTools(McpServer *server, EngineServices s);

void addReadTools(ToolRegistry &reg, const EngineServices &s);
void addTuningTools(ToolRegistry &reg, const EngineServices &s);
void addDspTools(ToolRegistry &reg, const EngineServices &s);
void addTransmitTools(ToolRegistry &reg, const EngineServices &s);

// Helpers the tool files share (McpEngineCommon.cpp).
namespace eng {

// The modes Lyra has, as Prefs names them: LSB USB CWL CWU DSB AM SAM FM DIGL DIGU.
const QStringList &modes();

// The receiver args["receiver"] names (1 or 2), or the one the console shows
// selected when it is left out: HL2Stream::focusedRx, except that split can
// leave the focus on VFO B with RX2 off, and the console then shows RX1.
int receiver(const EngineServices &s, const QJsonObject &args);
// The receiver the console shows selected.
int selectedReceiver(const EngineServices &s);
bool rx2On(const EngineServices &s);
// The receive stream runs.
bool streaming(const EngineServices &s);
// Anything keyed now: MOX/TUNE/2-Tone/noise (txDisplayActive covers QSK CW
// too), a key-down still inside its TR delay, a console CW message, or an
// MCP key-down not yet confirmed.
bool transmitting(const EngineServices &s);
// {"error": "transmitting", "message": "<what> is refused while transmitting"}
ToolResult refuseWhileTransmitting(const QString &what);
// {"error": "rx2_off", ...} when rx is 2 and RX2 is off.
bool rx2Missing(const EngineServices &s, int rx, ToolResult *out);

// One receiver as the set_* tools answer and get_state lists it: receiver,
// on, selected, vfo_hz (what the console's VFO readout shows, and what
// set_frequency's hz takes: in CW the carrier, a pitch from the dial),
// dial_hz (the receiver's DDS), mode, filter {low_hz, high_hz, width_hz},
// band, and for RX1 rit/xit/split/ctun/centre_hz; span_hz, zoom,
// s_meter_dbm, snr_db, volume_percent, muted.
QJsonObject receiverState(const EngineServices &s, int rx);
// The band replay while one plays, whose centre and dial RX1's spectrum and
// audio are at; else null.
const lyra::recorder::BandReplay *replayedBand(const EngineServices &s);
// The frequency the console's VFO readout shows (LiveSnapshotMapper): RX1's
// dial plus the CW marker offset; for RX2, VFO B under split, else RX2's
// dial plus its offset.
qint64 readoutHz(const EngineServices &s, int rx);

// Where the transmitter works from, as HL2Stream::pushEffectiveTxFreq points
// the TX NCO: VFO B under split, else RX1, moved by XIT.  In CW the keyed
// carrier sits a pitch from it (HL2Stream::cwTxCarrierOffsetHz).
double txDialHz(const lyra::ipc::HL2Stream &st);
// The band plan's warning for transmitting from dialHz in mode with the TX
// passband lowHz..highHz, by the transmit guard's rule (the guard refuses on
// it and get_transmit reports it): the console's out-of-band banner check
// (consoleTxBandWarning) on the whole signal from the TX filter's edges; in
// SSB and data on the carrier on the dial too (TUNE's zero-beat); in CW on
// the carrier the keyer keys and on the readout if that differs; and with
// region NONE, on the US table.  out() is false when there is none.
lyra::ui::TxWarning guardWarning(const lyra::ui::BandPlan &plan, const lyra::ui::Prefs &pr,
                                 const lyra::ipc::HL2Stream &st, const lyra::dsp::WdspEngine *we,
                                 double dialHz, const QString &mode, double lowHz, double highHz);

// The amateur band holding hz ("40m"), or "" outside them.
QString bandName(qint64 hz);
// The console's name for the engine's AGC mode (off/fast/med/slow ->
// Off/Fast/Medium/Slow), the spelling set_dsp's agc takes.
QString agcName(const QString &engineMode);
// v rounded to digits decimals (for JSON readability).
double round(double v, int digits = 1);

}  // namespace eng

}  // namespace lyra::mcp
