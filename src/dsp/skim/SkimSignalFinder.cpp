#include "dsp/skim/SkimSignalFinder.h"

#include <algorithm>
#include <cmath>

namespace lyra::dsp::skim {

namespace {
constexpr double kHistorySec   = 4.0;
constexpr double kFloorHalfHz  = 2000.0;   // local floor looks ±2 kHz
constexpr double kFloorBlockHz = 500.0;
constexpr float  kMinSnrDb     = 6.0f;
constexpr float  kMinKeyedDb   = 10.0f;
constexpr double kMergeHz      = 80.0;
// A carrier that wobbles or drifts rises and falls in any one bin, so it can
// pass the per-bin keying test.  The strongest bin within kKeyReachHz of it,
// though, holds steady; real keying makes that neighbourhood rise and fall
// too.  So a signal must also pass the keying test on its neighbourhood -- unless
// the neighbourhood's quietest frames are within kMaxOffDb of the noise floor,
// where it is the noise (the strongest of several noise bins), not a carrier,
// that sets them, as it does for a weak signal.
constexpr double kKeyReachHz   = 50.0;
constexpr float  kMaxOffDb     = 6.0f;
constexpr double kUsableFrac   = 0.45;     // ignore the outer edges of the IQ

int fftSizeFor(double rate) { int n = 1; while (n < rate / 12.0) n <<= 1; return n; }

float percentile(std::vector<float>& v, double p) {
    const size_t k = size_t(p * (v.size() - 1));
    std::nth_element(v.begin(), v.begin() + k, v.end());
    return v[k];
}
}  // namespace

SkimSignalFinder::SkimSignalFinder(double iqRate)
    : rate_(iqRate), fft_(fftSizeFor(iqRate)) {
    const int n = fft_.size();
    window_.resize(n);
    for (int i = 0; i < n; ++i) window_[i] = float(0.5 - 0.5 * std::cos(2 * M_PI * i / n));
    work_.resize(n);
    histFrames_ = std::max(4, int(std::ceil(kHistorySec * rate_ / (n / 2))));
}

void SkimSignalFinder::setSpan(double centreHz, double lowHz, double highHz) {
    centreHz_ = centreHz; lowHz_ = lowHz; highHz_ = highHz;
    const int n = fft_.size();
    const double df = rate_ / n;
    const double usable = kUsableFrac * rate_;
    const double lo = std::max(lowHz - centreHz - kFloorHalfHz, -usable);
    const double hi = std::min(highHz - centreHz + kFloorHalfHz, usable);
    binLo_ = int(std::floor(lo / df));
    binHi_ = std::max(binLo_, int(std::ceil(hi / df)));
    hist_.assign(histFrames_, std::vector<float>(binHi_ - binLo_ + 1, 0.f));
    histNext_ = histCount_ = 0;
    pending_.clear();
}

void SkimSignalFinder::feed(const std::complex<float>* iq, int n) {
    const int N = fft_.size(), hop = N / 2;
    pending_.insert(pending_.end(), iq, iq + n);
    size_t off = 0;
    while (pending_.size() - off >= size_t(N)) {
        for (int i = 0; i < N; ++i) work_[i] = pending_[off + i] * window_[i];
        analyseFrame();
        off += hop;
    }
    pending_.erase(pending_.begin(), pending_.begin() + off);
}

void SkimSignalFinder::analyseFrame() {
    if (hist_.empty()) return;
    fft_.run(work_.data());
    const int N = fft_.size();
    auto& frame = hist_[histNext_];
    for (int b = binLo_; b <= binHi_; ++b) frame[b - binLo_] = std::norm(work_[(b + N) % N]);
    histNext_ = (histNext_ + 1) % histFrames_;
    histCount_ = std::min(histCount_ + 1, histFrames_);
}

std::vector<SkimSignal> SkimSignalFinder::signals() const {
    std::vector<SkimSignal> out;
    if (histCount_ < 4 || hist_.empty()) return out;
    const int nb = binHi_ - binLo_ + 1;
    const double df = rate_ / fft_.size();

    // Per frame, the strongest bin within kKeyReachHz of each bin.
    const int reachBins = std::max(1, int(std::lround(kKeyReachHz / df)));
    std::vector<std::vector<float>> nbrMax(histCount_, std::vector<float>(nb));
    for (int f = 0; f < histCount_; ++f) {
        const auto& h = hist_[f];
        for (int i = 0; i < nb; ++i) {
            float m = 0;
            for (int j = std::max(0, i - reachBins); j <= std::min(nb - 1, i + reachBins); ++j) m = std::max(m, h[j]);
            nbrMax[f][i] = m;
        }
    }
    std::vector<float> mean(nb), keyedDb(nb), nbrOff(nb), nbrKeyedDb(nb), col(histCount_);
    for (int i = 0; i < nb; ++i) {
        double s = 0;
        for (int f = 0; f < histCount_; ++f) { col[f] = hist_[f][i]; s += col[f]; }
        mean[i] = float(s / histCount_);
        const float p90 = percentile(col, 0.9), p10 = percentile(col, 0.1);
        keyedDb[i] = 10.f * std::log10((p90 + 1e-20f) / (p10 + 1e-20f));
        for (int f = 0; f < histCount_; ++f) col[f] = nbrMax[f][i];
        nbrOff[i] = percentile(col, 0.1);
        nbrKeyedDb[i] = 10.f * std::log10((percentile(col, 0.9) + 1e-20f) / (nbrOff[i] + 1e-20f));
    }

    // Local floor: median of 500 Hz block medians within ±2 kHz.
    const int blk = std::max(1, int(kFloorBlockHz / df));
    const int nBlk = (nb + blk - 1) / blk;
    std::vector<float> blockMed(nBlk);
    for (int k = 0; k < nBlk; ++k) {
        std::vector<float> v(mean.begin() + k * blk, mean.begin() + std::min(nb, (k + 1) * blk));
        blockMed[k] = percentile(v, 0.5);
    }
    const int reach = int(kFloorHalfHz / kFloorBlockHz);
    std::vector<float> floorOf(nBlk);
    for (int k = 0; k < nBlk; ++k) {
        std::vector<float> v(blockMed.begin() + std::max(0, k - reach),
                             blockMed.begin() + std::min(nBlk, k + reach + 1));
        floorOf[k] = percentile(v, 0.5);
    }

    struct Cand { double hz; float snr; };
    std::vector<Cand> cands;
    for (int i = 1; i + 1 < nb; ++i) {
        const double hz = centreHz_ + (binLo_ + i) * df;
        if (hz < lowHz_ || hz > highHz_) continue;
        if (mean[i] < mean[i - 1] || mean[i] < mean[i + 1]) continue;
        const float snr = 10.f * std::log10((mean[i] + 1e-20f) / (floorOf[i / blk] + 1e-20f));
        if (snr < kMinSnrDb || keyedDb[i] < kMinKeyedDb) continue;
        const float offDb = 10.f * std::log10((nbrOff[i] + 1e-20f) / (floorOf[i / blk] + 1e-20f));
        if (offDb > kMaxOffDb && nbrKeyedDb[i] < kMinKeyedDb) continue;
        // parabolic interpolation on log power for sub-bin frequency
        const double a = std::log(mean[i - 1] + 1e-20), b = std::log(mean[i] + 1e-20),
                     c = std::log(mean[i + 1] + 1e-20);
        const double den = a - 2 * b + c;
        const double d = den != 0 ? 0.5 * (a - c) / den : 0.0;
        cands.push_back({hz + d * df, snr});
    }
    std::sort(cands.begin(), cands.end(), [](const Cand& x, const Cand& y) { return x.snr > y.snr; });
    for (const Cand& c : cands) {
        bool near = false;
        for (const auto& s : out) if (std::fabs(s.freqHz - c.hz) < kMergeHz) { near = true; break; }
        if (!near) out.push_back({c.hz, c.snr});
    }
    std::sort(out.begin(), out.end(), [](const SkimSignal& x, const SkimSignal& y) { return x.freqHz < y.freqHz; });
    return out;
}

}  // namespace lyra::dsp::skim
