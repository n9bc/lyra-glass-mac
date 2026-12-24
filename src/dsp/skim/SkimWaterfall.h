// Lyra — CW Skim: the Live tab's waterfall (see CONTEXT.md: CW Skim panel).
//
// A picture of the skim span, apart from the signal finder so that neither its
// speed nor how it looks can change what is found or decoded.  Same spectrum as
// the finder's (~12 Hz bins, 85 ms frames), at any column rate: a column is the
// mean of the frames of its time, at least one each 43 ms.
//
// Each frame is drawn as dB over its own noise floor (the median of the span and
// a little of the band around it), so a receiver gain step (Auto LNA takes 3 dB off
// at once and gives 1 dB back every few seconds) does not darken or brighten
// whole columns.
//
// Keying a carrier on and off spreads it: a clean 5 ms edge is still only 30 dB
// down 150 Hz away, whatever the window or frame length, so a station 50 dB over
// the noise would flare across 300 Hz each time it keys.  That flare is taken
// off, but never another station: keying spreads a line the same to both sides,
// so no more is taken off at a frequency than stands as far to the line's other
// side, no more than clean keying explains (real key clicks stay), and nothing
// beside a line that holds steady.  Pure C++, no Qt.
#pragma once
#include <complex>
#include <functional>
#include <vector>

#include "dsp/skim/SkimFft.h"

namespace lyra::dsp::skim {

// One column of the waterfall.
struct SkimColumn {
    long long          serial = 0;    // goes up by one per column (SkimEngine)
    double             lowHz = 0;     // RF frequency of db[0]
    double             binHz = 0;
    std::vector<float> db;            // dB over the noise floor, lowest frequency first
};

class SkimWaterfall {
public:
    static constexpr double kMinColumnsPerSecond = 1.0, kMaxColumnsPerSecond = 60.0;

    explicit SkimWaterfall(double iqRate);

    // As SkimSignalFinder::setSpan, but what is under way goes on over a move
    // (tuning), each signal at its own frequency: an 85 ms frame would never
    // fill between the steps of a turning knob.
    void setSpan(double centreHz, double lowHz, double highHz);
    // From the next column on.  Clamped to the limits above.
    void setColumnsPerSecond(double perSecond);
    // The IQ stops here (transmitting, lost samples): what comes next does not
    // join on to it.
    void gap();

    // onColumn gets each finished column, without a serial.
    void feed(const std::complex<float>* iq, int n, const std::function<void(SkimColumn&&)>& onColumn);

private:
    void analyseFrame(const std::complex<float>* x);
    bool steady(size_t i) const;
    void addFrame();       // cleans cur_ and adds it to the column

    double rate_;
    SkimFft fft_;
    std::vector<float> window_;
    // The power a line leaves this many bins away: when keyed, and when steady.
    std::vector<float> skirt_, steadySkirt_;
    std::vector<std::complex<float>> pending_, work_;
    double centreHz_ = 0;
    // The bins worked on, binLo_ signed (-n/2..n/2): the span's, which are
    // drawn_ of them from first_, and some on each side.
    int binLo_ = 0, bins_ = 0, first_ = 0, drawn_ = 0;
    double hop_ = 0, nextAt_ = 0;          // samples between frames; where the next starts in pending_
    int framesPerColumn_ = 1;
    // The frame before, the one being cleaned and the one after it, as power
    // over the noise floor.
    std::vector<float> prev_, cur_, next_;
    float prevNoise_ = 0, curNoise_ = 0, nextNoise_ = 0;   // the noise floor of each
    int held_ = 0;                        // how many of them are filled
    std::vector<float> top_, explained_, sorted_;
    std::vector<double> sum_;
    int summed_ = 0;
};

}  // namespace lyra::dsp::skim
