// CW Skim — the Live tab's waterfall.  Seam: SkimWaterfall's public interface
// (IQ in, columns of dB over the noise out).  No model, no Qt.
#include "dsp/skim/SkimWaterfall.h"
#include "check.h"
#include "synth.h"
#include <cmath>

using lyra::dsp::skim::SkimColumn;
using lyra::dsp::skim::SkimWaterfall;
using Iq = std::vector<std::complex<float>>;

constexpr double kRate = 96000;
constexpr double kNoise = 0.002;

static std::vector<SkimColumn> run(const Iq& x, double perSecond, size_t block = 1024, double rate = kRate) {
    SkimWaterfall w(rate);
    w.setSpan(0, -5000, 5000);
    w.setColumnsPerSecond(perSecond);
    std::vector<SkimColumn> out;
    for (size_t i = 0; i < x.size(); i += block)
        w.feed(x.data() + i, int(std::min(block, x.size() - i)), [&](SkimColumn&& c) { out.push_back(std::move(c)); });
    return out;
}

// The amplitude of a carrier `snr` dB over the noise in one bin of the picture.
static double amp(double snr) {
    double w1 = 0, w2 = 0;
    for (int i = 0; i < 8192; ++i) { const double w = 0.5 - 0.5 * std::cos(2 * M_PI * i / 8192); w1 += w; w2 += w * w; }
    return std::sqrt(kNoise * kNoise * w2 * std::pow(10, snr / 10)) / w1;
}
static Iq keyed(double snr, double wpm = 25, double hz = 0) {
    Iq x = skimtest::makeIq(kRate, 10, {}, kNoise, 3);
    skimtest::addMorseIq(x, kRate, hz, "CQ TEST K4PI K4PI CQ TEST K4PI K4PI CQ TEST", wpm, amp(snr));
    return x;
}
static float at(const SkimColumn& c, double hz) { return c.db[size_t(std::lround((hz - c.lowHz) / c.binHz))]; }

// How wide a line at 0 Hz is drawn: Hz within 500 Hz that stand `over` dB out
// of the noise, in the median column of those where the line shows.
static double widthHz(const std::vector<SkimColumn>& cols, float over) {
    std::vector<double> w;
    for (const auto& c : cols) {
        if (at(c, 0) < 15) continue;
        int lit = 0;
        for (double hz = -500; hz <= 500; hz += c.binHz) lit += at(c, hz) > over;
        w.push_back(lit * c.binHz);
    }
    std::sort(w.begin(), w.end());
    return w.empty() ? 1e9 : w[w.size() / 2];
}

TEST(columns_come_at_the_speed_asked_for_whatever_the_rate_or_block_size) {
    for (double rate : {48000.0, 96000.0, 192000.0, 384000.0})
        for (double speed : {2.0, 5.0, 10.0, 12.5, 40.0, 60.0}) {
            const size_t block = rate == 96000 ? 126 : 8192;
            const int n = int(run(skimtest::makeIq(rate, 10, {}, kNoise, 5), speed, block, rate).size());
            // The first needs a frame and the one after it.
            CHECK(n <= int(10 * speed) && n >= int(9.8 * speed) - 1);
        }
}

TEST(the_same_iq_gives_the_same_columns_in_any_blocks) {
    const Iq x = keyed(30);
    const auto a = run(x, 10, 126), b = run(x, 10, 8192);
    CHECK(a.size() == b.size() && !a.empty());
    for (size_t i = 0; i < std::min(a.size(), b.size()); ++i) CHECK(a[i].db == b[i].db);
}

TEST(noise_is_drawn_at_its_own_level) {
    for (double rms : {0.0002, 0.002, 0.05}) {
        double sum = 0; int n = 0;
        for (const auto& c : run(skimtest::makeIq(kRate, 10, {}, rms, 5), 2)) for (float v : c.db) { sum += v; ++n; }
        CHECK(std::fabs(sum / n) < 0.7);
    }
}

