// Lyra — CW Skim: signal finder.
//
// Watches RX1 IQ and reports the keyed CW signals inside the skim span (see
// CONTEXT.md: Skim span).  Keeps about 4 s of ~12 Hz-resolution spectra; a
// bin is a signal when it stands 6 dB over the local noise floor and is keyed
// (its p90/p10 power over those seconds is over 10 dB, which rejects steady
// carriers).  A strong signal must also be keyed across its neighbourhood (the
// strongest bin within 50 Hz), which rejects carriers that wobble or drift
// slowly: they rise and fall in any one bin but not across the neighbourhood.
// Peaks closer than 80 Hz are one signal.  Pure C++, no Qt.
#pragma once
#include <complex>
#include <vector>

#include "dsp/skim/SkimFft.h"

namespace lyra::dsp::skim {

struct SkimSignal {
    double freqHz = 0;   // absolute RF frequency
    float  snrDb  = 0;   // over the local noise floor
};

class SkimSignalFinder {
public:
    explicit SkimSignalFinder(double iqRate);

    // centreHz: RF frequency at the middle of the IQ.  lowHz/highHz: the skim
    // span (absolute).  Clears the history.
    void setSpan(double centreHz, double lowHz, double highHz);

    void feed(const std::complex<float>* iq, int n);

    std::vector<SkimSignal> signals() const;

private:
    void analyseFrame();

    double rate_;
    SkimFft fft_;
    std::vector<float> window_;
    std::vector<std::complex<float>> pending_, work_;
    double centreHz_ = 0, lowHz_ = 0, highHz_ = 0;
    int binLo_ = 0, binHi_ = 0;           // analysed bins, signed (-n/2..n/2)
    int histFrames_ = 0;
    std::vector<std::vector<float>> hist_; // ring of frames, power per analysed bin
    int histNext_ = 0, histCount_ = 0;
};

}  // namespace lyra::dsp::skim
