// CW Skim — a channel's text from overlapping windows.  Seam: SkimCopy's public
// interface.  No model: the windows' decoded characters are made up here.
#include "dsp/skim/SkimCopy.h"
#include "check.h"
#include <cstdio>
#include <functional>
#include <string>
#include <vector>

using lyra::dsp::TimedChar;
using lyra::dsp::skim::SkimCopy;

constexpr double kGuard = 0.5;

// Token id = the character itself; 0 is the blank.
static const std::vector<std::string>& tokens() {
    static const std::vector<std::string> t = [] {
        std::vector<std::string> v(128);
        for (int c = 1; c < 128; ++c) v[size_t(c)] = std::string(1, char(c));
        return v;
    }();
    return t;
}

// `text` with a letter every 0.35 s from startS; a space adds 0.25 s and has
// its token 0.1 s after the letter before it.
static std::vector<TimedChar> sent(const std::string& text, double startS) {
    std::vector<TimedChar> out;
    double t = startS;
    for (char c : text) {
        if (c == ' ') { out.push_back({t - 0.25, ' '}); t += 0.25; }
        else { out.push_back({t, c}); t += 0.35; }
    }
    return out;
}

// What a window ending at endS decodes, every character moved by `shift`.
static std::vector<TimedChar> window(const std::vector<TimedChar>& all, double endS, double shift = 0) {
    std::vector<TimedChar> out;
    for (TimedChar c : all) {
        c.t += shift;
        if (c.t > endS - SkimCopy::kWindowS && c.t <= endS) out.push_back(c);
    }
    return out;
}

enum class Win { Decoded, Gated, Skipped };   // Skipped: over budget, or replaced by a newer one

// A window every 2 s from 2 s to lastS; `what` says what became of each, and
// the characters move a little from one to the next.
static std::string stream(const std::vector<TimedChar>& all, double lastS,
                          const std::function<Win(double)>& what = [](double) { return Win::Decoded; },
                          double phase = 0) {
    SkimCopy c;
    std::string text;
    int k = 0;
    for (double e = 2 + phase; e <= lastS; e += 2, ++k) {
        const Win w = what(e);
        if (w == Win::Decoded) text += c.decoded(e, window(all, e, k % 2 ? 0.04 : -0.04), kGuard, tokens());
        if (w == Win::Gated) text += c.passed(e, tokens());
    }
    return text;
}

static bool is(const std::string& got, const std::string& want) {
    if (got != want) std::printf("    got  \"%s\"\n    want \"%s\"\n", got.c_str(), want.c_str());
    return got == want;
}

TEST(every_character_comes_out_once_wherever_the_windows_fall) {
    const std::string text = "CQ TEST K0EU K0EU TU EE N6XG 5NN 4 TU";
    for (double phase = 0; phase < 2; phase += 0.05)
        CHECK(is(stream(sent(text, 1), 24, [](double) { return Win::Decoded; }, phase), text));
}

TEST(a_character_waits_until_it_is_older_than_the_guard) {
    SkimCopy c;
    CHECK(c.decoded(4, {{3.0, 'K'}, {3.6, 'U'}}, kGuard, tokens()) == "K");
    CHECK(c.lastDecodedS() == 4);
    CHECK(c.decoded(6, {{3.0, 'K'}, {3.6, 'U'}}, kGuard, tokens()) == "U");
}

TEST(a_space_that_moves_is_not_two_spaces) {
    SkimCopy c;
    std::string t = c.decoded(6, {{4.0, 'T'}, {4.3, 'U'}, {4.5, ' '}}, kGuard, tokens());
    // The space token drifts across the pause until the next word comes.
    t += c.decoded(8, {{4.0, 'T'}, {4.3, 'U'}, {5.9, ' '}}, kGuard, tokens());
    t += c.decoded(10, {{4.3, 'U'}, {7.2, ' '}, {7.6, 'K'}}, kGuard, tokens());
    CHECK(is(t, "TU K"));
}

TEST(no_space_at_the_start) {
    SkimCopy c;
    CHECK(c.decoded(4, {{1.0, ' '}}, kGuard, tokens()).empty());
    CHECK(is(c.decoded(6, {{1.0, ' '}, {3.0, ' '}, {4.0, 'K'}}, kGuard, tokens()), "K"));
}

TEST(a_word_gap_first_seen_late_is_kept) {
    // The space sits on the settle line: too young in one window, and read a
    // little earlier in the next.
    SkimCopy c;
    std::string t = c.decoded(4, {{3.0, 'T'}, {3.35, 'U'}, {3.55, ' '}}, kGuard, tokens());
    t += c.decoded(6, {{3.0, 'T'}, {3.35, 'U'}, {3.45, ' '}, {4.0, 'K'}}, kGuard, tokens());
    CHECK(is(t, "TU K"));
}

