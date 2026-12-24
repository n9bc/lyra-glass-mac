// Unit test for lyra::dsp::SpeechProcessor (#88).  Qt-free, pure C++.
// Build + run:  cmake --build build --target test_speech
//               build/test_speech.exe
//
// Verifies the Auto-AGC leveller pulls quiet/loud toward the target, and
// the De-esser ducks the sibilance band but leaves out-of-band tones alone.

#include "dsp/SpeechProcessor.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>

using lyra::dsp::SpeechProcessor;

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kFs = 48000.0;
int g_fail = 0;

#define CHECK(cond)                                                        \
    do {                                                                   \
        if (!(cond)) {                                                     \
            std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond);    \
            ++g_fail;                                                      \
        }                                                                  \
    } while (0)

// Interleaved {I=sine, Q=0} buffer of nPairs pairs.
std::vector<double> sineIQ(double f, double amp, int nPairs) {
    std::vector<double> b(2 * nPairs, 0.0);
    for (int s = 0; s < nPairs; ++s)
        b[2 * s] = amp * std::sin(2.0 * kPi * f * s / kFs);
    return b;
}

// Peak |I| over the tail half.
double peakTail(const std::vector<double> &b, int nPairs) {
    double pk = 0.0;
    for (int s = nPairs / 2; s < nPairs; ++s)
        pk = std::max(pk, std::fabs(b[2 * s]));
    return pk;
}
double rmsTail(const std::vector<double> &b, int nPairs) {
    double sq = 0.0; int m = nPairs - nPairs / 2;
    for (int s = nPairs / 2; s < nPairs; ++s) sq += b[2 * s] * b[2 * s];
    return std::sqrt(sq / m);
}
}  // namespace

