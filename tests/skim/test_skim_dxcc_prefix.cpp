// CW Skim — the real DXCC prefix check behind the Skim spot rule.  Seam:
// lyra::engine::skimHasDxccPrefix (what CwSkim hands the skimmer) over
// Lyra's own prefix table (":/data/dxcc_prefix.csv").
#include "engine/SkimDxcc.h"
#include "check.h"

#include <QCoreApplication>

using lyra::engine::skimHasDxccPrefix;

TEST(junk_from_the_nov_29_capture_has_no_dxcc_prefix) {
    for (const char* c : {"12TU", "44W", "0XX1A"}) CHECK(!skimHasDxccPrefix(c));
}

TEST(real_calls_from_the_nov_29_capture_have_a_dxcc_prefix) {
    for (const char* c : {"K0EU", "N6XG", "VE6SV", "PJ4K", "9A1A", "KH6LC", "CR3A", "J38W"})
        CHECK(skimHasDxccPrefix(c));
}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    return runAll();
}
