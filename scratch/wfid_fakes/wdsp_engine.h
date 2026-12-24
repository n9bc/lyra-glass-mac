#pragma once
// Stand-in for src/wdsp_engine.h in test_wfid_gives_tx_back.
#include <QObject>
#include <QString>

namespace lyra::dsp {
class WdspEngine : public QObject {
public:
    QString mode() const { return uiMode; }
    QString uiMode = QStringLiteral("USB");
};
}  // namespace lyra::dsp