TEST(a_receiver_gain_step_leaves_no_band_in_the_picture) {
    // As Auto LNA does it: 3 dB off at once, then 1 dB back every 4 s.
    Iq x = skimtest::makeIq(kRate, 16, {{1000, amp(25), false}}, kNoise, 5);
    for (size_t i = 0; i < x.size(); ++i) {
        const double s = double(i) / kRate;
        const double db = s < 2 ? 0 : -3 + std::floor((s - 2) / 4);
        x[i] *= float(std::pow(10, db / 20));
    }
    for (double speed : {2.0, 10.0}) {
        float lo = 99, hi = -99, lineLo = 99, lineHi = -99;
        for (const auto& c : run(x, speed)) {
            // As much of the noise as there is: it wanders by itself, the more the fewer bins.
            double mean = 0; int bins = 0;
            for (double hz = -4900; hz < 4900; hz += c.binHz) if (std::fabs(hz - 1000) > 200) { mean += at(c, hz); ++bins; }
            mean /= bins;
            lo = std::min(lo, float(mean)); hi = std::max(hi, float(mean));
            lineLo = std::min(lineLo, at(c, 1000)); lineHi = std::max(lineHi, at(c, 1000));
        }
        CHECK(hi - lo < 1.0);
        CHECK(lineHi - lineLo < 2.5);
    }
}

TEST(a_keyed_line_is_nearly_as_narrow_as_a_carrier) {
    for (double snr : {20.0, 40.0, 60.0}) {
        const double carrier = widthHz(run(skimtest::makeIq(kRate, 10, {{0, amp(snr), false}}, kNoise, 3), 10), 8);
        CHECK(carrier < 50);
        for (double speed : {2.0, 10.0, 40.0}) {
            const double w = widthHz(run(keyed(snr), speed), 8);
            std::printf("    %.0f dB, %.0f/s: %.0f Hz (carrier %.0f)\n", snr, speed, w, carrier);
            CHECK(w < 75);
        }
    }
}

TEST(two_stations_200_hz_apart_have_dark_between_them) {
    Iq x = keyed(40);
    skimtest::addMorseIq(x, kRate, 200, "NNT6Q CWT DAVID NNT6Q CWT DAVID NNT6Q CWT", 28, amp(40));
    int both = 0, dark = 0;
    for (const auto& c : run(x, 10)) {
        if (at(c, 0) < 30 || at(c, 200) < 30) continue;
        ++both;
        dark += at(c, 100) < 8;
    }
    CHECK(both > 20 && dark > both * 8 / 10);
}

TEST(weak_stations_stay_in_the_picture) {
    // Alone at 8 dB, and 12 dB only 200 Hz from a 50 dB station.
    Iq x = keyed(50);
    skimtest::addMorseIq(x, kRate, -1500, "VE3NFN CQ VE3NFN CQ VE3NFN CQ VE3NFN CQ", 22, amp(8));
    skimtest::addMorseIq(x, kRate, 200, "DE N4ZZ N4ZZ K DE N4ZZ N4ZZ K DE N4ZZ", 22, amp(12));
    // Against the empty place on the strong station's other side.
    double alone = 0, beside = 0, empty = 0; int n = 0;
    for (const auto& c : run(x, 2)) { alone += at(c, -1500); beside += at(c, 200); empty += at(c, -200); ++n; }
    std::printf("    8 dB alone: %.1f dB; 12 dB beside 50 dB: %.1f dB, empty side %.1f dB\n", alone / n, beside / n, empty / n);
    CHECK(alone / n > 4);
    CHECK(beside / n > empty / n + 3);
}

// The part of a station's key-down columns, 10 a second, in which it is drawn
// (6 dB out of the noise) `hz` away from a strong one that sends all the while.
// lookHz: where to look for it, when not where it is.
static double drawn(double strongDb, bool strongKeyed, double weakDb, double hz, bool bothSides = false, double lookHz = 0) {
    const char* text = "DE N4ZZ N4ZZ K DE N4ZZ N4ZZ K DE N4ZZ";
    Iq x = strongKeyed ? keyed(strongDb) : skimtest::makeIq(kRate, 10, {{0, amp(strongDb), false}}, kNoise, 3);
    skimtest::addMorseIq(x, kRate, hz, text, 22, amp(weakDb));
    if (bothSides) skimtest::addMorseIq(x, kRate, -hz, "K5ZD TEST K5ZD K5ZD TEST K5ZD K5ZD", 19, amp(weakDb));
    Iq alone = skimtest::makeIq(kRate, 10, {}, kNoise, 3);
    skimtest::addMorseIq(alone, kRate, hz, text, 22, amp(40));
    const auto cols = run(x, 10), down = run(alone, 10);
    int on = 0, shown = 0;
    for (size_t i = 0; i < cols.size(); ++i) {
        if (at(down[i], hz) < 32) continue;
        ++on;
        const double bin = cols[i].binHz, look = lookHz != 0 ? lookHz : hz;
        shown += std::max({at(cols[i], look - bin), at(cols[i], look), at(cols[i], look + bin)}) > 6;
    }
    CHECK(on > 40);
    std::printf("    %.0f dB %+4.0f Hz from a %s of %.0f dB: %.0f %%%s\n", weakDb, hz, strongKeyed ? "station" : "carrier",
                strongDb, 100.0 * shown / std::max(on, 1), lookHz != 0 ? " on the empty side" : "");
    return double(shown) / std::max(on, 1);
}

