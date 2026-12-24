// Lyra — every typed settings catalog header (ticket 04).  Include this to
// have all rows registered in lyra::core::Catalog::global(), as the
// real-plist test does.  A catalog header is <subsystem>_settings.h next to
// the code that owns it; the settings_catalog_static test fails if one is
// not listed here.
#pragma once

#include "genslots_settings.h"
