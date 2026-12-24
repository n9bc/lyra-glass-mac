// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Brent Crier (N9BC) - part of Lyra (GPLv3+) per NOTICE.md
//
// Lyra — Deep CW neural CW decoder: tone lock, keying gate and speed.
//
// Looks at the 3200 Hz window the Deep CW model decodes, without changing it
// (the model is trained on raw audio):
//
//   - detectTone   the CW tone to follow in 400-1200 Hz (4096-pt FFT), or
//                  only near the operator's pitch, smoothed across windows
//   - analyse      what that tone's baseband envelope says about the keying:
//                  the p90/p10 ratio (keyed CW swings key-down <-> gaps, ratio
//                  tens to hundreds; dead air or a steady carrier stays flat,
//                  ~4-5), which gates the decoder so the model doesn't invent
//                  text on no signal; the sender's speed, for the panel readout
//                  and the commit rules; and the key-down runs it comes from
//                  (the decoder commits a letter once the gap after it is heard)
//
// The envelope is the tone mixed to baseband through two cascaded 1-pole
// low-pass filters (~90 Hz bandwidth), using incremental phasor rotation.
#pragma once

#include <complex>
#include <vector>

namespace lyra::dsp {

class CwToneTracker {
public:
    static constexpr int    kSr          = 3200;
    static constexpr int    kToneNfft    = 4096;
    static constexpr float  kDefaultTone = 600.0f;
    static constexpr float  kCondBwHz    = 90.0f;
    static constexpr float  kBandLoHz    = 400.0f;
    static constexpr float  kBandHiHz    = 1200.0f;

    // Where to look for the tone.  Default (centerHz <= 0) = strongest tone
    // anywhere in 400-1200 Hz, last 4096 samples.  centerHz > 0 pins the
    // search to centerHz +/- halfSpanHz (the operator's CW pitch), so a louder
    // neighbour outside that window is never locked.  wholeWindow averages the
    // spectrum over the full window instead of only the newest 4096 samples,
    // so a pause in the last 1.28 s can't move the lock off the station.
    struct ToneSearch {
        float centerHz    = 0.0f;
        float halfSpanHz  = 0.0f;
        bool  wholeWindow = false;
    };

    CwToneTracker();

    // Dominant CW tone (Hz), smoothed across calls via an EMA (alpha ~0.3).
    float detectTone(const float* audio, int n);
    float detectTone(const float* audio, int n, const ToneSearch& s);

    // One key-down run, in samples from the window start.  A run touching
    // either edge of the window (end == n: the key is still down) is cut there.
    struct KeyDown { int start, end; };

    // What the tone's envelope says about the window.  All zero / empty for
    // n < 4096.
    struct Keying {
        float ratio = 0.0f;             // p90/p10, the keying gate's metric
        // Speed (WPM): measure the complete key-down runs, split them into
        // dits and dahs and WPM = 1200 / dot_ms (PARIS).  0 when there isn't
        // enough keying to judge.  Approximate — for the panel readout and the
        // commit rules.
        float wpm = 0.0f;
        // The envelope thresholded with hysteresis about the key-up/key-down
        // midpoint, dropouts bridged and blips left out, in time order.
        std::vector<KeyDown> keyDown;
    };
    Keying analyse(const float* audio, int n, float toneHz) const;

    // The tone's baseband envelope, one value per input sample.
    std::vector<float> keyingEnvelope(const float* audio, int n, float toneHz) const;

    // The tone the last detectTone() locked to (kDefaultTone before the first).
    float lockedTone() const { return toneEma_ > 0.0f ? toneEma_ : kDefaultTone; }

private:
    static std::vector<KeyDown> keyDownRuns(const std::vector<float>& env, float lo, float hi);
    static float wpmOf(const std::vector<KeyDown>& runs, int n);
    void fft(std::vector<std::complex<double>>& a) const;   // radix-2, size kToneNfft

    std::vector<int>                  rev_;      // bit-reversal permutation (4096)
    std::vector<std::complex<double>> tw_;       // twiddles (2048)
    std::vector<double>               toneHann_; // Hann window for tone FFT (4096)
    float                             toneEma_ = 0.0f; // smoothed tone (Hz), 0 = unset
};

}  // namespace lyra::dsp
