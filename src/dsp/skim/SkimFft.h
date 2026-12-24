// Lyra — CW Skim: small in-place radix-2 complex FFT (power-of-two sizes).
#pragma once
#include <cmath>
#include <complex>
#include <vector>

namespace lyra::dsp::skim {

class SkimFft {
public:
    explicit SkimFft(int n) : n_(n), rev_(n), tw_(n / 2) {
        int bits = 0; while ((1 << bits) < n) ++bits;
        for (int i = 0; i < n; ++i) {
            int r = 0; for (int b = 0; b < bits; ++b) r |= ((i >> b) & 1) << (bits - 1 - b);
            rev_[i] = r;
        }
        for (int k = 0; k < n / 2; ++k) tw_[k] = std::polar(1.0f, float(-2.0 * M_PI * k / n));
    }
    int size() const { return n_; }
    // inverse=true computes the unscaled inverse transform.
    void run(std::complex<float>* a, bool inverse = false) const {
        for (int i = 0; i < n_; ++i) if (rev_[i] > i) std::swap(a[i], a[rev_[i]]);
        for (int len = 2; len <= n_; len <<= 1) {
            const int half = len >> 1, step = n_ / len;
            for (int base = 0; base < n_; base += len)
                for (int k = 0; k < half; ++k) {
                    std::complex<float> w = tw_[k * step];
                    if (inverse) w = std::conj(w);
                    const std::complex<float> u = a[base + k], v = a[base + k + half] * w;
                    a[base + k] = u + v; a[base + k + half] = u - v;
                }
        }
    }
private:
    int n_;
    std::vector<int> rev_;
    std::vector<std::complex<float>> tw_;
};

}  // namespace lyra::dsp::skim
