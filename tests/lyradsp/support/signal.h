// LyraDSP test signals: seeded, so one seed always gives the same samples.
//
// The driver's only random source is xorshift64*, seeded per case.  Gaussian
// noise comes from Box-Muller over it; tones come from a double phase
// accumulator.  The libm calls in this file are std::sqrt, std::log and
// std::sin (noise and tones) and std::pow (dbfsToAmplitude, which sets the
// case amplitudes), so the results depend on the platform libm.  No <random>
// distribution is used: their output is implementation-defined.
//
// Verified: the rx_usb golden is byte-identical across runs in one build tree,
// and between a tree with no build type (-O0) and RelWithDebInfo (-O2), with
// Apple clang 21.0.0, the macOS 27.2 SDK on arm64, the same libwdsp.dylib and
// the pinned wisdom.  Other compilers, libm versions and machines are not
// verified, so goldens are only comparable within that toolchain.
#pragma once

#include <cmath>
#include <cstdint>
#include <numbers>

namespace lyradsp_test {

// Cosines are taken as sin(x + pi/2): a sin and a cos of one argument would let
// the compiler fuse them into one sincos call whose results can differ in the
// last bit from separate calls, so a golden would depend on the optimizer.
inline constexpr double kHalfPi = std::numbers::pi / 2.0;

// xorshift64* (shifts 12, 25, 27; multiplier 0x2545F4914F6CDD1D).
class XorShift64Star {
public:
    // A zero state would stay zero forever; seed 0 maps to a fixed constant.
    explicit XorShift64Star(uint64_t seed)
        : state_(seed != 0 ? seed : 0x9E3779B97F4A7C15ull) {}

    uint64_t next()
    {
        state_ ^= state_ >> 12;
        state_ ^= state_ << 25;
        state_ ^= state_ >> 27;
        return state_ * 0x2545F4914F6CDD1Dull;
    }

    // Uniform in [0, 1), from the top 53 bits.
    double uniform() { return static_cast<double>(next() >> 11) * 0x1.0p-53; }

private:
    uint64_t state_;
};

// Unit-variance Gaussian samples by Box-Muller; each pair of uniforms gives
// two samples, the second returned by the following call.
class GaussianNoise {
public:
    explicit GaussianNoise(uint64_t seed) : rng_(seed) {}

    double next()
    {
        if (haveSpare_) {
            haveSpare_ = false;
            return spare_;
        }
        const double u1 = 1.0 - rng_.uniform();   // (0, 1]: log stays finite
        const double u2 = rng_.uniform();
        const double r = std::sqrt(-2.0 * std::log(u1));
        const double theta = 2.0 * std::numbers::pi * u2;
        spare_ = r * std::sin(theta);
        haveSpare_ = true;
        return r * std::sin(theta + kHalfPi);   // the cos term, through sin only
    }

private:
    XorShift64Star rng_;
    double spare_ = 0.0;
    bool haveSpare_ = false;
};

// A complex tone A * exp(j * phase) from a double phase accumulator kept in
// [0, 2*pi).  A negative frequency gives a tone below the centre.
class ComplexTone {
public:
    ComplexTone(double freqHz, double rateHz, double amplitude)
        : increment_(2.0 * std::numbers::pi * freqHz / rateHz), amplitude_(amplitude) {}

    void next(double *i, double *q)
    {
        *i = amplitude_ * std::sin(phase_ + kHalfPi);   // the cos term, through sin only
        *q = amplitude_ * std::sin(phase_);
        phase_ += increment_;
        if (phase_ >= 2.0 * std::numbers::pi)
            phase_ -= 2.0 * std::numbers::pi;
        else if (phase_ < 0.0)
            phase_ += 2.0 * std::numbers::pi;
    }

private:
    double phase_ = 0.0;
    double increment_;
    double amplitude_;
};

// dBFS relative to a full-scale complex amplitude of 1.0: a complex tone of
// amplitude dbfsToAmplitude(x) has power x dBFS, and complex noise has power
// x dBFS when each of I and Q has standard deviation dbfsToAmplitude(x) / sqrt(2).
inline double dbfsToAmplitude(double dbfs) { return std::pow(10.0, dbfs / 20.0); }

}  // namespace lyradsp_test
