// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Brent Crier (N9BC) - part of Lyra (GPLv3+) per NOTICE.md

#include "dsp/deepcw/CwToneTracker.h"

#include <algorithm>
#include <cmath>
#include <numeric>

namespace lyra::dsp {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr int    kBridge = static_cast<int>(0.010f * CwToneTracker::kSr);  // samples
constexpr int    kBlip   = static_cast<int>(0.015f * CwToneTracker::kSr);
}  // namespace

CwToneTracker::CwToneTracker() {
    // bit-reversal permutation for N = 4096 (12 bits)
    rev_.resize(kToneNfft);
    for (int i = 0; i < kToneNfft; ++i) {
        int r = 0, x = i;
        for (int b = 0; b < 12; ++b) { r = (r << 1) | (x & 1); x >>= 1; }
        rev_[i] = r;
    }
    tw_.resize(kToneNfft / 2);
    for (int k = 0; k < kToneNfft / 2; ++k)
        tw_[k] = std::complex<double>(std::cos(-2.0 * kPi * k / kToneNfft),
                                      std::sin(-2.0 * kPi * k / kToneNfft));
    // Hann window for tone-detection FFT (reduces sidelobe leakage vs rectangular)
    toneHann_.resize(kToneNfft);
    for (int i = 0; i < kToneNfft; ++i)
        toneHann_[i] = 0.5 - 0.5 * std::cos(2.0 * kPi * i / kToneNfft);
}

void CwToneTracker::fft(std::vector<std::complex<double>>& a) const {
    for (int i = 0; i < kToneNfft; ++i) {
        int j = rev_[i];
        if (j > i) std::swap(a[i], a[j]);
    }
    for (int len = 2; len <= kToneNfft; len <<= 1) {
        const int half = len >> 1;
        const int step = kToneNfft / len;
        for (int base = 0; base < kToneNfft; base += len) {
            for (int k = 0; k < half; ++k) {
                std::complex<double> w = tw_[k * step];
                std::complex<double> u = a[base + k];
                std::complex<double> v = a[base + k + half] * w;
                a[base + k]        = u + v;
                a[base + k + half] = u - v;
            }
        }
    }
}

float CwToneTracker::detectTone(const float* audio, int n) {
    return detectTone(audio, n, ToneSearch{});
}

float CwToneTracker::detectTone(const float* audio, int n,
                                const ToneSearch& s) {
    if (!audio || n < 8) {
        if (s.centerHz > 0.0f) return s.centerHz;
        return toneEma_ > 0 ? toneEma_ : kDefaultTone;
    }

    const double binHz = static_cast<double>(kSr) / kToneNfft;
    double loHz = kBandLoHz, hiHz = kBandHiHz;
    if (s.centerHz > 0.0f) {
        loHz = std::max<double>(kBandLoHz, s.centerHz - s.halfSpanHz);
        hiHz = std::min<double>(kBandHiHz, s.centerHz + s.halfSpanHz);
        if (hiHz <= loHz) return s.centerHz;     // pitch outside the band
    }
    const int lo = std::max(1, static_cast<int>(std::floor(loHz / binHz)));
    // Default range is the original exclusive [lo, hi); a pinned window is
    // inclusive of its top bin.
    const int hi = std::min(kToneNfft / 2,
                            static_cast<int>(std::ceil(hiHz / binHz))
                                + (s.centerHz > 0.0f ? 1 : 0));

    // Magnitude spectrum: newest 4096 samples (default), or the mean power
    // over every 4096 block of the window.
    std::vector<double> mag(static_cast<size_t>(kToneNfft / 2 + 1), 0.0);
    std::vector<std::complex<double>> buf(kToneNfft);
    auto accumulate = [&](int off, int m) {
        std::fill(buf.begin(), buf.end(), std::complex<double>(0.0, 0.0));
        for (int i = 0; i < m; ++i)
            buf[i] = std::complex<double>(audio[off + i] * toneHann_[i], 0.0);
        fft(buf);
        for (int b = lo; b < hi; ++b) mag[static_cast<size_t>(b)] += std::norm(buf[b]);
    };
    if (s.wholeWindow && n > kToneNfft) {
        const int hop = kToneNfft / 2;
        for (int off = 0; off + kToneNfft <= n; off += hop) accumulate(off, kToneNfft);
    } else {
        const int m = std::min(kToneNfft, n);
        accumulate(n - m, m);                    // analyse the most recent samples
    }

    int    best = lo;
    double bv   = -1.0;
    for (int b = lo; b < hi; ++b) {
        if (mag[static_cast<size_t>(b)] > bv) { bv = mag[static_cast<size_t>(b)]; best = b; }
    }
    const float raw = static_cast<float>(best * binHz);

    constexpr float kToneAlpha = 0.3f;
    if (toneEma_ <= 0.0f)
        toneEma_ = raw;
    else
        toneEma_ += kToneAlpha * (raw - toneEma_);
    return toneEma_;
}

