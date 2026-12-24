// Split from a spot's comment (src/SpotSplit.h).  No radio.
#include "SpotSplit.h"
#include "check.h"

static qint64 cw(const char *t, qint64 hz = 14025000) { return lyra::ui::spotSplitCarrier(t, hz, "CWU").value_or(0); }
static qint64 ssb(const char *t, qint64 hz = 14195000) { return lyra::ui::spotSplitCarrier(t, hz, "USB").value_or(0); }

TEST(a_number_after_or_before_up) {
    CHECK(cw("UP 2") == 14027000);
    CHECK(cw("up2") == 14027000);
    CHECK(cw("2 UP") == 14027000);
    CHECK(cw("599 up 2 tnx  de W3LPL") == 14027000);
    CHECK(cw("up 1.5") == 14026500);
    CHECK(cw("UP 2KHZ") == 14027000);
    CHECK(ssb("5 up  de K1TTT-2") == 14200000);
}
TEST(down) {
    CHECK(cw("DN 1") == 14024000);
    CHECK(cw("DOWN 1") == 14024000);
    CHECK(cw("band going down") == 0);
}
TEST(a_range_uses_its_lower_number) {
    CHECK(cw("UP 1-2") == 14026000);
    CHECK(cw("UP 2-1") == 14026000);
    CHECK(cw("1-2 UP") == 14026000);
    CHECK(ssb("UP 5 TO 10") == 14200000);
}
TEST(a_named_frequency) {
    CHECK(ssb("QSX 14205") == 14205000);
    CHECK(ssb("QSX 14.205") == 14205000);
    CHECK(ssb("QSX +2") == 14197000);
    CHECK(ssb("QSX -2") == 14193000);
    CHECK(ssb("UP 14.210") == 14210000);
    CHECK(ssb("QSX UP 5") == 14200000);
}
TEST(a_bare_up_depends_on_the_mode) {
    CHECK(cw("UP") == 14026000);
    CHECK(cw("599 UP") == 14026000);
    CHECK(cw("CQ UP  de N4ZR") == 14026000);
    CHECK(ssb("up") == 14200000);
    CHECK(!lyra::ui::spotSplitCarrier("UP", 14074000, "DIGU"));
}
TEST(what_only_looks_like_a_split) {
    CHECK(cw("UPSTATE NY") == 0);
    CHECK(cw("599 UP HERE") == 0);
    CHECK(cw("SETUP") == 0);
    CHECK(cw("COMING UP") == 0);
    CHECK(cw("SPLIT") == 0);
    CHECK(cw("") == 0);
    CHECK(cw("de UP2A") == 0);
    CHECK(cw("POTA US-12 UP") == 14026000);   // the park's number is not the split
}
TEST(never_outside_the_band_of_the_spot) {
    CHECK(ssb("QSX 7165") == 0);
    CHECK(ssb("UP 10", 14345000) == 0);
    CHECK(ssb("QSX 7165", 7065000) == 7165000);
    CHECK(cw("UP 2", 13000000) == 0);
}

int main() { return runAll(); }
