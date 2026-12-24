// LyraDSP Phase 0: the stock 2.11 dylib exports all 177 entry points Lyra
// uses, and reports version 211.  A missing export fails the link.
//   exit 0 pass, 1 fail.
#include "wdsp.h"

#include <cstdio>

namespace {

int g_failures = 0;

void check(const char *name, bool ok)
{
    std::printf("  %-62s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

struct Entry { const char *name; void *address; };

const Entry kEntries[] = {
#define LYRADSP_ENTRY(n) {#n, reinterpret_cast<void *>(&::n)},
#include "lyradsp/wdsp_entry_points.inc"
#undef LYRADSP_ENTRY
};

}  // namespace

int main()
{
    const int rows = static_cast<int>(sizeof kEntries / sizeof kEntries[0]);
    check("entry-point table has 177 rows", rows == 177);

    int nulls = 0;
    for (const Entry &e : kEntries) {
        if (!e.address) {
            std::printf("  null address: %s\n", e.name);
            ++nulls;
        }
    }
    check("every entry-point address is non-null", nulls == 0);
    check("GetWDSPVersion() == 211", GetWDSPVersion() == 211);
    return g_failures ? 1 : 0;
}
