#pragma once
// Stand-in for src/hl2_stream.h in test_wfid_gives_tx_back: keys at once and
// keeps the leveler rules of the real one (off in DIGU / DIGL, and while held
// off by pushLevelerRun).
#include "engine/TxRules.h"

#include <QObject>
#include <QString>

namespace lyra::ipc {
class HL2Stream : public QObject {
    Q_OBJECT
public:
    enum class PttSource { Manual };

    bool levelerOn() const { return leveler; }
    void setLevelerOn(bool on) { if (on != leveler) { leveler = on; ++levelerSaves; } }
    void pushLevelerRun(bool on) { held = !on; }
    bool levelerRuns() const { return leveler && !held && txMode != 7 && txMode != 9; }

    void setTxMode(int m) { txMode = m; }
    int pushWaterfallIdAudio(const QString &, double, bool) { ++bursts; return 1000; }
    quint32 rx1FreqHz() const { return 14200000; }
    int xvtrMatchingSlot(qint64) const { return -1; }
    bool keyDownAllowed(lyra::engine::txrules::Source) { return true; }
    bool moxActive() const { return mox; }
    void requestMox(bool on, PttSource = PttSource::Manual,
                    lyra::engine::txrules::Source = lyra::engine::txrules::Source::Console)
    {
        if (on == mox) return;
        mox = on;
        emit moxActiveChanged(on);
    }

    bool leveler = true, held = false, mox = false;
    int txMode = 1, bursts = 0;
    int levelerSaves = 0;   // writes of tx/levelerOn to the saved settings

signals:
    void moxActiveChanged(bool on);
};
}  // namespace lyra::ipc
