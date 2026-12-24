// Lyra — MCP engine install: installEngineTools, the one call EngineHost
// makes.  See McpEngine.h.
//
// It builds the CW transcript and the transmit guard over EngineTxPort, hands
// the guard to the server, wires the engine's TX signals to the guard, and
// registers every tool.  Every TX signal reaches TxGuard::poll queued, so a
// check never runs inside the engine's own setter (a poll that ends a
// key-down presses through TxController, which would re-enter it).
// TxController::pressed is the one direct connection: the guard's
// inOwnPress() is true only while its own press is on the stack, so that is
// where its presses can be told from the operator's.  Main thread only.

#include "mcp/McpEngine.h"

#include "engine/EngineHost.h"
#include "engine/TxController.h"
#include "hl2_stream.h"
#include "mcp/McpCwTranscript.h"
#include "mcp/McpEngineTxPort.h"
#include "mcp/McpServer.h"
#include "mcp/McpTxGuard.h"
#include "prefs.h"
#include "wdsp_engine.h"
#include "xvtrslots.h"

#include <QDebug>
#include <QObject>
#include <QString>

namespace lyra::mcp {

using lyra::dsp::WdspEngine;
using lyra::engine::TxController;
using lyra::ipc::HL2Stream;
using lyra::ui::Prefs;
using lyra::ui::XvtrSlots;

namespace {

// The console's name for a press, as the guard logs it and blocks on it.
QString pressName(TxController::Press p)
{
    switch (p) {
    case TxController::Press::Mox: return QStringLiteral("MOX");
    case TxController::Press::Tune: return QStringLiteral("TUN");
    case TxController::Press::TwoTone: return QStringLiteral("2-Tone");
    case TxController::Press::Vox: return QStringLiteral("VOX");
    case TxController::Press::PttDown:
    case TxController::Press::PttUp: return QStringLiteral("PTT");
    }
    return QStringLiteral("a TX control");
}

// sender's signal -> guard->poll(), queued.  The guard is the context, so a
// poll still queued when it goes is dropped with it.
template <typename Sender, typename Signal>
void pollOn(Sender *sender, Signal signal, TxGuard *guard)
{
    if (!sender) return;
    QObject::connect(sender, signal, guard, [guard] { guard->poll(); }, Qt::QueuedConnection);
}

// Every change that can make an MCP key-down unsafe or end it, so the guard
// sees it at once rather than on its next 100 ms poll.
void wireTxSignals(const EngineServices &s, TxGuard *guard)
{
    HL2Stream *st = s.stream;
    if (st) {
        // The stream, and every key and test signal.
        pollOn(st, &HL2Stream::runningChanged, guard);
        pollOn(st, &HL2Stream::moxActiveChanged, guard);
        pollOn(st, &HL2Stream::tuneEnabledChanged, guard);
        pollOn(st, &HL2Stream::twoToneEnabledChanged, guard);
        pollOn(st, &HL2Stream::noiseEnabledChanged, guard);
        pollOn(st, &HL2Stream::cwKeyingActiveChanged, guard);
        pollOn(st, &HL2Stream::voxEnabledChanged, guard);
        // The protections, and the TX timeout dropping the key.
        pollOn(st, &HL2Stream::txInhibitChanged, guard);
        pollOn(st, &HL2Stream::swrProtectTrippedChanged, guard);
        pollOn(st, &HL2Stream::txTimeoutFired, guard);
        // The drive.
        pollOn(st, &HL2Stream::txDriveLevelChanged, guard);
        pollOn(st, &HL2Stream::tuneDriveOverrideChanged, guard);
        // Where and how it transmits.
        pollOn(st, &HL2Stream::rx1FreqChanged, guard);
        pollOn(st, &HL2Stream::vfoBHzChanged, guard);
        pollOn(st, &HL2Stream::splitEnabledChanged, guard);
        pollOn(st, &HL2Stream::xitChanged, guard);
        pollOn(st, &HL2Stream::fmDeviationHzChanged, guard);
    }
    if (Prefs *pr = s.prefs) {
        pollOn(pr, &Prefs::modeChanged, guard);
        // The TUN drive mode and its two drives (main.cpp's orchestrator).
        pollOn(pr, &Prefs::tuneDriveModeChanged, guard);
        pollOn(pr, &Prefs::tuneDrivePctChanged, guard);
        pollOn(pr, &Prefs::fixedTuneDrivePctChanged, guard);
        // The TX filter's edges and the band plan's own settings.
        pollOn(pr, &Prefs::txFilterLowChanged, guard);
        pollOn(pr, &Prefs::txBandwidthChanged, guard);
        pollOn(pr, &Prefs::bandPlanRegionChanged, guard);
        pollOn(pr, &Prefs::bandPlanCountryChanged, guard);
        pollOn(pr, &Prefs::cbBandEnabledChanged, guard);
    }
    // The CW pitch moves the keyed carrier.
    if (WdspEngine *we = s.engine) {
        pollOn(we, &WdspEngine::cwPitchChanged, guard);
        pollOn(we, &WdspEngine::markerOffsetChanged, guard);
    }
    // A transverter slot's range or RX-only switch.
    XvtrSlots *xv = st ? st->xvtrSlots() : nullptr;
    if (!xv && s.host) xv = s.host->xvtrSlots();
    pollOn(xv, &XvtrSlots::slotsChanged, guard);

    if (TxController *tx = s.tx) {
        pollOn(tx, &TxController::liveChanged, guard);
        // Direct: pressed is emitted inside press(), so the guard's own
        // presses (keyDown, unkeyAll) arrive while inOwnPress() is true, and
        // every other press is the operator's.
        QObject::connect(
            tx, &TxController::pressed, guard,
            [guard](TxController::Press p) {
                if (guard->inOwnPress()) return;
                guard->consolePress(pressName(p));
            },
            Qt::DirectConnection);
    }
}

}  // namespace

TxGuard *installEngineTools(McpServer *server, EngineServices s)
{
    if (!server) return nullptr;
    s.server = server;
    s.cw = new CwTranscript(s.engine, server);

    // The port is given to the server after the guard: the server deletes
    // its children in the order they came, and the guard's destructor can
    // still unkey through the port.
    auto *port = new EngineTxPort(s);
    auto *guard = new TxGuard(port, server);
    port->setParent(server);
    port->setGuard(guard);
    s.guard = guard;
    // The server passes it allow_transmit and the limits from here on.
    server->setTxGuard(guard);
    wireTxSignals(s, guard);
    // The key-down gate's MCP row: Allow transmit with no Stop since.  Every
    // MCP key-down also passes the gate in HL2Stream, as Mcp.
    if (HL2Stream *st = s.stream) {
        auto push = [st, guard] { st->setMcpTxAllowed(guard->allowed() && !guard->blocked()); };
        QObject::connect(guard, &TxGuard::changed, st, push);
        push();
    }

    ToolRegistry &reg = server->registry();
    addReadTools(reg, s);
    addTuningTools(reg, s);
    addDspTools(reg, s);
    addTransmitTools(reg, s);
    qInfo().noquote() << QStringLiteral("[mcp] %1 tools ready").arg(reg.size());
    return guard;
}

}  // namespace lyra::mcp