TEST(a_steady_carrier_hides_no_station_beside_it) {
    for (double hz : {100.0, 150.0, 200.0, -100.0}) {
        CHECK(drawn(50, false, 15, hz) > 0.9);
        CHECK(drawn(60, false, 15, hz) > 0.9);
    }
    // 50 Hz is four bins, where the window itself leaves a little of the carrier.
    CHECK(drawn(50, false, 20, 50) > 0.9);
    // One on each side looks like a carrier's own keying, if it were keyed.
    CHECK(drawn(50, false, 20, 100, true) > 0.9);
}

TEST(a_strong_station_hides_no_other_beside_it) {
    // Its keying does cover the other while it changes, but not all the time.
    CHECK(drawn(50, true, 15, 200) > 0.8);
    CHECK(drawn(50, true, 20, 150) > 0.8);
    CHECK(drawn(50, true, 20, 100) > 0.65);
    CHECK(drawn(50, true, 25, 100) > 0.85);
    CHECK(drawn(50, true, 25, 50) > 0.6);
    CHECK(drawn(60, true, 20, 200) > 0.75);
    CHECK(drawn(60, true, 30, 100) > 0.65);
    CHECK(drawn(50, true, 20, 100, true) > 0.5);
}

TEST(a_station_beside_a_strong_one_gets_no_twin_on_its_other_side) {
    for (double hz : {100.0, 150.0, 200.0})
        for (double strong : {50.0, 60.0})
            for (double weak : {20.0, 30.0}) CHECK(drawn(strong, true, weak, hz, false, -hz) < 0.06);
}

// The receiver's centre moves while the IQ goes on, `step` Hz every `everyMs`.
static std::vector<SkimColumn> tuned(double step, double everyMs, double seconds, double perSecond,
                                     double carrierHz, double lowHz = -20000, double highHz = 20000) {
    Iq x = skimtest::makeIq(kRate, seconds, {}, kNoise, 5);
    const size_t block = size_t(kRate * everyMs / 1000);
    SkimWaterfall w(kRate);
    w.setColumnsPerSecond(perSecond);
    std::vector<SkimColumn> out;
    double phase = 0, centre = 0;
    const float level = float(amp(40));
    for (size_t i = 0; i < x.size(); i += block, centre += step) {
        const size_t n = std::min(block, x.size() - i);
        for (size_t k = 0; k < n; ++k) {
            x[i + k] += std::polar(level, float(phase));
            phase = std::fmod(phase + 2 * M_PI * (carrierHz - centre) / kRate, 2 * M_PI);
        }
        w.setSpan(centre, std::max(lowHz, centre - 5000), std::min(highHz, centre + 5000));
        w.feed(x.data() + i, int(n), [&](SkimColumn&& c) { out.push_back(std::move(c)); });
    }
    return out;
}

TEST(columns_go_on_while_tuning_with_each_signal_at_its_frequency) {
    for (double step : {10.0, -10.0, 37.0, 100.0}) {
        const auto cols = tuned(step, 50, 4, 10, step * 40);
        CHECK(cols.size() >= 38 && cols.size() <= 40);
        for (const auto& c : cols) {
            size_t best = 0;
            for (size_t i = 1; i < c.db.size(); ++i) if (c.db[i] > c.db[best]) best = i;
            CHECK(std::fabs(c.lowHz + double(best) * c.binHz - step * 40) < 1.6 * c.binHz);
            CHECK(c.db[best] > 30);
            // Not smeared: the noise 300 Hz off it stays noise.
            CHECK(at(c, step * 40 + 300) < 10 && at(c, step * 40 - 300) < 10);
        }
    }
    // A slow waterfall keeps what its column already has.
    CHECK(tuned(10, 100, 4, 2, 0).size() >= 7);
}

