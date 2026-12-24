// Lyra — CW Skim: the whole skimmer (see CONTEXT.md: CW Skim).
//
// RX1 IQ in, Skim rows and Skim spots out.  Ties together the signal finder
// (which keyed signals are in the skim span), the channelizer (one narrow
// audio channel per followed signal), the Deep CW decoder pool (text per
// channel) and the Skim spot rules (which decoded calls become Skim spots).
//
// process() runs on one thread (the CW Skim worker, or a test); decoded text
// arrives on the pool's worker threads; rows() and spots() may be read from
// any thread.  Time is audio time (startMs + samples processed), so IQ
// playback faster than real time ages rows and spots correctly.
// Pure C++, no Qt.
#pragma once
#include <atomic>
#include <complex>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "dsp/skim/SkimSpotRules.h"
#include "dsp/skim/SkimWaterfall.h"

namespace lyra::dsp::skim {

class SkimSignalFinder;
struct SkimSignal;
class SkimChannelizer;
class SkimDecoderPool;

// One signal CW Skim is following (CONTEXT.md: Skim row).
struct SkimRow {
    int         id = 0;
    double      freqHz = 0;       // absolute RF frequency
    float       snrDb = 0;
    int         wpm = 0;          // 0 = not known yet
    std::string text;             // decoded text so far (the last few hundred characters)
    long long   firstSeenMs = 0;
    long long   lastHeardMs = 0;  // last time Deep CW copied two or more characters on it (firstSeenMs until then)
};

class SkimEngine {
public:
    struct Options {
        double    iqRate = 96000;
        int       workers = 2;
        // Live (false): the decoder pool skips stale windows when it falls
        // behind.  Playback and tests (true): it waits, so nothing is skipped.
        bool      waitWhenBehind = false;
        // The radio's IQ is spectrally reversed (RF = centre - baseband offset).
        bool      spectrumReversed = false;
        long long startMs = 0;    // wall-clock ms at the first sample
        long long columnSerial = 0;   // the last waterfall column's serial of the engine before this one
        // A decoded call with no real DXCC prefix is never spotted unless it
        // is a Known call (SkimSpotRules).  Empty: every prefix counts.
        // Called from the pool's worker threads, so it must be thread-safe.
        std::function<bool(const std::string&)> hasRealPrefix;
    };

    explicit SkimEngine(Options o);
    ~SkimEngine();
    SkimEngine(const SkimEngine&) = delete;
    SkimEngine& operator=(const SkimEngine&) = delete;

    // Loads the Deep CW model (<dir>/<stem>.onnx) for every pool worker.
    bool loadModel(const std::string& dir, const std::string& stem = "deepcw");
    bool ready() const;
    std::string lastError() const;

    // Known calls (CONTEXT.md: Known call).  Called from the pool's worker
    // threads, so it must be thread-safe.
    void setKnownCall(std::function<bool(const std::string&)> isKnown);

    // RX1's centre and the skim span (absolute Hz).  A new span drops the
    // rows outside it; clearSpan() (tuned outside the CW segment) drops all.
    // Call these on the process() thread.
    void setSpan(double centreHz, double lowHz, double highHz);
    void clearSpan();

    // While transmitting nothing is processed and no row or spot is made.
    void setTransmitting(bool on);

    // RX1 IQ (one thread only).  joins: the places in it, in order, where
    // samples are missing before.  Only the waterfall starts afresh there.
    void process(const std::complex<float>* iq, int n, const std::vector<int>& joins = {});

    // Waits until every queued decode is done (playback, tests).
    void drain();

    long long nowMs() const;
    std::vector<SkimRow> rows() const;
    std::vector<SkimSpot> spots() const;

    // The Live tab's waterfall (any thread), apart from the half-second looks
    // that find and follow signals.  0 columns a second: nothing is drawn and
    // nothing is worked out for it.
    static constexpr size_t kKeptColumns = 120;       // the waterfall's width
    void setColumnsPerSecond(double perSecond) { columnsPerSecond_.store(perSecond); }
    // The columns after `serial`, oldest first, of the last kKeptColumns: a
    // reader that passes the last serial it has gets each column once.
    std::vector<SkimColumn> columnsAfter(long long serial) const;
    long long columnSerial() const { return columnSerial_.load(); }   // the newest column's

private:
    struct Track {
        int       rowId = 0;
        long long lastFoundMs = 0; // the finder last reported it
        std::string word;          // partial word not yet given to the spot rules
        std::vector<int> wpms;     // the last few windows' WPM
    };
    struct Opened { double hz; long long ms; int rowId; };   // rowId 0: a sweep step, no row
    // A new signal at hz is a sweeping carrier's next step, or sits beside a
    // row just dropped for copying nothing (call with mx_ held).
    bool sweepOrNearDropped(double hz, const std::vector<SkimSignal>& found, long long now);
    void onText(int channel, const std::string& text, int wpm);
    void updateTracks();
    void feedWaterfall(const std::complex<float>* iq, int n, const std::vector<int>& joins);
    void expire();

    Options opt_;
    std::unique_ptr<SkimSignalFinder> finder_;
    std::unique_ptr<SkimChannelizer>  chan_;
    SkimWaterfall waterfall_;
    std::unique_ptr<SkimDecoderPool>  pool_;

    mutable std::mutex mx_;           // rows_, columns_, tracks_, rules_
    std::map<int, SkimRow> rows_;     // by row id
    std::deque<SkimColumn> columns_;  // under mx_, oldest first
    std::map<int, Track>   tracks_;   // signals being decoded, by channel id
    std::vector<Opened>    opened_;   // recent row openings and sweep steps
    std::vector<Opened>    dropped_;  // rows recently dropped for copying nothing
    int nextRowId_ = 1;
    SkimSpotRules rules_;
    std::function<bool(const std::string&)> isKnown_;

    bool   haveSpan_ = false;
    double centreHz_ = 0, lowHz_ = 0, highHz_ = 0;
    std::atomic<bool> transmitting_{false};
    std::atomic<long long> samples_{0};
    std::atomic<double> columnsPerSecond_{0};
    double waterfallSpeed_ = 0;        // what waterfall_ runs at, 0 = stopped
    std::atomic<long long> columnSerial_{0};
    long long nextLookSamples_ = 0;
    std::vector<std::complex<float>> flipped_;
};

}  // namespace lyra::dsp::skim
