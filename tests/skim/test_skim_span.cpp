// CW Skim — skim span (ticket 05, pure part).  Seam: skimSpan().
#include "dsp/skim/SkimSpan.h"
#include "check.h"

using lyra::dsp::skim::skimSpan;
using lyra::dsp::skim::Segment;

// US CW segments from Lyra's band plan (src/bandplan.cpp).
static const std::vector<Segment> kUsCw = {
    {1800000, 1850000}, {3500000, 3600000}, {7000000, 7125000}, {14000000, 14150000},
    {21000000, 21200000}, {28000000, 28300000}};

TEST(on_40m_at_7030_the_span_covers_7000_to_the_receiver_edge) {
    auto s = skimSpan(7030000, 192000, kUsCw);
    CHECK(s.has_value());
    CHECK(s->lowHz == 7000000);
    CHECK(s->highHz == 7116400);      // 7.030 + 0.45 * 192 kHz (the usable part of the IQ)
}

TEST(tuned_up_in_the_20m_phone_band_there_is_nothing_to_skim) {
    CHECK(!skimSpan(14250000, 192000, kUsCw).has_value());
}

TEST(on_15m_the_192k_span_only_covers_part_of_the_segment) {
    auto s = skimSpan(21050000, 192000, kUsCw);
    CHECK(s.has_value());
    CHECK(s->lowHz == 21000000);
    CHECK(s->highHz == 21136400);
}

TEST(just_above_the_segment_the_span_is_the_overlap) {
    auto s = skimSpan(14200000, 192000, kUsCw);    // receiver reaches down to 14.1136
    CHECK(s.has_value());
    CHECK(s->lowHz == 14113600);
    CHECK(s->highHz == 14150000);
}

int main() { return runAll(); }