CwToneTracker::Keying CwToneTracker::analyse(const float* audio, int n,
                                             float tone) const {
    Keying k;
    if (!audio || n < kToneNfft) return k;
    // The locked tone's keying envelope; no AGC, since the ratio is scale-free.
    const std::vector<float> env = keyingEnvelope(audio, n, tone);
    // Robust on/off levels: 90th / 10th percentiles so clicks/dropouts don't
    // skew.  ratio = p90/p10.
    std::vector<float> s(env);
    const size_t lowAt = static_cast<size_t>(n / 10), highAt = static_cast<size_t>(n - 1 - n / 10);
    std::nth_element(s.begin(), s.begin() + lowAt, s.end());
    const float off = s[lowAt];                                  // ~key-up gaps
    std::nth_element(s.begin(), s.begin() + highAt, s.end());
    const float on = s[highAt];                                  // ~key-down
    k.ratio = on / (off + 1e-3f);
    if (on <= off) return k;

    const std::vector<KeyDown> runs = keyDownRuns(env, off, on);
    k.wpm = wpmOf(runs, n);
    // Shorter than 15 ms is a blip (a 60 WPM dit is 20 ms), unless it is a key
    // that has just gone down at the live edge.
    for (const KeyDown& r : runs)
        if (r.end - r.start >= kBlip || r.end == n) k.keyDown.push_back(r);
    return k;
}

std::vector<float> CwToneTracker::keyingEnvelope(const float* audio, int n,
                                                float tone) const {
    std::vector<float> env;
    if (!audio || n <= 0) return env;
    const float sr = static_cast<float>(kSr);
    const float pi = static_cast<float>(kPi);
    const float alpha = 1.0f - std::exp(-2.0f * pi * (kCondBwHz * 0.5f) / sr);
    const float ds = std::sin(-2.0f * pi * tone / sr);
    const float dc = std::cos(-2.0f * pi * tone / sr);
    float pr = 1.0f, pj = 0.0f, bI = 0.0f, bQ = 0.0f, cI = 0.0f, cQ = 0.0f;
    env.resize(static_cast<size_t>(n));
    for (int k = 0; k < n; ++k) {
        const float s = audio[k];
        const float di = s * pr, dq = s * pj;
        bI += alpha * (di - bI); bQ += alpha * (dq - bQ);
        cI += alpha * (bI - cI); cQ += alpha * (bQ - cQ);
        env[static_cast<size_t>(k)] = std::sqrt(cI * cI + cQ * cQ);
        const float npr = pr * dc - pj * ds, npj = pr * ds + pj * dc;
        pr = npr; pj = npj;
    }
    return env;
}

