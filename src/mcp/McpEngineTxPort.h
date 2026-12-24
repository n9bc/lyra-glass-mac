// Lyra — MCP engine TX port: the transmit guard's view of the running radio
// (lyra::mcp::TxPort, see McpTxGuard.h), and the one place MCP keys from.
//
// radio() reads what TxGuard checks from the objects the console reads them
// from: HL2Stream (the stream, every key and test signal, the protections and
// lockouts, the drive, where it transmits), TxController (the console's TX
// switch), Prefs (the mode, the TX filter, the TUN drive) and the host's
// BandPlan (the console's out-of-band rule, for where and how it would
// transmit).  keyDown presses the console's own MOX, TUN and 2-Tone through
// TxController, or hands text to the CW keyer; unkeyAll releases through
// TxController and aborts CW.  Only TxGuard calls them.
//
// A plain QObject, so the server owns it.  It has no signals or slots, so it
// has no Q_OBJECT either: AUTOMOC never sees a header with no .cpp of its own
// name.  Every engine object is held by QPointer and checked on each use.
// Main thread only.

#pragma once

#include "mcp/McpTxGuard.h"

#include <QObject>
#include <QPointer>
#include <QString>

namespace lyra::ipc { class HL2Stream; }
namespace lyra::dsp { class WdspEngine; }
namespace lyra::ui { class Prefs; class BandPlan; }
namespace lyra::engine { class EngineHost; class TxController; }

namespace lyra::mcp {

struct EngineServices;

class EngineTxPort : public QObject, public TxPort {
public:
    explicit EngineTxPort(const EngineServices &s, QObject *parent = nullptr);
    ~EngineTxPort() override;

    // The guard that keys through this port.  While it holds no key-down, a
    // key request still inside its TR delay counts as keyed, so MCP never
    // takes over another press in flight; while it holds one, only the wire
    // counts, so its own request is not on the air before the radio is.
    void setGuard(TxGuard *g) { guard_ = g; }

    Radio radio() const override;
    void keyDown(TxKind kind, const QString &cwText) override;
    void unkeyAll() override;
    void releaseOwn(TxKind kind) override;

private:
    // The band plan's objection to transmitting from dialHz in mode, or "".
    QString bandProblem(const lyra::ipc::HL2Stream &st, double dialHz, const QString &mode, double low,
                        double high) const;

    QPointer<lyra::engine::EngineHost> host_;
    QPointer<lyra::ipc::HL2Stream> stream_;
    QPointer<lyra::engine::TxController> tx_;
    QPointer<lyra::ui::Prefs> prefs_;
    QPointer<lyra::dsp::WdspEngine> engine_;
    QPointer<lyra::ui::BandPlan> plan_;
    QPointer<TxGuard> guard_;
};

}  // namespace lyra::mcp
