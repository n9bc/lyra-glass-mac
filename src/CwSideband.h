// Lyra — which CW sideband "CW" means.  A CW station is heard on either one,
// so the sideband in use stays, and CWU is the one to come into CW with.

#pragma once

#include <QString>

namespace lyra::ui {

inline QString cwModeFrom(const QString &modeInUse) {
    return modeInUse == QLatin1String("CWL") ? QStringLiteral("CWL") : QStringLiteral("CWU");
}

} // namespace lyra::ui
