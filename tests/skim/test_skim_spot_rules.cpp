// CW Skim — Skim spot rules (ticket 04).  Seam: SkimSpotRules' public interface.
#include "dsp/skim/SkimSpotRules.h"
#include "check.h"
#include <algorithm>
#include <set>
#include <string>

using lyra::dsp::skim::SkimSpotRules;

static bool hasSpot(const SkimSpotRules& r, const std::string& call) {
    for (const auto& s : r.spots()) if (s.call == call) return true;
    return false;
}
static const std::set<std::string> kKnown = {"K0EU", "N6XG", "W1AW"};
static SkimSpotRules makeRules() {
    return SkimSpotRules([](const std::string& c) { return kKnown.count(c) > 0; });
}

TEST(known_call_heard_once_is_spotted) {
    auto r = makeRules();
    r.heard(7050400.0, 20.0, "CQ TEST K0EU ", 0);
    CHECK(hasSpot(r, "K0EU"));
}

TEST(unknown_call_heard_once_is_not_spotted) {
    auto r = makeRules();
    r.heard(7048400.0, 20.0, "CQ ND7K ", 0);
    CHECK(!hasSpot(r, "ND7K"));
}

TEST(unknown_call_heard_twice_within_five_minutes_is_spotted) {
    auto r = makeRules();
    r.heard(7048400.0, 20.0, "CQ ND7K ", 0);
    r.heard(7048420.0, 20.0, "CQ ND7K ", 60'000);
    CHECK(hasSpot(r, "ND7K"));
}

TEST(unknown_call_heard_twice_six_minutes_apart_is_not_spotted) {
    auto r = makeRules();
    r.heard(7048400.0, 20.0, "CQ ND7K ", 0);
    r.heard(7048400.0, 20.0, "CQ ND7K ", 6 * 60'000);
    CHECK(!hasSpot(r, "ND7K"));
}

TEST(words_that_are_not_callsigns_are_never_spotted) {
    auto r = makeRules();
    for (int i = 0; i < 3; ++i) r.heard(7050400.0, 20.0, "CQ TEST 5NN TU DE 73 ", i * 10'000);
    CHECK(r.spots().empty());
}

TEST(a_contest_exchange_run_together_is_not_a_call) {
    // "5NN 5 TU" with the gaps missed, as Deep CW copied it on the Nov 29 capture;
    // ENN is 5NN with its first dits lost.
    auto r = makeRules();
    for (int i = 0; i < 3; ++i) r.heard(7010190.0, 26.0, "5NN5TU ENN8TU ENN4TU TNN14 ", i * 10'000);
    CHECK(r.spots().empty());
}

TEST(a_spotted_call_heard_again_stays_one_spot_with_a_newer_last_heard) {
    auto r = makeRules();
    r.heard(7050400.0, 20.0, "K0EU ", 0);
    r.heard(7050400.0, 20.0, "K0EU ", 30'000);
    CHECK(r.spots().size() == 1);
    CHECK(r.spots().front().lastHeardMs == 30'000);
}

TEST(same_call_on_neighbouring_channels_is_one_spot_at_the_strongest) {
    auto r = makeRules();
    r.heard(7048010.0, 10.5, "NB3VE ", 0);
    r.heard(7048100.0, 23.3, "NB3VE ", 1'000);
    r.heard(7048010.0, 10.5, "NB3VE ", 2'000);
    CHECK(r.spots().size() == 1);
    CHECK(r.spots().front().freqHz == 7048100.0);
}

TEST(a_spot_expires_ten_minutes_after_it_was_last_heard) {
    auto r = makeRules();
    r.heard(7050400.0, 20.0, "K0EU ", 0);
    r.heard(7050400.0, 20.0, "K0EU ", 5 * 60'000);
    r.tick(14 * 60'000);
    CHECK(hasSpot(r, "K0EU"));            // 9 min since last heard
    r.tick(15 * 60'000 + 1);
    CHECK(!hasSpot(r, "K0EU"));           // just over 10 min
}

TEST(nothing_heard_while_transmitting_counts) {
    auto r = makeRules();
    r.setTransmitting(true);
    r.heard(7050400.0, 20.0, "K0EU ", 0);
    r.heard(7048400.0, 20.0, "ND7K ", 0);
    r.setTransmitting(false);
    r.heard(7048400.0, 20.0, "ND7K ", 10'000);
    CHECK(!hasSpot(r, "K0EU"));
    CHECK(!hasSpot(r, "ND7K"));           // the TX-time hearing did not count
}

TEST(a_call_glued_to_a_following_cq_is_still_the_call) {
    auto r = makeRules();
    r.heard(7052350.0, 27.0, "N6XGCQ ", 0);
    r.heard(7052350.0, 27.0, "N6XGCQ ", 20'000);
    CHECK(hasSpot(r, "N6XG"));
    CHECK(!hasSpot(r, "N6XGCQ"));
}

TEST(a_known_call_that_ends_in_cq_letters_is_not_cut) {
    SkimSpotRules r([](const std::string& c) { return c == "K1RCQ"; });
    r.heard(7020000.0, 20.0, "K1RCQ ", 0);
    CHECK(hasSpot(r, "K1RCQ"));
    CHECK(!hasSpot(r, "K1R"));
}

// A stand-in for Lyra's DXCC prefix table: longest-prefix match, as DxccLookup does.
static bool realPrefix(const std::string& c) {
    static const std::set<std::string> kPrefixes = {"K", "N", "W", "VE", "PJ4", "9A", "3K9"};
    for (size_t n = std::min<size_t>(c.size(), 6); n >= 1; --n)
        if (kPrefixes.count(c.substr(0, n))) return true;
    return false;
}
static SkimSpotRules makePrefixRules() {
    return SkimSpotRules([](const std::string& c) { return kKnown.count(c) > 0; }, realPrefix);
}

TEST(a_call_with_no_real_dxcc_prefix_is_never_spotted) {
    auto r = makePrefixRules();
    for (int i = 0; i < 3; ++i) r.heard(7014110.0, 29.0, "CQ 12TU 44W ", i * 10'000);
    CHECK(r.spots().empty());
}

TEST(a_call_with_a_real_dxcc_prefix_is_spotted_after_two_hearings) {
    auto r = makePrefixRules();
    for (int i = 0; i < 2; ++i) r.heard(7024580.0, 30.0, "CQ VE6SV PJ4K 9A1A KD2KW ", i * 10'000);
    for (const char* c : {"VE6SV", "PJ4K", "9A1A", "KD2KW"}) CHECK(hasSpot(r, c));
}

TEST(a_known_call_is_spotted_even_without_a_prefix_match) {
    auto r = SkimSpotRules([](const std::string& c) { return c == "4U1UN"; }, realPrefix);
    r.heard(7020000.0, 25.0, "CQ 4U1UN ", 0);
    CHECK(hasSpot(r, "4U1UN"));
}

// Run-on calls: Deep CW glues the next letters onto a call ("KM6HBSE" for
// KM6HB then SE...).  Seen on the air 2026-12-05 and on the Nov 29 capture.
static bool spotted(const SkimSpotRules& r, const char* c) { return hasSpot(r, c); }

TEST(a_call_with_letters_run_on_counts_as_the_call_heard_there) {
    struct Case { const char* call; const char* runOn; };
    for (const Case c : {Case{"KM6HB", "KM6HBSE"}, Case{"N5NU", "N5NUNU"}, Case{"KA1IS", "KA1ISQ"},
                         Case{"KF0YUX", "KF0YUXQ"}, Case{"S53M", "S53MEST"}}) {
        auto r = makeRules();
        r.heard(7045200.0, 25.0, std::string(c.call) + " ", 0);
        r.heard(7045210.0, 25.0, std::string(c.runOn) + " ", 10'000);
        r.heard(7045200.0, 25.0, std::string(c.runOn) + " ", 20'000);
        CHECK(spotted(r, c.call));       // the run-on copies were hearings of the call
        CHECK(!spotted(r, c.runOn));
        if (!spotted(r, c.call) || spotted(r, c.runOn)) std::printf("    case %s / %s\n", c.call, c.runOn);
    }
}

// The other way round, Deep CW also cuts calls short (KA1I for KA1IS, PY2N for
// PY2NY on the Nov 29 capture).  A copy cut short must not take the real call's
// hearings: a run-on counts for the shorter form only if that was heard more.
TEST(a_copy_cut_short_does_not_take_the_calls_hearings) {
    auto r = makeRules();
    r.heard(7017000.0, 21.0, "KA1IS ", 0);
    r.heard(7017000.0, 21.0, "KA1I ", 10'000);
    r.heard(7017000.0, 21.0, "KA1IS ", 20'000);
    CHECK(spotted(r, "KA1IS"));
    CHECK(!spotted(r, "KA1I"));
}

TEST(a_copy_cut_short_does_not_take_over_a_spotted_call) {
    auto r = makeRules();
    r.heard(7017000.0, 21.0, "KA1IS ", 0);
    r.heard(7017000.0, 21.0, "KA1IS ", 10'000);
    r.heard(7017000.0, 21.0, "KA1I ", 20'000);
    r.heard(7017000.0, 21.0, "KA1IS ", 30'000);       // still KA1IS heard, not KA1I
    CHECK(spotted(r, "KA1IS"));
    CHECK(!spotted(r, "KA1I"));
}

TEST(a_long_suffix_call_spots_when_no_shorter_form_was_heard) {
    auto r = makeRules();
    r.heard(7020000.0, 22.0, "K1ABC ", 0);
    r.heard(7020000.0, 22.0, "K1ABC ", 10'000);
    CHECK(spotted(r, "K1ABC"));
}

TEST(a_longer_call_on_another_frequency_is_another_station) {
    auto r = makeRules();
    for (int i = 0; i < 2; ++i) {
        r.heard(7010000.0, 22.0, "K1AB ", i * 10'000);
        r.heard(7020000.0, 22.0, "K1ABC ", i * 10'000);
    }
    CHECK(spotted(r, "K1AB"));
    CHECK(spotted(r, "K1ABC"));
}

TEST(a_known_call_is_kept_whole_even_next_to_its_shorter_form) {
    auto r = SkimSpotRules([](const std::string& c) { return c == "W1AWX"; });
    r.heard(7030000.0, 22.0, "W1AW ", 0);
    r.heard(7030000.0, 22.0, "W1AWX ", 1'000);
    CHECK(spotted(r, "W1AWX"));
}

TEST(a_5nn_glued_onto_a_call_is_still_the_call) {
    auto r = makeRules();
    r.heard(7010190.0, 26.0, "TU KX1X5NN ", 0);
    r.heard(7010190.0, 26.0, "KX1X5NN ", 10'000);
    CHECK(spotted(r, "KX1X"));
}

TEST(tu_or_de_glued_onto_a_call_heard_there_is_the_call) {
    auto r = makeRules();
    r.heard(7010190.0, 26.0, "KX1X ", 0);
    r.heard(7010190.0, 26.0, "KX1XTU ", 10'000);
    CHECK(spotted(r, "KX1X"));
    CHECK(!spotted(r, "KX1XTU"));
    // Without a KX1X heard there, W1ADE stays a call of its own (an ADE suffix is real).
    auto q = makeRules();
    q.heard(7020000.0, 22.0, "W1ADE ", 0);
    q.heard(7020000.0, 22.0, "W1ADE ", 10'000);
    CHECK(spotted(q, "W1ADE"));
}

// Deep CW also loses a call's first letter or two (A5TB for AA5TB, seen on
// the air 2026-12-05).  Such a copy is a hearing of the full call, when the
// full call was heard there more often.
TEST(a_call_missing_its_first_letters_counts_as_the_call_heard_there) {
    struct Case { const char* call; const char* cut; };
    for (const Case c : {Case{"AA5TB", "A5TB"}, Case{"WB3IZU", "B3IZU"}, Case{"KD1MD", "D1MD"}}) {
        auto r = makeRules();
        r.heard(7055500.0, 25.0, std::string(c.call) + " ", 0);
        r.heard(7055500.0, 25.0, std::string(c.call) + " ", 10'000);   // spotted
        r.heard(7055510.0, 25.0, std::string(c.cut) + " ", 20'000);
        r.heard(7055500.0, 25.0, std::string(c.cut) + " ", 30'000);
        CHECK(spotted(r, c.call));
        CHECK(!spotted(r, c.cut));
        if (!spotted(r, c.call) || spotted(r, c.cut)) std::printf("    case %s / %s\n", c.call, c.cut);
    }
}

TEST(copies_missing_the_first_letter_heard_before_the_call_count_for_it) {
    auto r = makeRules();
    r.heard(7055500.0, 25.0, "A5TB ", 0);
    r.heard(7055500.0, 25.0, "AA5TB ", 10'000);
    r.heard(7055500.0, 25.0, "AA5TB ", 20'000);      // now heard more often than A5TB
    r.heard(7055500.0, 25.0, "A5TB ", 30'000);
    CHECK(spotted(r, "AA5TB"));
    CHECK(!spotted(r, "A5TB"));
}

TEST(a_short_call_on_another_frequency_is_another_station) {
    auto r = makeRules();
    for (int i = 0; i < 2; ++i) {
        r.heard(7055500.0, 25.0, "AA5TB ", i * 10'000);
        r.heard(7020000.0, 25.0, "A5TB ", i * 10'000 + 1'000);
    }
    CHECK(spotted(r, "AA5TB"));
    CHECK(spotted(r, "A5TB"));
}

TEST(a_short_call_heard_more_often_than_a_longer_one_there_stays_itself) {
    auto r = makeRules();
    for (int i = 0; i < 3; ++i) r.heard(7055500.0, 25.0, "A5TB ", i * 10'000);
    r.heard(7055500.0, 25.0, "AA5TB ", 40'000);
    CHECK(spotted(r, "A5TB"));
}

int main() { return runAll(); }
