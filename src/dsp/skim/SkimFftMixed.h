// Lyra — CW Skim: complex FFT for sizes 2^a * 3^b * 5^c (recursive mixed radix).
// Used once per block for the channelizer's wide forward transform.
#pragma once
#include <cmath>
#include <complex>
#include <vector>

namespace lyra::dsp::skim {

class SkimFftMixed {
public:
    explicit SkimFftMixed(int n) : n_(n), tw_(n) {
        for (int k = 0; k < n; ++k) tw_[k] = std::polar(1.0, -2.0 * M_PI * k / n);
        scratch_.resize(2 * n);
    }
    int size() const { return n_; }
    void run(std::complex<float>* a) {
        std::vector<std::complex<double>> x(a, a + n_);
        std::vector<std::complex<double>> y(n_);
        rec(x.data(), y.data(), n_, 1);
        for (int i = 0; i < n_; ++i) a[i] = std::complex<float>(y[i]);
    }
private:
    // out[k] = sum_j in[j*stride] W_n^{jk}, n | n_
    void rec(const std::complex<double>* in, std::complex<double>* out, int n, int stride) {
        if (n == 1) { out[0] = in[0]; return; }
        const int p = (n % 2 == 0) ? 2 : (n % 3 == 0) ? 3 : 5;
        const int m = n / p;
        for (int r = 0; r < p; ++r) rec(in + r * stride, out + r * m, m, stride * p);
        std::vector<std::complex<double>> t(n);
        const int twStep = n_ / n;
        for (int k = 0; k < n; ++k) {
            std::complex<double> acc = 0;
            for (int r = 0; r < p; ++r) acc += out[r * m + (k % m)] * tw_[(size_t(r) * k * twStep) % n_];
            t[k] = acc;
        }
        std::copy(t.begin(), t.end(), out);
    }
    int n_;
    std::vector<std::complex<double>> tw_, scratch_;
};

}  // namespace lyra::dsp::skim
