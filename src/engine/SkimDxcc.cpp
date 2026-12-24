// Lyra — CW Skim: the DXCC prefix check.  See SkimDxcc.h.
#include "engine/SkimDxcc.h"

#include "dxcc.h"

namespace lyra::engine {

bool skimHasDxccPrefix(const std::string &call) {
    static const lyra::ui::DxccLookup table;   // loaded once, then only read
    if (!table.loaded()) return true;
    return !table.isoOf(QString::fromStdString(call)).isEmpty();
}

} // namespace lyra::engine
