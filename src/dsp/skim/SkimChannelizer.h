// Lyra — CW Skim: channelizer.
//
// Cuts one narrow audio channel per followed signal out of RX1 IQ, ready for
// Deep CW: mono float audio at 3200 sps with the signal sitting at 600 Hz and
// everything more than ~100 Hz away from it removed.  An overlap-save FFT
// filter bank: one wide forward FFT per block is shared by every channel; each
// channel then costs only a small inverse FFT.  Each channel has its own AGC.
// Pure C++, no Qt.
#pragma once
#include <complex>
#include <functional>
#include <map>
#include <vector>

#include "dsp/skim/SkimFft.h"
#include "dsp/skim/SkimFftMixed.h"

namespace lyra::dsp::skim {

class SkimChannelizer {
public:
    static constexpr double kOutRate = 3200.0;
    static constexpr double kToneHz  = 600.0;

    // iqRate must be a multiple of 3200 (48k, 96k, 192k and 384k all are).
    explicit SkimChannelizer(double iqRate);

    void setCentre(double centreHz) { centreHz_ = centreHz; }

    // Returns the channel id.  Channels can be added and removed between feeds.
    int  addChannel(double freqHz);
    void removeChannel(int id);

    using Sink = std::function<void(int id, const float* audio, int n)>;
    void feed(const std::complex<float>* iq, int n, const Sink& out);

private:
    struct Channel { double freqHz; long long blocks = 0; float peak = 1e-6f; };
    void processBlock(const Sink& out);

    double rate_;
    int D_, M_, N_, S_;                         // decimation, small FFT, big FFT, step
    SkimFftMixed bigFft_;
    SkimFft smallFft_;
    std::vector<std::complex<float>> H_;        // filter response at bin offsets -kb..kb
    int kb_ = 0;                                // filter half-width in big-FFT bins
    double centreHz_ = 0;
    std::vector<std::complex<float>> inBuf_, X_, Z_;
    std::vector<float> audio_;
    std::map<int, Channel> channels_;
    int nextId_ = 1;
};

}  // namespace lyra::dsp::skim