TEST(a_fade_that_closes_the_gate_loses_and_repeats_nothing) {
    const std::string text = "CQ TEST K0EU K0EU TU N6XG 5NN";
    for (double phase = 0; phase < 2; phase += 0.1)
        for (double from : {4.0, 6.0, 8.0})
            CHECK(is(stream(sent(text, 1), 22, [&](double e) { return e > from && e < from + 2.1 ? Win::Gated : Win::Decoded; }, phase), text));
}

TEST(windows_that_were_never_decoded_lose_nothing_the_others_held) {
    // Every other window, 4 s apart: the next one still holds all of it.
    const std::string text = "CQ TEST K0EU K0EU TU N6XG 5NN";
    for (double phase = 0; phase < 2; phase += 0.1)
        CHECK(is(stream(sent(text, 1), 26, [](double e) { return int(e / 2) % 2 ? Win::Decoded : Win::Skipped; }, phase), text));
    // Two missing: the K, too young in the first window, is gone from the
    // next, which starts where the first ended.
    SkimCopy c;
    std::string t = c.decoded(4, {{3.0, 'T'}, {3.35, 'U'}, {3.7, 'K'}}, kGuard, tokens());
    t += c.decoded(10, {{4.05, 'N'}, {4.4, 'O'}, {9.7, 'E'}}, kGuard, tokens());
    CHECK(is(t, "TUKNO"));
}

TEST(audio_no_window_saw_is_missing_but_the_rest_stays_in_order) {
    const auto all = sent("CQ TEST K0EU K0EU TU N6XG 5NN", 1);
    const std::string t = stream(all, 26, [](double e) { return e > 5 && e < 13 ? Win::Skipped : Win::Decoded; });
    // The window at 4 s holds up to "K0" and the next one, at 14 s, starts at 8 s.
    CHECK(is(t, "CQ TEST K0 6XG 5NN"));
}

TEST(the_last_letters_come_out_when_the_gate_closes_on_them) {
    // K is 0.3 s old in the last window decoded; every window after is gated.
    SkimCopy c;
    std::string t = c.decoded(4, {{3.0, 'T'}, {3.35, 'U'}, {3.7, 'K'}}, kGuard, tokens());
    CHECK(is(t, "TU"));
    // A gated window that still holds the K leaves it: if the gate opens
    // again the K may read as a longer letter.
    t += c.passed(6, tokens());
    CHECK(is(t, "TU"));
    for (double e = 8; e < 20; e += 2) t += c.passed(e, tokens());
    CHECK(is(t, "TUK"));
}

TEST(a_letter_cut_off_by_the_end_of_a_window_is_read_again) {
    // The window ended inside a Q, and the gate was shut for the next one.
    SkimCopy c;
    std::string t = c.decoded(4, {{3.0, 'C'}, {3.8, 'M'}}, kGuard, tokens());
    t += c.passed(6, tokens());
    t += c.decoded(8, {{3.0, 'C'}, {4.05, 'Q'}, {7.0, 'K'}}, kGuard, tokens());
    CHECK(is(t, "CQK"));
}

TEST(nothing_repeats_in_the_silence_after_a_transmission) {
    // The last decoded window reads the last letter 10 ms later than when it
    // was committed, and the audio moves on past it.
    SkimCopy c;
    std::string t = c.decoded(4, {{3.0, 'T'}, {3.4, 'K'}}, kGuard, tokens());
    t += c.decoded(6, {{3.0, 'T'}, {3.41, 'K'}}, kGuard, tokens());
    for (double e = 8; e < 30; e += 2) t += c.passed(e, tokens());
    CHECK(is(t, "TK"));
}

TEST(a_stray_letter_behind_the_settled_text_is_not_added) {
    // Noise after a transmission: each window reads something else in it.
    SkimCopy c;
    std::string t = c.decoded(6, {{2.0, 'T'}, {2.4, 'U'}}, kGuard, tokens());
    t += c.decoded(8, {{2.0, 'T'}, {2.4, 'U'}, {3.6, 'E'}}, kGuard, tokens());      // settled long ago
    t += c.decoded(10, {{4.4, 'T'}}, kGuard, tokens());
    CHECK(is(t, "TU"));
    // One that only just missed the last window's settle line is a real letter
    // the shorter context got wrong.
    t += c.decoded(12, {{9.2, 'K'}}, kGuard, tokens());
    CHECK(is(t, "TU K"));
}

TEST(transmissions_far_apart_are_separate_words) {
    auto all = sent("DE K0EU", 1);
    for (const TimedChar& c : sent("CQ N6XG", 14)) all.push_back(c);
    for (double phase = 0; phase < 2; phase += 0.1) {
        CHECK(is(stream(all, 28, [](double e) { return e < 10 || e > 14 ? Win::Decoded : Win::Gated; }, phase), "DE K0EU CQ N6XG"));
        CHECK(is(stream(all, 28, [](double e) { return e < 6 || e > 16 ? Win::Decoded : Win::Skipped; }, phase), "DE K0EU CQ N6XG"));
    }
}

int main() { return runAll(); }
