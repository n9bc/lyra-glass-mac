// Lyra — TxController: the one C++ path the native console keys through.
//
// It replays today's TxPanel.qml sequences (the M5b plan's reference table)
// against HL2Stream:
//   MOX     toggles on moxActive
//   TUN     on: setTuneEnabled(1), requestMox(1)        off: requestMox(0)
//   2-Tone  on: setTwoToneEnabled(1), requestMox(1)     off: requestMox(0), setTwoToneEnabled(0)
//   VOX     toggles
//   PTT     momentary (Space bar): down keys (or unkeys if already keyed),
//           up always unkeys
//
// TX enable switch: `live` starts ON at every launch (the operator's call,
// 2026-12-04) and is never persisted.  It is the key-down gate's TX switch
// (engine/TxRules.h): HL2Stream holds the gate, so turning it off stops every
// source (TCI, serial PTT, VOX, both keyers, MCP, the foot switch), not only
// the console, and holds the radio's PA off so that the KEY jack is silent too.
// A key-down the gate refuses is logged as "[txctl] refused: … (<reason>)" and
// arms nothing.
// Unkey is never gated: a release (MOX/TUN/2-Tone while keyed, VOX off, or
// turning live off while keyed) always reaches the engine.  The bridge and
// Swift never name the raw engine setters (tx_no_raw_mox_static).
// Main thread only.

#pragma once

#include <QObject>
#include <QString>

#include "engine/TxRules.h"

namespace lyra::ipc { class HL2Stream; }

namespace lyra::engine {

class TxController : public QObject {
    Q_OBJECT
public:
    enum class Press { Mox, Tune, TwoTone, Vox, PttDown, PttUp };
    Q_ENUM(Press)

    explicit TxController(lyra::ipc::HL2Stream *stream, QObject *parent = nullptr);

    bool live() const { return live_; }
    // Turning live off while keyed releases first.
    void setLive(bool on);

    // gate: who is pressing, for the key-down gate.  The MCP transmit guard
    // presses as Mcp, so MCP's Allow transmit holds at the funnel too.
    void press(Press p,
               lyra::engine::txrules::Source gate = lyra::engine::txrules::Source::Console);
    // Releases any key (releaseKeys, then VOX off).  Ungated.
    void releaseAll();
    // Releases the keys and leaves VOX as it is: keyMox(0), also for a
    // key-down still inside its TR delay, and TUNE and 2-Tone disarmed.
    // While MOX is on the air the engine disarms them itself on the MOX-off
    // edge, after the keyup's tail; disarming them sooner would cut the tone
    // and move the carrier with the transmitter still keyed, and pass mic
    // audio at the main drive for that tail.  A key-down released inside the
    // TR delay has no such edge coming, so it is disarmed here; otherwise the
    // next MOX would key the tune carrier.  Ungated.  The MCP transmit guard
    // releases through this.
    void releaseKeys();
    // Disarms TUNE and 2-Tone now and leaves MOX as it is: for another
    // source (a PTT) that keyed MOX over them and now transmits.  Ungated.
    void disarmTestSignals();

    // Pure: the reference sequence for a press, given the engine's state.
    struct State {
        bool moxActive = false;
        bool tuneArmed = false;
        bool twoToneArmed = false;
        bool vox = false;
    };
    enum class Step { KeyMoxOn, KeyMoxOff, TuneOn, TwoToneOn, TwoToneOff, VoxOn, VoxOff, TuneOff };
    struct Plan {
        Step steps[2];
        int count = 0;
        bool keyDown = false;   // gated by live; a release never is
    };
    static Plan plan(Press p, const State &s);
    static QString describe(const Plan &plan);

signals:
    void liveChanged(bool on);
    // After every press() has been applied (or found inert or refused), so a
    // watcher sees the console's own presses: the MCP transmit guard releases
    // and blocks MCP keying on any press that is not its own.
    void pressed(lyra::engine::TxController::Press p);

private:
    State state() const;
    bool apply(Step s);         // false: Tune was refused

    lyra::ipc::HL2Stream *stream_ = nullptr;
    bool live_ = true;
    lyra::engine::txrules::Source gate_ = lyra::engine::txrules::Source::Console;
};

}  // namespace lyra::engine
