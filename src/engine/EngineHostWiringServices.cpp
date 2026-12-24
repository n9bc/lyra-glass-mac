// Lyra — engine host wiring: log verbosity and the weather service.  Moved
// from main.cpp unchanged (ticket 07); see engine/EngineHostWiring.h.

#include "engine/EngineHostWiring.h"

#include "logbuffer.h"
#include "prefs.h"
#include "wxservice.h"

#include <QObject>

namespace lyra::engine::wiring {

void logVerbosityFollow(lyra::ui::Prefs *prefs)
{
        // Live-apply the verbose-logging toggle (Settings → Hardware) to the
        // log buffer; the initial value was read from QSettings on install().
        lyra::ui::LogBuffer::instance().setVerbose(prefs->debugLogging());
        QObject::connect(prefs, &lyra::ui::Prefs::debugLoggingChanged, prefs,
                         [prefs]() {
                             lyra::ui::LogBuffer::instance().setVerbose(
                                 prefs->debugLogging());
                         });
}

void wxFollow(lyra::ui::Prefs *prefs, lyra::wx::WxService *wx)
{
        QObject::connect(prefs, &lyra::ui::Prefs::locationChanged,
                         wx, &lyra::wx::WxService::reloadConfig);
}

} // namespace lyra::engine::wiring