TEST(a_jump_to_another_band_starts_afresh) {
    SkimWaterfall w(kRate);
    w.setColumnsPerSecond(10);
    std::vector<SkimColumn> out;
    auto keep = [&](SkimColumn&& c) { out.push_back(std::move(c)); };
    const Iq x = skimtest::makeIq(kRate, 1, {{1000, amp(50), false}}, kNoise, 5), quiet = skimtest::makeIq(kRate, 1, {}, kNoise, 6);
    w.setSpan(0, -5000, 5000);
    w.feed(x.data(), int(x.size()), keep);
    out.clear();
    w.setSpan(7e6, 7e6 - 5000, 7e6 + 5000);
    w.feed(quiet.data(), int(quiet.size()), keep);
    CHECK(out.size() >= 8);
    for (const auto& c : out) for (float v : c.db) CHECK(v < 14);
}

TEST(a_narrow_span_draws_its_station_and_its_noise_as_a_wide_one_does) {
    // At the edge of the CW segment the span can be a few dozen bins, and a
    // busy one can have a signal in most of them.
    Iq x = keyed(40);
    for (double hz : {-60.0, 50.0, 110.0}) x = [&] { Iq y = x; const Iq t = skimtest::makeIq(kRate, 10, {{hz, amp(35), false}}, 0, 1); for (size_t i = 0; i < y.size(); ++i) y[i] += t[i]; return y; }();
    auto of = [&](double lo, double hi) {
        SkimWaterfall w(kRate);
        w.setSpan(0, lo, hi);
        w.setColumnsPerSecond(10);
        std::vector<SkimColumn> out;
        w.feed(x.data(), int(x.size()), [&](SkimColumn&& c) { out.push_back(std::move(c)); });
        return out;
    };
    const auto narrow = of(-120, 170), wide = of(-5000, 5000);
    CHECK(narrow.size() == wide.size() && !narrow.empty());
    float off = 0;
    for (size_t i = 0; i < std::min(narrow.size(), wide.size()); ++i)
        for (double hz : {-60.0, 50.0, 110.0}) off = std::max(off, std::fabs(at(narrow[i], hz) - at(wide[i], hz)));
    std::printf("    at most %.1f dB from the wide span's\n", off);
    CHECK(off < 1.5);
}

TEST(a_narrow_span_at_the_edge_of_the_band_draws_as_one_in_the_middle) {
    // The IQ ends beside it, so what tells the noise from its busy surroundings
    // is all on the other side.
    auto level = [](double lo) {
        std::vector<skimtest::Tone> tones;
        for (int i = 0; i < 55; ++i) tones.push_back({lo + 20 + i * 3 * kRate / 8192, amp(20), false});
        const Iq x = skimtest::makeIq(kRate, 5, tones, kNoise, 4);
        SkimWaterfall w(kRate);
        w.setSpan(0, lo, lo + 1172);
        w.setColumnsPerSecond(10);
        double sum = 0;
        int n = 0;
        w.feed(x.data(), int(x.size()), [&](SkimColumn&& c) {
            for (const auto& t : tones) if (t.offsetHz < lo + 1150) { sum += at(c, t.offsetHz); ++n; }   // those drawn
        });
        return sum / std::max(n, 1);
    };
    const double edge = level(-0.45 * kRate), middle = level(5000);
    std::printf("    %.1f dB at the edge, %.1f in the middle\n", edge, middle);
    CHECK(std::fabs(edge - middle) < 1.5);
}

TEST(real_key_clicks_are_still_drawn) {
    // Hard edges: wider than any clean keying, so it must show.
    Iq x = skimtest::makeIq(kRate, 10, {}, kNoise, 3);
    const float level = float(amp(60));
    for (size_t i = 0; i < x.size(); ++i)
        if (std::fmod(double(i) / kRate, 0.096) < 0.048) x[i] += level;
    CHECK(widthHz(run(x, 10), 8) > 250);
}

TEST(a_gap_in_the_iq_joins_nothing) {
    SkimWaterfall w(kRate);
    w.setSpan(0, -5000, 5000);
    w.setColumnsPerSecond(10);
    const Iq x = skimtest::makeIq(kRate, 1.05, {{1000, amp(50), false}}, kNoise, 5);
    std::vector<SkimColumn> out;
    auto keep = [&](SkimColumn&& c) { out.push_back(std::move(c)); };
    for (int i = 0; i < 4; ++i) { w.feed(x.data() + i * 7, int(x.size()) - i * 7, keep); w.gap(); }
    CHECK(out.size() > 30);
    for (const auto& c : out) CHECK(at(c, 1500) < 10);   // a join would spread the carrier over the band
}

int main() { return runAll(); }
