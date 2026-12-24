// CW Skim — channelizer (ticket 02).  Seam: SkimChannelizer's public interface.
#include "dsp/skim/SkimChannelizer.h"
#include "check.h"
#include "synth.h"
#include <cmath>
#include <map>

using lyra::dsp::skim::SkimChannelizer;
using skimtest::Tone;

constexpr double kRate = 96000, kCentre = 7030000;

// Run IQ through the channelizer; collect each channel's audio.
static std::map<int, std::vector<float>> run(SkimChannelizer& ch, const std::vector<std::complex<float>>& iq) {
    std::map<int, std::vector<float>> out;
    for (size_t i = 0; i < iq.size(); i += 4800)
        ch.feed(iq.data() + i, int(std::min<size_t>(4800, iq.size() - i)),
                [&](int id, const float* a, int n) { out[id].insert(out[id].end(), a, a + n); });
    return out;
}
// Power of a real signal at hz (single-bin DFT over the last second).
static double powerAt(const std::vector<float>& a, double hz, double rate = 3200) {
    const int n = int(rate), s = int(a.size()) - n;
    if (s < 0) return 0;
    std::complex<double> acc;
    for (int i = 0; i < n; ++i) acc += double(a[s + i]) * std::polar(1.0, -2 * M_PI * hz * i / rate);
    return std::norm(acc);
}
static double peakHz(const std::vector<float>& a) {
    if (a.size() < 3200) return 0;
    double best = 0, bestHz = 0;
    for (double hz = 400; hz <= 800; hz += 0.5) { double p = powerAt(a, hz); if (p > best) { best = p; bestHz = hz; } }
    return bestHz;
}

TEST(a_tone_comes_out_at_600_hz_in_its_channel) {
    SkimChannelizer ch(kRate); ch.setCentre(kCentre);
    const int id = ch.addChannel(kCentre + 12345.0);
    auto out = run(ch, skimtest::makeIq(kRate, 3.0, {{12345.0, 0.05, false}}));
    CHECK(out[id].size() > 3200 * 2);
    CHECK(std::fabs(peakHz(out[id]) - 600.0) <= 2.0);
}

TEST(works_at_192_khz_too) {
    SkimChannelizer ch(192000.0); ch.setCentre(kCentre);
    const int id = ch.addChannel(kCentre - 61234.0);
    auto out = run(ch, skimtest::makeIq(192000.0, 3.0, {{-61234.0, 0.05, false}}));
    CHECK(std::fabs(peakHz(out[id]) - 600.0) <= 2.0);
}

TEST(a_tone_300_hz_away_is_at_least_40_db_down) {
    SkimChannelizer ch(kRate); ch.setCentre(kCentre);
    const int id = ch.addChannel(kCentre + 5000.0);
    auto out = run(ch, skimtest::makeIq(kRate, 3.0, {{5000.0, 0.05, false}, {5300.0, 0.05, false}}));
    const double wanted = powerAt(out[id], 600.0), other = powerAt(out[id], 900.0);
    CHECK(10 * std::log10(wanted / (other + 1e-30)) >= 40.0);
}

TEST(a_channel_stays_clean_across_blocks_at_any_offset) {
    // An offset that is not a whole number of wide-FFT bins pairs must not click at block edges.
    for (double off : {3.125 * 1001, -7777.7, 31234.5}) {
        SkimChannelizer ch(kRate); ch.setCentre(kCentre);
        const int id = ch.addChannel(kCentre + off);
        auto out = run(ch, skimtest::makeIq(kRate, 3.0, {{off, 0.05, false}}, 1e-6));
        double total = 0; const auto& a = out[id];
        for (size_t i = a.size() - 3200; i < a.size(); ++i) total += double(a[i]) * a[i];
        double near = 0;
        for (double hz = 590; hz <= 610; hz += 1) near += powerAt(a, hz);
        // Parseval for the 3200-point DFT: sum over all bins = N * sum of squares;
        // a real tone puts half its energy at +600 Hz and half at -600 Hz.
        std::printf("    offset %.1f Hz: %.4f of the energy within 10 Hz of 600\n", off, 2 * near / (3200.0 * total));
        CHECK(2 * near / (3200.0 * total) > 0.95);
    }
}

TEST(adding_a_channel_mid_stream_leaves_the_others_unchanged) {
    auto iq = skimtest::makeIq(kRate, 3.0, {{2000.0, 0.05, true}, {-4000.0, 0.05, true}});
    SkimChannelizer solo(kRate); solo.setCentre(kCentre);
    const int a = solo.addChannel(kCentre + 2000.0);
    auto ref = run(solo, iq);

    SkimChannelizer both(kRate); both.setCentre(kCentre);
    const int a2 = both.addChannel(kCentre + 2000.0);
    std::map<int, std::vector<float>> got;
    auto sink = [&](int id, const float* x, int n) { got[id].insert(got[id].end(), x, x + n); };
    const size_t half = iq.size() / 2;
    both.feed(iq.data(), int(half), sink);
    both.addChannel(kCentre - 4000.0);
    both.feed(iq.data() + half, int(iq.size() - half), sink);
    CHECK(got[a2].size() == ref[a].size());
    bool same = got[a2].size() == ref[a].size();
    for (size_t i = 0; same && i < ref[a].size(); ++i) same = got[a2][i] == ref[a][i];
    CHECK(same);
}

int main() { return runAll(); }