std::vector<CwToneTracker::KeyDown> CwToneTracker::keyDownRuns(
        const std::vector<float>& env, float lo, float hi) {
    // On/off threshold halfway between the key-up and key-down levels (10th /
    // 90th percentiles, as the ratio), with hysteresis so noise riding on
    // the envelope can't chatter one element into several.  A half-peak
    // threshold let a single noise spike or a fading peak lift the bar until
    // real elements broke into slivers — the readout then pinned at 60 WPM.
    const float mid = 0.5f * (lo + hi), hyst = 0.15f * (hi - lo);
    const int n = static_cast<int>(env.size());

    // Key-down runs, with dropouts inside an element (gaps under 10 ms) bridged.
    std::vector<KeyDown> runs;
    auto add = [&runs](int start, int end) {
        if (!runs.empty() && start - runs.back().end < kBridge) runs.back().end = end;
        else runs.push_back({start, end});
    };
    bool on = env[0] > mid;
    int start = 0;
    for (int k = 0; k < n; ++k) {
        const float e = env[static_cast<size_t>(k)];
        const bool o = on ? (e > mid - hyst) : (e > mid + hyst);
        if (o == on) continue;
        if (on) add(start, k);
        start = k;
        on = o;
    }
    if (on) add(start, n);
    return runs;
}

float CwToneTracker::wpmOf(const std::vector<KeyDown>& runs, int n) {
    const float sr = static_cast<float>(kSr);
    // The complete marks (not touching either window edge — their length is
    // unknown) that are no blip, each with the gap after it (0 when that gap
    // runs into the window end).
    struct Elem { int mark, gap; };
    std::vector<Elem> elems;
    for (size_t i = 0; i < runs.size(); ++i) {
        const KeyDown& r = runs[i];
        if (r.start == 0 || r.end == n || r.end - r.start < kBlip) continue;
        elems.push_back({r.end - r.start, i + 1 < runs.size() ? runs[i + 1].start - r.end : 0});
    }
    if (elems.size() < 6) return 0.0f;

    // Dits vs dahs: split log mark lengths at the point that best separates
    // two groups (Otsu).  A clear split (dahs ~3x dits) gives the dit from
    // both groups (dah/3 counts too); no clear split = one element type, read
    // as dits (EEE, 5NN — far commoner than all-dah runs).
    std::vector<double> lg;
    for (const Elem& e : elems) lg.push_back(std::log(static_cast<double>(e.mark)));
    std::sort(lg.begin(), lg.end());
    const size_t cnt = lg.size();
    double total = 0.0;
    for (double x : lg) total += x;
    double best = -1.0, left = 0.0;
    size_t split = 1;
    for (size_t k = 1; k < cnt; ++k) {
        left += lg[k - 1];
        const double m1 = left / k, m2 = (total - left) / (cnt - k);
        const double between = double(k) * double(cnt - k) * (m2 - m1) * (m2 - m1);
        if (between > best) { best = between; split = k; }
    }
    const double g1 = std::exp(std::accumulate(lg.begin(), lg.begin() + split, 0.0) / split);
    const double g2 = std::exp(std::accumulate(lg.begin() + split, lg.end(), 0.0) / (cnt - split));
    double dit = (g2 / g1 >= 2.0 && g2 / g1 <= 4.5)
        ? (g1 * split + (g2 / 3.0) * (cnt - split)) / cnt
        : std::exp(lg[cnt / 2]);

    // Refine on mark + in-letter gap: a fade or a weak signal shortens the
    // marks above threshold and lengthens the gaps by the same amount, but
    // their sum stays 2 dits (dit) or 4 (dah).
    std::vector<double> fromPeriod;
    for (const Elem& e : elems) {
        if (e.gap <= 0 || e.gap > 2.0 * dit) continue;      // letter/word gap
        const double p = e.mark + e.gap;
        const double units = (p < 3.0 * dit) ? 2.0 : 4.0;
        if (p > 1.4 * dit && p < 5.5 * dit) fromPeriod.push_back(p / units);
    }
    if (fromPeriod.size() >= 4) {
        std::nth_element(fromPeriod.begin(), fromPeriod.begin() + fromPeriod.size() / 2,
                         fromPeriod.end());
        dit = fromPeriod[fromPeriod.size() / 2];
    }
    const float dotMs = static_cast<float>(dit) * 1000.0f / sr;
    const float wpm = 1200.0f / dotMs;                // PARIS: dot(ms) = 1200/wpm
    return std::clamp(wpm, 5.0f, 60.0f);
}

}  // namespace lyra::dsp
