// Lyra — CW Skim: the DXCC prefix check behind the Skim spot rule.
//
// A call CW Skim decodes becomes a Skim spot only when its prefix is a real
// DXCC prefix in Lyra's own table (":/data/dxcc_prefix.csv", via
// DxccLookup), unless it is a Known call.  Thread-safe: the skimmer's decoder
// threads call it; the table is loaded once and only read.
#pragma once

#include <string>

namespace lyra::engine {

// True when the call's longest prefix match in Lyra's DXCC table names a
// country.  True for everything if the table did not load, so a missing
// table never silences CW Skim.
bool skimHasDxccPrefix(const std::string &call);

} // namespace lyra::engine
