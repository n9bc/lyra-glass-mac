// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Brent Crier (N9BC) - part of Lyra (GPLv3+) per NOTICE.md
//
// Lyra — Deep CW neural CW decoder: audio -> log-magnitude spectrogram.
//
// The front-end the Deep CW model expects, per its published metadata
// (deepcw-engine model.onnx.json): 3200 Hz audio, STFT n_fft=256, hop=48,
// periodic Hann window, centred frames (reflect pad n_fft/2), |mag|, the 65
// bins spanning 400-1200 Hz, log1p.  No further normalisation.
//
// Output layout: row-major freq-major, element (f, t) at outTile[f * T + t].
// DeepCwModel transposes it to the model's [batch, 1, time, freq] input.
//
// The FFT is a from-scratch radix-2 implementation; no third-party (and no
// AGPL) code is used.
#pragma once

#include <complex>
#include <vector>

namespace lyra::dsp {

class DeepCwSpectrogram {
public:
    static constexpr int kNFft     = 256;
    static constexpr int kHop      = 48;
    static constexpr int kFreqBins = 65;    // bins 32..96 (400-1200 Hz @3200)
    static constexpr int kBinLo    = 32;    // ceil(400 / 12.5)

    DeepCwSpectrogram();

    // audio: mono @ 3200 Hz, `n` samples.  Fills `outTile` (resized to 65*T)
    // and sets `T` = number of STFT frames = 1 + n/hop.
    void compute(const float* audio, int n, std::vector<float>& outTile, int& T);

private:
    void fft256(std::complex<float>* a) const;   // in-place radix-2, N=256

    std::vector<float>          hann_;    // 256 Hann-window coefficients
    std::vector<int>            rev_;      // bit-reversal permutation (256)
    std::vector<std::complex<float>> tw_;  // twiddle factors
};

}  // namespace lyra::dsp
