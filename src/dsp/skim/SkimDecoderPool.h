// Lyra — CW Skim: Deep CW decoder pool.
//
// Runs one Deep CW decode per followed signal (channel), off the audio thread.
// Each channel keeps the last 6 s of its 3200 sps audio (from SkimChannelizer,
// signal at 600 Hz).  Whenever a channel has gathered `cadenceS` of new audio
// it is queued; a small pool of workers, each with its own DeepCwModel,
// decodes the 6 s window, lines it up with the channel's text so far and
// commits the new characters older than the commit guard, so each comes out
// once (SkimCopy).  A keying gate skips windows with no keyed CW so the model
// rarely invents text from noise.  It is lower than the main CW Decoder's
// (p90/p10 of 4, not 9): most stations a skimmer hears are weak, and at 9
// Deep CW was not even tried on ones it copies well.
//
// Driven by audio time, not the wall clock: push() as fast as you like, and
// drain() waits until every queued decode is done (tests, IQ playback).
#pragma once
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "dsp/skim/SkimCopy.h"

namespace lyra::dsp { class DeepCwModel; }

namespace lyra::dsp::skim {

class SkimDecoderPool {
public:
    struct Options {
        int    workers  = 2;
        double cadenceS = 2.0;   // re-decode each channel after this much new audio
        double guardS   = 0.5;   // commit delay: chars must be older than this
        // Live use (false): if a channel's last window is still waiting for a
        // worker, the newer window replaces it, so the cadence stretches when
        // the pool falls behind.  Playback and tests (true): push() waits
        // instead, so no audio is skipped.
        bool   waitWhenBehind = false;
        // Decode at most this many channels (0 = all), so a band full of
        // signals cannot outrun the workers: channels copying text first, then
        // ones not yet given a fair try, then ones that copied before, the
        // strongest first in each.  The rest wait until a place frees up; what
        // was already decoded of them still comes out.
        int    maxChannels = 0;
    };

    SkimDecoderPool();
    explicit SkimDecoderPool(Options o);
    ~SkimDecoderPool();
    SkimDecoderPool(const SkimDecoderPool&) = delete;
    SkimDecoderPool& operator=(const SkimDecoderPool&) = delete;

    // Loads <dir>/<stem>.onnx once per worker and starts the workers.
    bool loadModel(const std::string& dir, const std::string& stem = "deepcw");
    bool ready() const { return !models_.empty(); }
    const std::string& lastError() const { return lastError_; }

    // Audio for one channel at 3200 sps (signal at 600 Hz).  Any thread.
    void push(int channel, const float* audio, int n);
    void removeChannel(int channel);
    // How strong a channel's signal is (SNR, dB): ranks channels when there
    // are more than maxChannels.  Any thread.
    void setStrength(int channel, float snrDb);

    // Waits until no decode is queued or running.
    void drain();

    // New committed text for a channel, and the sender's WPM (0 = unknown).
    // Fires on a worker thread.
    std::function<void(int channel, const std::string& text, int wpm)> onText;

private:
    struct Chan {
        std::vector<float> ring;      // last 6 s
        double audioS    = 0;         // seconds pushed so far
        double sinceS    = 0;         // new audio since last queued
        SkimCopy copy;                // the text so far, as far as the next window needs it
        bool   queued    = false;     // a job for this channel is waiting
        int    busy      = 0;         // jobs running
        bool   removed   = false;
        float  strength  = 0;         // SNR (dB), from setStrength()
        int    tries     = 0;         // windows decoded so far
        double lastCopyS = -1e9;      // end of the last window that copied 2+ characters
    };
    // Whether a channel is among the maxChannels to decode (call with mx_ held).
    bool inBudget(int channel) const;
    struct Job { int channel; std::vector<float> window; double endS; };   // no window: over budget
    void worker(int idx);
    // Returns the committed text (and sets wpm); runs without the lock.
    std::string decodeOne(DeepCwModel& m, const std::vector<float>& window, double endS,
                          SkimCopy& copy, int& wpm);

    Options opt_;
    std::vector<std::unique_ptr<DeepCwModel>> models_;
    std::vector<std::thread> threads_;
    std::mutex mx_;
    std::condition_variable cv_, idle_;
    std::map<int, Chan> chans_;
    std::deque<Job> queue_;
    int running_ = 0;
    bool stop_ = false;
    std::string lastError_;
};

}  // namespace lyra::dsp::skim
