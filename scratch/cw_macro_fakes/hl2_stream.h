#pragma once
// Stand-in for src/hl2_stream.h in test_cw_macro_sets: writes down what would be keyed,
// and drops what the real one drops, as silently.
#include "engine/TxRules.h"

#include <QObject>
#include <QStringList>

namespace lyra::ipc {
class HL2Stream : public QObject {
    Q_OBJECT
public:
    using Refusal = lyra::engine::txrules::Refusal;
    void sendCw(const QString &text)
    {
        ++asked;
        if (cw && refusal == Refusal::None && stopText.isEmpty()) {
            if (blocksAfter) refusal = Refusal::KeyHeld;
            else sent << text;
        }
    }
    QString cwStopText() const { return stopText; }
    bool txModeIsCw() const { return cw; }
    Refusal keyDownRefusal(lyra::engine::txrules::Source source) const
    {
        return source == lyra::engine::txrules::Source::CwKeyer ? refusal : Refusal::None;
    }
    void abortCw() { ++aborts; busy = false; }
    bool cwKeyerBusy() const { return busy; }
    int cwKeyerSpeedWpm() const { return 25; }

    QStringList sent;
    QString stopText;       // CW is stopped, and text can't lift that yet
    bool blocksAfter = false;   // lifting a stop finds the key still down: the text goes nowhere
    int aborts = 0, asked = 0;
    bool busy = false, cw = true;
    Refusal refusal = Refusal::None;
};
}  // namespace lyra::ipc
