#include "dsp/skim/SkimChannelizer.h"

#include <algorithm>
#include <cmath>

namespace lyra::dsp::skim {

namespace {
constexpr int    kSmallFft    = 1024;      // M: output samples per block * 2
constexpr double kPassHz      = 100.0;     // channel half-width
constexpr double kAgcDecay    = 0.9995;    // per output sample (~0.6 s time constant)
constexpr float  kAgcTarget   = 0.5f;
}

SkimChannelizer::SkimChannelizer(double iqRate)
    : rate_(iqRate),
      D_(int(std::lround(iqRate / kOutRate))),
      M_(kSmallFft),
      N_(D_ * kSmallFft),
      S_(N_ / 2),
      bigFft_(N_),
      smallFft_(kSmallFft) {
    // Low-pass prototype: Blackman-windowed sinc, length L = N/2 + 1, cutoff kPassHz.
    const int L = N_ / 2 + 1;
    std::vector<std::complex<float>> h(N_, 0.f);
    const double fc = kPassHz / rate_;
    double sum = 0;
    for (int i = 0; i < L; ++i) {
        const double t = i - (L - 1) / 2.0;
        const double sinc = t == 0 ? 2 * fc : std::sin(2 * M_PI * fc * t) / (M_PI * t);
        const double w = 0.42 - 0.5 * std::cos(2 * M_PI * i / (L - 1)) + 0.08 * std::cos(4 * M_PI * i / (L - 1));
        h[i] = float(sinc * w); sum += sinc * w;
    }
    for (auto& v : h) v /= float(sum);
    bigFft_.run(h.data());
    // Keep only the bins where the filter is not ~zero (pass band + transition).
    const double df = rate_ / N_;
    kb_ = int(std::ceil((kPassHz + 8 * rate_ / L) / df));
    kb_ = std::min(kb_, M_ / 2 - int(std::ceil(kToneHz / (kOutRate / M_))) - 1);
    H_.resize(2 * kb_ + 1);
    for (int k = -kb_; k <= kb_; ++k) H_[k + kb_] = h[(k + N_) % N_];
    inBuf_.assign(N_ - S_, 0.f);              // overlap history starts as silence
    X_.resize(N_); Z_.resize(M_); audio_.resize(M_ / 2);
}

int SkimChannelizer::addChannel(double freqHz) {
    const int id = nextId_++;
    channels_[id] = Channel{freqHz};
    return id;
}

void SkimChannelizer::removeChannel(int id) { channels_.erase(id); }

void SkimChannelizer::feed(const std::complex<float>* iq, int n, const Sink& out) {
    inBuf_.insert(inBuf_.end(), iq, iq + n);
    while (int(inBuf_.size()) >= N_) {
        processBlock(out);
        inBuf_.erase(inBuf_.begin(), inBuf_.begin() + S_);
    }
}

void SkimChannelizer::processBlock(const Sink& out) {
    std::copy(inBuf_.begin(), inBuf_.begin() + N_, X_.begin());
    bigFft_.run(X_.data());
    const double df = rate_ / N_;                       // big-FFT bin width
    const int k600 = int(std::lround(kToneHz / (kOutRate / M_)));   // 600 Hz in small-FFT bins (even)
    const int discard = (N_ - S_) / D_;                 // overlap-save: drop the first L-1 outputs
    for (auto& [id, ch] : channels_) {
        const int k0 = int(std::lround((ch.freqHz - centreHz_) / df));
        std::fill(Z_.begin(), Z_.end(), std::complex<float>(0.f));
        for (int k = -kb_; k <= kb_; ++k)
            Z_[(k + k600 + M_) % M_] = X_[(k0 + k + N_) % N_] * H_[k + kb_];
        smallFft_.run(Z_.data(), /*inverse=*/true);
        // Shifting by k0 big-FFT bins advances the phase by pi*k0 per block (S = N/2).
        const float sign = ((k0 & 1) && (ch.blocks & 1)) ? -1.f : 1.f;
        const float scale = sign / float(N_);
        for (int i = 0; i < M_ - discard; ++i) {
            const float s = Z_[discard + i].real() * scale;
            ch.peak = std::max(std::fabs(s), ch.peak * float(kAgcDecay));
            audio_[i] = s * (kAgcTarget / ch.peak);
        }
        ++ch.blocks;
        out(id, audio_.data(), M_ - discard);
    }
}

}  // namespace lyra::dsp::skim
