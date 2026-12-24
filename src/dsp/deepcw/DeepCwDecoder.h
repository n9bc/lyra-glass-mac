// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Brent Crier (N9BC) - part of Lyra (GPLv3+) per NOTICE.md
//
// Lyra — Deep CW neural CW decoder: streaming adapter.
//
// Same shape as the classic fldigi-port decoder (src/dsp/CwDecoder.h) so it
// drops into WdspEngine beside it: setSampleRate(), process(mono,nframes),
// reset(), and a decoded-text callback.
//
// Streaming design: a rolling 6 s window at 3200 Hz is re-decoded several
// times per second on a WORKER THREAD (never the audio callback), and
// characters are committed with FRAME-TIMED COMMIT — each decoded char carries
// a frame time, and is emitted exactly once when its audio has settled: as
// soon as the letter gap after it has been heard (a key-up of 2.5 dits, in
// keying that fits the speed being tracked), or when it is older than `guard`
// seconds (1.3 s, more below 20 WPM) if that can't be told: no such gap, no
// speed yet, or a station at another speed or too weak to follow.  A char's
// estimated time moves a little between windows, so "exactly once" is decided
// by lining each window up with the chars already committed (identity + time),
// not by the time threshold alone.  Both rules are in DeepCwCommit.h.  So text
// STREAMS character-by-character into an accumulating transcript (~0.5 s after
// most letters end), instead of dumping/replacing a whole window.  onText
// therefore delivers INCREMENTAL committed text to append (not a full-window
// snapshot).
//
// Threading: the audio thread calls process()/reset() (which only decimate +
// buffer — cheap); the worker thread runs inference and fires onText.  The
// owner marshals onText to the GUI thread via a queued signal.
#pragma once

#include <atomic>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "dsp/deepcw/DeepCwModel.h"
#include "dsp/deepcw/DeepCwResampler.h"

namespace lyra::dsp {

class DeepCwDecoder {
public:
    DeepCwDecoder();
    ~DeepCwDecoder();

    DeepCwDecoder(const DeepCwDecoder&)            = delete;
    DeepCwDecoder& operator=(const DeepCwDecoder&) = delete;

    // Load <modelDir>/<stem>.onnx (+ sidecar); starts the worker on success.
    // Returns ready().
    bool loadModel(const std::string& modelDir,
                   const std::string& stem = DeepCwModel::kFileStem);
    bool ready() const { return model_.ready(); }

    // CTC blank-logit penalty, live-adjustable (audio-thread-safe atomic).
    // Higher = recover more dropped chars on weak audio, more spurious chars on
    // strong signals.  Initial value from LYRA_CW_BLANKPEN (default 0).
    float blankPenalty() const { return blankPen_.load(std::memory_order_relaxed); }
    void  setBlankPenalty(float p) { blankPen_.store(p, std::memory_order_relaxed); }
    const std::string& lastError() const { return model_.lastError(); }

    void setSampleRate(double hz);      // input rate (default 48 kHz)

    // Operator's CW pitch (Hz).  The tone lock searches only +/- 80 Hz around
    // it, so a louder station elsewhere in the passband never drives the
    // keying gate or the speed estimate.  0 = the loudest tone in 400-1200 Hz
    // (also forced by LYRA_CW_TONELOCK=loudest).
    void setToneHz(double hz) { toneHz_.store(static_cast<float>(hz),
                                              std::memory_order_relaxed); }

    // Explicitly stop the worker thread and join it.  Idempotent — safe to
    // call from an owner's teardown path even though ~DeepCwDecoder() calls
    // it again.  Callers that own objects the worker's callbacks
    // (onText/onWpm) dereference MUST call this and let it return BEFORE
    // destroying those objects, since the callbacks fire synchronously off
    // this worker thread and joining is the only way to guarantee none is
    // left in flight.
    void stop() { stopWorker(); }

    // Fires from the worker thread with the newly-committed characters to append
    // to the transcript (incremental, may be empty).
    std::function<void(const std::string& newText)> onText;

    // Fires from the worker thread with the estimated RX speed (WPM) when it
    // changes; 0 = indeterminate.
    std::function<void(int wpm)> onWpm;

    // hot path (audio thread) — decimate + buffer only; no inference here.
    void process(const float* mono, int nframes);
    void reset();

private:
    void startWorker();
    void stopWorker();
    void workerLoop();

    DeepCwModel     model_;
    DeepCwResampler decim_{48000.0, 3200.0};
    std::atomic<float> blankPen_{0.0f}; // CTC blank penalty (live, UI↔worker)
    std::atomic<float> toneHz_{0.0f};   // operator CW pitch (0 = loudest tone)

    // Tuning, fixed at construction (env overrides for A/B -- see the .cpp).
    bool   pinTone_   = true;
    float  keyingMin_ = 9.0f;

    // Shared rolling window (audio thread writes, worker reads), under mx_.
    std::mutex          mx_;
    std::vector<float>  ring_;          // fixed 6 s @ 3200 Hz, zero-padded
    long long           total3200_ = 0; // cumulative 3200 Hz samples seen
    double              committedT_ = 0.0; // newest committed char / silence (s)
    unsigned            gen_ = 0;       // bumped on reset() to discard in-flight
    bool                idleGap_ = false; // worker-only: in a keyed-CW pause
    int                 lastWpm_ = 0;     // worker-only: last emitted WPM
    std::vector<float>  tmp_;           // decimator scratch (audio thread)

    // Worker.
    std::thread             worker_;
    std::atomic<bool>       running_{false};
    std::condition_variable cv_;
};

}  // namespace lyra::dsp
