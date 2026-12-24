// Deep CW commit rules (which decoded characters to append, and when) and the
// keying analysis they stand on.  Qt-free, no model.
//   cmake --build build --target test_deepcw_commit
//   build/test_deepcw_commit

#include "dsp/deepcw/CwToneTracker.h"
#include "dsp/deepcw/DeepCwCommit.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <random>
#include <string>
#include <vector>

using namespace lyra::dsp;

namespace {

int g_fail = 0;
#define CHECK(cond, ...)                                                   \
    do {                                                                   \
        if (!(cond)) {                                                     \
            std::printf("FAIL %s:%d: ", __FILE__, __LINE__);               \
            std::printf(__VA_ARGS__);                                      \
            std::printf("\n");                                             \
            ++g_fail;                                                      \
        }                                                                  \
    } while (0)

constexpr double kSr       = 3200.0;
constexpr double kWindowS  = 6.0;
constexpr double kGuardS   = 1.3;
constexpr double kSpikeLead = 0.10;     // the model marks a letter this long before its end
constexpr double kSpaceLead = 0.075;    // and a word space this long before it (measured)

const char* morseFor(char c) {
    switch (c) {
        case 'A': return ".-";
        case 'C': return "-.-.";
        case 'E': return ".";
        case 'H': return "....";
        case 'I': return "..";
        case 'K': return "-.-";
        case 'M': return "--";
        case 'N': return "-.";
        case 'Q': return "--.-";
        case 'R': return ".-.";
        case 'T': return "-";
        case 'U': return "..-";
        case 'W': return ".--";
        case '1': return ".----";
        case '5': return ".....";
    }
    return "";
}

struct Span { double from, to; };       // key-down, audio seconds

struct Sent {
    std::vector<Span>      down;
    std::vector<TimedChar> chars;       // the model's spike for each char (id = the character)
    std::vector<double>    ends;        // end of each letter's last element
};

// Standard 1/3/7 spacing.  A word gap also gets the model's space token.
Sent key(const std::string& text, double wpm, double startS = 1.0) {
    const double dit = 1.2 / wpm;
    Sent s;
    double t = startS;
    for (char c : text) {
        if (c == ' ') {
            s.chars.push_back({t - 3.0 * dit - kSpaceLead, ' '});   // t is 3 dits past the letter
            s.ends.push_back(t - 3.0 * dit);
            t += 4.0 * dit;
            continue;
        }
        for (const char* p = morseFor(c); *p; ++p) {
            const double len = (*p == '.' ? 1.0 : 3.0) * dit;
            s.down.push_back({t, t + len});
            t += len + dit;
        }
        s.ends.push_back(t - dit);
        s.chars.push_back({t - dit - kSpikeLead, c});
        t += 2.0 * dit;
    }
    return s;
}

// `b` after `a`, from another station or at another speed.
Sent then(Sent a, const Sent& b) {
    a.down.insert(a.down.end(), b.down.begin(), b.down.end());
    a.chars.insert(a.chars.end(), b.chars.begin(), b.chars.end());
    a.ends.insert(a.ends.end(), b.ends.begin(), b.ends.end());
    return a;
}

// The key-down runs a 6 s window ending at `audioEnd` holds, in samples.
std::vector<CwToneTracker::KeyDown> heard(const Sent& s, double audioEnd) {
    std::vector<CwToneTracker::KeyDown> out;
    const double w0 = audioEnd - kWindowS;
    for (const Span& d : s.down) {
        const double a = std::max(d.from, w0), b = std::min(d.to, audioEnd);
        if (b > a) out.push_back({int(std::lround((a - w0) * kSr)), int(std::lround((b - w0) * kSr))});
    }
    return out;
}

// What the model has decoded by `audioEnd`.
std::vector<TimedChar> decodedBy(const Sent& s, double audioEnd) {
    std::vector<TimedChar> out;
    for (const TimedChar& c : s.chars)
        if (c.t >= audioEnd - kWindowS && c.t <= audioEnd) out.push_back(c);
    return out;
}

double settle(const Sent& s, double audioEnd, int wpm) {
    return settledByGap(decodedBy(s, audioEnd), heard(s, audioEnd), audioEnd - kWindowS,
                        audioEnd, ditSeconds(wpm), audioEnd - kGuardS);
}

std::string ids(const std::vector<TimedChar>& v) {
    std::string out;
    for (const TimedChar& c : v) out += static_cast<char>(c.id);
    return out;
}

// --- lining a window up with the text ---------------------------------------

void testAlignment() {
    // Nothing shown yet: everything settled is new, the rest waits.
    const std::vector<TimedChar> w1{{1.0, 'C'}, {1.6, 'Q'}, {2.4, 'D'}};
    auto fresh = newChars({}, w1, 2.0, 0.0);
    CHECK(ids(fresh) == "CQ", "first window: \"%s\"", ids(fresh).c_str());

    // The same letters a little later or earlier are not new, on either side
    // of the settle line; the one after them is.
    for (double shift : {-0.06, 0.06}) {
        std::vector<TimedChar> w2 = w1;
        for (TimedChar& c : w2) c.t += shift;
        const auto next = newChars(fresh, w2, 2.5, 1.6);
        CHECK(ids(next) == "D", "shift %+.2f: \"%s\"", shift, ids(next).c_str());
        const auto none = newChars(fresh, w2, 1.6 + shift, 1.6);
        CHECK(none.empty(), "shift %+.2f repeats \"%s\"", shift, ids(none).c_str());
    }

    // A letter just short of the line that moves back before it is not lost.
    auto e = newChars({}, {{1.0, 'A'}, {2.02, 'E'}}, 2.0, 0.0);
    CHECK(ids(e) == "A", "\"%s\"", ids(e).c_str());
    e = newChars(e, {{1.0, 'A'}, {1.98, 'E'}}, 2.4, 1.0);
    CHECK(ids(e) == "E", "\"%s\"", ids(e).c_str());

    // The model changing its mind about a shown letter adds nothing.
    e = newChars({{1.0, 'A'}, {1.5, 'B'}}, {{1.0, 'A'}, {1.52, 'C'}, {2.0, 'K'}}, 2.2, 1.5);
    CHECK(ids(e) == "K", "revised letter: \"%s\"", ids(e).c_str());

    // Two E's 0.24 s apart (20 WPM) are two letters.
    e = newChars({{1.0, 'E'}}, {{1.02, 'E'}, {1.26, 'E'}}, 1.5, 1.0);
    CHECK(ids(e) == "E" && e[0].t > 1.2, "EE: \"%s\"", ids(e).c_str());

    std::vector<TimedChar> old{{1.0, 'A'}, {1.9, 'B'}, {3.0, 'C'}};
    forgetBefore(old, 2.0);
    CHECK(ids(old) == "BC", "forgetBefore keeps \"%s\"", ids(old).c_str());
}

void testTimedChars() {
    CtcFrames fr;
    fr.ids    = {3, 0, 99, 5};          // 0 = blank, 99 = not in the table
    fr.frames = {0, 10, 20, 200};
    fr.T      = 400;
    const auto c = timedChars(fr, 10.0, 6.0, 42);
    CHECK(c.size() == 2 && c[0].id == 3 && c[1].id == 5, "%zu chars", c.size());
    CHECK(c.size() == 2 && c[0].t == 10.0 && c[1].t == 13.0, "times");
}

// --- the letter gap ----------------------------------------------------------

void testLetterCommitsOnceItsGapIsSeen() {
    // 12 WPM: dit 0.1 s, so 2.5 dits is 0.25 s and the letter is 0.35 s old then.
    const Sent s = key("K", 12.0);
    const double end = s.ends[0];
    CHECK(settle(s, end + 0.24, 12) < s.chars[0].t, "K committed before its gap was seen");
    CHECK(settle(s, end + 0.26, 12) >= s.chars[0].t, "K not committed with its gap open at the live edge");

    // The same once the next letter has started and closed the gap.
    const Sent two = key("KE", 12.0);
    CHECK(settle(two, two.ends[0] + 0.35, 12) >= two.chars[0].t, "K not committed after its gap closed");
    CHECK(settle(two, two.ends[0] + 0.35, 12) < two.chars[1].t, "E committed while keyed");
}

void testNoCommitInsideALetter() {
    // Part-way through Q the model may read M, or T: the key-up after it is
    // the 1-dit gap inside the letter, at any speed.
    for (int wpm : {8, 13, 20, 30, 45}) {
        const double dit = ditSeconds(wpm);
        Sent q = key("Q", wpm);
        const double endM = q.down[1].to;
        q.chars = {{endM - kSpikeLead, 'M'}};
        for (double e = endM + 0.001; e < q.ends[0]; e += 0.1 * dit)
            CHECK(settle(q, e, wpm) < q.chars[0].t || e - q.chars[0].t >= kGuardS,
                  "%d WPM: part of a Q committed %.2f s after its second dah", wpm, e - endM);
    }
}

void testSpeeds() {
    struct { int wpm; double after; } cases[] = {
        {8, 0.375 + 0.01},      // 2.5 dits
        {20, 0.20 + 0.01},      // 0.3 s old: 0.2 s after the letter's end
        {45, 0.20 + 0.01},
    };
    for (const auto& c : cases) {
        const Sent s = key("W", c.wpm);
        CHECK(settle(s, s.ends[0] + c.after, c.wpm) >= s.chars[0].t, "%d WPM: too late", c.wpm);
        CHECK(settle(s, s.ends[0] + c.after - 0.02, c.wpm) < s.chars[0].t, "%d WPM: too early", c.wpm);
    }
    CHECK(std::fabs(ditSeconds(12) - 0.1) < 1e-12, "dit at 12 WPM");
}

void testUnknownSpeedLeavesItToTheGuard() {
    // Before the first speed estimate nothing says how long a letter gap is:
    // at 8 WPM the gap inside a Q is 2.5 dits of 20 WPM.
    for (int wpm : {8, 20, 40}) {
        const Sent s = key("QK", wpm);
        for (double e = s.ends[0]; e < s.ends[1] + 2.0; e += 0.05)
            CHECK(settle(s, e, 0) == e - kGuardS, "%d WPM: settled by its gap at %.2f s", wpm, e);
    }
}

void testSpeedMisreadFromNoise() {
    // A slow station starts: the first estimates, still partly from noise, say
    // 23 WPM, and noise just before the letter left a run as short as a dit.
    // Dahs of 9 dits show that it isn't the speed.
    Sent q = key("Q", 8, 2.0);
    const double endM = q.down[1].to;
    q.chars = {{endM - kSpikeLead, 'M'}};
    q.down.insert(q.down.begin(), Span{1.90, 1.95});
    for (double e = endM + 0.01; e < endM + 1.1; e += 0.02)
        CHECK(settle(q, e, 23) < q.chars[0].t, "part of a Q settled %.2f s after its second dah", e - endM);
}

// The model's reading of a letter broken off after its first `n` elements.
char partOf(char c, size_t n) {
    const std::string code = std::string(morseFor(c)).substr(0, n);
    for (char p : std::string("TEAIMNKRWUH5Q1C"))
        if (code == morseFor(p)) return p;
    return 'T';
}

void testSlowerStationAnswers() {
    // The speed estimate still says `from` when a station at `to` WPM answers:
    // the gaps inside its letters are up to 3 of the old dits.  A letter read
    // before all of it was sent must not settle, however the pause falls.
    const struct { int from, to; } speeds[] = {{28, 18}, {25, 15}, {30, 20}, {28, 13}, {38, 13}, {36, 20}, {24, 8}};
    for (const auto& v : speeds)
        for (double pause : {0.35, 0.8, 1.4, 3.0})
            for (char c : std::string("KQRWU15NCAH")) {
                const Sent first = key("TU TU", v.from);
                const double dit = ditSeconds(v.to);
                Sent s = then(first, key(std::string(1, c), v.to, first.ends.back() + pause));
                const size_t n = s.down.size() - first.down.size();
                for (size_t k = 1; k < n; ++k) {                 // read before element k + 1 was heard
                    const double end = s.down[first.down.size() + k - 1].to;
                    s.chars.back() = {end - kSpikeLead, partOf(c, k)};
                    for (double e = end + 0.001; e < s.ends.back(); e += 0.1 * dit)
                        CHECK(settle(s, e, v.from) < end - kSpikeLead || e - s.chars.back().t >= kGuardS,
                              "%d -> %d WPM, %.2f s apart: %zu of %zu elements of %c settled", v.from, v.to,
                              pause, k, n, c);
                }
            }
    // Once the estimate has followed, letters settle by their gaps again.
    const Sent s = then(key("TU TU", 28), key("K1A", 13, 4.0));
    const size_t k1 = s.ends.size() - 2;
    CHECK(settle(s, s.ends[k1] + 0.25, 13) >= s.chars[k1].t, "1 not settled at the new speed");
}

void testALaterGapDoesNotVouchForAnotherSpeed() {
    // 28 -> 13 WPM: the model has read the K as T, E and T, and the letter gap
    // after it has been heard.  At the old speed that gap would settle all three.
    const Sent first = key("TU TU", 28);
    Sent s = then(first, key("K1", 13, first.ends.back() + 1.0));
    const size_t d = first.down.size(), c = first.chars.size();
    s.chars.erase(s.chars.begin() + long(c));
    for (size_t k = 0; k < 3; ++k)
        s.chars.insert(s.chars.begin() + long(c + k), {s.down[d + k].to - kSpikeLead, k == 1 ? 'E' : 'T'});
    const double e = s.down[d + 2].to + 3.0 * ditSeconds(13);
    CHECK(settle(s, e, 28) < s.chars[c].t, "settled to %.2f, T is at %.2f", settle(s, e, 28), s.chars[c].t);
}

void testNoiseDoesNotVouchForTheSpeed() {
    // A slower station sends a letter of dits only, so no dah shows that the
    // estimate is wrong, and noise leaves a run as short as a dit of the old
    // speed.  Standing alone, before or after the letter, it proves nothing.
    const struct { int from, to; } speeds[] = {{38, 13}, {30, 15}, {28, 13}};
    for (const auto& v : speeds)
        for (char c : std::string("IH5"))
            for (double blip : {0.016, 0.03, 0.045})
                for (double away : {-0.3, -0.1, 0.1, 0.3}) {
                    const Sent first = key("TU TU", v.from);
                    const Sent slow = key(std::string(1, c), v.to, first.ends.back() + 1.0);
                    Sent s = then(first, slow);
                    const double at = away < 0.0 ? slow.down[0].from + away - blip : slow.ends[0] + away;
                    s.down.insert(away < 0.0 ? s.down.begin() + long(first.down.size()) : s.down.end(),
                                  Span{at, at + blip});
                    for (size_t k = 1; k < slow.down.size(); ++k) {         // read before the rest was heard
                        const double t = slow.down[k - 1].to - kSpikeLead;
                        s.chars.back() = {t, partOf(c, k)};
                        for (double e = t + 0.3; e < t + kGuardS; e += 0.01)
                            CHECK(settle(s, e, v.from) < t,
                                  "%d -> %d WPM, %.0f ms of noise %+.1f s from %c: %zu elements settled after %.2f s",
                                  v.from, v.to, 1000.0 * blip, away, c, k, e - t);
                    }
                }
}

void testLetterOfOneDit() {
    // An E on its own is as isolated as noise, but it was decoded: its own
    // keying is at the speed, and its gap settles it.
    const Sent s = key("TU E", 20);
    CHECK(settle(s, s.ends.back() + 0.21, 20) >= s.chars.back().t, "a lone E waits for the guard");
}

void testFasterStationAnswers() {
    // The other way round no gap inside a letter is long enough to mislead: a
    // letter read before all of it was sent waits, the whole one settles by
    // its gap (2.5 dits of the old speed, and 0.3 s old).
    const struct { int from, to; } speeds[] = {{13, 28}, {13, 18}, {10, 20}, {8, 24}, {20, 30}};
    for (const auto& v : speeds)
        for (char c : std::string("KQC15")) {
            const Sent first = key("TU TU", v.from);
            Sent s = then(first, key(std::string(1, c), v.to, first.ends.back() + 0.8));
            const TimedChar whole = s.chars.back();
            const double gapHeard = s.ends.back() + std::max(2.5 * ditSeconds(v.from), 0.3 - kSpikeLead) + 0.01;
            CHECK(settle(s, gapHeard, v.from) >= whole.t, "%d -> %d WPM: %c not settled by its gap", v.from, v.to, c);
            const size_t n = s.down.size() - first.down.size();
            for (size_t k = 1; k < n; ++k) {
                const double t = s.down[first.down.size() + k - 1].to - kSpikeLead;
                s.chars.back() = {t, partOf(c, k)};
                for (double e = t + 0.01; e < s.ends.back(); e += 0.01)
                    CHECK(settle(s, e, v.from) < t, "%d -> %d WPM: %zu of %zu elements of %c settled",
                          v.from, v.to, k, n, c);
            }
        }
}

void testLetterWithoutItsOwnKeying() {
    // A strong station has stopped and a weak one answers: the on/off level
    // still sits above the weak keying, so its letters are decoded but none of
    // their elements is seen.  An empty envelope is not a letter gap.
    const Sent strong = key("TU TU", 25);
    const Sent weak = key("K1A", 25, strong.ends.back() + 1.0);
    Sent s = strong;
    s.chars.insert(s.chars.end(), weak.chars.begin(), weak.chars.end());       // decoded, not heard
    const double k = weak.chars[0].t;
    for (double e = k + 0.3; e < k + kGuardS; e += 0.05)
        CHECK(settle(s, e, 25) < k, "settled %.2f s after its time without its keying", e - k);
    CHECK(settledByGap({{4.0, 'K'}}, {}, 0.0, 5.0, 0.05, 3.7) == 3.7, "no keying at all");

    // Nor is a later letter's keying the letter's own: the strong one is back.
    s = strong;
    s.chars.push_back(weak.chars[0]);
    s = then(s, key("EE", 25, weak.ends[0] + 0.3));
    for (double e = k + 0.3; e < k + kGuardS; e += 0.05)
        CHECK(settle(s, e, 25) < k, "settled %.2f s after its time by a later letter's keying", e - k);
}

void testOrderAndStopping() {
    // Moving the live edge through a text, the settled letters are always the
    // first few, each 0.3 s old or more, and none is taken back.
    for (int wpm : {10, 20, 35}) {
        const Sent s = key("CQ W1AW EE K", wpm);
        size_t before = 0;
        for (double e = 1.0; e < s.ends.back() + 2.0; e += 0.013) {
            const double to = settle(s, e, wpm);
            size_t settled = 0;
            for (const TimedChar& c : s.chars) {
                if (c.t > to || c.id == ' ') continue;
                ++settled;
                CHECK(e >= c.t + 0.3 - 1e-9, "%d WPM: %c too young at %.2f s", wpm, c.id, e);
            }
            CHECK(settled >= before, "%d WPM: a letter went back at %.2f s", wpm, e);
            before = settled;
        }
        CHECK(before == 9, "%d WPM: %zu of 9 letters settled", wpm, before);
    }
    // The first letter without its gap stops the walk.
    const Sent s = key("KEE", 20.0);
    const double to = settle(s, s.ends[1] + 0.12, 20);      // second letter's gap still too short
    CHECK(to >= s.chars[0].t && to < s.chars[1].t, "settled to %.2f", to);
}

void testGuardIsTheFallback() {
    // Key held down: no gap ever comes, so only the guard settles the letter.
    Sent s = key("T", 20.0);
    s.down[0].to = 60.0;
    for (double e : {1.5, 2.0, 2.3})
        CHECK(settle(s, e, 20) == e - kGuardS, "at %.1f s", e);
    // Nothing decoded: the guard's own line.
    CHECK(settledByGap({}, {}, 0.0, 6.0, 0.06, 4.7) == 4.7, "empty window");
}

// Stream a text through both rules as the decoder does (a decode every 0.4 s,
// each with the letters moved a little) and record when each letter comes out.
void testStreamedOnce() {
    const std::string text = "CQ CQ W1AW W1AW K EE QTC";
    for (int speed : {10, 22, 40, 0}) {                    // 0: no speed estimate
        const double wpm = speed ? speed : 22.0;
        const Sent s = key(text, wpm);
        for (double phase : {0.0, 0.07, 0.19, 0.31}) {
            std::mt19937 rng(7);
            std::uniform_real_distribution<double> jitter(-0.05, 0.05);
            std::vector<TimedChar> committed;
            std::string out;
            std::vector<double> shown;
            double committedT = 0.0;
            for (double e = 1.0 + phase; e < s.ends.back() + 3.0; e += 0.4) {
                auto dec = decodedBy(s, e);
                for (size_t i = 0; i < dec.size(); ++i) {
                    if (dec[i].id == ' ') continue;
                    const double move = jitter(rng);
                    // Measured: a letter never moves past the space after it.
                    dec[i].t += i + 1 < dec.size() && dec[i + 1].id == ' ' ? -std::fabs(move) : move;
                }
                forgetBefore(committed, e - kWindowS);
                const double to = settledByGap(dec, heard(s, e), e - kWindowS, e,
                                               ditSeconds(speed), e - kGuardS);
                for (const TimedChar& c : newChars(committed, dec, to, committedT)) {
                    committed.push_back(c);
                    committedT = std::max(committedT, c.t);
                    out += static_cast<char>(c.id);
                    if (c.id != ' ') shown.push_back(e);
                }
            }
            CHECK(out == text, "%d WPM: \"%s\"", speed, out.c_str());
            std::vector<double> lag;
            for (size_t i = 0, n = 0; i < text.size() && n < shown.size(); ++i)
                if (text[i] != ' ') lag.push_back(shown[n++] - s.ends[i]);
            std::sort(lag.begin(), lag.end());
            CHECK(!lag.empty() && lag.front() > 0.0, "%d WPM: a letter before its end", speed);
            // Without a speed only the guard settles them: up to one decode later.
            CHECK(!lag.empty() && lag.back() < (speed ? kGuardS : kGuardS + 0.4), "%d WPM: slowest letter %.2f s",
                  speed, lag.empty() ? -1.0 : lag.back());
        }
    }
}

// The model often reads a letter wrong until it has heard all of it, and a
// little beyond.  Stream such a hand-over, a decode every 0.4 s: only what the
// model settled on may come out.
void testRevisedLetter() {
    for (double wpm : {13.0, 16.0, 18.0}) {
        const Sent first = key("TU TU", 28), second = key("K1A", wpm, first.ends.back() + 0.8);
        const Sent s = then(first, second);
        const size_t d = first.down.size();
        const double sure = second.ends[0] + 3.0 * ditSeconds(int(wpm)) + 0.1;   // K read as K from here
        for (double phase = 0.0; phase < 0.4; phase += 0.05) {
            std::vector<TimedChar> committed;
            std::string out;
            double committedT = 0.0;
            for (double e = 1.0 + phase; e < s.ends.back() + 3.0; e += 0.4) {
                auto dec = decodedBy(s, e);
                if (e < sure) {                                  // the K so far, as T E T
                    std::erase_if(dec, [&](const TimedChar& c) { return c.t == second.chars[0].t; });
                    for (size_t k = 0; k < 3; ++k)
                        if (const double t = s.down[d + k].to - kSpikeLead; t <= e)
                            dec.push_back({t, k == 1 ? 'E' : 'T'});
                }
                const double to = settledByGap(dec, heard(s, e), e - kWindowS, e, ditSeconds(28), e - kGuardS);
                for (const TimedChar& c : newChars(committed, dec, to, committedT)) {
                    committed.push_back(c);
                    committedT = std::max(committedT, c.t);
                    out += static_cast<char>(c.id);
                }
            }
            CHECK(out == "TU TUK1A", "28 -> %.0f WPM: \"%s\"", wpm, out.c_str());
        }
    }
}

// --- the keying analysis -----------------------------------------------------

std::vector<float> audioOf(const Sent& s, double lengthS, double noise) {
    std::vector<float> a(static_cast<size_t>(lengthS * kSr));
    std::mt19937 rng(3);
    std::normal_distribution<double> g(0.0, noise);
    for (size_t i = 0; i < a.size(); ++i) {
        const double t = double(i) / kSr;
        double env = 0.0;
        for (const Span& d : s.down)
            if (t >= d.from && t < d.to) env = std::min({1.0, (t - d.from) / 0.005, (d.to - t) / 0.005});
        a[i] = static_cast<float>(0.4 * env * std::sin(2.0 * 3.14159265358979 * 600.0 * t) + g(rng));
    }
    return a;
}

void testAnalyse() {
    const CwToneTracker tr;
    const Sent s = key("CQ W1A", 20.0, 0.5);
    const int n = static_cast<int>(6.0 * kSr);
    const auto a = audioOf(s, 6.0, 0.02);
    const auto k = tr.analyse(a.data(), n, 600.0f);

    // One run per element, each where it was sent (the filter delays ~5 ms).
    size_t sent = 0;
    for (const Span& d : s.down) sent += d.to < 6.0;
    CHECK(k.keyDown.size() == sent, "%zu runs, %zu elements sent", k.keyDown.size(), sent);
    for (size_t i = 0; i < std::min(sent, k.keyDown.size()); ++i) {
        CHECK(std::fabs(k.keyDown[i].start / kSr - s.down[i].from) < 0.015, "start of element %zu", i);
        CHECK(std::fabs(k.keyDown[i].end / kSr - s.down[i].to) < 0.015, "end of element %zu", i);
    }
    // The speed as sent; keyed CW is far above the decoder's gate (9).
    CHECK(std::fabs(k.wpm - 20.0f) < 1.5f, "wpm %.1f", k.wpm);
    CHECK(k.ratio > 12.0f, "keyed CW: ratio %.1f", k.ratio);
    for (double wpm : {10.0, 14.0, 28.0, 36.0}) {
        const auto b = audioOf(key("CQ W1AW C1A CQ W1A", wpm, 0.5), 6.0, 0.02);
        const float got = tr.analyse(b.data(), n, 600.0f).wpm;
        CHECK(std::fabs(got - wpm) < 0.08 * wpm, "%.0f WPM reads %.1f", wpm, got);
    }
    // Noise and a steady carrier stay below the gate.
    const auto noise = audioOf(Sent{}, 6.0, 0.1);
    CHECK(tr.analyse(noise.data(), n, 600.0f).ratio < 9.0f, "noise");
    Sent carrier;
    carrier.down.push_back({0.0, 6.0});
    const auto steady = audioOf(carrier, 6.0, 0.02);
    CHECK(tr.analyse(steady.data(), n, 600.0f).ratio < 2.0f, "carrier");

    // A key still down at the live edge is a run up to the edge, however short.
    const int cut = static_cast<int>((s.down[4].from + 0.02) * kSr);
    std::vector<float> w(static_cast<size_t>(n - cut), 0.0f);
    w.insert(w.end(), a.begin(), a.begin() + cut);
    const auto open = tr.analyse(w.data(), n, 600.0f);
    CHECK(!open.keyDown.empty() && open.keyDown.back().end == n, "open run");

    // Too little audio: nothing to say.
    const auto none = tr.analyse(a.data(), 1000, 600.0f);
    CHECK(none.ratio == 0.0f && none.wpm == 0.0f && none.keyDown.empty(), "short window");
}

}  // namespace

int main() {
    testAlignment();
    testTimedChars();
    testLetterCommitsOnceItsGapIsSeen();
    testNoCommitInsideALetter();
    testSpeeds();
    testUnknownSpeedLeavesItToTheGuard();
    testSpeedMisreadFromNoise();
    testSlowerStationAnswers();
    testALaterGapDoesNotVouchForAnotherSpeed();
    testNoiseDoesNotVouchForTheSpeed();
    testLetterOfOneDit();
    testFasterStationAnswers();
    testLetterWithoutItsOwnKeying();
    testOrderAndStopping();
    testGuardIsTheFallback();
    testStreamedOnce();
    testRevisedLetter();
    testAnalyse();
    if (g_fail == 0) std::printf("PASS\n");
    return g_fail == 0 ? 0 : 1;
}
