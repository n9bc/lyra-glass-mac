#pragma once
// Stand-in for src/prefs.h in test_wfid_gives_tx_back: the few settings the
// Waterfall ID controller reads.
#include <QObject>
#include <QString>

namespace lyra::ui {
class Prefs : public QObject {
    Q_OBJECT
public:
    bool wfIdEnabled() const { return enabled; }
    int wfIdIntervalMin() const { return 0; }
    double wfIdLevel() const { return 0.5; }
    QString callsign() const { return QStringLiteral("N9BC"); }
    QString micSource() const { return mic; }
    QString bandPlanRegion() const { return QStringLiteral("US"); }
    QString bandPlanCountry() const { return {}; }

    void arm() { enabled = true; emit wfIdEnabledChanged(); }
    void disarm() { enabled = false; emit wfIdEnabledChanged(); }
    QString mic = QStringLiteral("mic1");

signals:
    void wfIdEnabledChanged();
    void wfIdIntervalMinChanged();

private:
    bool enabled = false;
};
}  // namespace lyra::ui