int main() {
    const int N = 24000;   // 0.5 s — plenty for the levellers to settle

    // 1) Both stages off = passthrough.
    {
        SpeechProcessor sp; sp.setSampleRate(kFs);
        auto b = sineIQ(1000.0, 0.2, 64);
        const double before = b[2 * 10];
        sp.processInterleaved(b.data(), 64);
        CHECK(std::fabs(b[2 * 10] - before) < 1e-9);
    }

    // 2) Auto-AGC pulls a QUIET signal UP toward the target (-16 dBFS ≈ 0.158).
    {
        SpeechProcessor sp; sp.setSampleRate(kFs);
        sp.setAgcEnabled(true);
        sp.setAgcTargetDb(-16.0); sp.setAgcMaxGainDb(24.0);
        // The leveller recovers gain over ~1 s, so give it 3 s to come up.
        const int NQ = 3 * 48000;
        auto b = sineIQ(800.0, 0.05, NQ);  // quiet input
        sp.processInterleaved(b.data(), NQ);
        const double pk = peakTail(b, NQ);
        CHECK(pk > 0.10);          // amplified up from 0.05
        CHECK(pk < 0.26);          // toward, not wildly past, the 0.158 target
    }

    // 3) Auto-AGC pulls a LOUD signal DOWN toward the target.
    {
        SpeechProcessor sp; sp.setSampleRate(kFs);
        sp.setAgcEnabled(true);
        sp.setAgcTargetDb(-16.0); sp.setAgcMaxGainDb(24.0);
        auto b = sineIQ(800.0, 0.6, N);    // loud input
        sp.processInterleaved(b.data(), N);
        const double pk = peakTail(b, N);
        CHECK(pk < 0.30);          // pulled down from 0.6
        CHECK(pk > 0.08);
    }

    // 3b) Auto-AGC levels phrases, not syllables: a voice-like tone that
    //     alternates a loud "vowel" (-10 dBFS) and a soft "consonant" (-30
    //     dBFS) four times a second must keep its 20 dB contrast.  A gain
    //     that chases each syllable squeezes the contrast (pumping).
    {
        SpeechProcessor sp; sp.setSampleRate(kFs);
        sp.setAgcEnabled(true);
        sp.setAgcTargetDb(-16.0); sp.setAgcMaxGainDb(12.0);
        const int NS = 4 * 48000, seg = 6000;   // 125 ms segments
        std::vector<double> b(2 * NS, 0.0);
        for (int s = 0; s < NS; ++s) {
            const double amp = ((s / seg) % 2 == 0) ? 0.316 : 0.0316;
            b[2 * s] = amp * std::sin(2.0 * kPi * 700.0 * s / kFs);
        }
        sp.processInterleaved(b.data(), NS);
        // Last two loud/soft segment pairs: compare the segment RMS (skip
        // the first 20 ms of each so the envelope edge doesn't count).
        auto segRms = [&](int k) {
            double sq = 0.0; int m = 0;
            for (int s = k * seg + 960; s < (k + 1) * seg; ++s, ++m) sq += b[2 * s] * b[2 * s];
            return std::sqrt(sq / m);
        };
        const int last = NS / seg - 1;   // odd = soft segment
        const double contrastDb = 20.0 * std::log10(segRms(last - 1) / segRms(last));
        std::printf("agc syllable contrast: %.1f dB (input 20.0 dB)\n", contrastDb);
        CHECK(contrastDb > 17.0);
    }

    // 3c) Keying starts the leveller fresh: a gain pulled down by a loud
    //     over (and held through the silence after it) must not carry into
    //     the next over.  After requestReset() the next block must come out
    //     exactly as a fresh processor's would.
    {
        auto setup = [](SpeechProcessor &sp) {
            sp.setSampleRate(kFs);
            sp.setAgcEnabled(true);
            sp.setAgcTargetDb(-16.0); sp.setAgcMaxGainDb(12.0);
        };
        SpeechProcessor used; setup(used);
        auto loud = sineIQ(700.0, 0.9, N);
        used.processInterleaved(loud.data(), N);   // gain comes well down
        used.requestReset();
        SpeechProcessor fresh; setup(fresh);
        auto a = sineIQ(700.0, 0.05, N), b = a;
        used.processInterleaved(a.data(), N);
        fresh.processInterleaved(b.data(), N);
        double maxDiff = 0.0;
        for (int i = 0; i < 2 * N; ++i) maxDiff = std::max(maxDiff, std::fabs(a[i] - b[i]));
        CHECK(maxDiff < 1e-12);
    }

    // 4) De-esser ducks an in-band (6.5 kHz) tone above threshold.
    {
        SpeechProcessor sp; sp.setSampleRate(kFs);
        sp.setDeessEnabled(true);
        sp.setDeessFreqHz(6500.0); sp.setDeessThreshDb(-30.0);
        sp.setDeessRangeDb(10.0);
        auto b = sineIQ(6500.0, 0.4, N);
        const double in = rmsTail(sineIQ(6500.0, 0.4, N), N);
        sp.processInterleaved(b.data(), N);
        const double out = rmsTail(b, N);
        CHECK(out < 0.75 * in);    // sibilance band clearly attenuated
    }

    // 5) De-esser leaves an OUT-of-band (1 kHz) tone essentially untouched.
    {
        SpeechProcessor sp; sp.setSampleRate(kFs);
        sp.setDeessEnabled(true);
        sp.setDeessFreqHz(6500.0); sp.setDeessThreshDb(-30.0);
        sp.setDeessRangeDb(10.0);
        auto b = sineIQ(1000.0, 0.4, N);
        const double in = rmsTail(sineIQ(1000.0, 0.4, N), N);
        sp.processInterleaved(b.data(), N);
        const double out = rmsTail(b, N);
        CHECK(out > 0.9 * in);     // passband tone barely affected
    }

    // 6) Gate MUTES a below-threshold (noise-floor) signal.
    {
        SpeechProcessor sp; sp.setSampleRate(kFs);
        sp.setGateEnabled(true);
        sp.setGateThreshDb(-45.0); sp.setGateRangeDb(60.0); sp.setGateHoldMs(50.0);
        auto b = sineIQ(800.0, 0.002, N);     // -54 dBFS, below the -45 gate
        const double in = rmsTail(sineIQ(800.0, 0.002, N), N);
        sp.processInterleaved(b.data(), N);
        const double out = rmsTail(b, N);
        CHECK(out < 0.2 * in);                // heavily gated
    }

    // 7) Gate PASSES an above-threshold signal essentially untouched.
    {
        SpeechProcessor sp; sp.setSampleRate(kFs);
        sp.setGateEnabled(true);
        sp.setGateThreshDb(-45.0); sp.setGateRangeDb(60.0); sp.setGateHoldMs(50.0);
        auto b = sineIQ(800.0, 0.1, N);       // -20 dBFS, above the gate
        const double in = rmsTail(sineIQ(800.0, 0.1, N), N);
        sp.processInterleaved(b.data(), N);
        const double out = rmsTail(b, N);
        CHECK(out > 0.85 * in);               // passes
    }

    if (g_fail == 0) std::printf("test_speech: ALL PASS\n");
    else             std::printf("test_speech: %d FAILED\n", g_fail);
    return g_fail ? 1 : 0;
}
