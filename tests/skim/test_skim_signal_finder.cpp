// CW Skim — signal finder (ticket 01).  Seam: SkimSignalFinder's public interface.
#include "dsp/skim/SkimSignalFinder.h"
#include "check.h"
#include "synth.h"
#include <cmath>

using lyra::dsp::skim::SkimSignalFinder;
using lyra::dsp::skim::SkimSignal;
using skimtest::Tone;

constexpr double kRate = 96000, kCentre = 7030000;

static std::vector<SkimSignal> find(const std::vector<Tone>& tones, double lo, double hi) {
    SkimSignalFinder f(kRate);
    f.setSpan(kCentre, lo, hi);
    auto iq = skimtest::makeIq(kRate, 4.0, tones);
    f.feed(iq.data(), int(iq.size()));
    return f.signals();
}
static bool foundNear(const std::vector<SkimSignal>& s, double hz, double tol = 10) {
    for (const auto& x : s) if (std::fabs(x.freqHz - hz) <= tol) return true;
    return false;
}

TEST(keyed_tones_in_noise_are_found) {
    auto s = find({{-12000, 0.05, true}, {3000, 0.05, true}, {20000, 0.05, true}}, 7000000, 7125000);
    CHECK(s.size() == 3);
    CHECK(foundNear(s, kCentre - 12000));
    CHECK(foundNear(s, kCentre + 3000));
    CHECK(foundNear(s, kCentre + 20000));
}

TEST(a_steady_carrier_is_not_a_signal) {
    auto s = find({{5000, 0.05, false}, {8000, 0.05, true}}, 7000000, 7125000);
    CHECK(!foundNear(s, kCentre + 5000, 100));
    CHECK(foundNear(s, kCentre + 8000));
}

TEST(a_keyed_tone_outside_the_skim_span_is_not_reported) {
    auto s = find({{-20000, 0.05, true}, {10000, 0.05, true}}, 7020000, 7125000);
    CHECK(!foundNear(s, kCentre - 20000, 100));    // 7.010 is below the span
    CHECK(foundNear(s, kCentre + 10000));
}

TEST(tones_50_hz_apart_are_one_signal_and_150_hz_apart_are_two) {
    auto close = find({{1000, 0.05, true}, {1050, 0.03, true}}, 7000000, 7125000);
    CHECK(close.size() == 1);
    auto apart = find({{1000, 0.05, true}, {1150, 0.03, true, 18}}, 7000000, 7125000);
    CHECK(apart.size() == 2);
}

TEST(an_empty_span_finds_nothing) {
    auto s = find({{1000, 0.05, true}}, 7031000, 7031000 - 1);
    CHECK(s.empty());
}

// 80 m on 2026-12-05 was full of strong carriers that wobble or drift a few
// tens of Hz.  Each bin they cross rises and falls, which the per-bin keying
// test took for keying; the decoder then copied junk off them.  (A carrier
// sweeping faster than this, like the one seen on 40 m, is left to the
// engine's rule that a row which copies nothing goes.)
static void addWobblingCarrier(std::vector<std::complex<float>>& x, double offsetHz, double devHz,
                               double rateHz, double driftHzPerS, double amp) {
    double ph = 0;
    for (size_t i = 0; i < x.size(); ++i) {
        const double t = double(i) / kRate;
        const double f = offsetHz + devHz * std::sin(2 * M_PI * rateHz * t) + driftHzPerS * t;
        ph += 2 * M_PI * f / kRate;
        x[i] += std::polar(float(amp), float(ph));
    }
}

TEST(a_wobbling_or_drifting_carrier_is_not_a_signal) {
    struct Case { double dev, rate, drift; };
    for (const Case c : {Case{15, 1.0, 0}, Case{30, 0.5, 0}, Case{8, 3.0, 0}, Case{0, 0, 10}, Case{0, 0, 15}}) {
        SkimSignalFinder f(kRate);
        f.setSpan(kCentre, 7000000, 7125000);
        auto iq = skimtest::makeIq(kRate, 4.0, {{8000, 0.05, true}});
        addWobblingCarrier(iq, 5000, c.dev, c.rate, c.drift, 0.05);
        f.feed(iq.data(), int(iq.size()));
        const auto s = f.signals();
        const bool carrier = foundNear(s, kCentre + 5000, 150);
        if (carrier) std::printf("    carrier found: dev %.0f Hz at %.1f Hz, drift %.0f Hz/s\n", c.dev, c.rate, c.drift);
        CHECK(!carrier);
        CHECK(foundNear(s, kCentre + 8000));
    }
}

int main() { return runAll(); }
