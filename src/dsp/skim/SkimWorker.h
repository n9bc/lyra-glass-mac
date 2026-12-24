// Lyra — CW Skim: the worker thread around SkimEngine.
//
// feed() is called by WdspEngine's RX worker with every RX1 IQ block.  It
// never blocks: it copies the block into a lock-free single-producer ring
// (dropping the newest samples if the ring is full) and returns.  The CW Skim
// thread drains the ring into a SkimEngine, which it (re)builds whenever the
// IQ rate changes.  Settings (on/off, span, transmitting) come from the main
// thread and are applied on the CW Skim thread.  Pure C++, no Qt.
#pragma once
#include <atomic>
#include <complex>
#include <condition_variable>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "dsp/skim/SkimEngine.h"
#include "dsp/skim/SkimSpan.h"

namespace lyra::dsp::skim {

class SkimWorker {
public:
    enum class State { Off, Loading, NoModel, OutsideSegment, Transmitting, Running };

    struct Config {
        std::string modelDir;
        std::string modelStem = "deepcw";
        int  workers = 2;
        bool waitWhenBehind = false;   // true for IQ playback
        bool spectrumReversed = false;
        // See SkimEngine::Options::hasRealPrefix.
        std::function<bool(const std::string&)> hasRealPrefix;
    };

    SkimWorker();
    ~SkimWorker();
    SkimWorker(const SkimWorker&) = delete;
    SkimWorker& operator=(const SkimWorker&) = delete;

    // --- main thread ---
    void setConfig(const Config& c);           // takes effect at the next start
    void setEnabled(bool on);                  // starts / stops the CW Skim thread
    bool enabled() const { return enabled_.load(); }
    // RX1's centre and the skim span; nullopt = outside the CW segment.
    void setSpan(double centreHz, std::optional<Segment> span);
    void setTransmitting(bool on);
    void setKnownCall(std::function<bool(const std::string&)> isKnown);

    State state() const { return state_.load(); }
    std::string lastError() const;
    std::vector<SkimRow>  rows() const;
    std::vector<SkimSpot> spots() const;
    // The Live tab's waterfall: see SkimEngine.  Serials go on from one engine
    // to the next (off and on, a new IQ rate), so none is used twice.
    void setColumnsPerSecond(double perSecond) { columnsPerSecond_.store(perSecond); }   // at once
    std::vector<SkimColumn> columnsAfter(long long serial) const;
    long long columnSerial() const;
    long long droppedSamples() const { return dropped_.load(); }
    int iqRate() const { return rate_.load(); }   // 0 until IQ has arrived

    // --- RX worker thread (never blocks) ---
    void feed(const double* interleavedIq, int nframes, int iqRate);

private:
    void run();
    // joins: the places in what comes out where samples were dropped before.
    size_t pop(std::complex<float>* out, size_t max, std::vector<int>& joins);
    std::shared_ptr<SkimEngine> takeEngine();   // engine_ out, its column serial kept

    // SPSC ring: free-running head/tail, power-of-two capacity.
    std::vector<std::complex<float>> ring_;
    std::vector<unsigned char> joins_;   // beside ring_: 1 where samples were dropped just before
    bool droppedLast_ = false;           // feed()'s own: the last samples it got did not fit
    size_t mask_ = 0;
    std::atomic<size_t> head_{0}, tail_{0};
    std::atomic<int> rate_{0};
    std::atomic<long long> dropped_{0};

    std::atomic<bool> enabled_{false};
    std::atomic<State> state_{State::Off};
    std::atomic<double> columnsPerSecond_{0};

    mutable std::mutex mx_;     // everything below
    std::condition_variable cv_;
    Config cfg_;
    bool   stop_ = false;
    bool   spanSet_ = false;
    double centreHz_ = 0;
    std::optional<Segment> span_;
    bool   transmitting_ = false;
    std::function<bool(const std::string&)> isKnown_;
    std::string error_;
    std::shared_ptr<SkimEngine> engine_;   // read by rows()/spots() under mx_
    long long columnSerial_ = 0;           // the last column of the engines before engine_
    std::thread thread_;
};

}  // namespace lyra::dsp::skim
