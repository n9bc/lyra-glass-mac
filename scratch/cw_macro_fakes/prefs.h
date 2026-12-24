#pragma once
// Stand-in for src/prefs.h in test_cw_macro_sets: the operator's call.
#include <QObject>
#include <QString>

namespace lyra::ui {
class Prefs : public QObject {
    Q_OBJECT
public:
    QString callsign() const { return QStringLiteral("n0call"); }
};
}  // namespace lyra::ui
